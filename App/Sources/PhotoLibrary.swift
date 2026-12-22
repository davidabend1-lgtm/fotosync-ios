import FotoSyncCore
import Foundation
import Photos
import UIKit
import UniformTypeIdentifiers

/// Liest die Fotomediathek und exportiert Originaldateien.
///
/// Pro Foto bzw. Video wird die Originaldatei gesichert, auf Wunsch zusätzlich das Video
/// eines Live Photos und die bearbeitete Fassung (jeweils eigener Eintrag, siehe `PhotoVariant`).
final class PhotoLibrary: AssetExporter, @unchecked Sendable {
    enum PhotoError: LocalizedError {
        case notAuthorized

        var errorDescription: String? {
            String(localized: "Kein Zugriff auf die Fotos. Bitte in den Einstellungen erlauben.")
        }
    }

    /// Foto existiert nicht mehr oder hat keine Originaldatei: dauerhaft überspringen.
    enum AssetGone: LocalizedError, PermanentAssetError {
        case deleted(String)
        case noResource(String)

        var errorDescription: String? {
            switch self {
            case .deleted: return String(localized: "Foto wurde inzwischen gelöscht.")
            case .noResource: return String(localized: "Keine Originaldatei gefunden.")
            }
        }
    }

    private let tokenKey = "photoChangeToken"
    private let scopeKey = "photoScanScope"
    private let fullScanKey = "photoLastFullScan"
    private let variantsKey = "photoVariantSignature"
    private let rangeKey = "photoRangeSignature"
    private let filterKey = "photoFilterSignature"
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

    /// iOS hat noch nie gefragt.
    static var isUndetermined: Bool {
        PHPhotoLibrary.authorizationStatus(for: .readWrite) == .notDetermined
    }

    /// Fragt nach dem Zugriff, ohne endlos zu hängen, wenn iOS die Frage nicht zeigt
    /// (kommt vor, etwa wenn gerade eine andere Anzeige wechselt). Solange die Frage zu
    /// sehen ist, ist die App nicht aktiv; ist sie nach kurzer Zeit noch aktiv, kam keine
    /// Frage. Gibt danach den aktuellen Stand zurück.
    ///
    /// Auf manchen iPhones erscheint die Frage erst nach mehreren Sekunden (etwa direkt nach
    /// einer Neuinstallation). Deshalb wird bis zu `timeout` gewartet, ob die App inaktiv
    /// wird; erscheint die Frage, wartet die App auf die Antwort, so lange sie dauert.
    @MainActor
    static func requestAuthorizationOnce(timeout: TimeInterval = 8) async -> Bool {
        let resigned = OnceFlag()
        let observer = NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in
            _ = resigned.claim()
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let once = OnceFlag()
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { _ in
                if once.claim() { continuation.resume() }
            }
            Task { @MainActor in
                let start = Date()
                // Warten, bis die Frage erscheint (App wird inaktiv) oder die Zeit um ist.
                while !resigned.isClaimed && Date().timeIntervalSince(start) < timeout {
                    try? await Task.sleep(for: .seconds(0.25))
                    if !isUndetermined { break }
                }
                // Frage sichtbar: auf die Antwort warten (die Antwort kommt über den Callback).
                while UIApplication.shared.applicationState != .active {
                    try? await Task.sleep(for: .seconds(0.5))
                }
                try? await Task.sleep(for: .seconds(0.5))
                if once.claim() { continuation.resume() }
            }
        }
        return isAuthorized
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
        /// Beginn der Durchsuchung.
        let date: Date
        let wasFullScan: Bool
        let limited: Bool
        let variantSignature: String
        let range: PhotoRange
        /// Der Zeitraum wurde seit dem letzten Lauf geändert.
        let rangeChanged: Bool
        let filterSignature: String
        /// Der Filter wurde geändert: alle Fotos (PhotoKit-IDs), die jetzt dazu passen.
        /// Noch nicht gesicherte andere fallen aus der Warteschlange.
        let matchingAfterFilterChange: Set<String>?
        /// Schon gesicherte Bearbeitungen (`#edit`, `#editlive`), deren Foto seit der letzten
        /// Durchsuchung geändert wurde: neu sichern, damit das NAS die neueste Fassung hat.
        var reedited: [String] = []
    }

    /// Wann die Mediathek zuletzt durchsucht und das Ergebnis übernommen wurde.
    static func lastScan(from defaults: UserDefaults = .standard) -> Date? {
        defaults.object(forKey: lastScanKey) as? Date
    }
    private static let lastScanKey = "photoLastScan"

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
    ///
    /// `variants` bestimmt, welche Zusatzdateien (Live-Video, bearbeitete Fassung) dazukommen.
    /// Ändert sich die Auswahl, wird einmal die ganze Mediathek gründlich durchsucht, damit
    /// auch bei schon gesicherten Fotos die Zusatzdateien nachgeholt werden.
    ///
    /// `range` beschränkt auf Fotos, die im Zeitraum vor `now` aufgenommen wurden. Wird er
    /// geändert, wird die ganze Mediathek durchsucht (ein grösserer Zeitraum holt ältere nach).
    func newAssets(known: Set<String>, variants: Set<PhotoVariant> = [.original],
                   range: PhotoRange = .all, filter: PhotoFilter = .everything,
                   now: Date = Date()) throws -> Scan {
        guard Self.isAuthorized else { throw PhotoError.notAuthorized }
        let library = PHPhotoLibrary.shared()
        let currentToken = library.currentChangeToken
        let limited = Self.isLimited
        let signature = variants.map(\.rawValue).sorted().joined(separator: ",")
        let variantsChanged = defaults.string(forKey: variantsKey) != signature
        let rangeChanged = (defaults.string(forKey: rangeKey) ?? PhotoRange.all.rawValue) != range.rawValue
        let cutoff = range.cutoff(now: now)
        let inRange: (AssetDescriptor) -> Bool = { cutoff == nil || $0.creationDate >= cutoff! }
        let filterSignature = filter.signature
        let filterChanged = (defaults.string(forKey: filterKey) ?? PhotoFilter.everything.signature) != filterSignature
        let albumMembers = AlbumMembers(filter)

        let lastFullScan = defaults.object(forKey: fullScanKey) as? Date
        let fullScanDue = lastFullScan.map { now.timeIntervalSince($0) > Self.fullScanInterval } ?? true
        let lastScanWasFullAccess = defaults.string(forKey: scopeKey) == "full"

        if !limited, lastScanWasFullAccess, !fullScanDue, !variantsChanged, !rangeChanged, !filterChanged,
           let token = loadToken(), let changed = try? changedIdentifiers(since: token) {
            // Auch schon bekannte Fotos prüfen: eine neue Bearbeitung ist eine neue Datei.
            let found = descriptors(for: Array(changed), variants: variants, filter: filter, albumMembers: albumMembers)
            let assets = found.filter { !known.contains($0.id) && inRange($0) }
            let reedited = Self.reedited(among: found.filter { known.contains($0.id) },
                                         since: Self.lastScan(from: defaults))
            return Scan(assets: assets, token: currentToken, date: now, wasFullScan: false,
                        limited: limited, variantSignature: signature, range: range, rangeChanged: false,
                        filterSignature: filterSignature, matchingAfterFilterChange: nil, reedited: reedited)
        }
        // Gründlich (ohne Abkürzung über `known`), wenn Zusatzdateien neu dazukommen.
        var matching = Set<String>()
        let assets = allDescriptors(skipping: variantsChanged ? [] : known, variants: variants, since: cutoff,
                                    filter: filter, albumMembers: albumMembers, matching: &matching)
            .filter { !known.contains($0.id) && inRange($0) }
        return Scan(assets: assets, token: currentToken, date: now, wasFullScan: true,
                    limited: limited, variantSignature: signature, range: range, rangeChanged: rangeChanged,
                    filterSignature: filterSignature, matchingAfterFilterChange: filterChanged ? matching : nil)
    }

    /// Gesicherte Bearbeitungen, deren Foto nach `date` geändert wurde. iOS meldet nicht, ob
    /// die Bearbeitung oder nur z. B. „Favorit“ geändert wurde; ist die Datei gleich geblieben,
    /// merkt das der Sync-Kern an der Grösse und überträgt nichts.
    private static func reedited(among known: [AssetDescriptor], since date: Date?) -> [String] {
        let edits = known.filter { $0.kind == .photo(variant: .edit) || $0.kind == .photo(variant: .editlive) }
        guard let date, !edits.isEmpty else { return [] }
        let options = PHFetchOptions()
        options.includeHiddenAssets = true
        var modified = Set<String>()
        PHAsset.fetchAssets(withLocalIdentifiers: Array(Set(edits.map(\.baseID))), options: options)
            .enumerateObjects { asset, _, _ in
                if let changed = asset.modificationDate, changed > date { modified.insert(asset.localIdentifier) }
            }
        return edits.filter { modified.contains($0.baseID) }.map(\.id)
    }

    /// Alle Fotos (PhotoKit-IDs) in den gewählten Alben, `nil` wenn keine Alben gewählt sind.
    private static func members(ofAlbums albumIDs: [String]) -> Set<String>? {
        guard !albumIDs.isEmpty else { return nil }
        var members = Set<String>()
        let collections = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: albumIDs, options: nil)
        let options = PHFetchOptions()
        options.includeHiddenAssets = true
        collections.enumerateObjects { collection, _, _ in
            PHAsset.fetchAssets(in: collection, options: options).enumerateObjects { asset, _, _ in
                members.insert(asset.localIdentifier)
            }
        }
        return members
    }

    /// Fotos in den gewählten und in den ausgelassenen Alben, `nil` = keine solchen Alben.
    struct AlbumMembers {
        let selected: Set<String>?
        let excluded: Set<String>?

        init(_ filter: PhotoFilter) {
            selected = PhotoLibrary.members(ofAlbums: filter.albumIDs)
            excluded = PhotoLibrary.members(ofAlbums: filter.excludedAlbumIDs)
        }
    }

    private static func passes(_ asset: PHAsset, _ filter: PhotoFilter, _ albumMembers: AlbumMembers?) -> Bool {
        if filter.isEverything { return true }
        return filter.allows(isVideo: asset.mediaType == .video,
                             isScreenshot: asset.mediaSubtypes.contains(.photoScreenshot),
                             isHidden: asset.isHidden,
                             inSelectedAlbum: albumMembers?.selected?.contains(asset.localIdentifier) ?? true,
                             inExcludedAlbum: albumMembers?.excluded?.contains(asset.localIdentifier) ?? false)
    }

    /// Für die „Zeitreise“: je Aufnahmejahr, wie viele der zu sichernden Fotos und Videos
    /// schon auf dem NAS sind. Zählt nur, was nach Zeitraum und Filter gesichert werden soll.
    static func yearCoverage(done: Set<String>, filter: PhotoFilter, range: PhotoRange,
                             now: Date = Date()) -> [YearCoverage] {
        guard isAuthorized else { return [] }
        let options = PHFetchOptions()
        options.includeHiddenAssets = !filter.skipHidden
        options.predicate = NSPredicate(format: "mediaType == %d || mediaType == %d",
                                        PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
        let cutoff = range.cutoff(now: now)
        let members = AlbumMembers(filter)
        let calendar = Calendar.current
        var totals: [Int: (total: Int, saved: Int)] = [:]
        PHAsset.fetchAssets(with: options).enumerateObjects { asset, _, _ in
            autoreleasepool {
                guard let date = asset.creationDate else { return }
                if let cutoff, date < cutoff { return }
                guard Self.passes(asset, filter, members) else { return }
                let year = calendar.component(.year, from: date)
                var entry = totals[year] ?? (0, 0)
                entry.total += 1
                if done.contains(asset.localIdentifier) { entry.saved += 1 }
                totals[year] = entry
            }
        }
        return totals.map { YearCoverage(year: $0.key, total: $0.value.total, saved: $0.value.saved) }
            .sorted { $0.year < $1.year }
    }

    /// Alben für die Auswahl in den Einstellungen: eigene Alben und „Favoriten“.
    static func selectableAlbums() -> [(id: String, title: String)] {
        var result: [(id: String, title: String)] = []
        PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .smartAlbumFavorites, options: nil)
            .enumerateObjects { c, _, _ in result.append((c.localIdentifier, c.localizedTitle ?? "")) }
        PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil)
            .enumerateObjects { c, _, _ in result.append((c.localIdentifier, c.localizedTitle ?? "")) }
        return result
    }

    func commit(_ scan: Scan, now: Date = Date()) {
        saveToken(scan.token)
        defaults.set(scan.limited ? "limited" : "full", forKey: scopeKey)
        defaults.set(scan.variantSignature, forKey: variantsKey)
        defaults.set(scan.range.rawValue, forKey: rangeKey)
        defaults.set(scan.filterSignature, forKey: filterKey)
        defaults.set(scan.date, forKey: Self.lastScanKey)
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

    private func allDescriptors(skipping known: Set<String>, variants: Set<PhotoVariant>,
                                since cutoff: Date?, filter: PhotoFilter, albumMembers: AlbumMembers?,
                                matching: inout Set<String>) -> [AssetDescriptor] {
        let options = PHFetchOptions()
        options.includeHiddenAssets = !filter.skipHidden
        let media = NSPredicate(format: "mediaType == %d || mediaType == %d",
                                PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
        if let cutoff {
            options.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                media, NSPredicate(format: "creationDate >= %@", cutoff as NSDate),
            ])
        } else {
            options.predicate = media
        }
        let assets = PHAsset.fetchAssets(with: options)
        var result: [AssetDescriptor] = []
        var found = Set<String>()
        assets.enumerateObjects { asset, _, _ in
            // Pro Foto aufräumen: Bei zehntausenden Fotos sammeln sich sonst die temporären
            // PhotoKit-Objekte bis zum Ende der Suche an (im Hintergrund droht dann das Speicherlimit).
            autoreleasepool {
                guard Self.passes(asset, filter, albumMembers) else { return }
                found.insert(asset.localIdentifier)
                // Schon bekannt: Dateiname nicht erneut abfragen (spart bei grossen Mediatheken Minuten).
                guard !known.contains(asset.localIdentifier) else { return }
                result.append(contentsOf: Self.descriptors(for: asset, variants: variants))
            }
        }
        matching = found
        return result
    }

    /// Einträge für bestimmte Fotos, z. B. von Hand ausgewählte (ohne Filter). Unabhängig vom Zeitraum.
    func descriptors(for ids: [String], variants: Set<PhotoVariant>,
                     filter: PhotoFilter = .everything, albumMembers: AlbumMembers? = nil) -> [AssetDescriptor] {
        guard !ids.isEmpty else { return [] }
        let options = PHFetchOptions()
        options.includeHiddenAssets = true
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: options)
        var result: [AssetDescriptor] = []
        assets.enumerateObjects { asset, _, _ in
            autoreleasepool {
                guard asset.mediaType == .image || asset.mediaType == .video else { return }
                guard Self.passes(asset, filter, albumMembers) else { return }
                result.append(contentsOf: Self.descriptors(for: asset, variants: variants))
            }
        }
        return result
    }

    /// Original plus die gewünschten Zusatzdateien, soweit vorhanden.
    private static func descriptors(for asset: PHAsset, variants: Set<PhotoVariant>) -> [AssetDescriptor] {
        let resources = PHAssetResource.assetResources(for: asset)
        guard let original = resource(.original, of: asset, in: resources) else { return [] }
        let date = asset.creationDate ?? Date(timeIntervalSince1970: 0)
        var result = [AssetDescriptor(id: asset.localIdentifier, creationDate: date,
                                      originalFilename: original.originalFilename)]
        // Zusatzdateien heissen wie das Original (z. B. IMG_1234.MOV zu IMG_1234.HEIC),
        // damit sie auf dem NAS nebeneinander liegen.
        let baseName = (original.originalFilename as NSString).deletingPathExtension
        for variant in PhotoVariant.allCases where variant != .original && variants.contains(variant) {
            guard let extra = resource(variant, of: asset, in: resources) else { continue }
            result.append(AssetDescriptor(id: AssetDescriptor.photoID(asset.localIdentifier, variant),
                                          creationDate: date,
                                          originalFilename: baseName + "." + fileExtension(of: extra)))
        }
        return result
    }

    /// Alle Dateien eines Fotos, die vor dem Löschen vom iPhone auf dem NAS liegen müssen.
    /// Die Grösse bleibt offen: PhotoKit nennt sie nicht offiziell. Sie kommt aus der beim
    /// Sichern gespeicherten Prüfsumme oder aus einem frischen Export (`DeletionVerifier`).
    /// Ohne Dateien (`files` leer) gilt ein Foto als nicht gesichert und bleibt auf dem iPhone.
    static func deletionCandidate(for asset: PHAsset, variants: Set<PhotoVariant>) -> DeletionCandidate {
        // Serienbilder: gesichert wird nur das Hauptbild der Serie. Beim Löschen könnten die
        // anderen Bilder mitverschwinden, darum bleiben Serien immer auf dem iPhone.
        if isBurstWithMorePhotos(asset) { return DeletionCandidate(id: asset.localIdentifier, files: []) }
        return candidate(for: asset, variants: variants)
    }

    private static func isBurstWithMorePhotos(_ asset: PHAsset) -> Bool {
        guard let burst = asset.burstIdentifier else { return false }
        let options = PHFetchOptions()
        options.includeAllBurstAssets = true
        options.includeHiddenAssets = true
        options.fetchLimit = 2
        return PHAsset.fetchAssets(withBurstIdentifier: burst, options: options).count > 1
    }

    private static func candidate(for asset: PHAsset, variants: Set<PhotoVariant>) -> DeletionCandidate {
        DeletionCandidate(id: asset.localIdentifier,
                          files: descriptors(for: asset, variants: variants).map { .init(asset: $0, size: nil) })
    }

    private static func resource(_ variant: PhotoVariant, of asset: PHAsset,
                                 in resources: [PHAssetResource]) -> PHAssetResource? {
        let isVideo = asset.mediaType == .video
        switch variant {
        case .original:
            let preferred: PHAssetResourceType = isVideo ? .video : .photo
            return resources.first { $0.type == preferred } ?? resources.first
        case .live:
            return isVideo ? nil : resources.first { $0.type == .pairedVideo }
        case .edit:
            let type: PHAssetResourceType = isVideo ? .fullSizeVideo : .fullSizePhoto
            return resources.first { $0.type == type }
        case .raw:
            // RAW+JPEG: das JPEG ist die Originaldatei, die RAW-Datei liegt als zweite daneben.
            return isVideo ? nil : resources.first { $0.type == .alternatePhoto }
        case .editlive:
            return isVideo ? nil : resources.first { $0.type == .fullSizePairedVideo }
        }
    }

    private static func fileExtension(of resource: PHAssetResource) -> String {
        let ext = (resource.originalFilename as NSString).pathExtension
        if !ext.isEmpty { return ext }
        if let type = UTType(resource.uniformTypeIdentifier), let preferred = type.preferredFilenameExtension {
            return preferred.uppercased()
        }
        switch resource.type {
        case .pairedVideo, .fullSizePairedVideo, .fullSizeVideo, .video: return "MOV"
        default: return "JPG"
        }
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
                return String(localized: "Das Original konnte nicht aus iCloud geladen werden (keine Antwort). Wird später erneut versucht.")
            case .writeFailed:
                return String(localized: "Zu wenig freier Speicher auf dem iPhone für diese Datei.")
            }
        }
    }

    func exportOriginal(of asset: AssetDescriptor) async throws -> URL {
        guard case .photo(let variant) = asset.kind else { throw AssetGone.noResource(asset.id) }
        // Ausgeblendete Fotos ausdrücklich einschliessen: sonst gälten sie als gelöscht und
        // würden dauerhaft übersprungen, obwohl die Durchsuchung sie aufgenommen hat.
        let options = PHFetchOptions()
        options.includeHiddenAssets = true
        options.includeAllBurstAssets = true
        guard let phAsset = PHAsset.fetchAssets(withLocalIdentifiers: [asset.baseID], options: options).firstObject else {
            throw AssetGone.deleted(asset.id)
        }
        // Bearbeitung zurückgesetzt oder Live ausgeschaltet: Zusatzdatei gibt es nicht mehr.
        guard let resource = Self.resource(variant, of: phAsset, in: PHAssetResource.assetResources(for: phAsset)) else {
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

/// Lässt genau einen Aufrufer durch (für eine Antwort, die von zwei Seiten kommen kann).
final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    var isClaimed: Bool {
        lock.lock(); defer { lock.unlock() }
        return done
    }

    func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}
