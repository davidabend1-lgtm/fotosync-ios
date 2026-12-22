import Foundation

/// Freier Speicher auf dem NAS, zuletzt gemessen bei einer Verbindung.
public struct NASSpaceInfo: Codable, Sendable, Equatable {
    public var freeBytes: Int64
    public var totalBytes: Int64
    public var checkedAt: Date

    public init(freeBytes: Int64, totalBytes: Int64, checkedAt: Date) {
        self.freeBytes = max(0, freeBytes)
        self.totalBytes = max(0, totalBytes)
        self.checkedAt = checkedAt
    }

    public enum Level: Int, Sendable, Comparable {
        case ok, low, critical
        public static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }

    /// Knapp: unter 10 % oder unter 5 GB frei. Kritisch: unter 2 % oder unter 1 GB.
    /// Reicht der Platz nicht für die noch offenen Dateien, ist es mindestens knapp.
    public func level(pendingBytes: Int64 = 0) -> Level {
        let gb: Int64 = 1_000_000_000
        let share = totalBytes > 0 ? Double(freeBytes) / Double(totalBytes) : 1
        if freeBytes < 1 * gb || share < 0.02 { return .critical }
        if freeBytes < 5 * gb || share < 0.10 { return .low }
        if pendingBytes > 0 && pendingBytes > freeBytes { return .low }
        return .ok
    }

    /// Belegter Anteil 0…1.
    public var usedFraction: Double {
        totalBytes > 0 ? min(1, max(0, Double(totalBytes - freeBytes) / Double(totalBytes))) : 0
    }

    /// Ungefähr so viele Fotos passen noch (Durchschnitt aus bisher übertragenen Bytes).
    public func photosLeft(averageBytes: Int64) -> Int? {
        guard averageBytes > 0 else { return nil }
        return Int(freeBytes / averageBytes)
    }

    /// Soll gewarnt werden? Nur bei Verschlechterung oder nach `repeatAfter` erneut.
    public static func shouldWarn(level: Level, lastWarnedLevel: Level?, lastWarnedAt: Date?,
                                  now: Date, repeatAfter: TimeInterval = 3 * 24 * 3600) -> Bool {
        guard level > .ok else { return false }
        guard let lastWarnedLevel, let lastWarnedAt else { return true }
        if level > lastWarnedLevel { return true }
        return now.timeIntervalSince(lastWarnedAt) >= repeatAfter
    }
}
