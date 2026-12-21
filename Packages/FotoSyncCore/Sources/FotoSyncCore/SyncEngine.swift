import Foundation

/// Der Sync-Kern. Alle Auslöser (Nachtlauf, Sofortlauf beim Öffnen) rufen `run` auf.
///
/// Grundsätze für große Mediatheken:
/// - Nach jeder Datei wird der Zustand gespeichert.
/// - Arbeit in kleinen Paketen, neueste Fotos zuerst.
/// - Upload erst als `.partial`, dann umbenennen. Nach Abbruch wird fortgesetzt.
/// - Eine fehlerhafte Datei blockiert die anderen nicht.
public actor SyncEngine {
    public struct Configuration: Sendable {
        public var batchSize: Int
        /// Wartezeit nach dem ersten Fehler, verdoppelt sich pro Versuch.
        public var baseRetryDelay: TimeInterval
        public var maxRetryDelay: TimeInterval

        public init(batchSize: Int = 50,
                    baseRetryDelay: TimeInterval = 60,
                    maxRetryDelay: TimeInterval = 24 * 60 * 60) {
            self.batchSize = batchSize
            self.baseRetryDelay = baseRetryDelay
            self.maxRetryDelay = maxRetryDelay
        }
    }

    static let partialSuffix = ".partial"

    private let store: QueueStore
    private let remote: RemoteStorage
    /// Eine Verbindung pro gleichzeitigem Upload (die erste ist `remote`).
    private let workers: [RemoteStorage]
    /// Ergebnis des laufenden Laufs; die Arbeiter zählen hier gemeinsam hoch.
    private var summary = RunSummary()
    private let exporter: AssetExporter
    private let pathBuilder: RemotePathBuilder
    private let config: Configuration
    private let now: @Sendable () -> Date
    private var createdDirectories: Set<String> = []

    /// - Parameter extraRemotes: weitere Verbindungen zum selben NAS. Mit jeder läuft ein
    ///   zusätzlicher Upload gleichzeitig; das gleicht die Wartezeit pro Datei aus
    ///   (Export, Rückfragen beim NAS) und ist bei vielen kleinen Dateien deutlich schneller.
    public init(store: QueueStore,
                remote: RemoteStorage,
                extraRemotes: [RemoteStorage] = [],
                exporter: AssetExporter,
                pathBuilder: RemotePathBuilder,
                config: Configuration = Configuration(),
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store
        self.remote = remote
        self.workers = [remote] + extraRemotes
        self.exporter = exporter
        self.pathBuilder = pathBuilder
        self.config = config
        self.now = now
    }

    /// Nimmt neue Fotos in die Warteschlange auf. Bekannte Fotos werden übersprungen.
    @discardableResult
    public func enqueue(_ assets: [AssetDescriptor]) async throws -> Int {
        let entries = assets.map { QueueEntry(asset: $0, remotePath: pathBuilder.path(for: $0)) }
        return try await store.insertIfMissing(entries)
    }

    /// Arbeitet die Warteschlange ab, bis sie leer ist, `deadline` erreicht ist
    /// oder die Task abgebrochen wird.
    /// `onProgress` wird nach jeder Datei mit dem bisherigen Ergebnis aufgerufen,
    /// z. B. für die Fortschrittsanzeige der Live-Aktivität.
    /// `pauseWhen` wird vor jeder Datei mit den bisher übertragenen Bytes gefragt. Gibt es
    /// `true` zurück (z. B. Mobilfunk-Limit erreicht, WLAN verlassen), endet der Lauf wie
    /// bei `deadline`: laufende Dateien werden fertig, der Rest geht beim nächsten Mal weiter.
    public func run(until deadline: Date = .distantFuture,
                    onProgress: (@Sendable (RunSummary) -> Void)? = nil,
                    pauseWhen: (@Sendable (Int64) -> Bool)? = nil) async throws -> RunSummary {
        self.pauseWhen = pauseWhen
        defer { self.pauseWhen = nil }
        summary = RunSummary()
        stopRequested = false
        pending = []
        directoryNames = [:]
        _ = try await store.resetInterrupted()

        // Nicht im Heimnetz? Dann gar nicht erst anfangen, statt jede Datei
        // als fehlgeschlagen zu markieren.
        do {
            try await remote.checkConnection()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw SyncError.remoteUnavailable(String(describing: error))
        }

        while true {
            if shouldStop(deadline) { summary.stoppedEarly = true; return summary }
            let batch = try await store.nextBatch(limit: config.batchSize, now: now())
            if batch.isEmpty { return summary }

            pending = batch[...]
            do {
                try await withThrowingTaskGroup(of: Void.self) { group in
                    for remote in workers {
                        group.addTask { try await self.work(with: remote, deadline: deadline, onProgress: onProgress) }
                    }
                    // Ein Fehler (z. B. NAS weg) beendet auch die anderen Arbeiter.
                    try await group.waitForAll()
                }
            } catch {
                pending = []
                throw error
            }
            if stopRequested {
                stopRequested = false
                summary.stoppedEarly = true
                return summary
            }
        }
    }

    /// Noch nicht begonnene Einträge des aktuellen Pakets.
    private var pending: ArraySlice<QueueEntry> = []
    private var stopRequested = false

    /// Ein Arbeiter: holt sich den nächsten Eintrag, solange es welche gibt. Während er auf das
    /// NAS wartet, exportiert er schon seine nächste Datei (z. B. aus iCloud).
    private func work(with remote: RemoteStorage, deadline: Date,
                      onProgress: (@Sendable (RunSummary) -> Void)?) async throws {
        var next: (entry: QueueEntry, export: Prefetch)?
        do {
            while true {
                let entry: QueueEntry
                let prefetched: Prefetch?
                if let reserved = next {
                    (entry, prefetched) = (reserved.entry, reserved.export)
                    next = nil
                } else {
                    guard let first = pending.popFirst() else { return }
                    (entry, prefetched) = (first, nil)
                }
                if shouldStop(deadline) {
                    stopRequested = true
                    await discard(prefetched)
                    return
                }
                // Die nächste Datei für diesen Arbeiter vormerken und schon exportieren.
                if let following = pending.popFirst() {
                    next = (following, startExport(of: following.asset))
                }
                try await process(entry, with: remote, prefetched: prefetched)
                onProgress?(summary)
            }
        } catch {
            await discard(next?.export)
            throw error
        }
    }

    // MARK: - Eine Datei

    /// Ein im Voraus gestarteter Export.
    struct Prefetch {
        let id: String
        let task: Task<URL, Error>
    }

    private func startExport(of asset: AssetDescriptor) -> Prefetch {
        let exporter = self.exporter
        return Prefetch(id: asset.id, task: Task { try await exporter.exportOriginal(of: asset) })
    }

    /// Bricht einen nicht mehr gebrauchten Export ab und löscht seine Datei.
    private func discard(_ prefetch: Prefetch?) async {
        guard let prefetch else { return }
        prefetch.task.cancel()
        if let url = try? await prefetch.task.value { removeTemp(url) }
    }

    private func export(_ asset: AssetDescriptor, prefetched: Prefetch?) async throws -> URL {
        guard let prefetched else { return try await exporter.exportOriginal(of: asset) }
        return try await withTaskCancellationHandler {
            try await prefetched.task.value
        } onCancel: {
            prefetched.task.cancel()
        }
    }

    private func process(_ original: QueueEntry, with remote: RemoteStorage, prefetched: Prefetch?) async throws {
        var entry = original
        entry.state = .uploading
        try await store.update(entry)
        summary.lastFilename = (entry.asset.originalFilename as NSString).lastPathComponent

        var tempFile: URL?
        do {
            let file = try await export(entry.asset, prefetched: prefetched)
            tempFile = file
            let localSize = try Self.fileSize(of: file)
            // Prüfsumme parallel zum Upload berechnen (für die Prüfung vor dem Löschen vom iPhone).
            let digest = Task.detached(priority: .utility) { try? Checksum.sha256(of: file) }

            // Liegt laut Ordnerliste weder die Datei noch eine Teildatei auf dem NAS,
            // entfallen die beiden Rückfragen. (Ist die Liste veraltet, fangen das
            // Schreiben und Umbenennen ab: vorhandene Reste werden ersetzt.)
            let mayExist = await mayExist(entry.remotePath, with: remote)

            // Schon vollständig auf dem NAS (z. B. aus einem früheren Lauf
            // mit verlorener Datenbank)? Dann nicht noch einmal hochladen.
            if mayExist, let existing = try await remote.fileSize(at: entry.remotePath), existing == localSize {
                summary.skippedAlreadyOnNAS += 1
            } else if await existsElsewhere(entry.asset, size: localSize, with: remote) {
                // Liegt schon unter dem alten Ordnernamen (z. B. "2027/01" statt "2027/Jan2027").
                summary.skippedAlreadyOnNAS += 1
            } else {
                try await ensureDirectory(for: entry.remotePath, with: remote)
                let partial = entry.remotePath + Self.partialSuffix
                var offset: Int64 = 0
                if mayExist, let partialSize = try await remote.fileSize(at: partial) {
                    if partialSize > 0 && partialSize <= localSize {
                        offset = partialSize
                        summary.resumed += 1
                    } else {
                        try await remote.remove(at: partial)
                    }
                }
                let sent = try await upload(file, size: localSize, to: partial, from: offset,
                                            fileDate: entry.asset.creationDate, with: remote)
                summary.bytesTransferred += sent
                do {
                    try await remote.move(from: partial, to: entry.remotePath)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    // Unvollständige oder fremde Datei am Ziel: ersetzen. (Nur in diesem
                    // seltenen Fall nachfragen, spart sonst eine Rückfrage pro Datei.)
                    guard try await remote.fileSize(at: entry.remotePath) != nil else { throw error }
                    try await remote.remove(at: entry.remotePath)
                    try await remote.move(from: partial, to: entry.remotePath)
                }
                // Teildatei war schon vollständig (nichts geschrieben): Datum hier nachholen.
                if sent == 0 { try? await remote.setFileDate(entry.asset.creationDate, at: entry.remotePath) }
                summary.uploaded += 1
            }

            entry.state = .done
            entry.lastError = nil
            try await store.update(entry)
            if let sha = await digest.value {
                try? await store.recordFingerprint(Fingerprint(id: entry.asset.id, size: localSize, sha256: sha))
            }
        } catch is CancellationError {
            entry.state = .pending
            try await store.update(entry)
            removeTemp(tempFile)
            throw CancellationError()
        } catch let error as PermanentAssetError {
            entry.state = .skipped
            entry.lastError = ErrorText.describe(error)
            try await store.update(entry)
            summary.skipped += 1
        } catch {
            removeTemp(tempFile)
            tempFile = nil
            // NAS voll: jede weitere Datei würde ebenso scheitern. Eintrag offen lassen und den
            // Lauf beenden, statt zehntausende Dateien zu exportieren und als Fehler zu markieren.
            if Self.isStorageFull(error) {
                entry.state = .pending
                try await store.update(entry)
                throw SyncError.remoteFull
            }
            // Verbindung weg? Dann liegt es nicht an dieser Datei: Eintrag ohne
            // Fehlversuch zurücklegen und den Lauf beenden.
            if !(await isRemoteReachable(remote)) {
                entry.state = .pending
                try await store.update(entry)
                throw SyncError.remoteUnavailable(String(describing: error))
            }
            entry.attempts += 1
            entry.lastError = ErrorText.describe(error)
            entry.state = .failed(retryAfter: now().addingTimeInterval(retryDelay(attempts: entry.attempts)))
            try await store.update(entry)
            summary.failed += 1
        }
        removeTemp(tempFile)
    }

    /// Lädt die Datei ab `offset` hoch und prüft die Grösse auf dem NAS. Kommt die Datei
    /// unvollständig an (Verbindung kurz weg, Abbruch durch den Server), wird der Rest
    /// sofort angehängt, statt die ganze Datei als fehlerhaft zu markieren.
    /// Gibt die übertragenen Bytes zurück.
    /// Das Aufnahmedatum (`fileDate`) wird beim Schreiben als Datei-Datum gesetzt: Explorer und NAS
    /// zeigen dann das richtige Datum statt des Upload-Tages. EXIF mit Ort, Kamera usw. steckt
    /// unverändert in der Originaldatei.
    private func upload(_ file: URL, size localSize: Int64, to partial: String, from offset: Int64,
                        fileDate: Date, with remote: RemoteStorage) async throws -> Int64 {
        var offset = offset
        var transferred: Int64 = 0
        for _ in 0..<Self.maxResumeRounds {
            try Task.checkCancellation()
            if offset < localSize {
                try await remote.write(from: file, to: partial, offset: offset, fileDate: fileDate)
            }
            let remoteSize = try await remote.fileSize(at: partial) ?? 0
            transferred += max(0, remoteSize - offset)
            if remoteSize == localSize { return transferred }
            if remoteSize > localSize || remoteSize < 0 {
                // Grösser als das Original: unbrauchbar, beim nächsten Versuch neu anfangen.
                try? await remote.remove(at: partial)
                throw SyncError.sizeMismatch(path: partial)
            }
            try Task.checkCancellation()
            // Unvollständig: ab dem angekommenen Stand weiter.
            offset = remoteSize
        }
        throw SyncError.sizeMismatch(path: partial)
    }

    static let maxResumeRounds = 4

    // MARK: - Hilfsfunktionen

    /// Meldung vom NAS (POSIX ENOSPC). Voller Speicher auf dem iPhone kommt als Cocoa-Fehler
    /// aus dem Export und zählt hier bewusst nicht.
    static func isStorageFull(_ error: Error) -> Bool {
        let ns = error as NSError
        return ns.domain == NSPOSIXErrorDomain && ns.code == Int(POSIXErrorCode.ENOSPC.rawValue)
    }

    private func isRemoteReachable(_ remote: RemoteStorage) async -> Bool {
        do {
            try await remote.checkConnection()
            return true
        } catch {
            return false
        }
    }

    private var pauseWhen: (@Sendable (Int64) -> Bool)?

    private func shouldStop(_ deadline: Date) -> Bool {
        Task.isCancelled || now() >= deadline || (pauseWhen?(summary.bytesTransferred) ?? false)
    }

    func retryDelay(attempts: Int) -> TimeInterval {
        let exponent = Double(max(0, min(attempts - 1, 30)))
        return min(config.baseRetryDelay * pow(2, exponent), config.maxRetryDelay)
    }

    /// Ordnerinhalte (kleingeschrieben, das FRITZ!NAS unterscheidet nicht), einmal pro Lauf
    /// und Ordner geholt. Gleichzeitige Arbeiter teilen sich dieselbe Abfrage.
    private var directoryNames: [String: Task<Set<String>?, Never>] = [:]

    /// `false` nur, wenn die Ordnerliste sicher sagt, dass weder Datei noch Teildatei da sind.
    private func mayExist(_ path: String, with remote: RemoteStorage) async -> Bool {
        guard let slash = path.lastIndex(of: "/") else { return true }
        let dir = String(path[..<slash])
        let name = String(path[path.index(after: slash)...]).lowercased()
        guard let names = await listing(of: dir, with: remote) else { return true }
        return names.contains(name) || names.contains(name + Self.partialSuffix)
    }

    /// Einträge eines Ordners (kleingeschrieben), einmal pro Lauf geholt.
    private func listing(of dir: String, with remote: RemoteStorage) async -> Set<String>? {
        let task: Task<Set<String>?, Never>
        if let existing = directoryNames[dir] {
            task = existing
        } else {
            task = Task {
                guard let names = try? await remote.fileNames(inDirectory: dir) else { return nil }
                return Set(names.map { $0.lowercased() })
            }
            directoryNames[dir] = task
        }
        return await task.value
    }

    /// Ob dieselbe Datei mit gleicher Grösse schon unter einem anderen Ordner liegt
    /// (frühere Monatsordner-Einstellung oder andere Sprache, z. B. „Dateien“ statt „Files“).
    /// Fragt nur Ordner ab, die im übergeordneten Ordner wirklich vorkommen; ohne Ordnerliste
    /// wird nicht gesucht.
    private func existsElsewhere(_ asset: AssetDescriptor, size: Int64, with remote: RemoteStorage) async -> Bool {
        let primary = pathBuilder.path(for: asset).split(separator: "/", omittingEmptySubsequences: false)
        for alternative in pathBuilder.alternativePaths(for: asset) {
            let parts = alternative.split(separator: "/", omittingEmptySubsequences: false)
            // Erster Ordner, der sich vom eigentlichen Pfad unterscheidet, muss existieren.
            guard let diff = parts.indices.first(where: { $0 >= primary.count || parts[$0].lowercased() != primary[$0].lowercased() })
            else { continue }
            if diff < parts.count - 1 {
                let base = parts[..<diff].joined(separator: "/")
                guard let folders = await listing(of: base, with: remote),
                      folders.contains(parts[diff].lowercased()) else { continue }
            }
            // Sonst nur der Dateiname anders (andere Art von Dateinamen): gleicher Ordner.
            let dir = Self.parent(of: alternative)
            guard let files = await listing(of: dir, with: remote),
                  files.contains(String(alternative.dropFirst(dir.count + 1)).lowercased()) else { continue }
            if let existing = try? await remote.fileSize(at: alternative), existing == size { return true }
        }
        return false
    }

    private static func parent(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<slash])
    }

    private func ensureDirectory(for path: String, with remote: RemoteStorage) async throws {
        guard let slash = path.lastIndex(of: "/") else { return }
        let dir = String(path[..<slash])
        if createdDirectories.contains(dir) { return }
        try await remote.createDirectory(at: dir)
        createdDirectories.insert(dir)
    }

    private func removeTemp(_ url: URL?) {
        guard let url else { return }
        try? FileManager.default.removeItem(at: url)
    }

    static func fileSize(of url: URL) throws -> Int64 {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs[.size] as? NSNumber)?.int64Value ?? 0
    }
}

public enum SyncError: Error, Equatable, LocalizedError {
    case sizeMismatch(path: String)
    /// Das NAS ist nicht erreichbar; der Lauf wurde beendet, ohne Dateien als fehlerhaft zu markieren.
    case remoteUnavailable(String)
    /// Auf dem NAS ist kein Platz mehr; der Lauf wurde beendet, der Rest bleibt offen.
    case remoteFull

    public var errorDescription: String? {
        switch self {
        case .sizeMismatch:
            return CoreText.t("Die Datei kam nicht vollständig auf dem NAS an. Sie wird später erneut versucht.")
        case .remoteUnavailable:
            return CoreText.t("NAS nicht erreichbar.")
        case .remoteFull:
            return CoreText.t("Auf dem NAS ist kein Platz mehr frei.")
        }
    }
}

/// Verständliche Fehlertexte für die Anzeige in der App.
public enum ErrorText {
    public static func describe(_ error: Error) -> String {
        if let localized = error as? LocalizedError, let text = localized.errorDescription {
            return text
        }
        let ns = error as NSError
        if ns.domain == NSPOSIXErrorDomain, let code = POSIXErrorCode(rawValue: Int32(ns.code)) {
            switch code {
            case .ETIMEDOUT: return CoreText.t("Zeitüberschreitung bei der Verbindung zum NAS.")
            case .ENOSPC: return CoreText.t("Auf dem NAS ist kein Platz mehr frei.")
            case .EACCES, .EPERM: return CoreText.t("Keine Schreibrechte auf dem NAS. Benutzerrechte in der Fritzbox prüfen.")
            case .ECONNRESET, .ENOTCONN, .EPIPE, .ENETDOWN, .ENETUNREACH:
                return CoreText.t("Die Verbindung zum NAS wurde unterbrochen.")
            case .ENOENT: return CoreText.t("Ordner oder Datei auf dem NAS nicht gefunden.")
            default: break
            }
        }
        return ns.localizedDescription
    }

    /// Übersetzt ältere, gespeicherte Rohtexte (z. B. `sizeMismatch(path: …)`).
    public static func readable(_ stored: String) -> String {
        if stored.hasPrefix("sizeMismatch(") {
            return SyncError.sizeMismatch(path: "").errorDescription ?? stored
        }
        if stored.hasPrefix("remoteUnavailable(") { return CoreText.t("NAS nicht erreichbar.") }
        // Gespeicherte Texte in der aktuellen Sprache zeigen, soweit bekannt.
        return CoreText.t(stored)
    }
}
