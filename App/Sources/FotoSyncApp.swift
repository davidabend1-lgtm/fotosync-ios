import SwiftUI
import UserNotifications

@main
struct FotoSyncApp: App {
    @Environment(\.scenePhase) private var scenePhase

    init() {
        BackgroundSync.register()
        License.shared.start()
        HomeArrival.shared.start()
        Diagnostics.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .task {
                    guard !SyncCoordinator.Demo.isActive else { return }
                    await SyncCoordinator.shared.refreshStats()
                }
                // Knopf im Kontrollzentrum, Widget: picturenest://backup
                // Einrichtungs-Link oder QR-Code eines Familienmitglieds: picturenest://setup?…
                // (alte Links mit swissphotosafe:// funktionieren weiter)
                .onOpenURL { url in
                    if BackupLink.isBackupRequest(url) {
                        BackupLink.startBackup()
                    } else {
                        _ = IncomingSetup.shared.receive(url)
                    }
                }
                .sheet(item: Binding(get: { IncomingSetup.shared.pending },
                                     set: { IncomingSetup.shared.pending = $0 })) { pending in
                    SetupImportView(link: pending.link) { IncomingSetup.shared.pending = nil }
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
                Task { await License.shared.refresh() }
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
