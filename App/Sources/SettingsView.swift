import FotoSyncCore
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var settings = SyncSettings.load()
    @State private var password = Keychain.loadPassword() ?? ""
    @State private var test: ConnectionTest = .idle
    @State private var showSpeedChoice = false
    @State private var folderBrowser: SMBRemoteStorage?
    @State private var folders = FolderSources.load()
    @State private var showFolderImporter = false
    @State private var folderError: String?
    private let showsCancel: Bool
    private let onSave: (() -> Void)?

    init(showsCancel: Bool = true, onSave: (() -> Void)? = nil) {
        self.showsCancel = showsCancel
        self.onSave = onSave
    }

    /// Beispiel für den aktuellen Monat, z. B. "2027/Mär2027".
    static func example(_ style: MonthFolderStyle, date: Date = Date()) -> String {
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: date)
        let year = String(c.year ?? 2027)
        return year + "/" + MonthNames.folder(month: c.month ?? 1, year: year, style: style, language: AppLanguage.code)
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
                    Picker(selection: $settings.monthFolderStyle) {
                        ForEach(MonthFolderStyle.allCases, id: \.self) { style in
                            Text(Self.example(style)).tag(style)
                        }
                    } label: {
                        Label("Monatsordner", systemImage: "calendar")
                    }
                    Picker(selection: $settings.fileNameStyle) {
                        ForEach(FileNameStyle.allCases, id: \.self) { style in
                            Text(verbatim: style.example).tag(style)
                        }
                    } label: {
                        Label("Dateinamen", systemImage: "textformat")
                    }
                    .pickerStyle(.navigationLink)
                } header: {
                    Label("Wer bist du?", systemImage: "person.fill")
                } footer: {
                    Text("Deine Fotos landen im Ordner \(settings.rootFolder)/\(settings.ownerName.isEmpty ? "Name" : settings.ownerName)/\(Self.example(settings.monthFolderStyle)). Jede Person braucht einen eigenen Namen. Name, Hauptordner, Monatsordner oder Dateinamen später ändern gilt nur für neu hinzukommende Fotos; bereits gesicherte bleiben, wo sie sind, und werden nicht doppelt hochgeladen.")
                }

                Section {
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    } label: {
                        LabeledContent {
                            Text(AppLanguage.displayName)
                        } label: {
                            Label("Sprache", systemImage: "globe")
                        }
                    }
                } footer: {
                    Text("Die Sprache stellst du in den iOS-Einstellungen von Picture Nest ein. Sie gilt auch für die Namen der Monatsordner.")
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
                    Toggle("Verschlüsselt übertragen", isOn: $settings.encryptTransfer)
                    Button {
                        openFolderBrowser()
                    } label: {
                        Label("Ordner auf dem NAS wählen …", systemImage: "folder.badge.gearshape")
                    }
                    .disabled(settings.host.isEmpty || settings.username.isEmpty || password.isEmpty)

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
                    if let space = NASSpaceMonitor.load() {
                        NASSpaceRow(info: space)
                    }
                } header: {
                    Label("FRITZ!NAS", systemImage: "externaldrive.fill.badge.wifi")
                } footer: {
                    testFooter
                }

                Section {
                    Picker(selection: $settings.photoRange) {
                        ForEach(PhotoRange.allCases, id: \.self) { range in
                            Text(range.title).tag(range)
                        }
                    } label: {
                        Label("Fotos und Videos (Originale)", systemImage: "photo.on.rectangle")
                    }
                    NavigationLink {
                        PhotoFilterView(filter: $settings.photoFilter)
                    } label: {
                        LabeledContent {
                            Text(PhotoFilterView.summary(settings.photoFilter))
                        } label: {
                            Label("Alben und Filter", systemImage: "line.3.horizontal.decrease.circle")
                        }
                    }
                    Toggle(isOn: $settings.includeLiveVideos) {
                        Label("Live-Photo-Videos", systemImage: "livephoto")
                    }
                    Toggle(isOn: $settings.includeEdits) {
                        Label("Bearbeitete Fassungen", systemImage: "slider.horizontal.3")
                    }
                    Toggle(isOn: Binding(get: { settings.includeContacts }, set: setContacts)) {
                        Label("Kontakte (vCard)", systemImage: "person.crop.circle")
                    }
                    ForEach(folders) { folder in
                        Label(folder.name, systemImage: "folder.fill")
                    }
                    .onDelete { offsets in
                        for i in offsets { FolderSources.remove(folders[i]) }
                        folders = FolderSources.load()
                    }
                    Button {
                        showFolderImporter = true
                    } label: {
                        Label("Ordner aus der Dateien-App hinzufügen …", systemImage: "folder.badge.plus")
                    }
                } header: {
                    Label("Was wird gesichert", systemImage: "checklist")
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        if let folderError { Text(folderError).foregroundStyle(.red) }
                        if settings.photoRange != .all {
                            Text("Gesichert werden nur Fotos und Videos, die in diesem Zeitraum vor der jeweiligen Sicherung aufgenommen wurden. Ältere, noch nicht gesicherte fallen aus der Warteschlange. Einzelne Fotos kannst du auf der Startseite mit „Fotos auswählen“ trotzdem sichern.")
                        }
                        Text("Ordner, z. B. „Downloads“ oder Ordner in iCloud Drive, landen unter \(settings.rootFolder)/\(settings.ownerName.isEmpty ? String(localized: "Name") : settings.ownerName)/\(FolderNames.files(AppLanguage.code)), Kontakte unter …/\(FolderNames.contacts(AppLanguage.code)). Zum Entfernen eines Ordners nach links wischen.")
                        Text("Nicht möglich, weil iOS es keiner App erlaubt: Chats von WhatsApp und Nachrichten, Daten anderer Apps, Kalender, Notizen und Einstellungen. WhatsApp-Chats sichert WhatsApp selbst in iCloud, den Rest das iCloud-Backup des iPhones.")
                    }
                }

                Section {
                    Picker("Sichern", selection: $settings.scheduleKind) {
                        Text("Alle … Tage").tag(SyncSettings.ScheduleKind.days)
                        Text("An Wochentagen").tag(SyncSettings.ScheduleKind.weekdays)
                        Text("Alle … Monate").tag(SyncSettings.ScheduleKind.months)
                    }
                    switch settings.scheduleKind {
                    case .days:
                        Picker("Wie oft", selection: $settings.intervalDays) {
                            ForEach(BackupSchedule.dayChoices, id: \.self) { n in
                                Text(n == 1 ? String(localized: "Jede Nacht") : String(localized: "Alle \(n) Tage")).tag(n)
                            }
                        }
                    case .months:
                        Picker("Wie oft", selection: $settings.intervalMonths) {
                            ForEach(BackupSchedule.monthChoices, id: \.self) { n in
                                Text(n == 1 ? String(localized: "Jeden Monat") : String(localized: "Alle \(n) Monate")).tag(n)
                            }
                        }
                    case .weekdays:
                        WeekdayPicker(selection: $settings.weekdays)
                    }
                    Picker("Frühestens ab", selection: $settings.earliestHour) {
                        ForEach(0..<24, id: \.self) { hour in
                            Text(SyncSettings.hourText(hour)).tag(hour)
                        }
                    }
                    Toggle("Nur beim Laden", isOn: $settings.onlyWhileCharging)
                    Toggle("Meldung am Morgen", isOn: $settings.morningReport)
                    Toggle("Bildschirm an bei „Jetzt sichern“", isOn: $settings.keepScreenOnDuringBackup)
                    Stepper(value: $settings.reminderDays, in: 0...14) {
                        LabeledContent("Erinnerung",
                                       value: settings.reminderDays == 0 ? String(localized: "Aus") : String(localized: "\(settings.reminderDays) Tage nach Fälligkeit"))
                    }
                } header: {
                    Label("Automatische Sicherung", systemImage: "moon.stars.fill")
                } footer: {
                    let next = settings.nextEarliestStart().formatted(.dateTime.weekday(.wide).day().month(.wide).hour().minute())
                    if settings.onlyWhileCharging {
                        Text("Nächste Sicherung frühestens \(next). Den genauen Zeitpunkt wählt iOS, wenn das iPhone im WLAN ist und lädt. Klappt es in einer Nacht nicht, versucht Picture Nest es in der nächsten wieder. Die App nicht aus der App-Übersicht wegwischen, sonst lässt iOS die Sicherung aus.")
                    } else {
                        Text("Nächste Sicherung frühestens \(next). Den genauen Zeitpunkt wählt iOS, wenn das iPhone im WLAN ist. Klappt es in einer Nacht nicht, versucht Picture Nest es in der nächsten wieder. Die App nicht aus der App-Übersicht wegwischen, sonst lässt iOS die Sicherung aus.")
                    }
                }

                HomeArrivalSection()

                AwaySyncSection(settings: $settings)

                Section {
                    NavigationLink {
                        FritzBoxGuideView()
                    } label: {
                        Label("Anleitung: FRITZ!Box einrichten", systemImage: "book.pages")
                    }
                    NavigationLink {
                        let s = settings.normalized()
                        SetupShareView(link: SetupLink(host: s.host, share: s.share, rootFolder: s.rootFolder,
                                                       monthStyle: s.monthFolderStyle, encrypt: s.encryptTransfer))
                    } label: {
                        Label("Einrichtung an Familie weitergeben", systemImage: "qrcode")
                    }
                    .disabled(settings.host.isEmpty || settings.share.isEmpty || settings.addressProblem != nil)
                    NavigationLink {
                        BackupControlView()
                    } label: {
                        Label("Prüfen und Verlauf", systemImage: "checkmark.shield")
                    }
                    NavigationLink {
                        FamilyView()
                    } label: {
                        Label("Familienübersicht", systemImage: "person.3.fill")
                    }
                    NavigationLink {
                        SecondTargetView(settings: $settings)
                    } label: {
                        LabeledContent {
                            Text(settings.secondEnabled ? (settings.secondHost.isEmpty ? String(localized: "Ein") : settings.secondHost) : String(localized: "Aus"))
                        } label: {
                            Label("Zweites Sicherungsziel", systemImage: "externaldrive.badge.plus")
                        }
                    }
                    NavigationLink {
                        ShortcutsGuideView()
                    } label: {
                        Label("Kurzbefehle, Siri und Kontrollzentrum", systemImage: "square.grid.2x2")
                    }
                }

                LicenseSection()

                AboutSection()
            }
            .alert("Sicher oder schnell?", isPresented: $showSpeedChoice) {
                Button("Schnell (ohne Verschlüsselung)") { settings.encryptTransfer = false }
                Button("Sicher (verschlüsselt lassen)", role: .cancel) { settings.encryptTransfer = true }
            } message: {
                if let c = SyncCoordinator.shared.speedComparison {
                    Text(EncryptionChoice.explanation(speed: c.encrypted, plain: c.plain)
                         + "\n\n" + String(localized: "Die Wahl gilt, sobald du „Speichern“ tippst."))
                }
            }
            .navigationTitle("Einstellungen")
            .navigationBarTitleDisplayMode(.inline)
            .fileImporter(isPresented: $showFolderImporter, allowedContentTypes: [.folder]) { result in
                switch result {
                case .success(let url):
                    do {
                        _ = try FolderSources.add(url)
                        folders = FolderSources.load()
                        folderError = nil
                    } catch {
                        folderError = String(localized: "Ordner konnte nicht hinzugefügt werden: \(error.localizedDescription)")
                    }
                case .failure(let error):
                    folderError = String(localized: "Ordner konnte nicht geöffnet werden: \(error.localizedDescription)")
                }
            }
            .sheet(item: $folderBrowser) { storage in
                NASFolderPicker(storage: storage, shareName: settings.normalized().share) { folder in
                    settings.rootFolder = folder
                }
            }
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
                            test = .failure(String(localized: "Das Passwort konnte nicht sicher gespeichert werden. Bitte erneut versuchen."))
                            return
                        }
                        settings.save()
                        if settings.reminderDays > 0 || settings.morningReport { Reminders.requestPermission() }
                        MorningReportScheduler.scheduleMissedNotice(settings: settings.normalized())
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
        default:
            if !settings.host.isEmpty, let problem = settings.addressProblem {
                Text(problem).foregroundStyle(.red)
            } else {
                Text("Benutzer und Passwort legst du in der Fritzbox unter System > FRITZ!Box-Benutzer an, mit Zugang zu NAS-Inhalten. Schritt für Schritt: siehe „Anleitung: FRITZ!Box einrichten“ unten.\n\n„Verschlüsselt übertragen“ aus: deutlich schneller, weil die FRITZ!Box nicht entschlüsseln muss. Im eigenen WLAN (WPA2/WPA3) ist die Verbindung trotzdem geschützt; nur Geräte in deinem Heimnetz könnten mitlesen.")
            }
        }
    }

    /// Kontakte einschalten fragt zuerst nach der Erlaubnis.
    private func setContacts(_ on: Bool) {
        guard on else { settings.includeContacts = false; return }
        Task {
            let granted = ContactsBackup.isAuthorized ? true : await ContactsBackup.requestAccess()
            settings.includeContacts = granted
            folderError = granted ? nil : String(localized: "Ohne Zugriff auf die Kontakte geht das nicht. Erlauben in den iOS-Einstellungen unter Picture Nest > Kontakte.")
        }
    }

    private func openFolderBrowser() {
        let s = settings.normalized()
        folderBrowser = SMBRemoteStorage(config: s.storageConfig(password: password))
    }

    private func runTest() {
        test = .running
        Task {
            let result = await SyncCoordinator.shared.testConnection(settings: settings.normalized(), password: password)
            test = result.success ? .success(result.message) : .failure(result.message)
            // Unverschlüsselt deutlich schneller: selbst wählen lassen.
            if result.success, settings.encryptTransfer, SyncCoordinator.shared.speedComparison != nil {
                showSpeedChoice = true
            }
        }
    }
}

struct LabeledField: View {
    let title: LocalizedStringKey
    @Binding var text: String
    let prompt: LocalizedStringKey

    init(_ title: LocalizedStringKey, text: Binding<String>, prompt: LocalizedStringKey) {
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

/// Wochentage zum Antippen, Montag zuerst. Mindestens ein Tag bleibt gewählt.
private struct WeekdayPicker: View {
    @Binding var selection: Set<Int>

    var body: some View {
        HStack(spacing: 6) {
            ForEach(SyncSettings.weekdayOrder, id: \.self) { day in
                let isOn = selection.contains(day)
                Button {
                    if isOn {
                        if selection.count > 1 { selection.remove(day) }
                    } else {
                        selection.insert(day)
                    }
                } label: {
                    Text(SyncSettings.weekdaySymbol(day))
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .foregroundStyle(isOn ? Color.white : Color.primary)
                        .background(isOn ? Color.accentColor : Color.secondary.opacity(0.15),
                                    in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(SyncSettings.weekdaySymbol(day))
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(.vertical, 4)
    }
}

/// Für `.sheet(item:)`: jede Ordnerwahl ist eine eigene Verbindung.
extension SMBRemoteStorage: Identifiable {
    nonisolated var id: ObjectIdentifier { ObjectIdentifier(self) }
}
