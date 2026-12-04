import FotoSyncCore
import SwiftUI

struct ContentView: View {
    @State private var showSettings = false
    @State private var needsSetup = !SyncSettings.load().isComplete
    private var sync: SyncCoordinator { SyncCoordinator.shared }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    statusHeader
                }

                Section("Mediathek") {
                    LabeledContent("Gesichert", value: "\(sync.stats.done)")
                    LabeledContent("Offen", value: "\(sync.stats.pending)")
                    LabeledContent("Fehler (werden wiederholt)", value: "\(sync.stats.failed)")
                }

                Section {
                    Button {
                        startBackup()
                    } label: {
                        Label("Jetzt sichern", systemImage: "arrow.up.circle.fill")
                    }
                    .disabled(sync.isRunning || needsSetup)
                } footer: {
                    Text("Nachts sichert FotoSync automatisch, wenn das iPhone lädt und im WLAN ist. Den genauen Zeitpunkt bestimmt iOS. Die App nicht aus der App-Übersicht wegwischen, sonst startet iOS den Nachtlauf nicht.")
                }

                if !sync.recentErrors.isEmpty {
                    Section("Letzte Fehler") {
                        ForEach(sync.recentErrors, id: \.asset.id) { entry in
                            VStack(alignment: .leading) {
                                Text(entry.asset.originalFilename).font(.subheadline)
                                Text(entry.lastError ?? "Unbekannter Fehler")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("FotoSync")
            .toolbar {
                Button {
                    showSettings = true
                } label: {
                    Image(systemName: "gearshape")
                }
            }
            .sheet(isPresented: $showSettings, onDismiss: {
                needsSetup = !SyncSettings.load().isComplete
                BackgroundSync.scheduleNightly()
            }) {
                SettingsView()
            }
            .onAppear {
                if needsSetup { showSettings = true }
            }
        }
    }

    @ViewBuilder
    private var statusHeader: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch sync.phase {
            case .idle:
                if let last = sync.lastSuccess {
                    Text("Zuletzt vollständig gesichert")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(last, format: .relative(presentation: .named))
                        .font(.title2.bold())
                } else {
                    Text("Noch keine vollständige Sicherung").font(.title3.bold())
                }
            case .scanning:
                ProgressView("Mediathek wird durchsucht …")
            case let .uploading(done, total):
                ProgressView(value: Double(done), total: Double(max(total, 1))) {
                    Text("\(done) von \(total) gesichert")
                }
            }
            if let message = sync.lastMessage {
                Text(message).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    private func startBackup() {
        Task {
            if !PhotoLibrary.isAuthorized {
                guard await PhotoLibrary.requestAuthorization() else { return }
            }
            // Bevorzugt als Sofortlauf mit Live-Aktivität; sonst im Vordergrund.
            if !BackgroundSync.startManual() {
                await SyncCoordinator.shared.run(trigger: .manual)
            }
        }
    }
}

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var settings = SyncSettings.load()
    @State private var password = Keychain.loadPassword() ?? ""
    @State private var testResult: String?
    @State private var testing = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Dein Name (Ordner auf dem NAS)", text: $settings.ownerName)
                        .textInputAutocapitalization(.words)
                } header: {
                    Text("Wer bist du?")
                } footer: {
                    Text("Fotos landen in \(settings.rootFolder)/\(settings.ownerName.isEmpty ? "Name" : settings.ownerName)/Jahr/Monat.")
                }

                Section("FRITZ!NAS") {
                    TextField("Adresse", text: $settings.host)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .keyboardType(.URL)
                    TextField("Freigabe", text: $settings.share)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("Fritzbox-Benutzer", text: $settings.username)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Passwort", text: $password)
                    TextField("Hauptordner", text: $settings.rootFolder)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button(testing ? "Teste …" : "Verbindung testen") {
                        testing = true
                        Task {
                            testResult = await SyncCoordinator.shared.testConnection(settings: settings, password: password)
                            testing = false
                        }
                    }
                    .disabled(testing)
                    if let testResult {
                        Text(testResult).font(.footnote)
                    }
                }

                Section {
                    Picker("Frühestens ab", selection: $settings.earliestHour) {
                        ForEach(0..<24, id: \.self) { hour in
                            Text(String(format: "%02d:00", hour)).tag(hour)
                        }
                    }
                    Toggle("Nur beim Laden", isOn: $settings.onlyWhileCharging)
                    Stepper(value: $settings.reminderDays, in: 0...14) {
                        Text(settings.reminderDays == 0 ? "Keine Erinnerung"
                             : "Erinnern nach \(settings.reminderDays) Tagen")
                    }
                } header: {
                    Text("Nachtlauf")
                } footer: {
                    Text("iOS startet den Nachtlauf frühestens zur gewählten Uhrzeit, oft etwas später.")
                }
            }
            .navigationTitle("Einstellungen")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") {
                        settings.save()
                        Keychain.savePassword(password)
                        dismiss()
                    }
                    .disabled(!settings.isComplete || password.isEmpty)
                }
            }
        }
    }
}
