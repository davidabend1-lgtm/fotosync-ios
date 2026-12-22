import FotoSyncCore
import SwiftUI
import UIKit
import UserNotifications

// MARK: - Speicher auf dem NAS

/// Misst nach jeder Sicherung den freien Speicher und warnt, bevor das NAS voll ist.
@MainActor
enum NASSpaceMonitor {
    private static let infoKey = "nasSpaceInfo"
    private static let warnedLevelKey = "nasSpaceWarnedLevel"
    private static let warnedAtKey = "nasSpaceWarnedAt"
    private static let avgKey = "averageFileBytes"

    /// Zuletzt gemessener Stand (auch für die Startseite gedacht).
    static func load(from defaults: UserDefaults = .standard) -> NASSpaceInfo? {
        guard let data = defaults.data(forKey: infoKey) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(NASSpaceInfo.self, from: data)
    }

    static func save(_ info: NASSpaceInfo, to defaults: UserDefaults = .standard) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(info) { defaults.set(data, forKey: infoKey) }
    }

    /// Durchschnittliche Dateigrösse der bisher gesicherten Dateien (für «reicht noch für …»).
    static var averageFileBytes: Int64 {
        let value = UserDefaults.standard.object(forKey: avgKey) as? Int64 ?? 0
        return value > 0 ? value : 4_000_000
    }

    /// Misst den Speicher, merkt ihn sich und warnt bei Bedarf. Gibt einen kurzen Hinweis
    /// für die Meldung zurück, wenn es knapp wird.
    static func measure(_ remote: SMBRemoteStorage, settings: SyncSettings, summary: RunSummary,
                        openFiles: Int) async -> String? {
        if summary.uploaded > 0, summary.bytesTransferred > 0 {
            // Gleitender Durchschnitt, damit ein einzelnes grosses Video nicht alles verzerrt.
            let current = summary.bytesTransferred / Int64(summary.uploaded)
            let old = UserDefaults.standard.object(forKey: avgKey) as? Int64 ?? current
            UserDefaults.standard.set((old * 3 + current) / 4, forKey: avgKey)
        }
        guard let space = await remote.space(at: settings.rootFolder) else { return nil }
        let info = NASSpaceInfo(freeBytes: space.free, totalBytes: space.total, checkedAt: Date())
        save(info)
        let level = info.level(pendingBytes: Int64(openFiles) * averageFileBytes)
        warnIfNeeded(info, level: level)
        guard level > .ok else { return nil }
        return text(info, level: level)
    }

    static func text(_ info: NASSpaceInfo, level: NASSpaceInfo.Level) -> String {
        let free = ByteCountFormatter.string(fromByteCount: info.freeBytes, countStyle: .file)
        switch level {
        case .ok: return String(localized: "Noch \(free) frei auf dem NAS.")
        case .low: return String(localized: "Das NAS wird knapp: noch \(free) frei.")
        case .critical: return String(localized: "Das NAS ist fast voll: nur noch \(free) frei. Bitte Platz schaffen oder eine grössere Festplatte anschliessen.")
        }
    }

    private static func warnIfNeeded(_ info: NASSpaceInfo, level: NASSpaceInfo.Level) {
        let defaults = UserDefaults.standard
        let lastLevel = (defaults.object(forKey: warnedLevelKey) as? Int).flatMap(NASSpaceInfo.Level.init(rawValue:))
        let lastAt = defaults.object(forKey: warnedAtKey) as? Date
        if level == .ok {
            defaults.removeObject(forKey: warnedLevelKey)
            defaults.removeObject(forKey: warnedAtKey)
            return
        }
        guard NASSpaceInfo.shouldWarn(level: level, lastWarnedLevel: lastLevel, lastWarnedAt: lastAt, now: Date()) else { return }
        defaults.set(level.rawValue, forKey: warnedLevelKey)
        defaults.set(Date(), forKey: warnedAtKey)
        let content = UNMutableNotificationContent()
        content.title = level == .critical ? String(localized: "NAS fast voll") : String(localized: "NAS wird knapp")
        content.body = text(info, level: level)
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "nas-space", content: content, trigger: nil))
    }
}

/// Zeile «Speicher auf dem NAS» mit Balken, für Einstellungen (und auf Wunsch die Startseite).
struct NASSpaceRow: View {
    let info: NASSpaceInfo

    var body: some View {
        let level = info.level()
        let free = ByteCountFormatter.string(fromByteCount: info.freeBytes, countStyle: .file)
        let total = ByteCountFormatter.string(fromByteCount: info.totalBytes, countStyle: .file)
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent {
                Text("\(free) von \(total) frei")
            } label: {
                Label("Speicher auf dem NAS", systemImage: "internaldrive")
            }
            ProgressView(value: info.usedFraction)
                .tint(level == .ok ? Color.accentColor : (level == .low ? .orange : .red))
                .accessibilityLabel(Text("Belegt"))
                .accessibilityValue(Text(info.usedFraction.formatted(.percent.precision(.fractionLength(0)))))
            if let left = info.photosLeft(averageBytes: NASSpaceMonitor.averageFileBytes) {
                Text("Reicht ungefähr für \(left.formatted()) weitere Fotos und Videos. Gemessen \(info.checkedAt.formatted(.relative(presentation: .named))).")
                    .font(.caption)
                    .foregroundStyle(level == .ok ? Color.secondary : (level == .low ? .orange : .red))
            }
        }
    }
}

// MARK: - Familienübersicht

/// Legt den eigenen Stand auf dem NAS ab und liest den der anderen.
@MainActor
enum FamilyStatusSync {
    static func publish(_ remote: SMBRemoteStorage, settings: SyncSettings, stats: QueueStats,
                        lastSuccess: Date?, message: String?) async {
        guard !settings.ownerName.isEmpty else { return }
        let status = FamilyStatus(owner: settings.ownerName, device: UIDevice.current.model,
                                  appVersion: AppVersionFooter.versionText, lastRun: Date(), lastSuccess: lastSuccess,
                                  done: stats.done, pending: stats.pending, failed: stats.failed, lastMessage: message)
        guard let data = try? status.encoded() else { return }
        let folder = FamilyStatus.folder(root: settings.rootFolder)
        do {
            try await remote.createDirectory(at: folder)
            try await remote.writeSmallFile(data, to: folder + "/" + FamilyStatus.fileName(owner: settings.ownerName))
        } catch {
            Diagnostics.shared.note("Familienstatus nicht geschrieben: \(ErrorText.describe(error))")
        }
    }

    static func load(settings: SyncSettings, password: String) async throws -> [FamilyStatus] {
        let remote = SMBRemoteStorage(config: settings.storageConfig(password: password))
        defer { Task { await remote.disconnect() } }
        let folder = FamilyStatus.folder(root: settings.rootFolder)
        let files: [String: Int64]
        do {
            files = try await remote.files(in: folder)
        } catch where SMBRemoteStorage.isNotFound(error) {
            return []
        }
        var result: [FamilyStatus] = []
        for (name, size) in files where name.hasSuffix(".json") && size < 64 * 1024 {
            if let data = try? await remote.readAll(at: folder + "/" + name), let status = FamilyStatus.decode(data) {
                result.append(status)
            }
        }
        return result.sorted { $0.owner.localizedStandardCompare($1.owner) == .orderedAscending }
    }
}

struct FamilyView: View {
    @State private var members: [FamilyStatus] = []
    @State private var loading = true
    @State private var problem: String?

    var body: some View {
        List {
            if loading {
                HStack { ProgressView(); Text("Wird vom NAS geladen …") }
            } else if let problem {
                Text(problem).foregroundStyle(.red)
            } else if members.isEmpty {
                Text("Noch keine Einträge. Jedes iPhone mit Picture Nest erscheint hier nach seiner nächsten Sicherung.")
                    .foregroundStyle(.secondary)
            }
            ForEach(members) { member in
                FamilyRow(member: member, isMe: member.owner.caseInsensitiveCompare(SyncSettings.load().ownerName) == .orderedSame)
            }
            Section {
            } footer: {
                Text("Jedes iPhone legt nach der Sicherung eine kleine Datei mit seinem Stand im Ordner „.picturenest“ auf dem NAS ab: Name, Zeitpunkt und Anzahl der Dateien, keine Fotos und keine Standorte. Sie bleibt auf eurem NAS.")
            }
        }
        .navigationTitle("Familie")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
    }

    private func load() async {
        let settings = SyncSettings.load()
        guard settings.isComplete, let password = Keychain.loadPassword() else {
            problem = String(localized: "Bitte zuerst die NAS-Einstellungen ausfüllen.")
            loading = false
            return
        }
        guard await HomeNetwork.snapshot().kind != .none else {
            problem = String(localized: "Keine Internetverbindung.")
            loading = false
            return
        }
        do {
            members = try await FamilyStatusSync.load(settings: settings, password: password)
            problem = nil
        } catch {
            problem = String(localized: "NAS nicht erreichbar: \(ErrorText.describe(error))")
        }
        loading = false
    }
}

private struct FamilyRow: View {
    let member: FamilyStatus
    let isMe: Bool

    var body: some View {
        let health = member.health(now: Date())
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol(health))
                .font(.title2)
                .foregroundStyle(color(health))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(isMe ? String(localized: "\(member.owner) (du)") : member.owner).font(.headline)
                if let last = member.lastSuccess {
                    Text("Vollständig gesichert \(last.formatted(.relative(presentation: .named)))")
                        .font(.subheadline)
                } else {
                    Text("Noch nie vollständig gesichert").font(.subheadline)
                }
                Text("\(member.done.formatted()) gesichert, \(member.pending.formatted()) offen, \(member.failed.formatted()) Fehler")
                    .font(.caption).foregroundStyle(.secondary)
                Text("\(member.device), Picture Nest \(member.appVersion), zuletzt aktiv \(member.lastRun.formatted(.relative(presentation: .named)))")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private func symbol(_ health: FamilyStatus.Health) -> String {
        switch health {
        case .good: return "checkmark.circle.fill"
        case .attention: return "exclamationmark.circle.fill"
        case .overdue: return "xmark.octagon.fill"
        }
    }

    private func color(_ health: FamilyStatus.Health) -> Color {
        switch health {
        case .good: return .green
        case .attention: return .orange
        case .overdue: return .red
        }
    }
}

// MARK: - Meldung am Morgen

@MainActor
enum MorningReportScheduler {
    private static let resultID = "morning-report"
    private static let missedID = "morning-missed"

    /// Meldet, dass in der fälligen Nacht nicht gesichert wurde. Wird ersetzt, sobald der
    /// Nachtlauf startet. So merkt man auch, wenn iOS die Sicherung ausgelassen hat.
    static func scheduleMissedNotice(settings: SyncSettings) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [missedID])
        guard settings.morningReport else { return }
        let date = MorningReport.deliveryDate(for: settings.nextEarliestStart(), hour: SyncSettings.morningHour)
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Heute Nacht nicht gesichert")
        content.body = String(localized: "iOS hat Picture Nest in der Nacht nicht gestartet. Damit es klappt: iPhone über Nacht laden, im WLAN lassen und die App nicht aus der App-Übersicht wegwischen.")
        center.add(UNNotificationRequest(identifier: missedID, content: content, trigger: trigger(at: date)))
    }

    /// Ergebnis des Nachtlaufs, erscheint am Morgen.
    static func scheduleResult(settings: SyncSettings, success: Bool, message: String?) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [missedID, resultID])
        guard settings.morningReport else { return }
        let content = UNMutableNotificationContent()
        content.title = success ? String(localized: "Fotos gesichert") : String(localized: "Nachtlauf hat nicht geklappt")
        content.body = message ?? String(localized: "Öffne Picture Nest für Einzelheiten.")
        let date = MorningReport.deliveryDate(for: Date(), hour: SyncSettings.morningHour)
        center.add(UNNotificationRequest(identifier: resultID, content: content, trigger: trigger(at: date)))
    }

    static func cancelAll() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [missedID, resultID])
    }

    private static func trigger(at date: Date) -> UNNotificationTrigger {
        let interval = date.timeIntervalSinceNow
        if interval < 120 { return UNTimeIntervalNotificationTrigger(timeInterval: max(interval, 5), repeats: false) }
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
    }
}
