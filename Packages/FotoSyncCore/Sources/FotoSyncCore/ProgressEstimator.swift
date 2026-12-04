import Foundation

/// Fortschritt eines Laufs in Prozent, mit geschätzter Restzeit und Geschwindigkeit.
public struct ProgressEstimate: Equatable, Sendable {
    public let done: Int
    public let total: Int
    /// Geschätzte Restzeit in Sekunden, `nil` solange es noch zu wenig Messwerte gibt.
    public let remainingSeconds: TimeInterval?
    /// Gemessene Übertragungsrate in Bytes pro Sekunde.
    public let bytesPerSecond: Double?

    public var fraction: Double { total == 0 ? 0 : min(1, Double(done) / Double(total)) }
    /// Ganze Prozent, abgerundet: „100 %“ erst, wenn wirklich alles fertig ist.
    public var percent: Int { Int((fraction * 100).rounded(.down)) }
}

/// Schätzt die Restzeit aus dem bisherigen Verlauf.
///
/// Vor den ersten Dateien wird die Geschwindigkeit aus dem letzten Lauf oder dem
/// Verbindungstest verwendet, mit einer angenommenen mittleren Dateigrösse. Danach zählt
/// die tatsächlich gemessene Zeit pro Datei dieses Laufs.
public struct ProgressEstimator: Sendable {
    public let start: Date
    public let total: Int
    /// Geschwindigkeit aus Verbindungstest oder letztem Lauf (Bytes/s).
    public let knownBytesPerSecond: Double?
    /// Angenommene Grösse pro Datei, solange noch nichts gemessen ist (3 MB ≈ Foto).
    public var assumedBytesPerFile: Double = 3_000_000

    /// Ab so vielen Dateien und Sekunden zählt nur noch die Messung dieses Laufs.
    static let minimumFiles = 3
    static let minimumSeconds: TimeInterval = 5

    public init(start: Date, total: Int, knownBytesPerSecond: Double?) {
        self.start = start
        self.total = total
        self.knownBytesPerSecond = knownBytesPerSecond.flatMap { $0 > 0 ? $0 : nil }
    }

    public func estimate(done: Int, bytesTransferred: Int64, now: Date) -> ProgressEstimate {
        let elapsed = max(0, now.timeIntervalSince(start))
        let remainingFiles = max(0, total - done)

        var speed: Double?
        if elapsed >= 2 && bytesTransferred > 0 {
            speed = Double(bytesTransferred) / elapsed
        } else {
            speed = knownBytesPerSecond
        }

        var remaining: TimeInterval?
        if remainingFiles == 0 {
            remaining = 0
        } else if done >= Self.minimumFiles && elapsed >= Self.minimumSeconds {
            remaining = elapsed / Double(done) * Double(remainingFiles)
        } else if let known = knownBytesPerSecond {
            remaining = Double(remainingFiles) * assumedBytesPerFile / known
        }
        return ProgressEstimate(done: done, total: total, remainingSeconds: remaining, bytesPerSecond: speed)
    }
}
