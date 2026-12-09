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

    public init() {}
}

/// Prüft vor dem Löschen vom iPhone, ob jedes Foto wirklich auf dem NAS liegt.
///
/// Gelöscht werden darf ein Foto nur, wenn jede seiner Dateien auf dem NAS existiert und
/// genau so gross ist wie auf dem iPhone. Gesucht wird am Pfad aus der Warteschlange,
/// am heutigen Pfad und unter allen anderen Monatsordner-Einstellungen und Sprachen.
/// Ist etwas unklar (Grösse unbekannt, NAS antwortet nicht), bleibt das Foto auf dem iPhone.
public actor DeletionVerifier {
    private let remote: RemoteStorage
    private let pathBuilder: RemotePathBuilder
    private var listings: [String: Set<String>?] = [:]

    public init(remote: RemoteStorage, pathBuilder: RemotePathBuilder) {
        self.remote = remote
        self.pathBuilder = pathBuilder
    }

    /// `recordedPaths`: Zielpfade aus der Warteschlange (Eintrags-ID → Pfad), falls bekannt.
    /// `onProgress` meldet die Zahl der geprüften Fotos.
    public func verify(_ candidates: [DeletionCandidate], recordedPaths: [String: String] = [:],
                       onProgress: (@Sendable (Int) -> Void)? = nil) async throws -> DeletionReport {
        try await remote.checkConnection()
        var report = DeletionReport()
        for (index, candidate) in candidates.enumerated() {
            try Task.checkCancellation()
            var complete = !candidate.files.isEmpty
            var bytes: Int64 = 0
            for file in candidate.files {
                guard let size = file.size, size > 0,
                      await isOnNAS(file.asset, size: size, recorded: recordedPaths[file.asset.id]) else {
                    complete = false
                    break
                }
                bytes += size
            }
            if complete {
                report.safeIDs.append(candidate.id)
                report.safeBytes += bytes
            } else {
                report.notBackedUp.append(candidate.id)
            }
            onProgress?(index + 1)
        }
        return report
    }

    private func isOnNAS(_ asset: AssetDescriptor, size: Int64, recorded: String?) async -> Bool {
        var paths: [String] = []
        if let recorded { paths.append(recorded) }
        paths.append(pathBuilder.path(for: asset))
        paths.append(contentsOf: pathBuilder.alternativePaths(for: asset))
        var seen = Set<String>()
        for path in paths where seen.insert(path.lowercased()).inserted {
            guard await mayExist(path) else { continue }
            if let existing = try? await remote.fileSize(at: path), existing == size { return true }
        }
        return false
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
