import ActivityKit
import FotoSyncCore
import Foundation
import os
import WidgetKit

/// Live-Aktivität „Fotos werden gesichert“ auf dem Sperrbildschirm und in der Dynamic Island.
///
/// iOS zeigt für den Sofortlauf (BGContinuedProcessingTask) schon eine eigene Anzeige. Diese
/// Live-Aktivität springt nur ein, wenn es diesen Sofortlauf nicht gibt (z. B. Testversion mit
/// geänderter App-Kennung), damit nie zwei Anzeigen gleichzeitig erscheinen.
@MainActor
enum LiveBackupActivity {
    private static var activity: Activity<BackupActivityAttributes>?
    private static var lastUpdate = Date.distantPast
    private static var lastState: BackupActivityAttributes.ContentState?
    private static let log = Logger(subsystem: "ch.davidabend.fotonest", category: "LiveActivity")

    /// Nach dem Start von „Jetzt sichern“ aufrufen. Wartet kurz, ob iOS den Sofortlauf
    /// übernimmt; sonst startet die eigene Live-Aktivität (nur im Vordergrund möglich).
    static func startIfNeeded() {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            let sync = SyncCoordinator.shared
            guard sync.isRunning, !sync.hasContinuedTask, activity == nil,
                  ActivityAuthorizationInfo().areActivitiesEnabled else { return }
            let state = currentState(finished: false)
            do {
                activity = try Activity.request(attributes: BackupActivityAttributes(),
                                                content: ActivityContent(state: state, staleDate: nil))
                lastState = state
            } catch {
                log.error("Live-Aktivität nicht gestartet: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Fortschritt melden, höchstens alle 2 Sekunden (iOS drosselt sonst ohnehin).
    static func progressChanged() {
        guard let activity else { return }
        let now = Date()
        guard now.timeIntervalSince(lastUpdate) >= 2 else { return }
        let state = currentState(finished: false)
        guard state != lastState else { return }
        lastUpdate = now
        lastState = state
        Task { await activity.update(ActivityContent(state: state, staleDate: now.addingTimeInterval(300))) }
    }

    /// Lauf zu Ende: Abschluss kurz zeigen, dann verschwindet die Anzeige.
    static func finish() {
        guard let activity else { return }
        self.activity = nil
        var state = lastState ?? currentState(finished: true)
        state.finished = true
        state.estimatedEnd = nil
        state.failed = SyncCoordinator.shared.stats.failed
        if SyncCoordinator.shared.stats.pending == 0 { state.done = state.total }
        let content = ActivityContent(state: state, staleDate: nil)
        Task { await activity.end(content, dismissalPolicy: .after(Date().addingTimeInterval(10 * 60))) }
    }

    /// iOS hat den Sofortlauf doch übernommen: eigene Anzeige sofort entfernen.
    static func endBecauseSystemShowsProgress() {
        guard let activity else { return }
        self.activity = nil
        Task { await activity.end(nil, dismissalPolicy: .immediate) }
    }

    private static func currentState(finished: Bool) -> BackupActivityAttributes.ContentState {
        let sync = SyncCoordinator.shared
        var done = 0, total = 0
        if case let .uploading(d, t) = sync.phase { done = d; total = t }
        let progress = sync.progress
        let end = progress?.remainingSeconds.map { sync.progressUpdatedAt.addingTimeInterval($0) }
        // Auf 10 Sekunden runden, damit nicht jede kleine Schwankung eine Aktualisierung auslöst.
        let rounded = end.map { Date(timeIntervalSinceReferenceDate: ($0.timeIntervalSinceReferenceDate / 10).rounded() * 10) }
        return .init(done: done, total: total, estimatedEnd: rounded,
                     bytesPerSecond: progress?.bytesPerSecond.map { ($0 / 100_000).rounded() * 100_000 },
                     failed: sync.stats.failed, finished: finished)
    }
}

/// Legt den Stand der Sicherung für das Widget ab und lässt es neu zeichnen.
@MainActor
enum WidgetStatus {
    private static var lastPublished: NestStatusSnapshot?

    static func publish() {
        let sync = SyncCoordinator.shared
        guard !SyncCoordinator.Demo.isActive else { return }
        var fraction = sync.savedFraction
        if case let .uploading(done, total) = sync.phase, total > 0 {
            fraction = Double(done) / Double(total)
        }
        let snapshot = NestStatusSnapshot(done: sync.stats.done,
                                          pending: sync.stats.pending + sync.stats.uploading,
                                          failed: sync.stats.failed,
                                          lastSuccess: sync.lastSuccess,
                                          isRunning: sync.isRunning,
                                          fraction: fraction,
                                          updated: Date())
        var comparable = snapshot
        comparable.updated = lastPublished?.updated ?? snapshot.updated
        guard comparable != lastPublished else { return }
        lastPublished = snapshot
        snapshot.save()
        WidgetCenter.shared.reloadTimelines(ofKind: NestShared.widgetKind)
    }
}
