import Foundation

/// Ein Eintrag im Verlauf: wann eine Sicherung lief und was dabei herauskam.
public struct BackupRecord: Codable, Equatable, Sendable, Identifiable {
    public enum Outcome: String, Codable, Sendable {
        /// Fertig, nichts mehr offen.
        case complete
        /// Lief, aber es ist noch etwas offen (angehalten, Zeit um) oder einzelne Dateien hatten Fehler.
        case partial
        /// Ging nicht (NAS nicht erreichbar, nicht im WLAN …).
        case failed
    }

    public let id: UUID
    /// Auslöser, z. B. "manual", "nightly", "arrival".
    public let trigger: String
    public let start: Date
    public let end: Date
    public let outcome: Outcome
    public let uploaded: Int
    public let alreadyThere: Int
    public let failed: Int
    public let bytes: Int64
    /// Grund in Worten, nur wenn es nicht geklappt hat. Ohne Dateinamen.
    public let note: String?

    public init(id: UUID = UUID(), trigger: String, start: Date, end: Date, outcome: Outcome,
                uploaded: Int = 0, alreadyThere: Int = 0, failed: Int = 0, bytes: Int64 = 0, note: String? = nil) {
        self.id = id
        self.trigger = trigger
        self.start = start
        self.end = end
        self.outcome = outcome
        self.uploaded = uploaded
        self.alreadyThere = alreadyThere
        self.failed = failed
        self.bytes = bytes
        self.note = note
    }

    public var duration: TimeInterval { max(0, end.timeIntervalSince(start)) }
}

/// Die letzten Sicherungen, neueste zuerst. Bleibt nur auf dem iPhone.
public struct BackupHistory: Equatable, Sendable {
    public static let limit = 100
    public private(set) var records: [BackupRecord]

    public init(records: [BackupRecord] = []) {
        self.records = Array(records.prefix(Self.limit))
    }

    public mutating func add(_ record: BackupRecord) {
        records.insert(record, at: 0)
        if records.count > Self.limit { records.removeLast(records.count - Self.limit) }
    }

    /// Gesicherte Dateien und Bytes seit `date`.
    public func totals(since date: Date) -> (uploaded: Int, bytes: Int64) {
        records.filter { $0.end >= date }
            .reduce(into: (uploaded: 0, bytes: Int64(0))) { $0.uploaded += $1.uploaded; $0.bytes += $1.bytes }
    }

    public func encoded() -> Data? { try? JSONEncoder().encode(records) }

    /// Unlesbare Daten ergeben einen leeren Verlauf (er ist nur zur Information da).
    public static func decode(_ data: Data?) -> BackupHistory {
        guard let data, let records = try? JSONDecoder().decode([BackupRecord].self, from: data) else {
            return BackupHistory()
        }
        return BackupHistory(records: records)
    }
}
