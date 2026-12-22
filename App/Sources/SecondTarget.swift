import FotoSyncCore
import SwiftUI

/// Zweites Sicherungsziel (3-2-1-Regel): z. B. eine zweite Festplatte an einer anderen
/// FRITZ!Box bei Verwandten, per VPN erreichbar, oder ein zweites NAS zu Hause.
/// Es bekommt dieselben Dateien wie das erste Ziel, mit eigener Warteschlange.
@MainActor
enum SecondTargetSync {
    private static var cachedStore: SQLiteQueueStore?

    static func queueStore() throws -> SQLiteQueueStore {
        if let cachedStore { return cachedStore }
        let dir = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                              appropriateFor: nil, create: true)
        let store = try SQLiteQueueStore(url: dir.appendingPathComponent("queue-second.sqlite"))
        cachedStore = store
        return store
    }

    /// Stand der Warteschlange des zweiten Ziels (für die Einstellungen).
    static func stats() async -> QueueStats? {
        guard let store = try? queueStore() else { return nil }
        return try? await store.stats()
    }

    /// Sichert auf das zweite Ziel. Gibt eine kurze Zeile für die Meldung zurück.
    static func run(settings: SyncSettings, primary: SQLiteQueueStore, photos: PhotoLibrary,
                    deadline: Date, guard networkGuard: NetworkGuard) async -> String? {
        guard let password = Keychain.loadPassword(second: true) else {
            return String(localized: "Zweites Ziel: Passwort fehlt.")
        }
        let remote = SMBRemoteStorage(config: settings.secondStorageConfig(password: password))
        defer { Task { await remote.disconnect() } }
        do {
            let store = try queueStore()
            // Anderes Ziel eingetragen: alles dort nochmals prüfen. Was schon da ist, wird nicht
            // erneut übertragen, darum braucht es hier keine Rückfrage.
            if BackupTarget.isUnresolved(settings, second: true) { try await store.requeueAllDone() }
            BackupTarget.adopt(settings, second: true)
            let engine = SyncEngine(store: store, remote: remote, exporter: CombinedExporter(photos: photos),
                                    pathBuilder: settings.secondPathBuilder)
            // Alles, was das erste Ziel kennt, kommt auch hierher. Bekanntes wird übersprungen.
            try await engine.enqueue(try await primary.allAssets())
            let before = try await store.stats()
            let total = before.pending + before.failed
            SyncCoordinator.shared.showSecondTargetProgress(done: 0, total: total)
            let summary = try await engine.run(until: deadline, onProgress: { summary in
                let done = summary.processed
                let file = summary.lastFilename
                Task { @MainActor in
                    SyncCoordinator.shared.showSecondTargetProgress(done: done, total: total, file: file)
                }
            }, pauseWhen: { bytes in
                networkGuard.shouldPause(bytesTransferred: bytes)
            })
            EncryptionSetting.save(await remote.updatedEncryptionPolicy, second: true)
            let after = try await store.stats()
            var text = String(localized: "Zweites Ziel: \(summary.uploaded) gesichert")
            if after.pending + after.failed > 0 {
                text += ", " + String(localized: "\(after.pending + after.failed) offen")
            }
            return text
        } catch SyncError.remoteUnavailable {
            return String(localized: "Zweites Ziel nicht erreichbar, es geht beim nächsten Mal weiter.")
        } catch is CancellationError {
            return nil
        } catch {
            return String(localized: "Zweites Ziel: \(ErrorText.describe(error))")
        }
    }

    /// Verbindungstest für das zweite Ziel.
    static func test(settings: SyncSettings, password: String) async -> (Bool, String) {
        let remote = SMBRemoteStorage(config: settings.secondStorageConfig(password: password, reevaluate: true))
        defer { Task { await remote.disconnect() } }
        do {
            let encrypted = try await remote.testConnection()
            EncryptionSetting.save(await remote.updatedEncryptionPolicy, second: true)
            var text = encrypted ? String(localized: "Verbindung erfolgreich und verschlüsselt.")
                                 : String(localized: "Verbindung erfolgreich.")
            if let space = await remote.space(at: settings.secondRootFolder) {
                let free = ByteCountFormatter.string(fromByteCount: space.free, countStyle: .file)
                text += " " + String(localized: "Noch \(free) frei auf dem NAS.")
            }
            return (true, text)
        } catch {
            return (false, ErrorText.describe(error))
        }
    }
}

struct SecondTargetView: View {
    @Binding var settings: SyncSettings
    @State private var password = Keychain.loadPassword(second: true) ?? ""
    @State private var testResult: (ok: Bool, text: String)?
    @State private var testing = false
    @State private var stats: QueueStats?

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $settings.secondEnabled) {
                    Label("Zusätzlich hierhin sichern", systemImage: "externaldrive.badge.plus")
                }
            } footer: {
                Text("Eine Kopie ist keine Sicherung. Mit einem zweiten Ziel liegen deine Fotos an zwei Orten, z. B. auf einer zweiten Festplatte oder auf der FRITZ!Box bei Eltern oder Freunden (unterwegs per VPN erreichbar). Picture Nest sichert dorthin, sobald das erste Ziel fertig ist.")
            }
            if settings.secondEnabled {
                Section {
                    LabeledField("Adresse", text: $settings.secondHost, prompt: "192.168.178.1")
                    LabeledField("Freigabe", text: $settings.secondShare, prompt: "FRITZ.NAS")
                    LabeledField("Benutzer", text: $settings.secondUsername, prompt: "Fritzbox-Benutzer")
                    LabeledContent("Passwort") {
                        SecureField("Passwort", text: $password)
                            .multilineTextAlignment(.trailing)
                            .onChange(of: password) { _, new in Keychain.savePassword(new, second: true) }
                    }
                    LabeledField("Hauptordner", text: $settings.secondRootFolder, prompt: "Fotos")
                    Toggle("Verschlüsselt übertragen", isOn: $settings.secondEncrypt)
                    Button {
                        runTest()
                    } label: {
                        HStack {
                            Label("Verbindung testen", systemImage: "network")
                            Spacer()
                            if testing { ProgressView() }
                        }
                    }
                    .disabled(testing || settings.secondHost.isEmpty || settings.secondUsername.isEmpty || password.isEmpty)
                } header: {
                    Label("Zweites NAS", systemImage: "externaldrive.fill.badge.wifi")
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        if let testResult {
                            Text(testResult.text).foregroundStyle(testResult.ok ? .green : .red)
                        }
                        if let problem = NASAddress.hostProblem(settings.secondHost) ?? NASAddress.shareProblem(settings.secondShare),
                           !settings.secondHost.isEmpty {
                            Text(problem).foregroundStyle(.red)
                        }
                        if BackupTarget.sameTarget(settings) {
                            Text("Das ist derselbe Ort wie beim ersten Ziel. So entsteht keine zweite Kopie.")
                                .foregroundStyle(.red)
                        }
                        Text("Ordner wie beim ersten Ziel: \(settings.secondRootFolder)/\(settings.ownerName.isEmpty ? String(localized: "Name") : settings.ownerName)/…")
                    }
                }
                if let stats {
                    Section {
                        LabeledContent("Gesichert", value: stats.done.formatted())
                        LabeledContent("Offen", value: (stats.pending + stats.failed).formatted())
                    } header: {
                        Text("Stand")
                    }
                }
            }
        }
        .navigationTitle("Zweites Sicherungsziel")
        .navigationBarTitleDisplayMode(.inline)
        .task { stats = await SecondTargetSync.stats() }
    }

    private func runTest() {
        testing = true
        testResult = nil
        let s = settings.normalized()
        let pw = password
        Task {
            let (ok, text) = await SecondTargetSync.test(settings: s, password: pw)
            testResult = (ok, text)
            testing = false
        }
    }
}
