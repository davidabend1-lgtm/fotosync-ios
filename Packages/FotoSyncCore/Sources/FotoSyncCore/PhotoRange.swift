import Foundation

/// Welche Fotos gesichert werden: alle oder nur die eines Zeitraums bis jetzt
/// (nach Aufnahmedatum). Der Zeitraum rollt mit: „Letzte Woche“ heisst bei jedem
/// Lauf die sieben Tage vor diesem Lauf.
public enum PhotoRange: String, CaseIterable, Sendable {
    case all
    case hour
    case day
    case week
    case month
    case year
    case twoYears
    case fiveYears

    public var title: String {
        switch self {
        case .all: return "Alle Fotos"
        case .hour: return "Letzte Stunde"
        case .day: return "Letzter Tag"
        case .week: return "Letzte Woche"
        case .month: return "Letzter Monat"
        case .year: return "Letztes Jahr"
        case .twoYears: return "Letzte 2 Jahre"
        case .fiveYears: return "Letzte 5 Jahre"
        }
    }

    /// Fotos, die vor diesem Zeitpunkt aufgenommen wurden, werden nicht gesichert.
    /// `nil` bei „Alle Fotos“.
    public func cutoff(now: Date = Date(), calendar: Calendar = .current) -> Date? {
        let component: (Calendar.Component, Int)
        switch self {
        case .all: return nil
        case .hour: component = (.hour, -1)
        case .day: component = (.day, -1)
        case .week: component = (.day, -7)
        case .month: component = (.month, -1)
        case .year: component = (.year, -1)
        case .twoYears: component = (.year, -2)
        case .fiveYears: component = (.year, -5)
        }
        return calendar.date(byAdding: component.0, value: component.1, to: now)
    }

    /// Liegt ein Foto mit diesem Aufnahmedatum im Zeitraum?
    public func contains(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard let cutoff = cutoff(now: now, calendar: calendar) else { return true }
        return date >= cutoff
    }
}
