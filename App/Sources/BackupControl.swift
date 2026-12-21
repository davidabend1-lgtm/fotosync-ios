import FotoSyncCore
import Photos
import SwiftUI
import UIKit

// MARK: - Verlauf

/// Speichert den Verlauf der Sicherungen (nur auf diesem iPhone).
@MainActor
@Observable
final class BackupLog {
    static let shared = BackupLog()
    private static let key = "backupHistory"

    private(set) var history: BackupHistory

    private init() {
        history = SyncCoordinator.Demo.isActive ? Self.demo : BackupHistory.decode(UserDefaults.standard.data(forKey: Self.key))
    }

    func add(_ record: BackupRecord) {
        history.add(record)
        UserDefaults.standard.set(history.encoded(), forKey: Self.key)
    }

    private static var demo: BackupHistory {
        let night = Calendar.current.date(bySettingHour: 2, minute: 14, second: 0, of: Date()) ?? Date()
        func day(_ n: Int, _ trigger: String, _ outcome: BackupRecord.Outcome, _ up: Int, _ mb: Int64, _ minutes: Double,
                 note: String? = nil) -> BackupRecord {
            let start = night.addingTimeInterval(-Double(n) * 86_400)
            return BackupRecord(trigger: trigger, start: start, end: start.addingTimeInterval(minutes * 60),
                                outcome: outcome, uploaded: up, bytes: mb * 1_000_000, note: note)
        }
        return BackupHistory(records: [
            day(0, "nightly", .complete, 37, 214, 2),
            day(1, "nightly", .complete, 12, 68, 1),
            day(2, "nightly", .failed, 0, 0, 0.2, note: SyncCoordinator.unreachableText(.home)),
            day(3, "manual", .complete, 164, 1_930, 11),
            day(4, "nightly", .complete, 0, 0, 0.3),
        ])
    }
}

// MARK: - Sicherung prüfen

/// „Sicherung prüfen“: liegt alles, was als gesichert gilt, wirklich auf dem NAS?
/// Liest nur. Fehlende Fotos kommen erst auf ausdrücklichen Wunsch wieder in die Warteschlange.
@MainActor
@Observable
final class BackupCheckModel {
    static let shared = BackupCheckModel()

    struct Result: Equatable {
        var report: AuditReport
        /// Fehlen auf dem NAS, sind aber noch auf dem iPhone: können neu gesichert werden.
        var recoverable: [String]
        /// Fehlen auf dem NAS und sind auch nicht mehr auf dem iPhone.
        var lost: Int
    }

    enum Step: Equatable {
        case idle
        case running(done: Int, total: Int)
        case finished(Result)
        case failed(String)
    }

    private(set) var step: Step = .idle
    private(set) var requeued = false
    private(set) var lastCheck = UserDefaults.standard.object(forKey: "lastBackupCheck") as? Date
    private var task: Task<Void, Never>?

    var isRunning: Bool {
        if case .running = step { return true }
        return false
    }

    private init() {
        if SyncCoordinator.Demo.isActive {
            var report = AuditReport()
            report.checked = 18_342
            report.intact = 18_342
            report.contentChecked = 20
            step = .finished(Result(report: report, recoverable: [], lost: 0))
            lastCheck = Date()
        }
    }

    func start() {
        guard !isRunning, !SyncCoordinator.Demo.isActive else { return }
        step = .running(done: 0, total: 0)
        requeued = false
        task = Task {
            let screenWasKeptOn = UIApplication.shared.isIdleTimerDisabled
            UIApplication.shared.isIdleTimerDisabled = true
            let grace = BackgroundGrace.begin("Sicherung prüfen")
            await check()
            grace.end()
            UIApplication.shared.isIdleTimerDisabled = screenWasKeptOn
            task = nil
        }
    }

    func cancel() { task?.cancel() }

    private func check() async {
        let sync = SyncCoordinator.shared
        guard !sync.isRunning else {
            step = .failed(String(localized: "Es läuft gerade eine Sicherung. Bitte warten, bis sie fertig ist."))
            return
        }
        let settings = SyncSettings.load()
        guard settings.isComplete, let password = Keychain.loadPassword() else {
            step = .failed(String(localized: "Bitte zuerst die NAS-Einstellungen ausfüllen."))
            return
        }
        guard await HomeNetwork.isOnWiFi() else {
            step = .failed(String(localized: "Nicht im WLAN. Ob die Fotos auf dem NAS liegen, lässt sich nur zu Hause prüfen."))
            return
        }
        let smb = SMBRemoteStorage(config: settings.storageConfig(password: password))
        defer { Task { await smb.disconnect() } }
        do {
            let entries = try await sync.queueStore().doneAuditEntries()
            guard !entries.isEmpty else {
                step = .failed(String(localized: "Es wurde noch nichts gesichert, das sich prüfen liesse."))
                return
            }
            step = .running(done: 0, total: entries.count)
            Diagnostics.shared.note("Sicherung prüfen: \(entries.count) Dateien")
            let auditor = BackupAuditor(pathBuilder: settings.pathBuilder, list: { folder in
                try await Self.files(in: folder, on: smb)
            }, checksum: { path in
                // Stichprobe nicht lesbar: nicht mitzählen, die Datei ist ja da.
                do { return try await smb.sha256(at: path) } catch is CancellationError { throw CancellationError() } catch { return nil }
            })
            let report = try await Task.detached(priority: .userInitiated) { [step = Relay(self)] in
                try await auditor.run(entries) { done, total in step.send(done, total) }
            }.cancellableValue
            let missing = report.missing
            let present = await Task.detached { Self.stillOnPhone(Set(missing.map(\.asset.baseID))) }.value
            let recoverable = missing.filter { present.contains($0.asset.baseID) }.map(\.asset.id)
            step = .finished(Result(report: report, recoverable: recoverable, lost: missing.count - recoverable.count))
            lastCheck = Date()
            UserDefaults.standard.set(lastCheck, forKey: "lastBackupCheck")
            Diagnostics.shared.note("Sicherung geprüft: \(report.intact) gut, \(missing.count) fehlen, \(report.changed.count) verändert, \(report.contentChecked) Stichproben")
        } catch is CancellationError {
            step = .failed(String(localized: "Prüfung abgebrochen."))
        } catch {
            step = .failed(String(localized: "Prüfung nicht möglich: \(ErrorText.describe(error))"))
        }
    }

    fileprivate func progress(_ done: Int, _ total: Int) {
        if case .running = step { step = .running(done: done, total: total) }
    }

    /// Stellt die fehlenden Fotos wieder in die Warteschlange und startet die Sicherung.
    func backUpMissing() {
        guard case .finished(let result) = step, !result.recoverable.isEmpty, !requeued else { return }
        requeued = true
        Task {
            let sync = SyncCoordinator.shared
            do {
                let count = try await sync.queueStore().requeueDone(result.recoverable)
                Diagnostics.shared.note("Neu in die Warteschlange: \(count)")
                await sync.refreshStats()
                ManualBackup.start()
            } catch {
                requeued = false
                step = .failed(String(localized: "Fehlgeschlagen: \(ErrorText.describe(error))"))
            }
        }
    }

    /// Ordnerliste mit Wiederholung; `nil` nur, wenn das NAS sagt, dass es den Ordner nicht gibt.
    nonisolated private static func files(in folder: String, on smb: SMBRemoteStorage) async throws -> [String: Int64]? {
        var attempt = 0
        while true {
            do {
                return try await smb.files(in: folder)
            } catch where SMBRemoteStorage.isNotFound(error) {
                return nil
            } catch {
                try Task.checkCancellation()
                guard attempt < 2 else { throw error }
                attempt += 1
                try await Task.sleep(for: .seconds(2 * attempt))
            }
        }
    }

    /// Welche dieser Fotos (PhotoKit-IDs) noch auf dem iPhone sind.
    nonisolated private static func stillOnPhone(_ ids: Set<String>) -> Set<String> {
        guard PhotoLibrary.isAuthorized else { return [] }
        let options = PHFetchOptions()
        options.includeHiddenAssets = true
        let all = Array(ids)
        var found = Set<String>()
        for start in stride(from: 0, to: all.count, by: 500) {
            autoreleasepool {
                let part = Array(all[start..<min(start + 500, all.count)])
                PHAsset.fetchAssets(withLocalIdentifiers: part, options: options).enumerateObjects { asset, _, _ in
                    found.insert(asset.localIdentifier)
                }
            }
        }
        return found
    }
}

/// Reicht den Fortschritt der Prüfung an die Oberfläche weiter.
private struct Relay: Sendable {
    let send: @Sendable (Int, Int) -> Void

    @MainActor
    init(_ model: BackupCheckModel) {
        send = { done, total in Task { @MainActor in model.progress(done, total) } }
    }
}

private extension Task where Failure == Error {
    /// Wert der Aufgabe; wird die wartende Aufgabe abgebrochen, bricht auch diese ab.
    var cancellableValue: Success {
        get async throws {
            try await withTaskCancellationHandler { try await value } onCancel: { cancel() }
        }
    }
}

// MARK: - Ansicht

/// „Prüfen und Verlauf“: oben die Prüfung der Sicherung, darunter die letzten Läufe.
struct BackupControlView: View {
    private var check: BackupCheckModel { BackupCheckModel.shared }
    private var log: BackupLog { BackupLog.shared }
    private var sync: SyncCoordinator { SyncCoordinator.shared }

    var body: some View {
        List {
            checkSection
            historySection
        }
        .navigationTitle("Prüfen und Verlauf")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: Prüfung

    private var checkSection: some View {
        Section {
            switch check.step {
            case .idle:
                EmptyView()
            case .running(let done, let total):
                VStack(alignment: .leading, spacing: 8) {
                    if total > 0 {
                        ProgressView(value: Double(min(done, total)), total: Double(total))
                        Text("\(done.formatted()) von \(total.formatted()) geprüft")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    } else {
                        ProgressView()
                    }
                }
                .padding(.vertical, 4)
            case .finished(let result):
                resultRows(result)
            case .failed(let text):
                Label(text, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Theme.warning)
                    .font(.subheadline)
            }
            if check.isRunning {
                Button("Abbrechen", role: .cancel) { check.cancel() }
            } else {
                Button {
                    check.start()
                } label: {
                    Label("Sicherung jetzt prüfen", systemImage: "checkmark.shield")
                }
                .disabled(sync.isRunning)
            }
        } header: {
            Text("Sicherung prüfen")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if let last = check.lastCheck {
                    Text("Zuletzt geprüft: \(last.formatted(date: .abbreviated, time: .shortened))")
                }
                Text("Picture Nest schaut nach, ob jedes gesicherte Foto und Video wirklich auf dem NAS liegt und gleich gross ist. Einige Dateien werden als Stichprobe ganz zurückgelesen und verglichen. Dabei wird nichts verändert.")
            }
        }
    }

    @ViewBuilder
    private func resultRows(_ result: BackupCheckModel.Result) -> some View {
        let report = result.report
        HStack(spacing: 14) {
            Image(systemName: report.isHealthy ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                .font(.largeTitle)
                .foregroundStyle(report.isHealthy ? Theme.success : Theme.warning)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(report.isHealthy ? String(localized: "Alles da") : String(localized: "Nicht alles ist in Ordnung"))
                    .font(.headline)
                Text("\(report.intact.formatted()) von \(report.checked.formatted()) Dateien in richtiger Grösse auf dem NAS")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        if report.contentChecked > 0 {
            LabeledContent("Davon Inhalt verglichen", value: report.contentChecked.formatted())
        }
        if !result.recoverable.isEmpty {
            LabeledContent("Fehlen auf dem NAS", value: result.recoverable.count.formatted())
            if check.requeued {
                Label("Werden jetzt neu gesichert.", systemImage: "arrow.up.circle.fill")
                    .foregroundStyle(Theme.accent)
            } else {
                Button {
                    check.backUpMissing()
                } label: {
                    Label("Fehlende neu sichern", systemImage: "arrow.up.circle")
                }
                .disabled(sync.isRunning)
            }
        }
        if result.lost > 0 {
            VStack(alignment: .leading, spacing: 4) {
                LabeledContent("Fehlen auf dem NAS und auf dem iPhone", value: result.lost.formatted())
                Text("Diese Fotos wurden gesichert, sind aber an beiden Orten nicht mehr zu finden. Hast du sie nicht selbst gelöscht, schau im Papierkorb des NAS und in der Fotos-App unter „Zuletzt gelöscht“ nach.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        if !report.changed.isEmpty {
            NavigationLink {
                AuditFilesView(paths: report.changed.map(\.remotePath))
            } label: {
                LabeledContent("Auf dem NAS verändert", value: report.changed.count.formatted())
            }
        }
    }

    // MARK: Verlauf

    private var historySection: some View {
        Section {
            if log.history.records.isEmpty {
                Text("Noch keine Sicherung aufgezeichnet.").foregroundStyle(.secondary)
            }
            ForEach(log.history.records) { HistoryRow(record: $0) }
        } header: {
            Text("Verlauf")
        } footer: {
            if !log.history.records.isEmpty {
                let month = log.history.totals(since: Date().addingTimeInterval(-30 * 86_400))
                Text("In den letzten 30 Tagen gesichert: \(month.uploaded.formatted()) (\(month.bytes.formatted(.byteCount(style: .file)))). Der Verlauf bleibt auf diesem iPhone.")
            }
        }
    }
}

private struct HistoryRow: View {
    let record: BackupRecord

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .font(.title3)
                .accessibilityLabel(outcomeText)
            VStack(alignment: .leading, spacing: 2) {
                Text(record.start.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()))
                    .font(.subheadline.weight(.semibold))
                Text(verbatim: details).font(.caption).foregroundStyle(.secondary)
                if let note = record.note {
                    Text(verbatim: note).font(.caption).foregroundStyle(tint)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var details: String {
        var parts = [SyncCoordinator.Trigger(rawValue: record.trigger)?.title ?? record.trigger]
        if record.uploaded > 0 {
            parts.append(String(localized: "\(record.uploaded) gesichert"))
            if record.bytes > 0 { parts.append(record.bytes.formatted(.byteCount(style: .file))) }
        } else if record.outcome == .complete {
            parts.append(String(localized: "nichts Neues"))
        }
        if record.failed == 1 { parts.append(String(localized: "1 Fehler")) }
        if record.failed > 1 { parts.append(String(localized: "\(record.failed) Fehler")) }
        if record.duration >= 60 {
            parts.append(Duration.seconds(record.duration).formatted(.units(allowed: [.hours, .minutes], width: .narrow)))
        }
        return parts.joined(separator: " · ")
    }

    private var outcomeText: String {
        switch record.outcome {
        case .complete: return String(localized: "Vollständig")
        case .partial: return String(localized: "Teilweise")
        case .failed: return String(localized: "Nicht gesichert")
        }
    }

    private var symbol: String {
        switch record.outcome {
        case .complete: return "checkmark.circle.fill"
        case .partial: return "circle.lefthalf.filled"
        case .failed: return "xmark.circle.fill"
        }
    }

    private var tint: Color {
        switch record.outcome {
        case .complete: return Theme.success
        case .partial: return Theme.accent
        case .failed: return Theme.warning
        }
    }
}

/// Dateien, die auf dem NAS anders sind als beim Sichern (die ersten 200).
private struct AuditFilesView: View {
    let paths: [String]

    var body: some View {
        List {
            Section {
                ForEach(paths.sorted().prefix(200), id: \.self) { path in
                    Text(verbatim: path).font(.caption).textSelection(.enabled)
                }
            } footer: {
                Text("Diese Dateien haben auf dem NAS eine andere Grösse oder einen anderen Inhalt als beim Sichern. Hast du sie dort bearbeitet, ist alles gut: Picture Nest überschreibt sie nicht. Sonst lösche die Datei auf dem NAS und prüfe nochmals, dann lässt sie sich neu sichern, solange das Foto noch auf dem iPhone ist.")
            }
        }
        .navigationTitle("Auf dem NAS verändert")
        .navigationBarTitleDisplayMode(.inline)
    }
}
