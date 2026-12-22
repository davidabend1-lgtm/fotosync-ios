import Foundation

/// Stand eines iPhones, als kleine JSON-Datei auf dem NAS abgelegt
/// (`<Hauptordner>/.picturenest/<Name>.json`). So sieht jedes Familienmitglied,
/// wann bei den anderen zuletzt gesichert wurde. Die Datei bleibt auf dem eigenen NAS.
public struct FamilyStatus: Codable, Sendable, Equatable, Identifiable {
    public var owner: String
    public var device: String
    public var appVersion: String
    public var lastRun: Date
    public var lastSuccess: Date?
    public var done: Int
    public var pending: Int
    public var failed: Int
    public var lastMessage: String?

    public var id: String { owner.lowercased() }

    public init(owner: String, device: String, appVersion: String, lastRun: Date, lastSuccess: Date?,
                done: Int, pending: Int, failed: Int, lastMessage: String? = nil) {
        self.owner = owner
        self.device = device
        self.appVersion = appVersion
        self.lastRun = lastRun
        self.lastSuccess = lastSuccess
        self.done = done
        self.pending = pending
        self.failed = failed
        self.lastMessage = lastMessage
    }

    /// Ordner unter dem Hauptordner, in dem die Statusdateien liegen.
    public static let folderName = ".picturenest"

    public static func folder(root: String) -> String {
        let r = RemotePathBuilder.sanitizePath(root)
        return r.isEmpty ? folderName : r + "/" + folderName
    }

    /// Dateiname für einen Namen: nur Buchstaben, Ziffern, Leer- und Bindestrich.
    public static func fileName(owner: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_"))
        let cleaned = String(owner.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
            .trimmingCharacters(in: .whitespaces)
        return (cleaned.isEmpty ? "Unbekannt" : String(cleaned.prefix(60))) + ".json"
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    public static func decode(_ data: Data) -> FamilyStatus? {
        guard data.count < 64 * 1024 else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(FamilyStatus.self, from: data)
    }

    public enum Health: Sendable, Equatable {
        /// In den letzten 3 Tagen vollständig gesichert.
        case good
        /// 3 bis 7 Tage her oder Fehler offen.
        case attention
        /// Länger als 7 Tage oder noch nie vollständig.
        case overdue
    }

    public func health(now: Date) -> Health {
        guard let lastSuccess else { return .overdue }
        let days = now.timeIntervalSince(lastSuccess) / 86_400
        if days > 7 { return .overdue }
        if days > 3 || failed > 0 { return .attention }
        return .good
    }
}
