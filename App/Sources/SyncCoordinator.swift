import FotoSyncCore
import Foundation
import Observation
import UserNotifications

/// Führt einen Sicherungslauf aus und hält den Status für die Oberfläche bereit.
/// Wird von der App (Knopf), dem Nachtlauf und dem Sofortlauf gemeinsam genutzt.
@MainActor
@Observable
final class SyncCoordinator {
    static let shared = SyncCoordinator()

    enum Phase: Equatable {
        case idle
        case scanning
        case uploading(done: Int, total: Int)
    }

    private(set) var phase: Phase = .idle
    private(set) var stats = QueueStats()
    private(set) var lastSuccess: Date? = UserDefaults.standard.object(forKey: "lastSuccess") as? Date
    private(set) var lastMessage: String?
    private(set) var recentErrors: [QueueEntry] = []

    var isRunning: Bool { phase != .idle }

    private let photos = PhotoLibrary()
    private var store: SQLiteQueueStore?

    private init() {}

    // MARK: - Lauf

    enum Trigger: String { case manual = "Manuell", nightly = "Nachtlauf" }

    /// Ein Sicherungslauf. `onProgress` liefert (erledigt, gesamt) für die Live-Aktivität.
    @discardableResult
    func run(trigger: Trigger,
             until deadline: Date = .distantFuture,
             onProgress: (@Sendable (Int, Int) -> Void)? = nil) async -> Bool {
        guard !isRunning else { return false }
        let settings = SyncSettings.load()
        guard settings.isComplete, let password = Keychain.loadPassword() else {
            lastMessage = "Bitte zuerst die NAS-Einstellungen ausfüllen."
            return false
        }
        guard PhotoLibrary.isAuthorized else {
            lastMessage = PhotoLibrary.PhotoError.notAuthorized.errorDescription
            return false
        }

        phase = .scanning
        defer { phase = .idle }
        let remote = SMBRemoteStorage(config: .init(host: settings.host, share: settings.share,
                                                    username: settings.username, password: password))
        do {
            let store = try queueStore()
            photos.cleanUpTemporaryFiles()

            let engine = SyncEngine(
                store: store, remote: remote, exporter: photos,
                pathBuilder: RemotePathBuilder(root: settings.rootFolder, owner: settings.ownerName))

            // Durchsuchen der Mediathek kann bei großen Beständen dauern: nicht auf dem Haupt-Thread.
            let photos = self.photos
            let scan = try await Task.detached { try photos.newAssets() }.value
            try await engine.enqueue(scan.assets)
            photos.commit(scan.token)

            let startStats = try await store.stats()
            let total = startStats.pending + startStats.failed
            phase = .uploading(done: 0, total: total)
            onProgress?(0, total)

            let summary = try await engine.run(until: deadline) { summary in
                let done = summary.uploaded + summary.skippedAlreadyOnNAS + summary.failed
                onProgress?(done, total)
                Task { @MainActor in
                    SyncCoordinator.shared.phase = .uploading(done: done, total: total)
                }
            }
            await remote.disconnect()
            await refreshStats()

            if summary.failed == 0 && !summary.stoppedEarly {
                lastSuccess = Date()
                UserDefaults.standard.set(lastSuccess, forKey: "lastSuccess")
                scheduleReminder(days: settings.reminderDays)
            }
            lastMessage = "\(trigger.rawValue): \(summary.uploaded) gesichert, "
                + "\(summary.skippedAlreadyOnNAS) schon vorhanden, \(summary.failed) Fehler"
                + (summary.stoppedEarly ? ", wird fortgesetzt" : "")
            return true
        } catch is CancellationError {
            await remote.disconnect()
            await refreshStats()
            lastMessage = "\(trigger.rawValue) unterbrochen, wird beim nächsten Mal fortgesetzt."
            return false
        } catch {
            await remote.disconnect()
            await refreshStats()
            lastMessage = "\(trigger.rawValue) fehlgeschlagen: \(error.localizedDescription)"
            return false
        }
    }

    func refreshStats() async {
        guard let store = try? queueStore() else { return }
        stats = (try? await store.stats()) ?? stats
        recentErrors = (try? await store.failedEntries(limit: 50)) ?? []
    }

    func testConnection(settings: SyncSettings, password: String) async -> String {
        let remote = SMBRemoteStorage(config: .init(host: settings.host, share: settings.share,
                                                    username: settings.username, password: password))
        do {
            try await remote.testConnection()
            await remote.disconnect()
            return "Verbindung erfolgreich."
        } catch {
            return "Verbindung fehlgeschlagen: \(error.localizedDescription)"
        }
    }

    // MARK: - Hilfen

    private func queueStore() throws -> SQLiteQueueStore {
        if let store { return store }
        let dir = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                              appropriateFor: nil, create: true)
        let s = try SQLiteQueueStore(url: dir.appendingPathComponent("queue.sqlite"))
        store = s
        return s
    }

    /// Erinnerung, falls in den nächsten Tagen keine Sicherung mehr gelingt.
    /// Jede erfolgreiche Sicherung schiebt sie wieder nach hinten.
    private func scheduleReminder(days: Int) {
        let center = UNUserNotificationCenter.current()
        let id = "backup-reminder"
        center.removePendingNotificationRequests(withIdentifiers: [id])
        guard days > 0 else { return }
        let content = UNMutableNotificationContent()
        content.title = "Fotos nicht gesichert"
        content.body = "Seit \(days) Tagen wurden keine Fotos auf das NAS gesichert. Öffne FotoSync zu Hause im WLAN."
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: TimeInterval(days * 24 * 60 * 60), repeats: false)
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }
}
