import Foundation
#if canImport(ActivityKit)
import ActivityKit
#endif

/// Gemeinsam von App und Widget-Erweiterung genutzt (Quelldatei in beiden Targets).
enum NestShared {
    /// App Group für den Stand der Sicherung, den das Widget anzeigt.
    /// Ohne Berechtigung (z. B. Testversion über Sideloadly) bleibt der gemeinsame Speicher
    /// leer, das Widget zeigt dann einfach den Knopf „Fotos sichern“.
    static let appGroup = "group.ch.davidabend.fotonest"
    static let widgetKind = "backup-widget"

    static var defaults: UserDefaults? { UserDefaults(suiteName: appGroup) }
}

/// Stand der Sicherung für das Widget auf dem Homescreen und Sperrbildschirm.
struct NestStatusSnapshot: Codable, Equatable {
    var done: Int
    var pending: Int
    var failed: Int
    var lastSuccess: Date?
    var isRunning: Bool
    /// Anteil gesichert (0…1).
    var fraction: Double
    var updated: Date

    private static let key = "nestStatus"

    var allSaved: Bool { done > 0 && pending == 0 && failed == 0 }

    static func load() -> NestStatusSnapshot? {
        guard let data = NestShared.defaults?.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(NestStatusSnapshot.self, from: data)
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        NestShared.defaults?.set(data, forKey: Self.key)
    }
}

#if canImport(ActivityKit)
/// Live-Aktivität „Fotos werden gesichert“ (Sperrbildschirm und Dynamic Island).
struct BackupActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var done: Int
        var total: Int
        /// Geschätztes Ende, `nil` solange noch nicht genug gemessen ist.
        var estimatedEnd: Date?
        var bytesPerSecond: Double?
        var failed: Int
        var finished: Bool

        var fraction: Double { total == 0 ? 0 : min(1, Double(done) / Double(total)) }
        var percent: Int { Int((fraction * 100).rounded(.down)) }
    }
}
#endif
