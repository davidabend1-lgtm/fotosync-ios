import Foundation

/// Stand der Freischaltung: Testphase, abgelaufen oder gekauft.
public enum LicenseState: Equatable, Sendable {
    /// Version ohne Kauf (Testversion zum Selbstinstallieren, Entwicklung): alles frei.
    case unlimited
    /// Testphase noch nicht gestartet.
    case notStarted
    /// Testphase läuft bis `ends`, noch `daysLeft` Tage (aufgerundet, mindestens 1).
    case trial(ends: Date, daysLeft: Int)
    /// Testphase vorbei, nicht gekauft.
    case expired
    /// Einmalkauf vorhanden.
    case purchased

    /// Neue Sicherungen sind erlaubt. Alles andere (Wiederherstellen usw.) ist nie gesperrt.
    public var allowsBackup: Bool {
        switch self {
        case .unlimited, .trial, .purchased: return true
        case .notStarted, .expired: return false
        }
    }
}

/// Regeln der Testphase, ohne StoreKit und damit überall testbar.
public enum TrialPolicy {
    public static let days = 7
    private static let day: TimeInterval = 24 * 60 * 60

    public static func end(start: Date) -> Date {
        start.addingTimeInterval(Double(days) * day)
    }

    public static func state(enforced: Bool, purchased: Bool, trialStart: Date?, now: Date) -> LicenseState {
        guard enforced else { return .unlimited }
        if purchased { return .purchased }
        guard let trialStart else { return .notStarted }
        let ends = end(start: trialStart)
        guard now < ends else { return .expired }
        let left = Int((ends.timeIntervalSince(now) / day).rounded(.up))
        // Uhr zurückgestellt: nie mehr als die volle Dauer anzeigen.
        return .trial(ends: ends, daysLeft: min(max(left, 1), days))
    }
}
