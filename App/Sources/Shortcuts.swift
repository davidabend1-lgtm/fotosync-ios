import AppIntents
import FotoSyncCore
import Foundation

/// Kurzbefehle und Siri: „Jetzt sichern“ und „Sicherungsstatus“.
///
/// Damit lässt sich z. B. in der Kurzbefehle-App eine Automation „Beim Verbinden mit dem
/// WLAN zu Hause: Fotos jetzt sichern“ einrichten. Die Sicherung braucht die offene App
/// (iOS erlaubt den Sofortlauf mit Fortschrittsanzeige nur aus dem Vordergrund), deshalb
/// öffnet „Jetzt sichern“ die App. Der Status läuft ohne die App zu öffnen.
struct StartBackupIntent: AppIntent {
    static let title: LocalizedStringResource = "Fotos jetzt sichern"
    static let description = IntentDescription("Öffnet die App und sichert neue Fotos und Videos auf dein NAS.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        BackupLink.startBackup()
        return .result()
    }
}

struct BackupStatusIntent: AppIntent {
    static let title: LocalizedStringResource = "Sicherungsstatus"
    static let description = IntentDescription("Sagt, wann zuletzt vollständig gesichert wurde und wie viele Dateien noch warten.")

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let sync = SyncCoordinator.shared
        await sync.refreshStats()
        var text = BackupStatusText.make(lastSuccess: sync.lastSuccess, stats: sync.stats)
        await License.shared.refresh()
        if let blocked = License.shared.blockedMessage { text += " " + blocked }
        return .result(value: text, dialog: IntentDialog(stringLiteral: text))
    }
}

struct AppShortcutList: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: StartBackupIntent(),
                    phrases: ["Fotos sichern mit \(.applicationName)",
                              "\(.applicationName) jetzt sichern"],
                    shortTitle: "Jetzt sichern",
                    systemImageName: "arrow.up.circle")
        AppShortcut(intent: BackupStatusIntent(),
                    phrases: ["Sicherungsstatus von \(.applicationName)",
                              "Wann hat \(.applicationName) zuletzt gesichert"],
                    shortTitle: "Sicherungsstatus",
                    systemImageName: "checkmark.circle")
    }
}

/// Text für den Status-Kurzbefehl, z. B. „Zuletzt gesichert: vor 2 Tagen. 12 Dateien warten.“
enum BackupStatusText {
    static func make(lastSuccess: Date?, stats: QueueStats, now: Date = Date()) -> String {
        let last: String
        if let lastSuccess {
            let when = lastSuccess.formatted(.relative(presentation: .named))
            last = String(localized: "Zuletzt vollständig gesichert: \(when).")
        } else {
            last = String(localized: "Noch keine vollständige Sicherung.")
        }
        let open = stats.pending + stats.uploading + stats.failed
        let rest: String
        switch open {
        case 0: rest = String(localized: "Alles gesichert.")
        case 1: rest = String(localized: "1 Datei wartet noch.")
        default: rest = String(localized: "\(open) Dateien warten noch.")
        }
        return last + " " + rest
    }
}

/// Öffnen über `picturenest://backup` (früher `swissphotosafe://backup`), z. B. vom Knopf im Kontrollzentrum oder vom Widget.
enum BackupLink {
    static let scheme = SetupLink.scheme

    /// `true`, wenn die Adresse eine Sicherung anfordert.
    static func isBackupRequest(_ url: URL) -> Bool {
        SetupLink.isAppScheme(url.scheme) && url.host?.lowercased() == "backup"
    }

    @MainActor
    static func startBackup() {
        guard !SyncCoordinator.Demo.isActive else { return }
        // Noch nicht eingerichtet: die App zeigt dann die Einrichtung, nichts starten.
        guard SyncSettings.load().isComplete else { return }
        ManualBackup.start()
    }
}
