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
    private let exporter: AssetExporter
    private let pathBuilder: RemotePathBuilder
    private let config: Configuration
    private let now: @Sendable () -> Date
    private var createdDirectories: Set<String> = []

    public init(store: QueueStore,
                remote: RemoteStorage,
                exporter: AssetExporter,
                pathBuilder: RemotePathBuilder,
                config: Configuration = Configuration(),
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store
        self.remote = remote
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
    public func run(until deadline: Date = .distantFuture,
                    onProgress: (@Sendable (RunSummary) -> Void)? = nil) async throws -> RunSummary {
        var summary = RunSummary()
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

            for entry in batch {
                if shouldStop(deadline) { summary.stoppedEarly = true; return summary }
                try await process(entry, summary: &summary)
                onProgress?(summary)
            }
        }
    }

    // MARK: - Eine Datei

    private func process(_ original: QueueEntry, summary: inout RunSummary) async throws {
        var entry = original
        entry.state = .uploading
        try await store.update(entry)

        var tempFile: URL?
        do {
            let file = try await exporter.exportOriginal(of: entry.asset)
            tempFile = file
            let localSize = try Self.fileSize(of: file)

            // Schon vollständig auf dem NAS (z. B. aus einem früheren Lauf
            // mit verlorener Datenbank)? Dann nicht noch einmal hochladen.
            if let existing = try await remote.fileSize(at: entry.remotePath), existing == localSize {
                summary.skippedAlreadyOnNAS += 1
            } else {
                try await ensureDirectory(for: entry.remotePath)
                let partial = entry.remotePath + Self.partialSuffix
                var offset: Int64 = 0
                if let partialSize = try await remote.fileSize(at: partial) {
                    if partialSize > 0 && partialSize <= localSize {
                        offset = partialSize
                        summary.resumed += 1
                    } else {
                        try await remote.remove(at: partial)
                    }
                }
                if offset < localSize {
                    try await remote.write(from: file, to: partial, offset: offset)
                    summary.bytesTransferred += localSize - offset
                }
                guard try await remote.fileSize(at: partial) == localSize else {
                    throw SyncError.sizeMismatch(path: partial)
                }
                if try await remote.fileSize(at: entry.remotePath) != nil {
                    // Unvollständige oder fremde Datei am Ziel: ersetzen.
                    try await remote.remove(at: entry.remotePath)
                }
                try await remote.move(from: partial, to: entry.remotePath)
                summary.uploaded += 1
            }

            entry.state = .done
            entry.lastError = nil
            try await store.update(entry)
        } catch is CancellationError {
            entry.state = .pending
            try await store.update(entry)
            removeTemp(tempFile)
            throw CancellationError()
        } catch let error as PermanentAssetError {
            entry.state = .skipped
            entry.lastError = String(describing: error)
            try await store.update(entry)
            summary.skipped += 1
        } catch {
            removeTemp(tempFile)
            tempFile = nil
            // Verbindung weg? Dann liegt es nicht an dieser Datei: Eintrag ohne
            // Fehlversuch zurücklegen und den Lauf beenden.
            if !(await isRemoteReachable()) {
                entry.state = .pending
                try await store.update(entry)
                throw SyncError.remoteUnavailable(String(describing: error))
            }
            entry.attempts += 1
            entry.lastError = String(describing: error)
            entry.state = .failed(retryAfter: now().addingTimeInterval(retryDelay(attempts: entry.attempts)))
            try await store.update(entry)
            summary.failed += 1
        }
        removeTemp(tempFile)
    }

    // MARK: - Hilfsfunktionen

    private func isRemoteReachable() async -> Bool {
        do {
            try await remote.checkConnection()
            return true
        } catch {
            return false
        }
    }

    private func shouldStop(_ deadline: Date) -> Bool {
        Task.isCancelled || now() >= deadline
    }

    func retryDelay(attempts: Int) -> TimeInterval {
        let exponent = Double(max(0, min(attempts - 1, 30)))
        return min(config.baseRetryDelay * pow(2, exponent), config.maxRetryDelay)
    }

    private func ensureDirectory(for path: String) async throws {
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

public enum SyncError: Error, Equatable {
    case sizeMismatch(path: String)
    /// Das NAS ist nicht erreichbar; der Lauf wurde beendet, ohne Dateien als fehlerhaft zu markieren.
    case remoteUnavailable(String)
}
