import BackgroundTasks
import Foundation
import os

/// Hintergrund-Aufgaben:
/// - Nachtlauf (BGProcessingTask): iOS startet ihn, typischerweise nachts beim Laden im WLAN.
/// - Sofortlauf (BGContinuedProcessingTask): startet per Knopf und läuft mit
///   Fortschrittsanzeige weiter, wenn man die App verlässt.
enum BackgroundSync {
    /// Systemprotokoll. Fehlertexte sind `.private` und erscheinen nur auf dem eigenen Gerät
    /// bzw. mit angeschlossenem Mac im Klartext. Zugangsdaten werden nie protokolliert.
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "FotoSync", category: "BackgroundSync")

    static let nightlyID = permittedIdentifier(endingWith: ".nightly")
    static let manualID = permittedIdentifier(endingWith: ".manual")
    static let checkID = permittedIdentifier(endingWith: ".check")

    /// Liest die Kennung aus `BGTaskSchedulerPermittedIdentifiers` in der Info.plist.
    /// Die Einträge werden beim Bauen festgelegt. Wird die App später mit einer anderen
    /// Bundle-ID neu signiert (z. B. mit Sideloadly und kostenlosem Apple-Konto),
    /// stimmen sie trotzdem, während eine aus der Bundle-ID gebildete Kennung nicht mehr
    /// erlaubt wäre und die App beim Start abstürzen ließe.
    static func permittedIdentifier(endingWith suffix: String, in bundle: Bundle = .main) -> String {
        let permitted = bundle.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String] ?? []
        let candidates = permitted.filter { $0.hasSuffix(suffix) }
        // iOS startet Aufgaben nur, wenn die Kennung unter der tatsächlichen Bundle-ID liegt.
        let runtimePrefix = (bundle.bundleIdentifier ?? "") + "."
        return candidates.first { $0.hasPrefix(runtimePrefix) }
            ?? candidates.first
            ?? (bundle.bundleIdentifier ?? "FotoSync") + suffix
    }

    /// `false`, wenn die App mit geänderter Bundle-ID installiert wurde (z. B. Sideloadly mit
    /// kostenlosem Apple-Konto hängt die Team-ID an) und die Hintergrund-Kennungen nicht mehr
    /// dazu passen. iOS nimmt die Aufträge dann an, startet sie aber nie, ohne Fehlermeldung.
    static var backgroundTasksUsable: Bool {
        let prefix = (Bundle.main.bundleIdentifier ?? "") + "."
        return manualID.hasPrefix(prefix) && nightlyID.hasPrefix(prefix)
    }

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
        BGTaskScheduler.shared.register(forTaskWithIdentifier: checkID, using: nil) { task in
            guard let task = task as? BGContinuedProcessingTask else { return }
            handleCheck(task)
        }
    }

    // MARK: - Nachtlauf

    /// Wann iOS den Nachtlauf zuletzt gestartet hat. Zur Kontrolle auf der Startseite.
    static let lastNightlyStartKey = "lastNightlyStart"
    static var lastNightlyStart: Date? {
        UserDefaults.standard.object(forKey: lastNightlyStartKey) as? Date
    }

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
            log.error("Nachtlauf konnte nicht angemeldet werden: \(error.localizedDescription, privacy: .private)")
        }
        // Morgen-Meldung «nicht gesichert», falls iOS den Nachtlauf auslässt (wird sonst ersetzt).
        Task { @MainActor in MorningReportScheduler.scheduleMissedNotice(settings: settings) }
    }

    private static func handleNightly(_ task: BGProcessingTask) {
        // Gleich den nächsten Nachtlauf anmelden, egal wie dieser ausgeht.
        scheduleNightly()
        UserDefaults.standard.set(Date(), forKey: lastNightlyStartKey)
        // Laut Zeitplan noch nicht fällig (z. B. Einstellung geändert): nichts tun.
        guard SyncSettings.load().isDue() else {
            task.setTaskCompleted(success: true)
            return
        }
        let work = Task { @MainActor in
            await SyncCoordinator.shared.run(trigger: .nightly)
        }
        let completion = CompleteOnce(task)
        // Wenn iOS die Zeit beendet: sofort abbrechen und sofort zurückmelden,
        // sonst plant iOS künftige Nachtläufe seltener ein.
        task.expirationHandler = {
            work.cancel()
            completion.complete(success: false)
        }
        Task {
            let ok = await work.value
            await MainActor.run {
                MorningReportScheduler.scheduleResult(settings: SyncSettings.load(), success: ok,
                                                      message: SyncCoordinator.shared.lastMessage)
            }
            completion.complete(success: ok)
        }
    }

    // MARK: - Sofortlauf

    /// Bittet iOS, den laufenden „Jetzt sichern“-Lauf als Sofortlauf mit Live-Aktivität
    /// im Hintergrund weiterlaufen zu lassen. Muss direkt nach dem Antippen aufgerufen werden.
    /// Die Sicherung selbst läuft unabhängig davon (`SyncCoordinator.startManualRun`).
    /// Gibt `false` zurück, wenn iOS den Auftrag ablehnt.
    @discardableResult
    static func requestContinuedProcessing() -> Bool {
        let request = BGContinuedProcessingTaskRequest(identifier: manualID,
                                                       title: String(localized: "Fotos sichern"),
                                                       subtitle: String(localized: "Wird vorbereitet …"))
        request.strategy = .fail
        do {
            try BGTaskScheduler.shared.submit(request)
            return true
        } catch {
            log.error("Sofortlauf abgelehnt: \(error.localizedDescription, privacy: .private)")
            return false
        }
    }

    private static func handleManual(_ task: BGContinuedProcessingTask) {
        task.progress.totalUnitCount = 1
        task.progress.completedUnitCount = 0
        let completion = CompleteOnce(task)
        task.expirationHandler = {
            Task { @MainActor in SyncCoordinator.shared.cancelManualRun() }
            completion.complete(success: false)
        }
        Task { @MainActor in
            let sync = SyncCoordinator.shared
            sync.hasContinuedTask = true
            LiveBackupActivity.endBecauseSystemShowsProgress()
            sync.manualProgress.setHandler { done, total in
                task.progress.totalUnitCount = Int64(max(total, 1))
                task.progress.completedUnitCount = Int64(min(done, max(total, 1)))
                task.updateTitle(String(localized: "Fotos sichern"), subtitle: String(localized: "\(done) von \(total)"))
            }
            // Hängt sich an den laufenden Lauf an (oder startet einen, falls keiner läuft).
            let ok = await sync.startManualRun().value
            sync.manualProgress.setHandler(nil)
            sync.hasContinuedTask = false
            completion.complete(success: ok)
        }
    }

    // MARK: - Prüfung vor dem Löschen

    /// Bittet iOS, die laufende Prüfung („Speicher freigeben“) im Hintergrund mit
    /// Fortschrittsanzeige weiterlaufen zu lassen. Direkt nach dem Antippen aufrufen.
    @discardableResult
    static func requestCheckContinuation() -> Bool {
        let request = BGContinuedProcessingTaskRequest(identifier: checkID,
                                                       title: String(localized: "Fotos prüfen"),
                                                       subtitle: String(localized: "Wird vorbereitet …"))
        request.strategy = .fail
        do {
            try BGTaskScheduler.shared.submit(request)
            return true
        } catch {
            log.error("Prüfung im Hintergrund abgelehnt: \(error.localizedDescription, privacy: .private)")
            return false
        }
    }

    private static func handleCheck(_ task: BGContinuedProcessingTask) {
        task.progress.totalUnitCount = 1
        task.progress.completedUnitCount = 0
        let completion = CompleteOnce(task)
        task.expirationHandler = {
            Task { @MainActor in SpaceSaverModel.running?.cancelCheck() }
            completion.complete(success: false)
        }
        Task { @MainActor in
            guard let model = SpaceSaverModel.running, let work = model.verifyTask else {
                completion.complete(success: true)
                return
            }
            Diagnostics.shared.note("Hintergrundaufgabe gestartet")
            model.onProgress = { done, total in
                task.progress.totalUnitCount = Int64(max(total, 1))
                task.progress.completedUnitCount = Int64(min(done, max(total, 1)))
                task.updateTitle(String(localized: "Fotos prüfen"), subtitle: String(localized: "\(done) von \(total)"))
            }
            await work.value
            model.onProgress = nil
            completion.complete(success: !work.isCancelled)
        }
    }
}

/// Meldet eine Hintergrund-Aufgabe genau einmal als beendet.
private final class CompleteOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    private let task: BGTask

    init(_ task: BGTask) { self.task = task }

    func complete(success: Bool) {
        lock.lock()
        let first = !done
        done = true
        lock.unlock()
        if first { task.setTaskCompleted(success: success) }
    }
}
