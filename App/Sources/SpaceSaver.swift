import AVFoundation
import FotoSyncCore
import Photos
import PhotosUI
import SwiftUI
import UIKit

// MARK: - Auswahl

/// Was mit gesicherten Fotos auf dem iPhone geschehen soll.
enum SpaceAction: String, CaseIterable, Identifiable {
    /// Vom iPhone löschen (Original bleibt auf dem NAS).
    case delete
    /// Durch eine kleinere Kopie ersetzen (Original bleibt auf dem NAS).
    case shrink

    var id: String { rawValue }
    var title: String {
        switch self {
        case .delete: return String(localized: "Löschen")
        case .shrink: return String(localized: "Kleinere Kopie behalten")
        }
    }
}

enum SpaceMedia: String, CaseIterable, Identifiable {
    case all, photos, videos, screenshots, longVideos

    /// Ab dieser Dauer gilt ein Video als lang (belegt meist viel Speicher).
    static let longVideoSeconds: TimeInterval = 60

    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: return String(localized: "Fotos und Videos")
        case .photos: return String(localized: "Nur Fotos")
        case .videos: return String(localized: "Nur Videos")
        case .screenshots: return String(localized: "Bildschirmfotos")
        case .longVideos: return String(localized: "Lange Videos (ab 1 Minute)")
        }
    }

    func matches(_ asset: PHAsset) -> Bool {
        switch self {
        case .all: return asset.mediaType == .image || asset.mediaType == .video
        case .photos: return asset.mediaType == .image
        case .videos: return asset.mediaType == .video
        case .longVideos: return asset.mediaType == .video && asset.duration >= Self.longVideoSeconds
        case .screenshots: return asset.mediaType == .image && asset.mediaSubtypes.contains(.photoScreenshot)
        }
    }

}

/// Kopien, die Picture Nest selbst erstellt hat. Sie werden nicht noch einmal gesichert
/// (das Original liegt schon auf dem NAS) und nicht noch einmal verkleinert.
enum ShrunkCopies {
    private static let key = "shrunkCopies"

    static func load() -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
    }

    static func add(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        UserDefaults.standard.set(Array(load().union(ids)), forKey: key)
    }
}

// MARK: - Ablauf

struct YearCount: Identifiable, Equatable {
    let year: Int
    let count: Int
    var id: Int { year }
}

@MainActor
@Observable
final class SpaceSaverModel {
    enum Step: Equatable {
        case choosing
        /// Fotos der gewählten Jahre werden zusammengestellt.
        case searching(done: Int, total: Int)
        case checking(done: Int, total: Int)
        case checked
        case working(done: Int, total: Int)
        /// Löschen läuft (iOS fragt gerade nach).
        case deleting
        case finished(String)
        case failed(String)
    }

    var action: SpaceAction = .delete
    var media: SpaceMedia = .all
    var selectedYears: Set<Int> = []
    /// Favoriten nie löschen oder verkleinern.
    var keepFavorites = true
    /// Inhalt jeder Datei vom NAS zurücklesen und vergleichen (SHA-256). Langsamer, aber
    /// der einzige Beweis, dass die Datei auf dem NAS unversehrt ist.
    var compareContent = true
    /// Nach erfolgreicher Prüfung gleich löschen bzw. ersetzen (iOS fragt trotzdem nach).
    var performAfterCheck = false
    var pickedIDs: [String] = []
    var step: Step = .choosing
    private(set) var yearCounts: [YearCount] = []
    private(set) var report: DeletionReport?
    private var checkedAt = Date()
    private var checkTask: Task<Void, Never>?

    var hasSelection: Bool { !selectedYears.isEmpty || !pickedIDs.isEmpty }
    var isBusy: Bool {
        switch step {
        case .searching, .checking, .working, .deleting: return true
        default: return false
        }
    }

    /// Zahl der Fotos und Videos je Aufnahmejahr, neueste zuerst.
    func loadYears() async {
        let media = self.media
        let keepFavorites = self.keepFavorites
        let counts = await Task.detached { () -> [(Int, Int)] in
            guard PhotoLibrary.isAuthorized else { return [] }
            let copies = ShrunkCopies.load()
            var byYear: [Int: Int] = [:]
            let calendar = Calendar.current
            PHAsset.fetchAssets(with: nil).enumerateObjects { asset, _, _ in
                guard media.matches(asset), !copies.contains(asset.localIdentifier),
                      !(keepFavorites && asset.isFavorite), let date = asset.creationDate else { return }
                byYear[calendar.component(.year, from: date), default: 0] += 1
            }
            return byYear.sorted { $0.key > $1.key }.map { ($0.key, $0.value) }
        }.value
        yearCounts = counts.map { YearCount(year: $0.0, count: $0.1) }
        selectedYears = selectedYears.filter { year in counts.contains { $0.0 == year } }
    }

    /// Die gerade laufende Prüfung, für die iOS-Hintergrundaufgabe (`BackgroundSync`).
    static weak var running: SpaceSaverModel?
    /// Nur die Prüfung selbst (ohne das anschliessende Löschen, das iOS nur im Vordergrund
    /// bestätigen lässt).
    private(set) var verifyTask: Task<Void, Never>?
    /// Fortschritt für die Hintergrundaufgabe (geprüft, gesamt).
    var onProgress: ((Int, Int) -> Void)?
    /// Nach dem Löschen oder Ersetzen: Listen auffrischen (Aufräumen).
    var onFinished: (() -> Void)?

    /// Startet die Prüfung (abbrechbar). Sie läuft weiter, wenn man die App verlässt:
    /// als iOS-Hintergrundaufgabe mit Fortschrittsanzeige (wie „Jetzt sichern“). Wo iOS das
    /// nicht erlaubt (z. B. mit Sideloadly installiert), bleibt nur kurze Zeit; dann geht es
    /// bei der Rückkehr weiter, unterbrochene NAS-Verbindungen werden neu aufgebaut.
    /// Nur die einzeln ausgewählten Fotos prüfen bzw. löschen, die Jahre bleiben aussen vor
    /// (aus der Jahresansicht gestartet).
    private(set) var onlyPicked = false

    func startCheck(onlyPicked: Bool = false) {
        guard !isBusy else { return }
        self.onlyPicked = onlyPicked
        step = .searching(done: 0, total: 0)
        report = nil
        let verify = Task {
            let screenWasKeptOn = UIApplication.shared.isIdleTimerDisabled
            UIApplication.shared.isIdleTimerDisabled = true
            defer { UIApplication.shared.isIdleTimerDisabled = screenWasKeptOn }
            // Kurze Gnadenfrist von iOS, falls die Hintergrundaufgabe nicht erlaubt ist.
            let grace = BackgroundGrace.begin("Prüfung")
            defer { grace.end() }
            let log = Diagnostics.shared
            log.begin("Prüfung")
            log.note("Auswahl: Jahre \(onlyPicked ? [] : selectedYears.sorted()), einzeln \(pickedIDs.count), \(media.rawValue), gründlich \(compareContent)")
            await check()
            log.end("Prüfung")
        }
        verifyTask = verify
        Self.running = self
        checkTask = Task {
            await withTaskCancellationHandler { await verify.value } onCancel: { verify.cancel() }
            verifyTask = nil
            onProgress = nil
            if Self.running === self { Self.running = nil }
            checkTask = nil
            if performAfterCheck, case .checked = step, let report, !report.safeIDs.isEmpty {
                // Löschen fragt iOS im Vordergrund nach: warten, bis die App wieder offen ist.
                await Self.waitUntilActive()
                await perform(action)
            }
        }
        if BackgroundSync.requestCheckContinuation() {
            Diagnostics.shared.note("Hintergrundaufgabe angemeldet")
        }
    }

    static func waitUntilActive() async {
        while UIApplication.shared.applicationState != .active {
            for await _ in NotificationCenter.default.notifications(named: UIApplication.didBecomeActiveNotification) {
                break
            }
        }
    }

    /// Löscht ohne Blick aufs NAS alles, was Picture Nest laut eigener Liste fertig hochgeladen
    /// hat (alle Dateien des Fotos). Der Rest bleibt. iOS fragt vor dem Löschen nach.
    func startQuickDelete(onlyPicked: Bool = false) {
        guard !isBusy else { return }
        self.onlyPicked = onlyPicked
        step = .searching(done: 0, total: 0)
        report = nil
        checkTask = Task {
            await quickDelete()
            checkTask = nil
        }
    }

    private func quickDelete() async {
        let sync = SyncCoordinator.shared
        // Nach einem NAS-Wechsel sagt die eigene Liste nichts über das neue NAS aus.
        guard !BackupTarget.isUnresolved(SyncSettings.load()) else {
            step = .failed(String(localized: "Die NAS-Adresse wurde geändert. Bitte zuerst auf der Startseite angeben, ob es ein anderes NAS ist."))
            return
        }
        guard !sync.isRunning else {
            step = .failed(String(localized: "Es läuft gerade eine Sicherung. Bitte warten, bis sie fertig ist."))
            return
        }
        checkedAt = Date()
        guard let candidates = await searchCandidates(variants: SyncSettings.load().photoVariants) else { return }
        do {
            let store = try sync.queueStore()
            let done = try await store.doneIDs(among: candidates.flatMap { $0.files.map(\.asset.id) })
            var result = DeletionReport()
            for candidate in candidates {
                if !candidate.files.isEmpty && candidate.files.allSatisfy({ done.contains($0.asset.id) }) {
                    result.safeIDs.append(candidate.id)
                } else {
                    result.notBackedUp.append(candidate.id)
                }
            }
            // Bearbeitete Fotos, die seit der letzten Sicherung geändert wurden: die neue Fassung
            // liegt noch nicht auf dem NAS, also behalten.
            let edited = Set(candidates.filter { $0.files.contains { $0.asset.kind == .photo(variant: .edit) } }.map(\.id))
            let backedUpAt = PhotoLibrary.lastScan() ?? sync.lastSuccess ?? .distantPast
            let current = Set(Self.unchanged(result.safeIDs.filter(edited.contains), since: backedUpAt))
            result.notBackedUp += result.safeIDs.filter { edited.contains($0) && !current.contains($0) }
            result.safeIDs.removeAll { edited.contains($0) && !current.contains($0) }
            report = result
            guard !result.safeIDs.isEmpty else {
                step = .failed(String(localized: "Keines der ausgewählten Fotos wurde von Picture Nest gesichert. Es wurde nichts gelöscht."))
                return
            }
            step = .checked
            await perform(.delete)
            if case .finished(let message) = step, !result.notBackedUp.isEmpty {
                step = .finished(message + " " + String(localized: "\(result.notBackedUp.count) nicht gesicherte bleiben auf dem iPhone."))
            }
        } catch {
            step = .failed(String(localized: "Fehlgeschlagen: \(ErrorText.describe(error))"))
        }
    }

    /// Stellt die ausgewählten Fotos zusammen. `nil`: abgebrochen oder nichts gefunden
    /// (Meldung steht dann schon da).
    private func searchCandidates(variants: Set<PhotoVariant>) async -> [DeletionCandidate]? {
        let years = onlyPicked ? [] : selectedYears
        let picked = pickedIDs
        let media = self.media
        let keepFavorites = self.keepFavorites
        step = .searching(done: 0, total: 0)
        let search = Task.detached(priority: .userInitiated) {
            Self.candidates(years: years, picked: picked, media: media, keepFavorites: keepFavorites,
                            variants: variants) { done, total in
                Task { @MainActor in
                    if case .searching = self.step { self.step = .searching(done: done, total: total) }
                }
            }
        }
        let candidates = await withTaskCancellationHandler { await search.value } onCancel: { search.cancel() }
        guard !Task.isCancelled else {
            step = .failed(String(localized: "Prüfung abgebrochen."))
            return nil
        }
        guard !candidates.isEmpty else {
            step = .failed(String(localized: "Keine passenden Fotos oder Videos ausgewählt."))
            return nil
        }
        return candidates
    }

    func cancelCheck() {
        checkTask?.cancel()
    }

    /// Prüft für jedes ausgewählte Foto, ob es vollständig auf dem NAS liegt.
    private func check() async {
        let sync = SyncCoordinator.shared
        guard !sync.isRunning else {
            step = .failed(String(localized: "Es läuft gerade eine Sicherung. Bitte warten, bis sie fertig ist."))
            return
        }
        let settings = SyncSettings.load()
        guard settings.isComplete, let password = Keychain.loadPassword() else {
            step = .failed(String(localized: "Bitte zuerst die NAS-Einstellungen ausfüllen."))
            return
        }
        guard await HomeNetwork.isOnWiFi() else {
            step = .failed(String(localized: "Nicht im WLAN. Ob die Fotos auf dem NAS liegen, lässt sich nur zu Hause prüfen."))
            return
        }
        let mode: DeletionVerifier.Mode = compareContent ? .content : .quick
        checkedAt = Date()
        report = nil
        guard let candidates = await searchCandidates(variants: settings.photoVariants) else { return }
        step = .checking(done: 0, total: candidates.count)
        onProgress?(0, candidates.count)

        Diagnostics.shared.note("\(candidates.count) Fotos zu prüfen")
        let smb = SMBRemoteStorage(config: settings.storageConfig(password: password))
        let remote = LoggingRemoteStorage(base: smb)
        defer { Task { await smb.disconnect() } }
        do {
            let ids = candidates.flatMap { $0.files.map(\.asset.id) }
            let store = try? sync.queueStore()
            let recorded = (try? await store?.remotePaths(for: ids)) ?? [:]
            let prints = (try? await store?.fingerprints(for: ids)) ?? [:]
            let library = PhotoLibrary()
            // Ohne gespeicherte Prüfsumme (vor dieser Version gesichert, oder Bearbeitungen):
            // die Datei frisch vom iPhone exportieren und prüfen.
            // Frisch berechnete Prüfsummen von Originalen werden gespeichert: die nächste
            // Prüfung derselben Fotos muss sie nicht noch einmal exportieren.
            let localChecksum: DeletionVerifier.LocalChecksum = { asset in
                let log = Diagnostics.shared
                log.note("Export: Datei .\((asset.originalFilename as NSString).pathExtension.lowercased())")
                let url: URL
                do {
                    url = try await library.exportOriginal(of: asset)
                } catch {
                    log.note("Export fehlgeschlagen: Datei .\((asset.originalFilename as NSString).pathExtension.lowercased()): \(error.localizedDescription)")
                    throw error
                }
                defer { try? FileManager.default.removeItem(at: url) }
                let size = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
                let print = Fingerprint(id: asset.id, size: size, sha256: try Checksum.sha256(of: url))
                log.note("Prüfsumme lokal: Datei .\((asset.originalFilename as NSString).pathExtension.lowercased()), \(size / 1_048_576) MB")
                if asset.kind == .photo(variant: .original) { try? await store?.recordFingerprint(print) }
                return print
            }
            let verifier = DeletionVerifier(remote: remote, pathBuilder: settings.pathBuilder,
                                            mode: mode, localChecksum: localChecksum)
            let total = candidates.count
            let result = try await verifier.verify(candidates, recordedPaths: recorded,
                                                   fingerprints: prints) { done in
                if done % 25 == 0 || done == total { Diagnostics.shared.note("Geprüft: \(done) von \(total)") }
                Task { @MainActor in
                    if case .checking = self.step { self.step = .checking(done: done, total: total) }
                    self.onProgress?(done, total)
                }
            }
            report = result
            step = .checked
            Diagnostics.shared.note("Ergebnis: \(result.safeIDs.count) sicher, \(result.notBackedUp.count) nicht gesichert, \(result.contentMismatch.count) abweichend, \(result.unreadable.count) nicht lesbar")
        } catch is CancellationError {
            step = .failed(String(localized: "Prüfung abgebrochen."))
        } catch {
            step = .failed(String(localized: "Prüfung nicht möglich: \(ErrorText.describe(error))"))
        }
    }

    /// Alle Fotos der gewählten Jahre und die einzeln ausgewählten, mit ihren Dateien.
    /// Pro Jahr wird nur dieses Jahr geladen (nicht die ganze Mediathek), und jedes Foto in
    /// einem eigenen Autorelease-Pool, damit auch 50'000 Fotos den Speicher nicht füllen.
    nonisolated private static func candidates(years: Set<Int>, picked: [String], media: SpaceMedia,
                                               keepFavorites: Bool, variants: Set<PhotoVariant>,
                                               progress: @escaping @Sendable (Int, Int) -> Void) -> [DeletionCandidate] {
        let copies = ShrunkCopies.load()
        // Von Hand ausgewählte Fotos gelten auch, wenn sie Favoriten sind.
        let pickedSet = Set(picked)
        var fetches: [PHFetchResult<PHAsset>] = years.sorted().map { fetchAssets(inYear: $0) }
        if !picked.isEmpty {
            fetches.append(PHAsset.fetchAssets(withLocalIdentifiers: picked, options: nil))
        }
        let total = fetches.reduce(0) { $0 + $1.count }
        var seen = Set<String>()
        var result: [DeletionCandidate] = []
        var done = 0
        progress(0, total)
        for fetch in fetches {
            for index in 0..<fetch.count {
                if Task.isCancelled { return [] }
                autoreleasepool {
                    let asset = fetch.object(at: index)
                    let id = asset.localIdentifier
                    if media.matches(asset), !copies.contains(id),
                       !(keepFavorites && asset.isFavorite && !pickedSet.contains(id)),
                       seen.insert(id).inserted {
                        result.append(PhotoLibrary.deletionCandidate(for: asset, variants: variants))
                    }
                }
                done += 1
                if done % 250 == 0 { progress(done, total) }
            }
        }
        progress(total, total)
        return result
    }

    /// Fotos und Videos eines Aufnahmejahres (Ortszeit), älteste zuerst.
    nonisolated static func fetchAssets(inYear year: Int) -> PHFetchResult<PHAsset> {
        let calendar = Calendar.current
        let start = calendar.date(from: DateComponents(year: year, month: 1, day: 1)) ?? .distantPast
        let end = calendar.date(from: DateComponents(year: year + 1, month: 1, day: 1)) ?? .distantFuture
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "creationDate >= %@ AND creationDate < %@", start as NSDate, end as NSDate)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        return PHAsset.fetchAssets(with: options)
    }

    /// Löscht die geprüften Fotos oder ersetzt sie durch kleinere Kopien. iOS fragt vorher nach.
    func perform(_ chosen: SpaceAction) async {
        guard let report, !report.safeIDs.isEmpty else { return }
        // Seit der Prüfung bearbeitete Fotos (neue Fassung noch nicht auf dem NAS) bleiben.
        let ids = Self.unchanged(report.safeIDs, since: checkedAt)
        guard !ids.isEmpty else {
            step = .failed(String(localized: "Die Fotos wurden seit der Prüfung geändert. Bitte zuerst sichern und erneut prüfen."))
            return
        }
        do {
            switch chosen {
            case .delete:
                step = .deleting
                try await Self.delete(ids)
                step = .finished(String(localized: "\(ids.count) Fotos und Videos gelöscht. Sie liegen 30 Tage unter „Zuletzt gelöscht“ in der Fotos-App und bleiben auf dem NAS."))
            case .shrink:
                let replaced = try await shrink(ids)
                step = .finished(String(localized: "\(replaced) Fotos und Videos durch kleinere Kopien ersetzt. Die Originale liegen 30 Tage unter „Zuletzt gelöscht“ in der Fotos-App und bleiben auf dem NAS."))
            }
            self.report = nil
            pickedIDs = []
            onFinished?()
            await loadYears()
        } catch {
            step = .failed(Self.describe(error))
        }
    }

    private static func unchanged(_ ids: [String], since date: Date) -> [String] {
        var result: [String] = []
        PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil).enumerateObjects { asset, _, _ in
            if (asset.modificationDate ?? .distantPast) <= date { result.append(asset.localIdentifier) }
        }
        return result
    }

    private static func describe(_ error: Error) -> String {
        if let photosError = error as? PHPhotosError, photosError.code == .userCancelled {
            return String(localized: "Abgebrochen. Es wurde nichts gelöscht.")
        }
        let ns = error as NSError
        if ns.domain == "PHPhotosErrorDomain" && ns.code == 3072 {
            return String(localized: "Abgebrochen. Es wurde nichts gelöscht.")
        }
        return String(localized: "Fehlgeschlagen: \(error.localizedDescription)")
    }

    private static func delete(_ ids: [String]) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
            PHAssetChangeRequest.deleteAssets(assets)
        }
    }

    /// Erstellt für jedes Foto eine kleinere Kopie und löscht in einem Schritt (eine
    /// Rückfrage von iOS) die Originale. Lehnt man ab, bleibt alles, wie es war.
    private func shrink(_ ids: [String]) async throws -> Int {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("Verkleinert", isDirectory: true)
        try? FileManager.default.removeItem(at: temp)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }

        var prepared: [(asset: PHAsset, file: URL, isVideo: Bool)] = []
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        var list: [PHAsset] = []
        assets.enumerateObjects { asset, _, _ in list.append(asset) }
        step = .working(done: 0, total: list.count)
        for (index, asset) in list.enumerated() {
            try Task.checkCancellation()
            let target = temp.appendingPathComponent(UUID().uuidString)
            // Einzelne Fehler (z. B. Original nicht aus iCloud ladbar): Foto bleibt unverändert.
            if asset.mediaType == .video {
                if let file = try? await Self.smallVideo(asset, to: target.appendingPathExtension("mp4")) {
                    prepared.append((asset, file, true))
                }
            } else if let file = try? await Self.smallPhoto(asset, to: target.appendingPathExtension("heic")) {
                prepared.append((asset, file, false))
            }
            step = .working(done: index + 1, total: list.count)
        }
        guard !prepared.isEmpty else {
            throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey:
                String(localized: "Es konnte keine kleinere Kopie erstellt werden.")])
        }

        // Alben, in denen die Originale liegen, damit die Kopien dort wieder auftauchen.
        var albums: [String: [PHAssetCollection]] = [:]
        for item in prepared {
            var found: [PHAssetCollection] = []
            PHAssetCollection.fetchAssetCollectionsContaining(item.asset, with: .album, options: nil)
                .enumerateObjects { collection, _, _ in
                    if collection.canPerform(.addContent) { found.append(collection) }
                }
            albums[item.asset.localIdentifier] = found
        }

        var newIDs: [String] = []
        try await PHPhotoLibrary.shared().performChanges {
            var placeholders: [String] = []
            for item in prepared {
                let request = PHAssetCreationRequest.forAsset()
                let options = PHAssetResourceCreationOptions()
                options.shouldMoveFile = true
                request.addResource(with: item.isVideo ? .video : .photo, fileURL: item.file, options: options)
                request.creationDate = item.asset.creationDate
                request.location = item.asset.location
                request.isFavorite = item.asset.isFavorite
                request.isHidden = item.asset.isHidden
                if let placeholder = request.placeholderForCreatedAsset {
                    placeholders.append(placeholder.localIdentifier)
                    for album in albums[item.asset.localIdentifier] ?? [] {
                        PHAssetCollectionChangeRequest(for: album)?.addAssets([placeholder] as NSArray)
                    }
                }
            }
            PHAssetChangeRequest.deleteAssets(prepared.map(\.asset) as NSArray)
            newIDs = placeholders
        }
        // Die Kopien nicht noch einmal aufs NAS sichern: das Original liegt schon dort.
        ShrunkCopies.add(newIDs)
        return prepared.count
    }

    /// Längste Kante der Kopie in Pixeln (etwa 4 Megapixel bei 4:3).
    static let photoEdge: CGFloat = 2400

    private static func smallPhoto(_ asset: PHAsset, to target: URL) async throws -> URL {
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true
        options.resizeMode = .exact
        options.version = .current
        let longest = CGFloat(max(asset.pixelWidth, asset.pixelHeight))
        let scale = longest > photoEdge ? photoEdge / longest : 1
        let size = CGSize(width: CGFloat(asset.pixelWidth) * scale, height: CGFloat(asset.pixelHeight) * scale)
        let image: UIImage = try await withCheckedThrowingContinuation { continuation in
            var resumed = false
            PHImageManager.default().requestImage(for: asset, targetSize: size, contentMode: .aspectFit,
                                                  options: options) { image, info in
                guard !resumed else { return }
                if (info?[PHImageResultIsDegradedKey] as? Bool) == true { return }
                resumed = true
                if let image { continuation.resume(returning: image) } else {
                    continuation.resume(throwing: (info?[PHImageErrorKey] as? Error) ?? CocoaError(.fileReadUnknown))
                }
            }
        }
        guard let data = image.heicData() else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: target)
        return target
    }

    private static func smallVideo(_ asset: PHAsset, to target: URL) async throws -> URL {
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        options.version = .current
        let session: AVAssetExportSession = try await withCheckedThrowingContinuation { continuation in
            PHImageManager.default().requestExportSession(forVideo: asset, options: options,
                                                          exportPreset: AVAssetExportPresetHEVC1920x1080) { session, info in
                if let session { continuation.resume(returning: session) } else {
                    continuation.resume(throwing: (info?[PHImageErrorKey] as? Error) ?? CocoaError(.fileReadUnknown))
                }
            }
        }
        try await session.export(to: target, as: .mp4)
        return target
    }
}

// MARK: - Ansicht

struct SpaceSaverView: View {
    @State private var model = SpaceSaverModel()
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var showInfo = false
    @State private var interruptedRun = Diagnostics.shared.interruptedRun

    var body: some View {
        Form {
            Section {
                Picker("Was soll passieren?", selection: $model.action) {
                    ForEach(SpaceAction.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker("Art", selection: $model.media) {
                    ForEach(SpaceMedia.allCases) { Text($0.title).tag($0) }
                }
                Toggle("Favoriten behalten", isOn: $model.keepFavorites)
                Toggle("Inhalt vergleichen (gründlich)", isOn: $model.compareContent)
                Toggle(model.action == .delete ? LocalizedStringKey("Nach der Prüfung direkt löschen")
                       : LocalizedStringKey("Nach der Prüfung direkt ersetzen"), isOn: $model.performAfterCheck)
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                Button {
                    withAnimation { showInfo.toggle() }
                } label: {
                    Label(showInfo ? String(localized: "Info ausblenden") : String(localized: "Info"),
                          systemImage: showInfo ? "info.circle.fill" : "info.circle")
                        .font(.footnote)
                }
                .buttonStyle(.borderless)
                if !SyncSettings.load().includeLiveVideos || !SyncSettings.load().includeEdits {
                    Label("Live-Photo-Videos oder bearbeitete Fassungen werden laut deinen Einstellungen nicht gesichert. Sie gehen beim Löschen verloren.",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.warning)
                }
                if showInfo {
                Text(model.action == .delete
                     ? LocalizedStringKey("Gelöscht wird nur, was vollständig auf dem NAS liegt (Datei vorhanden, gleiche Grösse). Alles andere bleibt auf dem iPhone. Achtung: Fotos in einer geteilten iCloud-Mediathek verschwinden auch für die anderen Teilnehmer.")
                     : LocalizedStringKey("Fotos werden durch eine Kopie mit etwa 4 Megapixeln ersetzt, Videos durch eine Fassung in Full HD. Aufnahmedatum, Ort, Favorit und Alben bleiben. Live Photos werden zu normalen Fotos, Bearbeitungen werden fest übernommen. Ersetzt wird nur, was vollständig auf dem NAS liegt."))
                Text(model.compareContent
                     ? LocalizedStringKey("Gründlich: Jede Datei wird vom NAS zurückgelesen und Byte für Byte (SHA-256) mit dem iPhone verglichen. Das dauert etwa so lange wie das Sichern selbst.")
                     : LocalizedStringKey("Schnell: Verglichen werden nur Name und Grösse. Beschädigte Dateien auf dem NAS fallen so nicht auf."))
                if Diagnostics.shared.hasLog {
                    ReportProblemButton {
                        Label("Diagnoseprotokoll senden", systemImage: "envelope")
                            .font(.footnote)
                    }
                }
                }
                }
            }

            Section {
                if model.yearCounts.isEmpty {
                    Text("Keine Fotos gefunden.").foregroundStyle(.secondary)
                } else {
                    let all = Set(model.yearCounts.map(\.year))
                    Button(model.selectedYears == all ? String(localized: "Keine Jahre") : String(localized: "Alle Jahre")) {
                        model.selectedYears = model.selectedYears == all ? [] : all
                        model.step = .choosing
                    }
                }
                ForEach(model.yearCounts) { entry in
                    yearRow(entry)
                }
            } header: {
                Text("Jahre")
            } footer: {
                Text("Kreis antippen, um das ganze Jahr auszuwählen. Jahreszahl antippen, um die Fotos anzusehen und einzelne auszuwählen.")
            }

            if interruptedRun != nil {
                Section {
                    Label("Die letzte Prüfung wurde unerwartet beendet. Bitte das Diagnoseprotokoll senden, damit der Fehler gefunden werden kann.",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.warning)
                    ReportProblemButton {
                        Label("Diagnoseprotokoll senden", systemImage: "envelope")
                    }
                    Button("Ausblenden") {
                        Diagnostics.shared.clearInterrupted()
                        interruptedRun = nil
                    }
                }
            }

            Section {
                PhotosPicker(selection: $pickerItems, maxSelectionCount: nil, selectionBehavior: .ordered,
                             matching: pickerFilter, preferredItemEncoding: .current, photoLibrary: .shared()) {
                    Label(model.pickedIDs.isEmpty ? String(localized: "Einzelne Fotos auswählen …")
                          : String(localized: "\(model.pickedIDs.count) einzeln ausgewählt"),
                          systemImage: "checkmark.circle")
                }
                if !model.pickedIDs.isEmpty {
                    Button("Einzelauswahl leeren", role: .destructive) {
                        model.pickedIDs = []
                        model.step = .choosing
                    }
                }
            } header: {
                Text("Einzelne Fotos")
            }

        }
        .navigationTitle("Speicher freigeben")
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.loadYears() }
        .onChange(of: model.media) { _, _ in
            model.step = .choosing
            Task { await model.loadYears() }
        }
        .onChange(of: model.compareContent) { _, _ in if !model.isBusy { model.step = .choosing } }
        .onChange(of: model.keepFavorites) { _, _ in
            model.step = .choosing
            Task { await model.loadYears() }
        }
        .onChange(of: model.pickedIDs) { _, _ in
            // Nach dem Löschen ist die Auswahl leer: Die Erfolgsmeldung soll stehen bleiben.
            if case .finished = model.step, model.pickedIDs.isEmpty { return }
            if !model.isBusy { model.step = .choosing }
        }
        .onChange(of: pickerItems) { _, items in
            let ids = items.compactMap(\.itemIdentifier)
            guard !ids.isEmpty else { return }
            model.pickedIDs = Array(Set(model.pickedIDs).union(ids))
            pickerItems = []
            model.step = .choosing
        }
        // Prüfen, Fortschritt und Löschen immer unten sichtbar, auch bei langer Jahresliste.
        .safeAreaInset(edge: .bottom) {
            SpaceStepView(model: model, hint: String(localized: "Jahre oder einzelne Fotos auswählen, dann prüfen und löschen."))
        }
        .interactiveDismissDisabled(model.isBusy)
    }

    private func yearRow(_ entry: YearCount) -> some View {
        let selected = model.selectedYears.contains(entry.year)
        return NavigationLink {
            YearPhotosView(year: entry.year, media: model.media, keepFavorites: model.keepFavorites,
                           pickedIDs: $model.pickedIDs, model: model)
        } label: {
            HStack(spacing: 12) {
                Button {
                    if selected { model.selectedYears.remove(entry.year) } else { model.selectedYears.insert(entry.year) }
                    model.step = .choosing
                } label: {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.title2)
                        .foregroundStyle(selected ? Theme.accent : .secondary)
                }
                .buttonStyle(.borderless)
                .disabled(model.isBusy)
                .accessibilityLabel(Text(String(entry.year)))
                .accessibilityAddTraits(selected ? .isSelected : [])
                Text(String(entry.year))
                Spacer()
                Text(entry.count.formatted()).foregroundStyle(.secondary)
            }
        }
    }

    private var pickerFilter: PHPickerFilter {
        switch model.media {
        case .all: return .any(of: [.images, .videos, .livePhotos])
        case .photos: return .any(of: [.images, .livePhotos])
        case .videos, .longVideos: return .videos
        case .screenshots: return .screenshots
        }
    }
}

/// Prüfen, Fortschritt, Ergebnis und Löschen am unteren Rand (Speicher freigeben, Aufräumen).
struct SpaceStepView: View {
    let model: SpaceSaverModel
    /// Hinweis, solange nichts ausgewählt ist.
    let hint: String
    /// Kleinere Kopien anbieten. Bei doppelten Fotos ergibt das keinen Sinn.
    var offersShrink = true

    @State private var confirmShrink = false
    @State private var confirmQuickDelete = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            stepContent
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.bar)
        .alert("Ohne Prüfung löschen?", isPresented: $confirmQuickDelete) {
            Button("Löschen", role: .destructive) { model.startQuickDelete() }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("Gelöscht wird, was Picture Nest laut eigener Liste vollständig hochgeladen hat. Ob die Dateien noch auf dem NAS liegen und unversehrt sind, wird nicht nachgeschaut. Nicht gesicherte Fotos bleiben auf dem iPhone.")
        }
        .alert("Kleinere Kopien erstellen?", isPresented: $confirmShrink) {
            Button("Ersetzen", role: .destructive) { Task { await model.perform(.shrink) } }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("Die Originale verschwinden vom iPhone und bleiben auf dem NAS. iOS fragt gleich noch einmal nach.")
        }
    }

    @ViewBuilder
    private var stepContent: some View {
        switch model.step {
        case .choosing:
            Button {
                model.startCheck()
            } label: {
                Label("Auf dem NAS prüfen", systemImage: "checkmark.shield")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!model.hasSelection)
            if model.hasSelection && model.action == .delete {
                Button(role: .destructive) {
                    confirmQuickDelete = true
                } label: {
                    Label("Ohne Prüfung löschen", systemImage: "trash")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            if !model.hasSelection {
                Text(hint)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        case .searching(let done, let total):
            ProgressView(value: Double(done), total: Double(max(total, 1))) {
                Text(total == 0 ? String(localized: "Fotos werden gesucht …")
                     : String(localized: "Fotos werden gesucht: \(done) von \(total) …"))
            }
            cancelButton
        case .checking(let done, let total):
            ProgressView(value: Double(done), total: Double(max(total, 1))) {
                Text("Prüfe \(done) von \(total) …")
            }
            Text("Der Bildschirm bleibt während der Prüfung an. Bitte die App offen lassen.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            cancelButton
        case .checked:
            if let report = model.report {
                reportView(report)
            }
        case .working(let done, let total):
            ProgressView(value: Double(done), total: Double(max(total, 1))) {
                Text("Kleinere Kopien: \(done) von \(total)")
            }
        case .deleting:
            ProgressView {
                Text("Wird gelöscht … Bitte in der Rückfrage von iOS bestätigen.")
            }
        case .finished(let message):
            Label(message, systemImage: "checkmark.circle.fill").foregroundStyle(Theme.success)
            Button("Weitere auswählen") { model.step = .choosing }
                .buttonStyle(.bordered)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
            Button("Erneut prüfen") { model.startCheck(onlyPicked: model.onlyPicked) }
                .buttonStyle(.bordered)
                .disabled(!model.hasSelection)
        }
    }

    private var cancelButton: some View {
        Button("Abbrechen", role: .cancel) { model.cancelCheck() }
            .buttonStyle(.bordered)
    }

    /// Ergebnis der Prüfung mit den Knöpfen zum Löschen und zum Ersetzen durch kleinere
    /// Kopien. Die gewählte Aktion steht zuoberst, die andere ist trotzdem möglich.
    @ViewBuilder
    private func reportView(_ report: DeletionReport) -> some View {
        let bytes = ByteCountFormatter.string(fromByteCount: report.safeBytes, countStyle: .file)
        if report.safeIDs.isEmpty {
            Label("Keines der ausgewählten Fotos liegt schon vollständig auf dem NAS. Zuerst sichern.",
                  systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(Theme.warning)
        } else {
            Label("\(report.safeIDs.count) Fotos und Videos liegen vollständig auf dem NAS (\(bytes) auf dem iPhone).",
                  systemImage: "checkmark.shield.fill")
                .foregroundStyle(Theme.success)
        }
        if !report.contentMismatch.isEmpty {
            Label("\(report.contentMismatch.count) Dateien auf dem NAS sind gleich gross, haben aber einen anderen Inhalt. Diese Fotos bleiben auf dem iPhone.",
                  systemImage: "exclamationmark.octagon.fill")
                .font(.footnote)
                .foregroundStyle(Theme.warning)
        }
        if !report.unreadable.isEmpty {
            Label("\(report.unreadable.count) Dateien liessen sich nicht vom NAS zurücklesen (keine Antwort). Diese Fotos bleiben auf dem iPhone. Später nochmals prüfen.",
                  systemImage: "questionmark.circle.fill")
                .font(.footnote)
                .foregroundStyle(Theme.warning)
        }
        if !report.notBackedUp.isEmpty {
            Text("\(report.notBackedUp.count) sind noch nicht vollständig gesichert und bleiben auf dem iPhone.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        if !report.safeIDs.isEmpty {
            let delete = Button(role: .destructive) {
                Task { await model.perform(.delete) }
            } label: {
                Label("\(report.safeIDs.count) vom iPhone löschen", systemImage: "trash")
                    .frame(maxWidth: .infinity)
            }
            let shrink = Button {
                confirmShrink = true
            } label: {
                Label("\(report.safeIDs.count) durch kleinere Kopien ersetzen", systemImage: "arrow.down.right.and.arrow.up.left")
                    .frame(maxWidth: .infinity)
            }
            if model.action == .delete {
                delete.buttonStyle(.borderedProminent).controlSize(.large)
                if offersShrink { shrink.buttonStyle(.bordered) }
                Text("iOS fragt vor dem Löschen nach. Gelöschtes liegt danach noch 30 Tage unter „Zuletzt gelöscht“ in der Fotos-App.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                shrink.buttonStyle(.borderedProminent).controlSize(.large)
                delete.buttonStyle(.bordered)
                Text("Spart erfahrungsgemäss etwa 60 bis 80 Prozent. Die Originale liegen danach noch 30 Tage unter „Zuletzt gelöscht“; erst wenn sie dort weg sind, ist der Speicher frei.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        Button("Auswahl ändern") { model.step = .choosing }
            .buttonStyle(.borderless)
            .font(.footnote)
    }
}

/// Bittet iOS um etwas Zeit im Hintergrund (rund eine halbe Minute) und gibt sie wieder frei.
@MainActor
final class BackgroundGrace {
    private var id = UIBackgroundTaskIdentifier.invalid

    static func begin(_ name: String) -> BackgroundGrace {
        let grace = BackgroundGrace()
        grace.id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak grace] in
            // iOS ruft das auf dem Hauptthread auf und erwartet sofortiges Freigeben.
            MainActor.assumeIsolated { grace?.end() }
        }
        return grace
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
