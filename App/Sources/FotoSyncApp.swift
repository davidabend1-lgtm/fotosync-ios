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
                    _ = try? await UNUserNotificationCenter.current()
                        .requestAuthorization(options: [.alert, .sound])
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
