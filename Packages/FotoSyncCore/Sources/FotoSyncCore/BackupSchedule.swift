import Foundation

/// Wann die automatische Sicherung fällig ist.
///
/// Bezugspunkt ist immer die letzte vollständige Sicherung. Gelingt eine Sicherung
/// in einer Nacht nicht (kein Ladegerät, nicht im WLAN), bleibt sie fällig und wird
/// in der nächsten Nacht erneut versucht.
public enum BackupSchedule: Equatable, Sendable {
    /// Alle `n` Tage (1 = jede Nacht).
    case everyDays(Int)
    /// In der Nacht auf die gewählten Wochentage (1 = Sonntag … 7 = Samstag, wie `Calendar`).
    case weekdays(Set<Int>)
    /// Alle `n` Monate.
    case everyMonths(Int)

    public static let daily = BackupSchedule.everyDays(1)
    public static let dayChoices = Array(1...31)
    public static let monthChoices = Array(1...12)

    /// Ist die Sicherung zum Zeitpunkt `now` fällig?
    public func isDue(at now: Date, lastSuccess: Date?, calendar: Calendar) -> Bool {
        let today = calendar.startOfDay(for: now)
        switch self {
        case .everyDays(let n):
            guard let lastSuccess else { return true }
            let last = calendar.startOfDay(for: lastSuccess)
            guard let due = calendar.date(byAdding: .day, value: max(n, 1), to: last) else { return true }
            return today >= due
        case .everyMonths(let n):
            guard let lastSuccess else { return true }
            let last = calendar.startOfDay(for: lastSuccess)
            guard let due = calendar.date(byAdding: .month, value: max(n, 1), to: last) else { return true }
            return today >= due
        case .weekdays(let days):
            let days = days.isEmpty ? Set(1...7) : days
            // Fällig ist der letzte gewählte Tag bis heute (heute eingeschlossen),
            // falls seit dessen Beginn noch keine vollständige Sicherung gelang.
            for back in 0..<7 {
                guard let day = calendar.date(byAdding: .day, value: -back, to: today) else { continue }
                if days.contains(calendar.component(.weekday, from: day)) {
                    guard let lastSuccess else { return true }
                    return lastSuccess < day
                }
            }
            return false
        }
    }

    /// Frühester Start der nächsten automatischen Sicherung: die nächste fällige Nacht
    /// zur Stunde `hour`, frühestens `minimumDelay` nach `now`.
    public func nextRun(after now: Date, lastSuccess: Date?, hour: Int, calendar: Calendar,
                        minimumDelay: TimeInterval = 15 * 60) -> Date {
        let minimum = now.addingTimeInterval(minimumDelay)
        let today = calendar.startOfDay(for: now)
        for offset in 0...400 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: today),
                  let candidate = calendar.date(bySettingHour: min(max(hour, 0), 23), minute: 0,
                                                second: 0, of: day) else { continue }
            if isDue(at: candidate, lastSuccess: lastSuccess, calendar: calendar) {
                return max(candidate, minimum)
            }
        }
        return minimum
    }

    /// Längster Abstand zwischen zwei planmäßigen Sicherungen in Tagen. Für die Erinnerung
    /// „lange nicht gesichert“, damit sie bei seltenen Sicherungen nicht zu früh kommt.
    public var longestGapDays: Int {
        switch self {
        case .everyDays(let n): return max(n, 1)
        case .everyMonths(let n): return max(n, 1) * 31
        case .weekdays(let days):
            let sorted = (days.isEmpty ? Set(1...7) : days).sorted()
            var gap = 0
            for (i, d) in sorted.enumerated() {
                let next = i + 1 < sorted.count ? sorted[i + 1] : sorted[0] + 7
                gap = max(gap, next - d)
            }
            return gap
        }
    }
}
