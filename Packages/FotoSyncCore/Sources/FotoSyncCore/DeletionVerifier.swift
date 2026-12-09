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

    public init(remote: RemoteStorage, pathBuilder: RemotePathBuilder, mode: Mode = .content,
                localChecksum: LocalChecksum? = nil) {
        self.remote = remote
        self.pathBuilder = pathBuilder
        self.mode = mode
        self.localChecksum = localChecksum
    }

    /// `recordedPaths`: Zielpfade aus der Warteschlange (Eintrags-ID → Pfad), falls bekannt.
    /// `onProgress` meldet die Zahl der geprüften Fotos.
    /// `fingerprints`: beim Sichern gespeicherte Prüfsummen (Eintrags-ID → Fingerabdruck).
    public func verify(_ candidates: [DeletionCandidate], recordedPaths: [String: String] = [:],
                       fingerprints: [String: Fingerprint] = [:],
                       onProgress: (@Sendable (Int) -> Void)? = nil) async throws -> DeletionReport {
        try await remote.checkConnection()
        var report = DeletionReport()
        for (index, candidate) in candidates.enumerated() {
            try Task.checkCancellation()
            var outcome = Outcome.safe
            var bytes: Int64 = 0
            if candidate.files.isEmpty { outcome = .missing }
            for file in candidate.files {
                let (result, size) = await check(file, recorded: recordedPaths[file.asset.id],
                                                 fingerprint: fingerprints[file.asset.id])
                guard result == .safe else { outcome = result; break }
                bytes += size
            }
            switch outcome {
            case .safe:
                report.safeIDs.append(candidate.id)
                report.safeBytes += bytes
            case .missing:
                report.notBackedUp.append(candidate.id)
            case .mismatch:
                report.notBackedUp.append(candidate.id)
                report.contentMismatch.append(candidate.id)
            }
            onProgress?(index + 1)
        }
        return report
    }

    private enum Outcome { case safe, missing, mismatch }

    private func check(_ file: DeletionCandidate.File, recorded: String?,
                       fingerprint: Fingerprint?) async -> (Outcome, Int64) {
        var size = file.size
        var expected: String?
        let isOriginal = file.asset.kind == .photo(variant: .original)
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
              let path = await pathOnNAS(file.asset, size: size, recorded: recorded) else { return (.missing, 0) }
        guard mode == .content else { return (.safe, size) }
        guard let expected else { return (.missing, 0) }
        guard let actual = try? await remote.sha256(at: path) else { return (.missing, 0) }
        return actual == expected ? (.safe, size) : (.mismatch, 0)
    }

    private func pathOnNAS(_ asset: AssetDescriptor, size: Int64, recorded: String?) async -> String? {
        var paths: [String] = []
        if let recorded { paths.append(recorded) }
        paths.append(pathBuilder.path(for: asset))
        paths.append(contentsOf: pathBuilder.alternativePaths(for: asset))
        var seen = Set<String>()
        for path in paths where seen.insert(path.lowercased()).inserted {
            guard await mayExist(path) else { continue }
            if let existing = try? await remote.fileSize(at: path), existing == size { return path }
        }
        return nil
    }

    /// `false` nur, wenn die Ordnerliste sicher sagt, dass die Datei nicht da ist.
    private func mayExist(_ path: String) async -> Bool {
        guard let slash = path.lastIndex(of: "/") else { return true }
        let dir = String(path[..<slash])
        let name = String(path[path.index(after: slash)...]).lowercased()
        let names: Set<String>?
        if let cached = listings[dir] {
            names = cached
        } else {
            let listed = (try? await remote.fileNames(inDirectory: dir))?.map { $0.lowercased() }
            names = listed.map(Set.init)
            listings[dir] = .some(names)
        }
        guard let names else { return true }
        return names.contains(name)
    }
}
