import Foundation

/// Meldung am Morgen nach dem Nachtlauf.
public enum MorningReport {
    /// Wann die Meldung zu einem Lauf (oder zu einer fälligen Nacht) erscheint:
    /// vor `hour` am selben Tag um `hour`; tagsüber (bis 20 Uhr) gleich; abends am nächsten Morgen.
    public static func deliveryDate(for date: Date, hour: Int, calendar: Calendar = .current) -> Date {
        let h = min(max(hour, 0), 23)
        let current = calendar.component(.hour, from: date)
        let morning = calendar.date(bySettingHour: h, minute: 0, second: 0, of: date) ?? date
        if current < h { return morning }
        if current < 20 { return date.addingTimeInterval(60) }
        return calendar.date(byAdding: .day, value: 1, to: morning) ?? morning
    }
}
