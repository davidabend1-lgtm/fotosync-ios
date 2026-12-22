import Foundation

/// Ein laut Warteschlange gesichertes Foto oder Video, für „Sicherung prüfen“.
public struct AuditEntry: Sendable, Equatable {
    public let asset: AssetDescriptor
    /// Zielpfad, unter dem es gesichert wurde.
    public let remotePath: String
    /// Grösse und Prüfsumme beim Sichern. `nil` bei älteren Sicherungen.
    public let fingerprint: Fingerprint?

    public init(asset: AssetDescriptor, remotePath: String, fingerprint: Fingerprint? = nil) {
        self.asset = asset
        self.remotePath = remotePath
        self.fingerprint = fingerprint
    }
}

/// Ergebnis von „Sicherung prüfen“.
public struct AuditReport: Sendable, Equatable {
    /// Geprüfte Dateien insgesamt.
    public var checked = 0
    /// Davon auf dem NAS gefunden und unauffällig.
    public var intact = 0
    /// Nicht mehr auf dem NAS (oder dort leer, 0 Bytes). Können neu gesichert werden.
    public var missing: [AuditEntry] = []
    /// Liegen auf dem NAS, aber mit anderer Grösse oder anderem Inhalt als beim Sichern.
    /// Vielleicht dort absichtlich bearbeitet: Picture Nest überschreibt sie nie von selbst.
    public var changed: [AuditEntry] = []
    /// So viele Dateien wurden ganz zurückgelesen und per Prüfsumme verglichen.
    public var contentChecked = 0

    public init() {}

    public var isHealthy: Bool { missing.isEmpty && changed.isEmpty }
}

public enum AuditError: Error, Equatable, LocalizedError {
    /// Der Hauptordner fehlt ganz: eher ein abgezogener USB-Speicher als gelöschte Fotos.
    case rootMissing(String)

    public var errorDescription: String? {
        switch self {
        case .rootMissing:
            return CoreText.t("Der Hauptordner ist auf dem NAS nicht zu finden. Ist der USB-Speicher angesteckt und stimmt der Ordner in den Einstellungen?")
        }
    }
}

/// Vergleicht die Liste der gesicherten Fotos mit dem, was wirklich auf dem NAS liegt.
/// Liest nur, ändert nichts.
///
/// - Jeder Ordner wird einmal aufgelistet (Namen und Grössen), das geht auch bei
///   Zehntausenden Fotos schnell.
/// - Antwortet das NAS mit einem Fehler, endet die Prüfung mit diesem Fehler. Eine Datei gilt
///   nur dann als fehlend, wenn das NAS den Ordner lesen konnte oder sicher sagt, dass es ihn
///   nicht gibt.
/// - Zusätzlich wird eine kleine Stichprobe ganz zurückgelesen und per SHA-256 verglichen.
public struct BackupAuditor: Sendable {
    /// Dateien eines Ordners mit Grösse, `nil` wenn es den Ordner nicht gibt.
    public typealias Listing = @Sendable (_ folder: String) async throws -> [String: Int64]?
    public typealias RemoteChecksum = @Sendable (_ path: String) async throws -> String?

    /// Grössere Dateien kommen nicht in die Stichprobe (dauert auf langsamen NAS zu lange).
    public static let sampleMaxBytes: Int64 = 20_000_000

    private let pathBuilder: RemotePathBuilder
    private let list: Listing
    private let checksum: RemoteChecksum

    public init(pathBuilder: RemotePathBuilder, list: @escaping Listing, checksum: @escaping RemoteChecksum) {
        self.pathBuilder = pathBuilder
        self.list = list
        self.checksum = checksum
    }

    /// `onProgress` meldet (geprüft, gesamt); die Stichprobe zählt mit.
    public func run(_ entries: [AuditEntry], sampleSize: Int = 20,
                    onProgress: (@Sendable (Int, Int) -> Void)? = nil) async throws -> AuditReport {
        var generator = SystemRandomNumberGenerator()
        return try await run(entries, sampleSize: sampleSize, using: &generator, onProgress: onProgress)
    }

    func run<G: RandomNumberGenerator>(_ entries: [AuditEntry], sampleSize: Int, using generator: inout G,
                                       onProgress: (@Sendable (Int, Int) -> Void)? = nil) async throws -> AuditReport {
        var report = AuditReport()
        guard !entries.isEmpty else { return report }
        guard try await list(pathBuilder.root) != nil else { throw AuditError.rootMissing(pathBuilder.root) }

        var folders = FolderCache()
        var sample: [(entry: AuditEntry, path: String)] = []
        var candidates = 0
        // Nach Ordnern sortiert: jeder Ordner wird einmal geladen und danach wieder vergessen.
        for entry in entries.sorted(by: { $0.remotePath < $1.remotePath }) {
            try Task.checkCancellation()
            switch try await locate(entry, &folders) {
            case .missing:
                report.missing.append(entry)
            case .changed:
                report.changed.append(entry)
            case .found(let path, let size):
                report.intact += 1
                // Stichprobe: jede geeignete Datei hat dieselbe Chance (Reservoir).
                if sampleSize > 0, entry.fingerprint != nil, size <= Self.sampleMaxBytes {
                    candidates += 1
                    if sample.count < sampleSize {
                        sample.append((entry, path))
                    } else {
                        let slot = Int.random(in: 0..<candidates, using: &generator)
                        if slot < sampleSize { sample[slot] = (entry, path) }
                    }
                }
            }
            report.checked += 1
            if report.checked % 50 == 0 || report.checked == entries.count {
                onProgress?(report.checked, entries.count + min(sampleSize, candidates))
            }
        }

        let total = entries.count + sample.count
        for (index, item) in sample.enumerated() {
            try Task.checkCancellation()
            if let expected = item.entry.fingerprint?.sha256, let actual = try await checksum(item.path) {
                report.contentChecked += 1
                if actual != expected {
                    report.intact -= 1
                    report.changed.append(item.entry)
                }
            }
            onProgress?(entries.count + index + 1, total)
        }
        return report
    }

    // MARK: - Eine Datei

    private enum Finding { case found(path: String, size: Int64), changed, missing }

    /// Sucht am Pfad aus der Warteschlange, am heutigen Pfad und unter allen anderen
    /// Ordner- und Dateinamen-Einstellungen (dort kann die Datei schon früher gelegen haben).
    private func locate(_ entry: AuditEntry, _ folders: inout FolderCache) async throws -> Finding {
        var differs = false
        switch try await look(at: entry.remotePath, entry, &folders) {
        case .found(let path, let size): return .found(path: path, size: size)
        case .changed: differs = true
        case .missing: break
        }
        var seen: Set<String> = [entry.remotePath.lowercased()]
        for path in [pathBuilder.path(for: entry.asset)] + pathBuilder.alternativePaths(for: entry.asset)
        where seen.insert(path.lowercased()).inserted {
            switch try await look(at: path, entry, &folders) {
            case .found(let path, let size): return .found(path: path, size: size)
            case .changed: differs = true
            case .missing: break
            }
        }
        return differs ? .changed : .missing
    }

    private func look(at path: String, _ entry: AuditEntry, _ folders: inout FolderCache) async throws -> Finding {
        let slash = path.lastIndex(of: "/")
        let folder = slash.map { String(path[..<$0]) } ?? ""
        let name = (slash.map { String(path[path.index(after: $0)...]) } ?? path).lowercased()
        guard let size = try await folders.files(in: folder, list)?[name] else { return .missing }
        if let expected = entry.fingerprint?.size {
            if size == expected { return .found(path: path, size: size) }
            return size == 0 ? .missing : .changed
        }
        // Grösse beim Sichern unbekannt: vorhanden und nicht leer genügt.
        return size > 0 ? .found(path: path, size: size) : .missing
    }

    /// Ordnerlisten (Namen kleingeschrieben, SMB unterscheidet nicht). Hält nur die letzten
    /// Ordner im Speicher.
    private struct FolderCache {
        private var lists: [String: [String: Int64]?] = [:]
        private var order: [String] = []
        private let limit = 200

        mutating func files(in folder: String, _ list: Listing) async throws -> [String: Int64]? {
            if let known = lists[folder] { return known }
            let loaded = try await list(folder).map { files in
                Dictionary(files.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { max($0, $1) })
            }
            lists[folder] = .some(loaded)
            order.append(folder)
            if order.count > limit { lists.removeValue(forKey: order.removeFirst()) }
            return loaded
        }
    }
}
