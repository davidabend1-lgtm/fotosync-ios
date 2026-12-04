import BackgroundTasks
import Foundation

/// Hintergrund-Aufgaben:
/// - Nachtlauf (BGProcessingTask): iOS startet ihn, typischerweise nachts beim Laden im WLAN.
/// - Sofortlauf (BGContinuedProcessingTask): startet per Knopf und läuft mit
///   Fortschrittsanzeige weiter, wenn man die App verlässt.
enum BackgroundSync {
    static var nightlyID: String { (Bundle.main.bundleIdentifier ?? "FotoSync") + ".nightly" }
    static var manualID: String { (Bundle.main.bundleIdentifier ?? "FotoSync") + ".manual" }

    /// Muss beim App-Start aufgerufen werden, bevor die App fertig gestartet ist.
    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: nightlyID, using: nil) { task in
            guard let task = task as? BGProcessingTask else { return }
            handleNightly(task)
        }
        BGTaskScheduler.shared.register(forTaskWithIdentifier: manualID, using: nil) { task in
            guard let task = task as? BGContinuedProcessingTask else { return }
            handleManual(task)
        }
    }

    // MARK: - Nachtlauf

    static func scheduleNightly() {
        let settings = SyncSettings.load()
        let request = BGProcessingTaskRequest(identifier: nightlyID)
        request.requiresNetworkConnectivity = true
        request.requiresExternalPower = settings.onlyWhileCharging
        request.earliestBeginDate = settings.nextEarliestStart()
        do {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: nightlyID)
            try BGTaskScheduler.shared.submit(request)
        } catch {
            print("Nachtlauf konnte nicht angemeldet werden: \(error)")
        }
    }

    private static func handleNightly(_ task: BGProcessingTask) {
        // Gleich den nächsten Nachtlauf anmelden, egal wie dieser ausgeht.
        scheduleNightly()
        let work = Task { @MainActor in
            await SyncCoordinator.shared.run(trigger: .nightly)
        }
        task.expirationHandler = { work.cancel() }
        Task {
            let ok = await work.value
            task.setTaskCompleted(success: ok)
        }
    }

    // MARK: - Sofortlauf

    /// Startet eine Sicherung, die im Hintergrund weiterlaufen darf.
    /// Muss durch eine Aktion des Nutzers ausgelöst werden (Knopf).
    /// Gibt `false` zurück, wenn iOS den Auftrag ablehnt; dann läuft die Sicherung
    /// nur, solange die App offen ist.
    static func startManual() -> Bool {
        let request = BGContinuedProcessingTaskRequest(identifier: manualID,
                                                       title: "Fotos sichern",
                                                       subtitle: "Wird vorbereitet …")
        request.strategy = .fail
        do {
            try BGTaskScheduler.shared.submit(request)
            return true
        } catch {
            print("Sofortlauf abgelehnt: \(error)")
            return false
        }
    }

    private static func handleManual(_ task: BGContinuedProcessingTask) {
        task.progress.totalUnitCount = 1
        task.progress.completedUnitCount = 0

        let work = Task { @MainActor in
            await SyncCoordinator.shared.run(trigger: .manual) { done, total in
                task.progress.totalUnitCount = Int64(max(total, 1))
                task.progress.completedUnitCount = Int64(min(done, max(total, 1)))
                task.updateTitle("Fotos sichern", subtitle: "\(done) von \(total)")
            }
        }
        task.expirationHandler = { work.cancel() }
        Task {
            let ok = await work.value
            task.setTaskCompleted(success: ok)
        }
    }
}
