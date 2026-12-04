import SwiftUI
import UserNotifications

@main
struct FotoSyncApp: App {
    @Environment(\.scenePhase) private var scenePhase

    init() {
        BackgroundSync.register()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .task {
                    guard !SyncCoordinator.Demo.isActive else { return }
                    await SyncCoordinator.shared.refreshStats()
                }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                BackgroundSync.scheduleNightly()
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
