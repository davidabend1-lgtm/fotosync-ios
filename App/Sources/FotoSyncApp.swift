import SwiftUI
import UserNotifications

@main
struct FotoSyncApp: App {
    @Environment(\.scenePhase) private var scenePhase

    init() {
        BackgroundSync.register()
        Diagnostics.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .task {
                    guard !SyncCoordinator.Demo.isActive else { return }
                    await SyncCoordinator.shared.refreshStats()
                }
                // Knopf im Kontrollzentrum, Widget: swissphotosafe://backup
                .onOpenURL { url in
                    if BackupLink.isBackupRequest(url) { BackupLink.startBackup() }
                }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                BackgroundSync.scheduleNightly()
                UIApplication.shared.isIdleTimerDisabled = false
            case .active:
                // Nach einem Nachtlauf oder geänderter Fotofreigabe gleich die aktuellen Zahlen zeigen.
                guard !SyncCoordinator.Demo.isActive else { return }
                Task { await SyncCoordinator.shared.refreshStats() }
                ManualBackup.resumeIfNeeded()
                ManualBackup.updateIdleTimer()
            default:
                break
            }
        }
    }
}

/// Mitteilungen erst erfragen, wenn klar ist, wofür: beim Speichern der Einstellungen
/// mit eingeschalteter Erinnerung (statt gleich beim ersten Start, neben der Begrüssung).
enum Reminders {
    static func requestPermission() {
        Task {
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        }
    }
}
