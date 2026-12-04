import SwiftUI

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var settings = SyncSettings.load()
    @State private var password = Keychain.loadPassword() ?? ""
    @State private var test: ConnectionTest = .idle
    private let showsCancel: Bool
    private let onSave: (() -> Void)?

    init(showsCancel: Bool = true, onSave: (() -> Void)? = nil) {
        self.showsCancel = showsCancel
        self.onSave = onSave
    }

    enum ConnectionTest: Equatable {
        case idle, running, success(String), failure(String)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Vorname", text: $settings.ownerName)
                        .textInputAutocapitalization(.words)
                        .textContentType(.givenName)
                } header: {
                    Label("Wer bist du?", systemImage: "person.fill")
                } footer: {
                    Text("Deine Fotos landen im Ordner \(settings.rootFolder)/\(settings.ownerName.isEmpty ? "Name" : settings.ownerName)/Jahr/Monat. Jede Person braucht einen eigenen Namen. Später ändern legt einen neuen Ordner an.")
                }

                Section {
                    LabeledField("Adresse", text: $settings.host, prompt: "fritz.nas")
                    LabeledField("Freigabe", text: $settings.share, prompt: "FRITZ.NAS")
                    LabeledField("Benutzer", text: $settings.username, prompt: "Fritzbox-Benutzer")
                    LabeledContent("Passwort") {
                        SecureField("Passwort", text: $password)
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledField("Hauptordner", text: $settings.rootFolder, prompt: "Fotos")

                    Button {
                        runTest()
                    } label: {
                        HStack {
                            Label("Verbindung testen", systemImage: "network")
                            Spacer()
                            testBadge
                        }
                    }
                    .disabled(test == .running || settings.host.isEmpty || settings.username.isEmpty)
                } header: {
                    Label("FRITZ!NAS", systemImage: "externaldrive.fill.badge.wifi")
                } footer: {
                    testFooter
                }

                Section {
                    Picker("Frühestens ab", selection: $settings.earliestHour) {
                        ForEach(0..<24, id: \.self) { hour in
                            Text(String(format: "%02d:00 Uhr", hour)).tag(hour)
                        }
                    }
                    Toggle("Nur beim Laden", isOn: $settings.onlyWhileCharging)
                    Stepper(value: $settings.reminderDays, in: 0...14) {
                        LabeledContent("Erinnerung",
                                       value: settings.reminderDays == 0 ? "Aus" : "nach \(settings.reminderDays) Tagen")
                    }
                } header: {
                    Label("Nachtlauf", systemImage: "moon.stars.fill")
                } footer: {
                    Text("iOS startet die Sicherung frühestens zur gewählten Uhrzeit, wenn das iPhone im WLAN ist. Die App nicht aus der App-Übersicht wegwischen, sonst lässt iOS den Nachtlauf aus.")
                }

                AboutSection()
            }
            .navigationTitle("Einstellungen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if showsCancel {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Abbrechen") { dismiss() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    // "Speichern", nicht "Sichern": "sichern" heisst in dieser App "Backup machen".
                    Button("Speichern") {
                        guard Keychain.savePassword(password) else {
                            test = .failure("Das Passwort konnte nicht sicher gespeichert werden. Bitte erneut versuchen.")
                            return
                        }
                        settings.save()
                        if settings.reminderDays > 0 { Reminders.requestPermission() }
                        onSave?()
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(!settings.isComplete || password.isEmpty)
                }
            }
        }
    }

    @ViewBuilder
    private var testBadge: some View {
        switch test {
        case .idle: EmptyView()
        case .running: ProgressView()
        case .success: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failure: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
        }
    }

    @ViewBuilder
    private var testFooter: some View {
        switch test {
        case .success(let text): Text(text).foregroundStyle(.green)
        case .failure(let text): Text(text).foregroundStyle(.red)
        default: Text("Benutzer und Passwort legst du in der Fritzbox unter System > FRITZ!Box-Benutzer an, mit Zugang zu NAS-Inhalten.")
        }
    }

    private func runTest() {
        test = .running
        Task {
            let result = await SyncCoordinator.shared.testConnection(settings: settings.normalized(), password: password)
            test = result.success ? .success(result.message) : .failure(result.message)
        }
    }
}

private struct LabeledField: View {
    let title: String
    @Binding var text: String
    let prompt: String

    init(_ title: String, text: Binding<String>, prompt: String) {
        self.title = title
        self._text = text
        self.prompt = prompt
    }

    var body: some View {
        LabeledContent(title) {
            TextField(prompt, text: $text)
                .multilineTextAlignment(.trailing)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        }
    }
}
