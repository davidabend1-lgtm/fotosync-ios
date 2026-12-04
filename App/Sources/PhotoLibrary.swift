import FotoSyncCore
import Foundation
import Photos

/// Liest die Fotomediathek und exportiert Originaldateien.
///
/// Version 1 sichert pro Foto bzw. Video die Originaldatei. Bei Live Photos
/// ist das das Foto, bearbeitete Fassungen werden noch nicht gesichert.
final class PhotoLibrary: AssetExporter, @unchecked Sendable {
    enum PhotoError: LocalizedError {
        case notAuthorized

        var errorDescription: String? {
            "Kein Zugriff auf die Fotos. Bitte in den Einstellungen erlauben."
        }
    }

    /// Foto existiert nicht mehr oder hat keine Originaldatei: dauerhaft überspringen.
    enum AssetGone: LocalizedError, PermanentAssetError {
        case deleted(String)
        case noResource(String)

        var errorDescription: String? {
            switch self {
            case .deleted: return "Foto wurde inzwischen gelöscht."
            case .noResource: return "Keine Originaldatei gefunden."
            }
        }
    }

    private let tokenKey = "photoChangeToken"
    private let defaults: UserDefaults
    private let tempDirectory: URL

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        tempDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("Export", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
    }

    // MARK: - Berechtigung

    /// Voller oder eingeschränkter Zugriff. Bei eingeschränktem Zugriff („Ausgewählte Fotos“)
    /// sichert die App nur die freigegebenen Fotos, wie es die App-Store-Richtlinien erwarten.
    static var isAuthorized: Bool {
        isGranted(PHPhotoLibrary.authorizationStatus(for: .readWrite))
    }

    /// `true`, wenn nur ausgewählte Fotos freigegeben sind.
    static var isLimited: Bool {
        PHPhotoLibrary.authorizationStatus(for: .readWrite) == .limited
    }

    static func requestAuthorization() async -> Bool {
        isGranted(await PHPhotoLibrary.requestAuthorization(for: .readWrite))
    }

    private static func isGranted(_ status: PHAuthorizationStatus) -> Bool {
        status == .authorized || status == .limited
    }

    // MARK: - Neue Fotos finden

    /// Liefert alle Fotos und Videos, die seit dem letzten bestätigten Stand neu sind.
    /// Beim ersten Mal (oder wenn iOS die Änderungshistorie verworfen hat) die ganze Mediathek.
    /// Erst nach `commit(_:)` gilt der neue Stand, damit bei einem Abbruch nichts verloren geht.
    func newAssets() throws -> (assets: [AssetDescriptor], token: PHPersistentChangeToken) {
        guard Self.isAuthorized else { throw PhotoError.notAuthorized }
        let library = PHPhotoLibrary.shared()
        let currentToken = library.currentChangeToken

        let result: [AssetDescriptor]
        if let token = loadToken(), let changed = try? changedIdentifiers(since: token) {
            result = descriptors(for: Array(changed))
        } else {
            result = allDescriptors()
        }
        return (result, currentToken)
    }

    func commit(_ token: PHPersistentChangeToken) {
        saveToken(token)
    }

    /// Setzt die Änderungserkennung zurück, damit beim nächsten Lauf alles geprüft wird.
    func resetChangeTracking() {
        defaults.removeObject(forKey: tokenKey)
    }

    private func changedIdentifiers(since token: PHPersistentChangeToken) throws -> Set<String> {
        var ids = Set<String>()
        for change in try PHPhotoLibrary.shared().fetchPersistentChanges(since: token) {
            let details = try change.changeDetails(for: .asset)
            ids.formUnion(details.insertedLocalIdentifiers)
            ids.formUnion(details.updatedLocalIdentifiers)
        }
        return ids
    }

    private func allDescriptors() -> [AssetDescriptor] {
        let options = PHFetchOptions()
        options.includeHiddenAssets = true
        options.predicate = NSPredicate(format: "mediaType == %d || mediaType == %d",
                                        PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
        let assets = PHAsset.fetchAssets(with: options)
        var result: [AssetDescriptor] = []
        result.reserveCapacity(assets.count)
        assets.enumerateObjects { asset, _, _ in
            if let d = Self.descriptor(for: asset) { result.append(d) }
        }
        return result
    }

    private func descriptors(for ids: [String]) -> [AssetDescriptor] {
        guard !ids.isEmpty else { return [] }
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        var result: [AssetDescriptor] = []
        assets.enumerateObjects { asset, _, _ in
            guard asset.mediaType == .image || asset.mediaType == .video else { return }
            if let d = Self.descriptor(for: asset) { result.append(d) }
        }
        return result
    }

    private static func descriptor(for asset: PHAsset) -> AssetDescriptor? {
        guard let resource = originalResource(for: asset) else { return nil }
        return AssetDescriptor(id: asset.localIdentifier,
                               creationDate: asset.creationDate ?? Date(timeIntervalSince1970: 0),
                               originalFilename: resource.originalFilename)
    }

    private static func originalResource(for asset: PHAsset) -> PHAssetResource? {
        let resources = PHAssetResource.assetResources(for: asset)
        let preferred: [PHAssetResourceType] = asset.mediaType == .video ? [.video] : [.photo]
        return resources.first { preferred.contains($0.type) } ?? resources.first
    }

    // MARK: - Export

    func exportOriginal(of asset: AssetDescriptor) async throws -> URL {
        guard let phAsset = PHAsset.fetchAssets(withLocalIdentifiers: [asset.id], options: nil).firstObject else {
            throw AssetGone.deleted(asset.id)
        }
        guard let resource = Self.originalResource(for: phAsset) else {
            throw AssetGone.noResource(asset.id)
        }
        let target = tempDirectory.appendingPathComponent(UUID().uuidString)
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true // Originale aus iCloud laden

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                PHAssetResourceManager.default().writeData(for: resource, toFile: target, options: options) { error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                }
            }
        } onCancel: {
            // Der Export läuft weiter, die Datei wird beim nächsten Aufräumen gelöscht.
        }
        return target
    }

    /// Löscht übrig gebliebene Exportdateien aus abgebrochenen Läufen.
    func cleanUpTemporaryFiles() {
        let fm = FileManager.default
        for url in (try? fm.contentsOfDirectory(at: tempDirectory, includingPropertiesForKeys: nil)) ?? [] {
            try? fm.removeItem(at: url)
        }
    }

    // MARK: - Token speichern

    private func loadToken() -> PHPersistentChangeToken? {
        guard let data = defaults.data(forKey: tokenKey) else { return nil }
        return try? NSKeyedUnarchiver.unarchivedObject(ofClass: PHPersistentChangeToken.self, from: data)
    }

    private func saveToken(_ token: PHPersistentChangeToken) {
        if let data = try? NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: true) {
            defaults.set(data, forKey: tokenKey)
        }
    }
}
