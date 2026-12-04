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
    private let scopeKey = "photoScanScope"
    private let fullScanKey = "photoLastFullScan"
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

    /// Ergebnis einer Durchsuchung. Erst `commit(_:)` macht den neuen Stand gültig,
    /// damit bei einem Abbruch nichts verloren geht.
    struct Scan {
        let assets: [AssetDescriptor]
        let token: PHPersistentChangeToken
        let wasFullScan: Bool
        let limited: Bool
    }

    /// Spätestens nach so vielen Tagen wird die ganze Mediathek erneut abgeglichen,
    /// als Sicherheitsnetz, falls iOS eine Änderung nicht gemeldet hat.
    static let fullScanInterval: TimeInterval = 7 * 24 * 60 * 60

    /// Liefert alle Fotos und Videos, die seit dem letzten bestätigten Stand neu sind.
    ///
    /// Die ganze Mediathek wird durchsucht beim ersten Mal, wenn iOS die Änderungshistorie
    /// verworfen hat, bei eingeschränktem Zugriff (eine geänderte Auswahl meldet iOS nicht
    /// als Änderung), nach einem Wechsel von „Ausgewählte Fotos“ zu „Voller Zugriff“ und
    /// spätestens alle 7 Tage. `known` sind die IDs, die schon in der Warteschlange stehen;
    /// für sie wird die teure Abfrage des Dateinamens übersprungen.
    func newAssets(known: Set<String>, now: Date = Date()) throws -> Scan {
        guard Self.isAuthorized else { throw PhotoError.notAuthorized }
        let library = PHPhotoLibrary.shared()
        let currentToken = library.currentChangeToken
        let limited = Self.isLimited

        let lastFullScan = defaults.object(forKey: fullScanKey) as? Date
        let fullScanDue = lastFullScan.map { now.timeIntervalSince($0) > Self.fullScanInterval } ?? true
        let lastScanWasFullAccess = defaults.string(forKey: scopeKey) == "full"

        if !limited, lastScanWasFullAccess, !fullScanDue,
           let token = loadToken(), let changed = try? changedIdentifiers(since: token) {
            let ids = changed.subtracting(known)
            return Scan(assets: descriptors(for: Array(ids)), token: currentToken,
                        wasFullScan: false, limited: limited)
        }
        return Scan(assets: allDescriptors(excluding: known), token: currentToken,
                    wasFullScan: true, limited: limited)
    }

    func commit(_ scan: Scan, now: Date = Date()) {
        saveToken(scan.token)
        defaults.set(scan.limited ? "limited" : "full", forKey: scopeKey)
        if scan.wasFullScan { defaults.set(now, forKey: fullScanKey) }
    }

    /// Setzt die Änderungserkennung zurück, damit beim nächsten Lauf alles geprüft wird.
    func resetChangeTracking() {
        defaults.removeObject(forKey: tokenKey)
        defaults.removeObject(forKey: fullScanKey)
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

    private func allDescriptors(excluding known: Set<String>) -> [AssetDescriptor] {
        let options = PHFetchOptions()
        options.includeHiddenAssets = true
        options.predicate = NSPredicate(format: "mediaType == %d || mediaType == %d",
                                        PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
        let assets = PHAsset.fetchAssets(with: options)
        var result: [AssetDescriptor] = []
                assets.enumerateObjects { asset, _, _ in
            // Schon bekannt: Dateiname nicht erneut abfragen (spart bei grossen Mediatheken Minuten).
            guard !known.contains(asset.localIdentifier) else { return }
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
