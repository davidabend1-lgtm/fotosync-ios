import Foundation

/// Ein Foto oder Video der Mediathek, das vom iPhone gelöscht werden soll, mit allen
/// Dateien, die vorher nachweislich auf dem NAS liegen müssen (Original und die
/// eingeschalteten Zusatzdateien wie Live-Video oder bearbeitete Fassung).
public struct DeletionCandidate: Sendable, Equatable {
    public struct File: Sendable, Equatable {
        public let asset: AssetDescriptor
        /// Grösse der Datei auf dem iPhone. `nil`: unbekannt, dann wird nicht gelöscht.
        public let size: Int64?

        public init(asset: AssetDescriptor, size: Int64?) {
            self.asset = asset
            self.size = size
        }
    }

    /// PHAsset-ID
    public let id: String
    public let files: [File]

    public init(id: String, files: [File]) {
        self.id = id
        self.files = files
    }
}

/// Ergebnis der Prüfung vor dem Löschen.
public struct DeletionReport: Sendable, Equatable {
    /// Fotos, deren Dateien alle vollständig (gleiche Grösse) auf dem NAS liegen.
    public var safeIDs: [String] = []
    /// Speicher, den diese Fotos auf dem iPhone belegen.
    public var safeBytes: Int64 = 0
    /// Fotos, die (noch) nicht vollständig auf dem NAS liegen. Sie bleiben auf dem iPhone.
    public var notBackedUp: [String] = []
    /// Davon: Datei auf dem NAS gleich gross, aber mit anderem Inhalt (beschädigt).
    public var contentMismatch: [String] = []
    /// Davon: Datei liegt auf dem NAS, liess sich aber nicht zurücklesen (NAS antwortet
    /// nicht, auch nach Wiederholungen). Nicht prüfbar, bleibt auf dem iPhone.
    public var unreadable: [String] = []

    public init() {}
}

/// Prüft vor dem Löschen vom iPhone, ob jedes Foto wirklich auf dem NAS liegt.
///
/// Gelöscht werden darf ein Foto nur, wenn jede seiner Dateien auf dem NAS existiert und
/// genau so gross ist wie auf dem iPhone. Gesucht wird am Pfad aus der Warteschlange,
/// am heutigen Pfad und unter allen anderen Monatsordner-Einstellungen und Sprachen.
///
/// Gründlich (`.content`, Standard) wird zusätzlich jede Datei vom NAS zurückgelesen und
/// ihre SHA-256-Prüfsumme mit der des iPhones verglichen: mit der beim Sichern gespeicherten
/// (Originale) oder, falls keine da ist, mit einer frisch berechneten (`localChecksum`).
/// Ist etwas unklar (Grösse unbekannt, NAS antwortet nicht), bleibt das Foto auf dem iPhone.
public actor DeletionVerifier {
    public enum Mode: Sendable { case quick, content }
    /// Grösse und Prüfsumme einer Datei auf dem iPhone, frisch berechnet.
    public typealias LocalChecksum = @Sendable (AssetDescriptor) async throws -> Fingerprint

    private let remote: RemoteStorage
    private let pathBuilder: RemotePathBuilder
    private let mode: Mode
    private let localChecksum: LocalChecksum?
    private var listings: [String: Set<String>?] = [:]
    /// Fotos werden parallel geprüft (Export auf dem iPhone), das NAS aber nur nacheinander.
    private let nas = AsyncGate()
    /// Wartezeiten vor erneuten Versuchen, wenn das NAS mit einem Fehler antwortet (nicht
    /// "gibt es nicht"). Typisch nach einer Pause im Hintergrund: die Verbindung ist tot und
    /// wird neu aufgebaut. Ohne Wiederholung gälte das Foto fälschlich als nicht gesichert.
    private let retryDelays: [UInt64]

    public init(remote: RemoteStorage, pathBuilder: RemotePathBuilder, mode: Mode = .content,
                retryDelays: [UInt64] = [5_000_000_000],
                localChecksum: LocalChecksum? = nil) {
        self.remote = remote
        self.pathBuilder = pathBuilder
        self.mode = mode
        self.retryDelays = retryDelays
        self.localChecksum = localChecksum
    }

    /// Eine NAS-Anfrage, nacheinander mit den anderen, bei Fehlern mit Wiederholungen.
    /// Abbrechen beendet das Warten sofort.
    private func nasCall<T: Sendable>(_ body: @escaping @Sendable () async throws -> T) async throws -> T {
        var attempt = 0
        while true {
            do {
                return try await nas.run(body)
            } catch {
                try Task.checkCancellation()
                guard attempt < retryDelays.count else { throw error }
                try await Task.sleep(nanoseconds: retryDelays[attempt])
                attempt += 1
            }
        }
    }

    /// `recordedPaths`: Zielpfade aus der Warteschlange (Eintrags-ID → Pfad), falls bekannt.
    /// `fingerprints`: beim Sichern gespeicherte Prüfsummen (Eintrags-ID → Fingerabdruck).
    /// `onProgress` meldet die Zahl der geprüften Fotos.
    /// `parallel`: so viele Fotos werden gleichzeitig geprüft (Export auf dem iPhone und Lesen
    /// vom NAS überlappen sich so).
    public func verify(_ candidates: [DeletionCandidate], recordedPaths: [String: String] = [:],
                       fingerprints: [String: Fingerprint] = [:], parallel: Int = 3,
                       onProgress: (@Sendable (Int) -> Void)? = nil) async throws -> DeletionReport {
        let remote = self.remote
        try await nasCall { try await remote.checkConnection() }
        var outcomes = [(Outcome, Int64)](repeating: (.missing, 0), count: candidates.count)
        try await withThrowingTaskGroup(of: (Int, Outcome, Int64).self) { group in
            var next = 0
            var done = 0
            let width = max(1, parallel)
            while next < candidates.count && next < width {
                let index = next
                group.addTask { try await self.evaluate(candidates[index], index: index, recordedPaths, fingerprints) }
                next += 1
            }
            while let (index, outcome, bytes) = try await group.next() {
                outcomes[index] = (outcome, bytes)
                done += 1
                onProgress?(done)
                if next < candidates.count {
                    let index = next
                    group.addTask { try await self.evaluate(candidates[index], index: index, recordedPaths, fingerprints) }
                    next += 1
                }
            }
        }
        var report = DeletionReport()
        for (candidate, (outcome, bytes)) in zip(candidates, outcomes) {
            switch outcome {
            case .safe:
                report.safeIDs.append(candidate.id)
                report.safeBytes += bytes
            case .missing:
                report.notBackedUp.append(candidate.id)
            case .mismatch:
                report.notBackedUp.append(candidate.id)
                report.contentMismatch.append(candidate.id)
            case .unreadable:
                report.notBackedUp.append(candidate.id)
                report.unreadable.append(candidate.id)
            }
        }
        return report
    }

    private func evaluate(_ candidate: DeletionCandidate, index: Int, _ recordedPaths: [String: String],
                          _ fingerprints: [String: Fingerprint]) async throws -> (Int, Outcome, Int64) {
        try Task.checkCancellation()
        guard !candidate.files.isEmpty else { return (index, .missing, 0) }
        var bytes: Int64 = 0
        for file in candidate.files {
            let (result, size) = try await check(file, recorded: recordedPaths[file.asset.id],
                                             fingerprint: fingerprints[file.asset.id])
            guard result == .safe else { return (index, result, 0) }
            bytes += size
        }
        try Task.checkCancellation()
        return (index, .safe, bytes)
    }

    private enum Outcome { case safe, missing, mismatch, unreadable }

    private func check(_ file: DeletionCandidate.File, recorded: String?,
                       fingerprint: Fingerprint?) async throws -> (Outcome, Int64) {
        var size = file.size
        var expected: String?
        let isOriginal = file.asset.kind == .photo(variant: .original) || file.asset.kind == .photo(variant: .raw)
        // Gespeicherte Prüfsumme nur für Originale: sie ändern sich nie. Bearbeitungen
        // können neuer sein als die gesicherte Fassung, darum dort frisch berechnen.
        if isOriginal, let fingerprint, size == nil || size == fingerprint.size {
            size = fingerprint.size
            expected = fingerprint.sha256
        } else if mode == .content || size == nil, let localChecksum {
            guard let local = try? await localChecksum(file.asset),
                  size == nil || size == local.size else { return (.missing, 0) }
            size = local.size
            expected = local.sha256
        }
        guard let size, size > 0,
              let path = try await pathOnNAS(file.asset, size: size, recorded: recorded) else { return (.missing, 0) }
        guard mode == .content else { return (.safe, size) }
        guard let expected else { return (.missing, 0) }
        let remote = self.remote
        let actual: String?
        do {
            actual = try await nasCall { try await remote.sha256(at: path) }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return (.unreadable, 0)
        }
        guard let actual else { return (.missing, 0) }
        return actual == expected ? (.safe, size) : (.mismatch, 0)
    }

    private func pathOnNAS(_ asset: AssetDescriptor, size: Int64, recorded: String?) async throws -> String? {
        var paths: [String] = []
        if let recorded { paths.append(recorded) }
        paths.append(pathBuilder.path(for: asset))
        paths.append(contentsOf: pathBuilder.alternativePaths(for: asset))
        var seen = Set<String>()
        for path in paths where seen.insert(path.lowercased()).inserted {
            guard try await mayExist(path) else { continue }
            let remote = self.remote
            let existing: Int64?
            do {
                existing = try await nasCall { try await remote.fileSize(at: path) }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                existing = nil
            }
            if let existing, existing == size { return path }
        }
        return nil
    }

    /// `false` nur, wenn die Ordnerliste sicher sagt, dass die Datei nicht da ist.
    private func mayExist(_ path: String) async throws -> Bool {
        guard let slash = path.lastIndex(of: "/") else { return true }
        let dir = String(path[..<slash])
        let name = String(path[path.index(after: slash)...]).lowercased()
        let names: Set<String>?
        if let cached = listings[dir] {
            names = cached
        } else {
            let remote = self.remote
            let listed: Set<String>?
            do {
                listed = try await nasCall { try await remote.fileNames(inDirectory: dir) }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Unklar: nicht merken, beim nächsten Foto im selben Ordner neu fragen.
                return true
            }
            names = listed.map { Set($0.map { $0.lowercased() }) }
            listings[dir] = .some(names)
        }
        guard let names else { return true }
        return names.contains(name)
    }
}
