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

    /// Kommt so lange beim Laden aus iCloud kein einziges Byte, wird abgebrochen.
    /// Die Datei wird später erneut versucht; die anderen laufen weiter.
    static let exportStallTimeout: TimeInterval = 120

    enum ExportError: LocalizedError {
        case stalled
        case writeFailed

        var errorDescription: String? {
            switch self {
            case .stalled:
                return "Das Original konnte nicht aus iCloud geladen werden (keine Antwort). Wird später erneut versucht."
            case .writeFailed:
                return "Zu wenig freier Speicher auf dem iPhone für diese Datei."
            }
        }
    }

    func exportOriginal(of asset: AssetDescriptor) async throws -> URL {
        guard let phAsset = PHAsset.fetchAssets(withLocalIdentifiers: [asset.id], options: nil).firstObject else {
            throw AssetGone.deleted(asset.id)
        }
        guard let resource = Self.originalResource(for: phAsset) else {
            throw AssetGone.noResource(asset.id)
        }
        let target = tempDirectory.appendingPathComponent(UUID().uuidString)
        do {
            try await Self.stream(resource, to: target)
        } catch {
            try? FileManager.default.removeItem(at: target)
            throw error
        }
        return target
    }

    /// Schreibt die Originaldatei in Stücken in `target`, ohne sie ganz in den Speicher zu laden.
    /// Lädt Originale aus iCloud. Bricht ab bei Abbruch des Laufs und wenn der Download hängt.
    private static func stream(_ resource: PHAssetResource, to target: URL) async throws {
        guard FileManager.default.createFile(atPath: target.path, contents: nil),
              let handle = try? FileHandle(forWritingTo: target) else {
            throw ExportError.writeFailed
        }
        let state = ExportState(handle: handle)
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true // Originale aus iCloud laden
        options.progressHandler = { _ in state.touch() }
        let manager = PHAssetResourceManager.default()

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                guard state.attach(continuation) else { return } // schon abgebrochen
                let requestID = manager.requestData(for: resource, options: options, dataReceivedHandler: { data in
                    state.write(data)
                }, completionHandler: { error in
                    state.finish(error)
                })
                state.requestID = requestID
                // Wächter: kein Fortschritt mehr? Dann abbrechen statt ewig zu warten.
                Task.detached {
                    while !state.isFinished {
                        try? await Task.sleep(for: .seconds(10))
                        if state.secondsSinceLastActivity > exportStallTimeout {
                            manager.cancelDataRequest(requestID)
                            state.finish(ExportError.stalled)
                        }
                    }
                }
            }
        } onCancel: {
            if let id = state.requestID { manager.cancelDataRequest(id) }
            state.finish(CancellationError())
        }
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

/// Zustand eines laufenden Exports. Wird von PhotoKit-Callbacks (beliebige Threads),
/// dem Wächter und dem Abbruch angesprochen, daher mit Sperre.
private final class ExportState: @unchecked Sendable {
    private let lock = NSLock()
    private let handle: FileHandle
    private var lastActivity = Date()
    private var finished = false
    private var writeError: Error?
    private var continuation: CheckedContinuation<Void, Error>?
    private var outcome: Error??
    var requestID: PHAssetResourceDataRequestID?

    init(handle: FileHandle) { self.handle = handle }

    var isFinished: Bool { lock.lock(); defer { lock.unlock() }; return finished }

    var secondsSinceLastActivity: TimeInterval {
        lock.lock(); defer { lock.unlock() }
        return Date().timeIntervalSince(lastActivity)
    }

    func touch() {
        lock.lock(); lastActivity = Date(); lock.unlock()
    }

    func write(_ data: Data) {
        lock.lock(); defer { lock.unlock() }
        lastActivity = Date()
        guard !finished, writeError == nil else { return }
        do { try handle.write(contentsOf: data) } catch { writeError = error }
    }

    /// Merkt sich, wen `finish` benachrichtigt. War der Export schon beendet (Abbruch kam
    /// zuerst), wird sofort mit dessen Ergebnis fortgesetzt und `false` zurückgegeben.
    func attach(_ newContinuation: CheckedContinuation<Void, Error>) -> Bool {
        lock.lock()
        if let outcome {
            lock.unlock()
            if let error = outcome { newContinuation.resume(throwing: error) } else { newContinuation.resume() }
            return false
        }
        continuation = newContinuation
        lock.unlock()
        return true
    }

    /// Beendet den Export genau einmal.
    func finish(_ error: Error?) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        let result: Error? = error ?? writeError.map { _ in PhotoLibrary.ExportError.writeFailed }
        outcome = .some(result)
        let continuation = continuation
        self.continuation = nil
        try? handle.close()
        lock.unlock()
        if let result { continuation?.resume(throwing: result) } else { continuation?.resume() }
    }
}
