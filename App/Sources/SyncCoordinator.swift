import FotoSyncCore
import Foundation
import Observation
import UIKit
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
    /// Prozent, Restzeit und Geschwindigkeit des laufenden Laufs.
    private(set) var progress: ProgressEstimate?
    /// Die Sicherung läuft verschlüsselt und langsam: Startseite bietet „Schneller sichern?“ an.
    var offerFasterTransfer: Double?
    /// Ergebnis des Verbindungstests: (verschlüsselt, unverschlüsselt) in Bytes pro Sekunde,
    /// wenn unverschlüsselt deutlich schneller wäre. Die Einstellungen bieten dann die Wahl an.
    var speedComparison: (encrypted: Double, plain: Double)?
    /// Zeitpunkt der letzten Schätzung, damit die Restzeit zwischen zwei Dateien weiterläuft.
    private(set) var progressUpdatedAt = Date()
    /// Zuletzt gesicherte Datei des laufenden Laufs.
    private(set) var lastFilename: String?
    /// Hinweise zu Ordnern, die nicht mehr lesbar sind.
    private(set) var folderProblems: [String] = []
    private(set) var stats = QueueStats()
    private(set) var lastSuccess: Date? = UserDefaults.standard.object(forKey: "lastSuccess") as? Date
    private(set) var lastMessage: String?
    private(set) var recentErrors: [QueueEntry] = []
    /// Die neuesten gesicherten Fotos (PHAsset-IDs) für „Sicher im Nest“ auf der Startseite.
    private(set) var recentlySaved: [String] = []
    /// Die letzte Sicherung ist ganz fehlgeschlagen (nicht nur einzelne Dateien).
    private(set) var lastRunFailed = false

    var isRunning: Bool { phase != .idle }

    /// Anteil der gesicherten Fotos an allen bekannten Fotos (0…1).
    var savedFraction: Double {
        let total = stats.relevantTotal
        return total == 0 ? 0 : Double(stats.done) / Double(total)
    }

    private let photos = PhotoLibrary()
    private var store: SQLiteQueueStore?

    /// Der laufende „Jetzt sichern“-Lauf, damit Knopf und Sofortlauf denselben Lauf teilen.
    private var manualTask: Task<Bool, Never>?
    /// Fortschritt des „Jetzt sichern“-Laufs für die Live-Aktivität.
    let manualProgress = ProgressRelay()
    /// `true`, solange iOS den Lauf als Sofortlauf (Live-Aktivität) im Hintergrund weiterlaufen lässt.
    var hasContinuedTask = false
    /// iOS hat den Lauf im Hintergrund beendet: beim nächsten Öffnen automatisch weitermachen.
    var resumeWhenActive = false

    private init() {
        #if DEBUG
        if let screen = Demo.screen { applyDemo(screen) }
        #endif
    }

    // MARK: - Vorführmodus (für Bildschirmfotos im Simulator)

    /// Startargument `-demoScreen <name>` zeigt Beispieldaten statt echter Daten.
    /// Nur in Debug-Builds; im App-Store-Build immer aus.
    enum Demo {
        static var screen: String? {
            #if DEBUG
            UserDefaults.standard.string(forKey: "demoScreen")
            #else
            nil
            #endif
        }
        static var isActive: Bool { screen != nil }
    }

    #if DEBUG

    private func applyDemo(_ screen: String) {
        let calendar = Calendar.current
        lastSuccess = calendar.date(byAdding: .hour, value: -7, to: Date())
        stats.done = 18_342
        stats.pending = 0
        stats.failed = 0
        switch screen {
        case "uploading":
            stats.done = 17_911
            stats.pending = 431
            phase = .uploading(done: 289, total: 431)
            lastMessage = nil
        case "errors":
            stats.pending = 12
            stats.failed = 2
            lastMessage = "\(Trigger.nightly.title): " + [String(localized: "\(214) gesichert"), String(localized: "\(0) schon vorhanden"), String(localized: "\(2) Fehler")].joined(separator: ", ")
            let date = Date(timeIntervalSince1970: 1_764_000_000)
            recentErrors = [
                QueueEntry(asset: .init(id: "demo-1", creationDate: date, originalFilename: "IMG_4821.MOV"),
                           remotePath: "", state: .failed(retryAfter: Date()), attempts: 2,
                           lastError: "Das Original konnte nicht aus iCloud geladen werden (keine Antwort). Wird später erneut versucht."),
                QueueEntry(asset: .init(id: "demo-2", creationDate: date, originalFilename: "IMG_4790.HEIC"),
                           remotePath: "", state: .failed(retryAfter: Date()), attempts: 1,
                           lastError: "NAS nicht erreichbar."),
            ]
        case "empty":
            lastSuccess = nil
            stats = QueueStats()
        default:
            lastMessage = "\(Trigger.nightly.title): " + [String(localized: "\(37) gesichert"), String(localized: "\(0) schon vorhanden"), String(localized: "\(0) Fehler")].joined(separator: ", ")
        }
    }
    #endif

    // MARK: - Lauf

    enum Trigger: String {
        case manual, nightly, arrival
        var title: String {
            switch self {
            case .manual: return String(localized: "Manuell")
            case .nightly: return String(localized: "Nachtlauf")
            case .arrival: return String(localized: "Heimkommen")
            }
        }
    }

    /// Ein Sicherungslauf. `onProgress` liefert (erledigt, gesamt) für die Live-Aktivität.
    @discardableResult
    func run(trigger: Trigger,
             until deadline: Date = .distantFuture,
             onProgress: (@Sendable (Int, Int) -> Void)? = nil) async -> Bool {
        guard !Demo.isActive else { return false }
        guard !isRunning else {
            if trigger == .manual { lastMessage = String(localized: "Es läuft bereits eine Sicherung.") }
            return false
        }
        let settings = SyncSettings.load()
        guard settings.isComplete, let password = Keychain.loadPassword() else {
            lastMessage = String(localized: "Bitte zuerst die NAS-Einstellungen ausfüllen.")
            return false
        }
        guard PhotoLibrary.isAuthorized else {
            lastMessage = PhotoLibrary.PhotoError.notAuthorized.errorDescription
            return false
        }
        // Testphase nicht gestartet oder abgelaufen: keine neuen Sicherungen.
        guard await License.shared.allowsBackup() else {
            lastMessage = License.shared.blockedMessage
            Diagnostics.shared.note("Sicherung nicht gestartet: Testphase nicht aktiv")
            recordBlocked(trigger: trigger)
            return false
        }
        let network = await HomeNetwork.snapshot()
        if let block = NetworkRules.block(for: network, rules: settings.awayRules) {
            lastMessage = Self.text(for: block, settings: settings)
            recordBlocked(trigger: trigger)
            return false
        }

        phase = .scanning
        isStopping = false
        let started = Date()
        runSummary = RunSummary()
        WidgetStatus.publish()
        defer {
            phase = .idle
            progress = nil
            lastFilename = nil
            isStopping = false
            activeRun = nil
            LiveBackupActivity.finish()
            WidgetStatus.publish()
        }
        // Eigene Aufgabe, damit „Anhalten“ auch den Nachtlauf erreicht.
        let inner = Task { @MainActor () -> Bool in
            await self.performRun(trigger: trigger, settings: settings, password: password,
                                  network: network, deadline: deadline, onProgress: onProgress)
        }
        activeRun = inner
        let ok = await withTaskCancellationHandler {
            await inner.value
        } onCancel: {
            inner.cancel()
        }
        recordHistory(trigger: trigger, started: started, ok: ok, cancelled: inner.isCancelled)
        return ok
    }

    /// Im Verlauf zeigen, warum ein automatischer Lauf nichts gesichert hat.
    private func recordBlocked(trigger: Trigger) {
        guard trigger != .manual else { return }
        BackupLog.shared.add(BackupRecord(trigger: trigger.rawValue, start: Date(), end: Date(),
                                          outcome: .failed, note: lastMessage))
    }

    /// Zwischenstand des laufenden Laufs, für den Verlauf (auch wenn er abbricht).
    private var runSummary = RunSummary()

    private func recordHistory(trigger: Trigger, started: Date, ok: Bool, cancelled: Bool) {
        let s = runSummary
        let outcome: BackupRecord.Outcome
        // Der Lauf kam ans Ende, aber fast nichts kam an (z. B. keine Schreibrechte): kein Erfolg.
        let worked = ok && !s.mostlyFailed
        if worked {
            outcome = s.stoppedEarly || s.failed > 0 ? .partial : .complete
        } else {
            outcome = cancelled || s.uploaded > 0 ? .partial : .failed
        }
        BackupLog.shared.add(BackupRecord(trigger: trigger.rawValue, start: started, end: Date(), outcome: outcome,
                                          uploaded: s.uploaded, alreadyThere: s.skippedAlreadyOnNAS,
                                          failed: s.failed, bytes: s.bytesTransferred, note: worked ? nil : lastMessage))
    }

    private func performRun(trigger: Trigger, settings: SyncSettings, password: String, network: NetworkSnapshot,
                            deadline: Date, onProgress: (@Sendable (Int, Int) -> Void)?) async -> Bool {
        // Wacht über Netzwechsel (z. B. Haus verlassen) und das Mobilfunk-Limit.
        let networkGuard = NetworkGuard(rules: settings.awayRules, snapshot: network)
        let watcher = HomeNetwork.Watcher { networkGuard.update($0) }
        defer { watcher.stop() }
        if network.kind == .cellular {
            Diagnostics.shared.note("Sicherung über Mobilfunk, VPN \(network.vpnActive)")
        }
        let remote = SMBRemoteStorage(config: settings.storageConfig(password: password))
        // Weitere Verbindungen für gleichzeitige Uploads (bei vielen kleinen Dateien viel schneller).
        let extras = (1..<SyncSettings.parallelUploads).map { _ in
            SMBRemoteStorage(config: settings.storageConfig(password: password))
        }
        defer { Task { for extra in extras { await extra.disconnect() } } }
        do {
            let store = try queueStore()
            photos.cleanUpTemporaryFiles()

            let engine = SyncEngine(
                store: store, remote: remote, extraRemotes: extras, exporter: CombinedExporter(photos: photos),
                pathBuilder: settings.pathBuilder)

            // Durchsuchen der Mediathek kann bei großen Beständen dauern: nicht auf dem Haupt-Thread.
            let photos = self.photos
            BackupTarget.adoptIfUnknown(settings)
            // Übersprungene Fotos (waren gelöscht oder nicht freigegeben) gelten nicht als bekannt:
            // sind sie wieder da, findet die Durchsuchung sie und sie werden erneut versucht.
            let skipped = try await store.skippedIdentifiers().filter {
                !$0.hasPrefix(AssetDescriptor.filePrefix) && !$0.hasPrefix(AssetDescriptor.contactsPrefix)
            }
            let known = try await store.allIdentifiers().subtracting(skipped)
            let variants = settings.photoVariants
            let range = settings.photoRange
            let filter = settings.photoFilter
            let includeContacts = settings.includeContacts
            let (scan, extraAssets, problems) = try await Task.detached {
                let scan = try photos.newAssets(known: known, variants: variants, range: range, filter: filter)
                let files = FolderSources.newFiles(known: known)
                var extras = files.assets
                if includeContacts, let contacts = ContactsBackup.newEntry(known: known) {
                    extras.append(contacts)
                }
                return (scan, extras, files.problems)
            }.value
            // Zeitraum verkleinert: ältere, noch nicht gesicherte Fotos fallen heraus.
            if scan.rangeChanged, let cutoff = range.cutoff() {
                try await store.removeUnsentPhotos(createdBefore: cutoff)
            }
            // Filter geändert (z. B. nur noch ein Album): andere, noch nicht gesicherte fallen heraus.
            if let matching = scan.matchingAfterFilterChange {
                try await store.removeUnsentPhotos(notIn: matching)
            }
            // Von Picture Nest verkleinerte Kopien nicht sichern: das Original liegt schon auf dem NAS.
            let copies = ShrunkCopies.load()
            let photoAssets = copies.isEmpty ? scan.assets : scan.assets.filter { !copies.contains($0.baseID) }
            try await engine.enqueue(photoAssets + extraAssets)
            let changedAgain = scan.reedited + photoAssets.map(\.id).filter(skipped.contains)
            try await store.requeue(changedAgain)
            // Auch das zweite Ziel braucht die neue Fassung. Gleich vormerken, falls dieser Lauf vorher endet.
            if settings.secondIsComplete { try await SecondTargetSync.queueStore().requeue(changedAgain) }
            photos.commit(scan)
            folderProblems = problems

            // Von Hand gestartet: auch Dateien mit Fehler gleich erneut versuchen.
            // So stimmen auch „x von y“ und die Restzeit.
            if trigger == .manual { try await store.retryFailedNow() }
            let startStats = try await store.stats()
            let total = startStats.pending + startStats.failed
            phase = .uploading(done: 0, total: total)
            onProgress?(0, total)
            let started = Date()
            let estimator = ProgressEstimator(start: started, total: total,
                                              knownBytesPerSecond: SpeedMemory.bytesPerSecond)
            progress = estimator.estimate(done: 0, bytesTransferred: 0, now: started)
            progressUpdatedAt = started

            let summary = try await engine.run(until: deadline, onProgress: { summary in
                let done = summary.processed
                onProgress?(done, total)
                let estimate = estimator.estimate(done: done, bytesTransferred: summary.bytesTransferred, now: Date())
                let lastFile = summary.lastFilename
                let elapsed = Date().timeIntervalSince(started)
                Task { @MainActor in
                    let sync = SyncCoordinator.shared
                    if summary.processed >= sync.runSummary.processed { sync.runSummary = summary }
                    if sync.offerFasterTransfer == nil, let speed = estimate.bytesPerSecond,
                       EncryptionChoice.shouldOffer(speed: speed, elapsed: elapsed) {
                        EncryptionChoice.markOffered()
                        sync.offerFasterTransfer = speed
                    }
                    SyncCoordinator.shared.lastFilename = lastFile
                    SyncCoordinator.shared.phase = .uploading(done: done, total: total)
                    SyncCoordinator.shared.progress = estimate
                    SyncCoordinator.shared.progressUpdatedAt = Date()
                    LiveBackupActivity.progressChanged()
                }
            }, pauseWhen: { bytes in
                networkGuard.shouldPause(bytesTransferred: bytes)
            })
            runSummary = summary
            SpeedMemory.record(bytes: summary.bytesTransferred, seconds: Date().timeIntervalSince(started))
            let after = try await store.stats()
            // Freien Speicher messen und bei Bedarf warnen (vor dem Trennen der Verbindung).
            let spaceNote = await NASSpaceMonitor.measure(remote, settings: settings, summary: summary,
                                                          openFiles: after.pending + after.failed)

            // "Vollständig gesichert", wenn nichts mehr offen ist. Einzelne Fehler-Dateien
            // werden weiter versucht, halten die Erfolgsmeldung aber nicht auf.
            // Schlägt fast alles fehl (z. B. keine Schreibrechte), ist das kein Erfolg.
            if !summary.stoppedEarly && !summary.mostlyFailed && after.pending == 0 && after.uploading == 0 {
                lastSuccess = Date()
                UserDefaults.standard.set(lastSuccess, forKey: "lastSuccess")
            }
            // Das NAS war erreichbar und es wurde gearbeitet: Erinnerung nach hinten schieben.
            if !summary.mostlyFailed { scheduleReminder(days: settings.effectiveReminderDays) }

            var parts = [String(localized: "\(summary.uploaded) gesichert")]
            if summary.skippedAlreadyOnNAS > 0 { parts.append(String(localized: "\(summary.skippedAlreadyOnNAS) schon vorhanden")) }
            if summary.skipped > 0 { parts.append(String(localized: "\(summary.skipped) gelöscht/übersprungen")) }
            parts.append(summary.failed == 1 ? String(localized: "1 Fehler") : String(localized: "\(summary.failed) Fehler"))
            if summary.stoppedEarly {
                if let block = networkGuard.pauseReason {
                    parts.append(Self.pauseText(for: block, settings: settings))
                } else {
                    parts.append(String(localized: "wird fortgesetzt"))
                }
            }
            var message = "\(trigger.title): " + parts.joined(separator: ", ")
            if let spaceNote { message += "\n" + spaceNote }
            // Stand für die Familienübersicht auf dem NAS ablegen.
            await FamilyStatusSync.publish(remote, settings: settings, stats: after,
                                           lastSuccess: lastSuccess, message: message)
            await finish(remote)

            // Zweites Sicherungsziel: dieselben Dateien, sobald das erste fertig ist.
            if settings.secondIsComplete, !summary.stoppedEarly, !Task.isCancelled {
                lastMessage = message
                if let second = await SecondTargetSync.run(settings: settings, primary: store, photos: photos,
                                                           deadline: deadline, guard: networkGuard) {
                    message += "\n" + second
                }
            }
            lastMessage = message
            lastRunFailed = summary.mostlyFailed
            Diagnostics.shared.note("Sicherung beendet: \(summary.uploaded) gesichert, \(summary.failed) Fehler")
            return true
        } catch SyncError.remoteUnavailable {
            await finish(remote)
            let now = await HomeNetwork.snapshot()
            lastMessage = Self.unreachableText(NetworkRules.unreachableHint(for: now, rules: settings.awayRules))
            lastRunFailed = true
            Diagnostics.shared.note("Sicherung fehlgeschlagen: NAS nicht erreichbar")
            return false
        } catch is CancellationError {
            await finish(remote)
            lastMessage = isStopping
                ? String(localized: "Angehalten. Beim nächsten Mal geht es dort weiter.")
                : String(localized: "\(trigger.title) unterbrochen, wird beim nächsten Mal fortgesetzt.")
            return false
        } catch {
            await finish(remote)
            lastMessage = String(localized: "\(trigger.title) fehlgeschlagen: \(ErrorText.describe(error))")
            lastRunFailed = true
            Diagnostics.shared.note("Sicherung fehlgeschlagen: \(ErrorText.describe(error))")
            return false
        }
    }

    /// Fortschritt beim zweiten Sicherungsziel (läuft nach dem ersten).
    func showSecondTargetProgress(done: Int, total: Int, file: String? = nil) {
        phase = .uploading(done: done, total: total)
        progress = nil
        lastFilename = file.map { String(localized: "Zweites Ziel: \($0)") }
        progressUpdatedAt = Date()
    }

    // MARK: - Netz-Texte

    /// Warum nicht gesichert wird (vor dem Start).
    static func text(for block: NetworkBlock, settings: SyncSettings) -> String {
        switch block {
        case .offline:
            return String(localized: "Keine Internetverbindung. Es geht beim nächsten Mal weiter.")
        case .wifiOnly:
            return String(localized: "Nicht im WLAN. Gesichert wird nur im WLAN. Unterwegs per VPN sichern kannst du in den Einstellungen einschalten.")
        case .cellularNotAllowed:
            return String(localized: "Nicht im WLAN. Über Mobilfunk sichern ist in den Einstellungen ausgeschaltet.")
        case .lowDataMode:
            return String(localized: "Datensparmodus ist an. Über Mobilfunk wird dann nicht gesichert.")
        case .cellularLimitReached:
            return pauseText(for: block, settings: settings)
        }
    }

    /// Zusatz in der Meldung, wenn ein Lauf wegen des Netzes angehalten hat.
    static func pauseText(for block: NetworkBlock, settings: SyncSettings) -> String {
        switch block {
        case .cellularLimitReached:
            let limit = ByteCountFormatter.string(fromByteCount: settings.awayRules.cellularLimitBytes ?? 0, countStyle: .decimal)
            return String(localized: "Mobilfunk-Limit von \(limit) erreicht, geht im WLAN weiter")
        case .offline:
            return String(localized: "Verbindung weg, wird fortgesetzt")
        default:
            return String(localized: "WLAN verlassen, geht im WLAN weiter")
        }
    }

    static func unreachableText(_ hint: NetworkRules.UnreachableHint) -> String {
        switch hint {
        case .home:
            return String(localized: "NAS nicht erreichbar. Bist du zu Hause im WLAN und ist die Fritzbox an? Es geht beim nächsten Mal dort weiter.")
        case .homeOrVPN:
            return String(localized: "NAS nicht erreichbar. Zu Hause: Ist die Fritzbox an? Unterwegs: Ist das VPN (WireGuard) verbunden? Es geht beim nächsten Mal dort weiter.")
        case .needsVPN:
            return String(localized: "NAS nicht erreichbar. Über Mobilfunk geht es nur mit VPN: In der WireGuard-App die Verbindung zur FRITZ!Box einschalten, am besten mit „Bei Bedarf aktivieren“.")
        case .vpnNoAnswer:
            return String(localized: "NAS nicht erreichbar, obwohl ein VPN verbunden ist. Ist es das VPN zur eigenen FRITZ!Box? Klappt fritz.nas nicht, als Adresse 192.168.178.1 eintragen.")
        }
    }

    /// Zusammenfassung für einen Fehlerbericht. Ohne Dateinamen; wird beim Senden zusätzlich
    /// von Adressen, Namen und Pfaden bereinigt.
    var reportSummary: String {
        let s = SyncSettings.load()
        var lines = [
            "Letzte Meldung: \(lastMessage ?? "-")",
            "Warteschlange: \(stats.pending) offen, \(stats.done) gesichert, \(stats.failed) Fehler, \(stats.skipped) übersprungen",
            "Einstellungen: Verschlüsselung \(s.encryptTransfer), nur beim Laden \(s.onlyWhileCharging), Live-Videos \(s.includeLiveVideos), Bearbeitungen \(s.includeEdits), Kontakte \(s.includeContacts)",
            "Unterwegs: \(s.syncAway), Mobilfunk \(s.awayCellular), Limit \(s.awayCellularLimitMB) MB",
            "Hintergrund möglich: \(BackgroundSync.backgroundTasksUsable), eingeschränkter Fotozugriff: \(PhotoLibrary.isLimited)",
        ]
        if let lastSuccess { lines.append("Letzte vollständige Sicherung: \(lastSuccess.formatted(.iso8601))") }
        for entry in recentErrors.prefix(20) {
            let ext = (entry.asset.originalFilename as NSString).pathExtension.lowercased()
            lines.append("Fehler (\(ext.isEmpty ? "?" : ext), \(entry.attempts) Versuche): \(entry.lastError ?? "?")")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Jetzt sichern

    /// Startet „Jetzt sichern“ sofort, ohne auf iOS zu warten. Läuft schon einer,
    /// wird dieser zurückgegeben. Der Sofortlauf mit Live-Aktivität hängt sich nur an
    /// diesen Lauf an (siehe `BackgroundSync`). Startet iOS ihn nicht, etwa bei einer
    /// selbst installierten App, läuft die Sicherung trotzdem.
    @discardableResult
    func startManualRun() -> Task<Bool, Never> {
        if let manualTask { return manualTask }
        let relay = manualProgress
        relay.reset()
        let task = Task { @MainActor () -> Bool in
            let ok = await SyncCoordinator.shared.run(trigger: .manual) { done, total in
                relay.send(done: done, total: total)
            }
            SyncCoordinator.shared.manualTask = nil
            return ok
        }
        manualTask = task
        return task
    }

    /// Von Hand ausgewählte Fotos in die Warteschlange stellen und gleich sichern.
    /// Gilt unabhängig vom eingestellten Zeitraum. Schon gesicherte werden nicht doppelt gesichert.
    func backUpPicked(_ identifiers: [String]) async {
        guard !identifiers.isEmpty, !Demo.isActive else { return }
        let settings = SyncSettings.load()
        guard settings.isComplete else {
            lastMessage = String(localized: "Bitte zuerst die NAS-Einstellungen ausfüllen.")
            return
        }
        let photos = self.photos
        let variants = settings.photoVariants
        let assets = await Task.detached { photos.descriptors(for: identifiers, variants: variants) }.value
        guard !assets.isEmpty else {
            lastMessage = String(localized: "Die ausgewählten Fotos sind für Picture Nest nicht freigegeben.")
            return
        }
        do {
            let store = try queueStore()
            let builder = settings.pathBuilder
            let added = try await store.insertIfMissing(assets.map {
                QueueEntry(asset: $0, remotePath: builder.path(for: $0), state: .pending)
            })
            await refreshStats()
            let photoCount = Set(assets.map(\.baseID)).count
            lastMessage = added == 0
                ? String(localized: "Auswahl ist schon gesichert oder bereits in der Warteschlange.")
                : (photoCount == 1 ? String(localized: "1 Foto ausgewählt, wird gesichert …") : String(localized: "\(photoCount) Fotos ausgewählt, werden gesichert …"))
        } catch {
            lastMessage = String(localized: "Auswahl konnte nicht übernommen werden: \(ErrorText.describe(error))")
            return
        }
        ManualBackup.start()
    }

    func cancelManualRun() {
        manualTask?.cancel()
    }

    /// Der Lauf, der gerade arbeitet (Knopf oder Nachtlauf), zum Anhalten.
    private var activeRun: Task<Bool, Never>?
    private(set) var isStopping = false

    /// „Anhalten“: bricht den laufenden Lauf ab. Offene Dateien bleiben in der Warteschlange.
    func stopRun() {
        resumeWhenActive = false
        guard isRunning else { return }
        isStopping = true
        manualTask?.cancel()
        activeRun?.cancel()
    }

    /// Hinweis unter dem Fortschrittsring, z. B. wenn der Fotozugriff fehlt.
    func show(message: String) {
        lastMessage = message
    }

    func refreshStats() async {
        guard !Demo.isActive else { return }
        guard let store = try? queueStore() else { return }
        stats = (try? await store.stats()) ?? stats
        recentErrors = (try? await store.failedEntries(limit: 50)) ?? []
        recentlySaved = (try? await store.recentDonePhotoIDs(limit: 12)) ?? recentlySaved
        WidgetStatus.publish()
    }

    /// Verbindung trennen, die gelernte Verschlüsselungs-Festlegung speichern, Zahlen auffrischen.
    private func finish(_ remote: SMBRemoteStorage) async {
        EncryptionSetting.save(await remote.updatedEncryptionPolicy)
        await remote.disconnect()
        await refreshStats()
    }

    /// Ausdrücklicher Verbindungstest. Bestimmt auch neu, ob verschlüsselt werden muss.
    func testConnection(settings: SyncSettings, password: String) async -> (success: Bool, message: String) {
        if Demo.isActive { return (true, String(localized: "Verbindung erfolgreich und verschlüsselt.")) }
        let remote = SMBRemoteStorage(config: settings.storageConfig(password: password, reevaluate: true))
        speedComparison = nil
        do {
            let encrypted = try await remote.testConnection()
            EncryptionSetting.save(await remote.updatedEncryptionPolicy)
            // Kurzer Geschwindigkeitstest (8 MB) für die Restzeit-Schätzung. Scheitert er
            // (z. B. keine Schreibrechte), meldet der Test das gleich mit.
            var speedText = ""
            var writeProblem: String?
            do {
                if !settings.rootFolder.isEmpty { try await remote.createDirectory(at: settings.rootFolder) }
                let speed = try await remote.measureUploadSpeed(in: settings.rootFolder)
                SpeedMemory.store(speed)
                speedText = " " + String(localized: "Geschwindigkeit: \(SpeedMemory.format(speed)).")
                // Zum Vergleich unverschlüsselt messen: zeigt, was das Ausschalten bringen würde.
                if settings.encryptTransfer {
                    var plain = settings
                    plain.encryptTransfer = false
                    let other = SMBRemoteStorage(config: plain.storageConfig(password: password))
                    if let plainSpeed = try? await other.measureUploadSpeed(in: settings.rootFolder),
                       plainSpeed > speed * 1.3 {
                        speedComparison = (speed, plainSpeed)
                        speedText += " " + String(localized: "Unverschlüsselt wären es \(SpeedMemory.format(plainSpeed)) (Einstellung „Verschlüsselt übertragen“).")
                    }
                    await other.disconnect()
                }
            } catch {
                writeProblem = ErrorText.describe(error)
            }
            await remote.disconnect()
            if let writeProblem {
                return (false, String(localized: "Verbunden, aber Schreiben in „\(settings.rootFolder)“ klappt nicht: \(writeProblem)"))
            }
            if encrypted {
                return (true, String(localized: "Verbindung erfolgreich und verschlüsselt (SMB3).") + speedText)
            }
            if !settings.encryptTransfer {
                return (true, String(localized: "Verbindung erfolgreich (unverschlüsselt, wie eingestellt).") + speedText)
            }
            return (true, String(localized: "Verbindung erfolgreich, aber unverschlüsselt: Das NAS bietet keine SMB3-Verschlüsselung an. Im eigenen WLAN mit WPA2/WPA3 ist das üblich.") + speedText)
        } catch {
            return (false, String(localized: "Verbindung fehlgeschlagen: \(error.localizedDescription)"))
        }
    }

    // MARK: - Hilfen

    func queueStore() throws -> SQLiteQueueStore {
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
        content.title = String(localized: "Fotos nicht gesichert")
        content.body = String(localized: "Seit \(days) Tagen wurden keine Fotos auf das NAS gesichert. Öffne Picture Nest zu Hause im WLAN.")
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: TimeInterval(days * 24 * 60 * 60), repeats: false)
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }
}

/// Gibt den Fortschritt eines Laufs an einen Empfänger weiter, der sich auch erst
/// später anmelden kann (die Live-Aktivität startet ggf. nach dem Lauf).
final class ProgressRelay: @unchecked Sendable {
    private let lock = NSLock()
    private var last: (done: Int, total: Int)?
    private var handler: (@Sendable (Int, Int) -> Void)?

    func reset() {
        lock.lock(); last = nil; lock.unlock()
    }

    func send(done: Int, total: Int) {
        lock.lock()
        last = (done, total)
        let handler = handler
        lock.unlock()
        handler?(done, total)
    }

    /// Meldet einen Empfänger an (oder ab mit `nil`) und liefert ihm sofort den letzten Stand.
    func setHandler(_ newHandler: (@Sendable (Int, Int) -> Void)?) {
        lock.lock()
        handler = newHandler
        let last = last
        lock.unlock()
        if let last, let newHandler { newHandler(last.done, last.total) }
    }
}

/// Merkt sich die zuletzt gemessene Übertragungsrate für die erste Restzeit-Schätzung.
enum SpeedMemory {
    private static let key = "measuredBytesPerSecond"

    static var bytesPerSecond: Double? {
        let value = UserDefaults.standard.double(forKey: key)
        return value > 0 ? value : nil
    }

    static func store(_ bytesPerSecond: Double) {
        guard bytesPerSecond.isFinite, bytesPerSecond > 0 else { return }
        UserDefaults.standard.set(bytesPerSecond, forKey: key)
    }

    /// Nach einem Lauf: nur bei genug Daten, sonst ist die Messung zu ungenau.
    static func record(bytes: Int64, seconds: TimeInterval) {
        guard bytes > 20_000_000, seconds > 5 else { return }
        store(Double(bytes) / seconds)
    }

    static func format(_ bytesPerSecond: Double) -> String {
        let mb = bytesPerSecond / 1_000_000
        let digits = mb >= 10 ? 0 : 1
        return mb.formatted(.number.precision(.fractionLength(digits))) + " MB/s"
    }

    /// „noch ca. 12 Min.“, „noch ca. 2 Std. 10 Min.“, „noch wenige Sekunden“
    static func formatRemaining(_ seconds: TimeInterval) -> String {
        if seconds < 60 { return String(localized: "noch wenige Sekunden") }
        let minutes = Int((seconds / 60).rounded(.up))
        if minutes < 60 { return String(localized: "noch ca. \(minutes) Min.") }
        let hours = minutes / 60, rest = minutes % 60
        if hours >= 24 { return String(localized: "noch ca. \(Int((Double(hours) / 24).rounded())) Tage") }
        return rest == 0 ? String(localized: "noch ca. \(hours) Std.") : String(localized: "noch ca. \(hours) Std. \(rest) Min.")
    }
}


/// Wahl zwischen sicherer (verschlüsselt) und schneller Übertragung.
/// Wird höchstens alle 14 Tage angeboten, damit es nicht nervt.
enum EncryptionChoice {
    private static let key = "encryptionChoiceOffered"
    /// Darunter gilt die verschlüsselte Übertragung als langsam.
    static let slowBytesPerSecond: Double = 5_000_000

    @MainActor
    static func shouldOffer(speed: Double, elapsed: TimeInterval, now: Date = Date()) -> Bool {
        guard SyncSettings.load().encryptTransfer, elapsed > 45, speed > 0, speed < slowBytesPerSecond,
              UIApplication.shared.applicationState == .active else { return false }
        if let last = UserDefaults.standard.object(forKey: key) as? Date,
           now.timeIntervalSince(last) < 14 * 24 * 60 * 60 { return false }
        return true
    }

    static func markOffered(now: Date = Date()) {
        UserDefaults.standard.set(now, forKey: key)
    }

    /// Text für beide Popups.
    static func explanation(speed: Double, plain: Double? = nil) -> String {
        var text = String(localized: "Verschlüsselt sind es gerade \(SpeedMemory.format(speed)).")
        if let plain { text += " " + String(localized: "Ohne Verschlüsselung wären es \(SpeedMemory.format(plain)).") }
        else { text += " " + String(localized: "Ohne Verschlüsselung ist es meist ein Vielfaches schneller.") }
        return text + "\n\n" + String(localized: "Sicher: Die Fotos werden auf dem Weg zum NAS verschlüsselt. Die FRITZ!Box muss jedes Stück entschlüsseln, das bremst.\n\nSchnell: Ohne diese Verschlüsselung. Dein WLAN bleibt mit WPA2/WPA3 geschützt, aber Geräte in deinem Heimnetz könnten mitlesen.\n\nÄndern kannst du das jederzeit in den Einstellungen unter „Verschlüsselt übertragen“.")
    }
}
