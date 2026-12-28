import FotoSyncCore
import PhotosUI
import SwiftUI

struct ContentView: View {
    @State private var showSettings = false
    @State private var showOnboarding = !SyncSettings.load().isComplete
    @State private var showErrors = SyncCoordinator.Demo.screen == "errors"
    @State private var showAwakeScreen = false
    /// Vorführmodus `-demoScreen control`: gleich „Prüfen und Verlauf“ zeigen (Bildschirmfotos).
    @State private var showControl = SyncCoordinator.Demo.screen == "control"
    /// Vorführmodus `-demoScreen timetravel`: gleich die Zeitreise zeigen (Bildschirmfotos).
    @State private var showTimeTravel = SyncCoordinator.Demo.screen == "timetravel"
    /// Vorführmodus `-demoScreen cleanup`: gleich „Aufräumen“ zeigen (Bildschirmfotos).
    @State private var showCleanup = ["cleanup", "cleanup-duplicates"].contains(SyncCoordinator.Demo.screen)
    @State private var pickedItems: [PhotosPickerItem] = []
    @State private var transferRevision = 0
    @State private var photoRange = SyncSettings.load().photoRange
    /// Neu zeichnen, wenn man aus den iOS-Einstellungen zurückkommt (Fotozugriff geändert).
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private var sync: SyncCoordinator { SyncCoordinator.shared }
    private var timeTravel: TimeTravelModel { TimeTravelModel.shared }

    /// Grundstimmung der Startseite (Farben von Hintergrund und Ring).
    private var mood: NestMood {
        if sync.isRunning { return .working }
        if sync.stats.failed > 0 { return .attention }
        if sync.stats.done + sync.stats.pending == 0 { return .fresh }
        if sync.stats.pending > 0 { return .working }
        return .safe
    }

    /// Neueste gesicherte Fotos; im Vorführmodus gezeichnete Platzhalter.
    private var safeInNest: (ids: [String], demo: Bool) {
        if SyncCoordinator.Demo.isActive {
            return (sync.stats.done > 0 ? (0..<8).map { "demo-\($0)" } : [], true)
        }
        return (sync.recentlySaved, false)
    }

    var body: some View {
        // Die Begrüssung ersetzt die Startseite, statt über ihr zu liegen: zwei Vollbild-
        // Ansichten am selben Ort (Begrüssung und Wach-Modus) liessen „Los geht's“ hängen.
        if showOnboarding {
            OnboardingView {
                showOnboarding = false
                BackgroundSync.scheduleNightly()
            }
        } else {
            home
        }
    }

    private var home: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    // Ohne Fotozugriff geht nichts: diese Karte ganz oben, bis der Zugriff da ist.
                    if !SyncCoordinator.Demo.isActive && !PhotoLibrary.isAuthorized && scenePhase == .active {
                        photoAccessCard
                    }
                    LicenseCard()
                    StatusHero(sync: sync, mood: mood)
                    statPanel
                    if !SyncCoordinator.Demo.isActive, let space = NASSpaceMonitor.load() {
                        // Freier Platz auf dem NAS (nach jeder Sicherung gemessen).
                        NASSpaceRow(info: space)
                            .padding(16)
                            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                    }
                    backupButton
                    if !safeInNest.ids.isEmpty {
                        SafeInNestStrip(identifiers: safeInNest.ids, demo: safeInNest.demo)
                    }
                    if !timeTravel.years.isEmpty {
                        NavigationLink {
                            TimeTravelView()
                        } label: {
                            TimeTravelCard(years: timeTravel.years, completeCount: timeTravel.completeCount)
                        }
                        .buttonStyle(.plain)
                    }
                    TransferModeCard()
                        .id(transferRevision) // nach Einstellungen/Popup neu laden
                    NightlyCard(settings: SyncSettings.load())
                    quickActions
                    if !BackgroundSync.backgroundTasksUsable {
                        backgroundHintCard
                    }
                    if PhotoLibrary.isLimited {
                        limitedAccessCard
                    }
                    if !sync.recentErrors.isEmpty {
                        errorCard
                    }
                    ForEach(sync.folderProblems, id: \.self) { problem in
                        Card {
                            Label(problem, systemImage: "folder.badge.questionmark")
                                .font(.caption)
                                .foregroundStyle(Theme.warning)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 24)
            }
            .background {
                // Im Vorführmodus still: der Simulator im CI zeichnet ohne Grafikkarte, eine
                // Dauer-Animation verhindert dort die Bildschirmfotos.
                NestBackdrop(mood: mood, animated: sync.isRunning && !SyncCoordinator.Demo.isActive)
            }
            .navigationTitle("Picture Nest")
            .navigationDestination(isPresented: $showControl) { BackupControlView() }
            .navigationDestination(isPresented: $showCleanup) {
                if SyncCoordinator.Demo.screen == "cleanup-duplicates" { CleanupDuplicatesDemo() } else { CleanupView() }
            }
            .modifier(NASChangePrompt(revision: transferRevision))
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showControl = true
                    } label: {
                        Image(systemName: "checkmark.shield")
                    }
                    .accessibilityLabel("Prüfen und Verlauf")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("Einstellungen")
                }
            }
            .sheet(isPresented: $showSettings, onDismiss: {
                photoRange = SyncSettings.load().photoRange
                transferRevision += 1
                BackgroundSync.scheduleNightly()
            }) {
                SettingsView()
            }
            .task {
                // Noch nie gefragt (z. B. kam die Frage in der Begrüssung nicht): beim Öffnen
                // der Startseite gleich die iOS-Frage zeigen, nicht erst auf einen Knopfdruck.
                guard !SyncCoordinator.Demo.isActive, PhotoLibrary.isUndetermined else { return }
                try? await Task.sleep(for: .seconds(0.8))
                guard PhotoLibrary.isUndetermined, UIApplication.shared.applicationState == .active else { return }
                await PhotoAccess.requestOrOpenSettings()
            }
            .task {
                // Vorführmodus: Einstellungen erst nach dem ersten Bild öffnen, sonst geht
                // das Blatt beim Start verloren.
                guard SyncCoordinator.Demo.screen == "settings" else { return }
                try? await Task.sleep(for: .seconds(1))
                showSettings = true
            }
            .sheet(isPresented: Binding(get: { License.shared.showPaywall },
                                        set: { License.shared.showPaywall = $0 }),
                   onDismiss: { License.shared.backupRequested = false }) {
                NavigationStack {
                    PaywallView()
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Schliessen", systemImage: "xmark") { License.shared.showPaywall = false }
                            }
                        }
                }
            }
            .task {
                // Eingerichtet, aber Testphase noch nicht gestartet: gleich anbieten, sonst
                // würde nachts nichts gesichert.
                try? await Task.sleep(for: .seconds(1.2))
                await License.shared.refresh()
                guard License.shared.state == .notStarted, !showSettings,
                      SyncCoordinator.Demo.isActive || !PhotoLibrary.isUndetermined else { return }
                License.shared.showPaywall = true
            }
            .alert("Schneller sichern?", isPresented: Binding(
                get: { sync.offerFasterTransfer != nil },
                set: { if !$0 { sync.offerFasterTransfer = nil } })) {
                Button("Schnell (ohne Verschlüsselung)") {
                    SpeedChoice.chooseFast(restart: true)
                    transferRevision += 1
                }
                Button("Sicher (verschlüsselt lassen)", role: .cancel) {}
            } message: {
                Text(EncryptionChoice.explanation(speed: sync.offerFasterTransfer ?? 0))
            }
            .onChange(of: sync.isRunning) { _, running in
                ManualBackup.updateIdleTimer()
                if !running {
                    showAwakeScreen = false
                    Task { await timeTravel.refresh(force: true) }
                }
            }
            .task { await timeTravel.refresh() }
            .navigationDestination(isPresented: $showTimeTravel) {
                TimeTravelView()
            }
            .fullScreenCover(isPresented: $showAwakeScreen) {
                AwakeScreen(sync: sync) { showAwakeScreen = false }
            }
        }
    }

    // MARK: - Bausteine

    /// Die drei Zahlen in einer Glasleiste.
    private var statPanel: some View {
        HStack(spacing: 0) {
            StatTile(value: sync.stats.done, label: String(localized: "Gesichert"),
                     symbol: "checkmark.circle.fill", tint: Theme.success)
            Divider().frame(height: 40)
            StatTile(value: sync.stats.pending + sync.stats.uploading, label: String(localized: "Offen"),
                     symbol: "clock.fill", tint: Theme.accent)
            Divider().frame(height: 40)
            StatTile(value: sync.stats.failed, label: String(localized: "Fehler"),
                     symbol: "exclamationmark.triangle.fill",
                     tint: sync.stats.failed > 0 ? Theme.warning : .secondary)
        }
        .padding(.vertical, 14)
        .padding(.horizontal, 4)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
    }

    /// „Speicher freigeben“ und „Wiederherstellen“ als zwei grosse Kacheln
    /// (bei sehr grosser Schrift untereinander), darunter „Aufräumen“.
    private var quickActions: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 12))
            : AnyLayout(HStackLayout(spacing: 12))
        return VStack(spacing: 12) {
            layout {
                NavigationLink {
                    SpaceSaverView()
                } label: {
                    ActionTile(symbol: "externaldrive.badge.checkmark", tint: .teal,
                               title: String(localized: "Speicher freigeben"),
                               detail: String(localized: "Gesicherte Fotos und Videos vom iPhone löschen oder verkleinern"))
                }
                NavigationLink {
                    RestoreView()
                } label: {
                    ActionTile(symbol: "arrow.down.to.line", tint: .indigo,
                               title: String(localized: "Wiederherstellen"),
                               detail: String(localized: "Fotos und Videos vom NAS zurück aufs iPhone holen"))
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            NavigationLink {
                CleanupView()
            } label: {
                ActionTile(symbol: "sparkles", tint: .orange,
                           title: String(localized: "Aufräumen"),
                           detail: String(localized: "Doppelte und ähnliche Fotos, Bildschirmfotos und grosse Videos finden"))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .buttonStyle(.plain)
        .disabled(sync.isRunning)
        .opacity(sync.isRunning ? 0.55 : 1)
    }

    @ViewBuilder
    private var backupButton: some View {
        if sync.isRunning {
            // Wach-Modus als Hauptaktion: so läuft eine grosse Sicherung sicher durch.
            // Anhalten: offene Dateien bleiben in der Warteschlange, beim nächsten Mal geht es weiter.
            HStack(spacing: 12) {
                Button {
                    showAwakeScreen = true
                } label: {
                    Label("Wach-Modus", systemImage: "moon.stars.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.glassProminent)
                .tint(.indigo)

                Button(role: .destructive) {
                    sync.stopRun()
                } label: {
                    Label(sync.isStopping ? "Hält an …" : "Anhalten", systemImage: "stop.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.glass)
                .tint(.red)
                .disabled(sync.isStopping)
            }
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .sensoryFeedback(.impact(weight: .light), trigger: showAwakeScreen)

            Text("Wach-Modus: Der Bildschirm wird dunkel, das iPhone sperrt nicht und die Sicherung läuft durch. Ideal über Nacht am Ladegerät.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 8)
        } else {
            Button {
                startBackup()
            } label: {
                Label("Jetzt sichern", systemImage: "arrow.up.circle.fill")
                    .font(.title3.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.extraLarge)
            .sensoryFeedback(.success, trigger: sync.isRunning)

            selectionRow
        }
    }

    /// Zeitraum der Sicherung und einzelne Fotos von Hand auswählen.
    private var selectionRow: some View {
        HStack(spacing: 12) {
            Menu {
                Picker("Zeitraum", selection: Binding(get: { photoRange }, set: setPhotoRange)) {
                    ForEach(PhotoRange.allCases, id: \.self) { range in
                        Text(range.title).tag(range)
                    }
                }
            } label: {
                Label(photoRange.title, systemImage: "calendar")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            }
            .menuStyle(.button)
            .accessibilityLabel("Zeitraum: \(photoRange.title)")

            PhotosPicker(selection: $pickedItems, maxSelectionCount: nil, selectionBehavior: .ordered,
                         matching: .any(of: [.images, .videos, .livePhotos]),
                         preferredItemEncoding: .current, photoLibrary: .shared()) {
                Label("Fotos auswählen", systemImage: "checkmark.circle")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            }
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .onChange(of: pickedItems) { _, items in
            let ids = items.compactMap(\.itemIdentifier)
            guard !items.isEmpty else { return }
            pickedItems = []
            Task {
                if !PhotoLibrary.isAuthorized {
                    guard await PhotoAccess.requestOrOpenSettings() else {
                        sync.show(message: String(localized: "Ohne Zugriff auf deine Fotos kann Picture Nest nichts sichern."))
                        return
                    }
                }
                await sync.backUpPicked(ids)
            }
        }
    }

    private func setPhotoRange(_ range: PhotoRange) {
        photoRange = range
        var settings = SyncSettings.load()
        settings.photoRange = range
        settings.save()
        sync.show(message: range == .all
            ? String(localized: "Es werden alle Fotos gesichert.")
            : String(localized: "Gesichert werden nur noch Fotos von: \(range.title)."))
    }

    /// Testversion mit geänderter Bundle-ID: iOS lässt keine Hintergrund-Aufgaben zu.
    private var backgroundHintCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                Label("Sicherung nur bei offener App", systemImage: "iphone.slash")
                    .font(.subheadline.weight(.semibold))
                Text("Diese Installation hat eine geänderte App-Kennung (\(Bundle.main.bundleIdentifier ?? "?")). Deshalb lässt iOS Picture Nest nicht im Hintergrund oder nachts sichern. Für grosse Sicherungen die App offen lassen, der Bildschirm bleibt dabei an. Am besten am Ladegerät.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Hinweis bei „Ausgewählte Fotos“: gesichert wird nur, was freigegeben ist.
    /// Kein Fotozugriff: direkt hier erlauben (iOS fragt) oder in die iOS-Einstellungen springen.
    private var photoAccessCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Label("Kein Zugriff auf deine Fotos", systemImage: "photo.badge.exclamationmark")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.warning)
                Text(PhotoLibrary.isUndetermined
                     ? String(localized: "Damit Picture Nest deine Fotos sichern kann, braucht es den Zugriff. Tippe auf „Zugriff erlauben“ und wähle „Voller Zugriff“.")
                     : String(localized: "Der Zugriff wurde abgelehnt. In den iOS-Einstellungen unter Fotos „Voller Zugriff“ wählen, dann hierher zurückkommen."))
                    .font(.caption).foregroundStyle(.secondary)
                if PhotoLibrary.isUndetermined && PhotoAccess.state.promptMissing {
                    Text("iOS hat die Frage nicht angezeigt. In den iOS-Einstellungen lässt sich das nicht ändern (dort steht nur „Privater Zugriff“), die Frage muss aus Picture Nest kommen. So geht's: Picture Nest in der App-Übersicht nach oben wegwischen, neu öffnen und nochmals „Zugriff erlauben“ tippen. Hilft das nicht: iPhone neu starten. Als letzte Möglichkeit Picture Nest löschen und neu installieren (die NAS-Einstellungen musst du dann neu eintragen).")
                        .font(.caption)
                        .foregroundStyle(Theme.warning)
                }
                Button {
                    Task { await PhotoAccess.requestOrOpenSettings() }
                } label: {
                    Label(PhotoLibrary.isUndetermined ? String(localized: "Zugriff erlauben") : String(localized: "iOS-Einstellungen öffnen"),
                          systemImage: "hand.raised.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.warning)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var limitedAccessCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                Label("Nur ausgewählte Fotos freigegeben", systemImage: "photo.badge.exclamationmark")
                    .font(.subheadline.weight(.semibold))
                Text("Picture Nest sichert nur die Fotos, die du freigegeben hast. Für eine vollständige Sicherung in den iOS-Einstellungen unter Picture Nest > Fotos „Voller Zugriff“ wählen.")
                    .font(.caption).foregroundStyle(.secondary)
                Button(String(localized: "iOS-Einstellungen öffnen")) {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .font(.caption.weight(.semibold))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var errorCard: some View {
        Card {
            DisclosureGroup(isExpanded: $showErrors) {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(sync.recentErrors, id: \.asset.id) { entry in
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: Self.symbol(for: entry.asset))
                                .foregroundStyle(.secondary)
                                .frame(width: 20)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.asset.originalFilename).font(.subheadline.weight(.medium))
                                Text(entry.lastError.map(ErrorText.readable) ?? String(localized: "Unbekannter Fehler"))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Text("Diese Dateien werden automatisch erneut versucht.")
                        .font(.caption).foregroundStyle(.secondary)
                    ReportProblemButton(context: sync.reportSummary) {
                        Label("Fehlerbericht senden", systemImage: "envelope")
                            .font(.caption.weight(.semibold))
                    }
                }
                .padding(.top, 8)
            } label: {
                Label(sync.recentErrors.count == 1 ? "1 Datei mit Fehler" : "\(sync.recentErrors.count) Dateien mit Fehlern", systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.warning)
            }
            .tint(.secondary)
        }
    }

    private static func symbol(for asset: AssetDescriptor) -> String {
        switch asset.kind {
        case .file: return "doc.fill"
        case .contacts: return "person.crop.circle.fill"
        case .photo:
            let name = asset.originalFilename.uppercased()
            return name.hasSuffix(".MOV") || name.hasSuffix(".MP4") ? "video.fill" : "photo.fill"
        }
    }

    private func startBackup() {
        ManualBackup.start()
    }
}

/// „Jetzt sichern“: startet den Lauf und hält ihn so lange am Leben, wie iOS es erlaubt.
///
/// - Im Vordergrund läuft er beliebig lange; auf Wunsch bleibt der Bildschirm dabei an,
///   damit das iPhone nicht sperrt.
/// - Im Hintergrund läuft er weiter, solange iOS den Sofortlauf (Live-Aktivität) erlaubt,
///   sonst noch ca. 30 Sekunden.
/// - Beendet iOS ihn, geht es beim nächsten Öffnen der App automatisch weiter.
@MainActor
enum ManualBackup {
    static func start() {
        Task {
            let sync = SyncCoordinator.shared
            guard await License.shared.allowsBackup() else {
                if let message = License.shared.blockedMessage { sync.show(message: message) }
                License.shared.backupRequested = true
                License.shared.showPaywall = true
                return
            }
            if !PhotoLibrary.isAuthorized {
                guard await PhotoAccess.requestOrOpenSettings() else {
                    sync.show(message: PhotoLibrary.isUndetermined
                        ? String(localized: "Ohne Zugriff auf deine Fotos kann Picture Nest nichts sichern. Tippe auf „Zugriff erlauben“ und wähle „Voller Zugriff“.")
                        : String(localized: "Ohne Zugriff auf deine Fotos kann Picture Nest nichts sichern. Tippe auf „iOS-Einstellungen öffnen“ und wähle bei Fotos „Voller Zugriff“."))
                    return
                }
            }
            sync.resumeWhenActive = false
            let work = sync.startManualRun()
            BackgroundSync.requestContinuedProcessing()
            LiveBackupActivity.startIfNeeded()

            let app = UIApplication.shared
            let holder = BackgroundTaskHolder()
            holder.id = app.beginBackgroundTask(withName: "Jetzt sichern") {
                if !sync.hasContinuedTask && sync.isRunning {
                    // Zeit im Hintergrund abgelaufen: sauber anhalten, beim Öffnen weiter.
                    holder.interrupted = true
                    sync.resumeWhenActive = true
                    sync.cancelManualRun()
                }
                holder.end()
            }
            _ = await work.value
            holder.end()
            if holder.interrupted {
                sync.show(message: String(localized: "iOS hat die Sicherung im Hintergrund angehalten. Sie geht automatisch weiter, sobald Picture Nest wieder offen ist."))
            }
        }
    }

    /// Beim Zurückkehren in die App: unterbrochenen Lauf fortsetzen.
    static func resumeIfNeeded() {
        let sync = SyncCoordinator.shared
        guard sync.resumeWhenActive, !sync.isRunning else { return }
        start()
    }

    /// Bildschirm anlassen, solange im Vordergrund gesichert wird (verhindert die Sperre).
    static func updateIdleTimer() {
        let keepOn = SyncSettings.load().keepScreenOnDuringBackup && SyncCoordinator.shared.isRunning
        UIApplication.shared.isIdleTimerDisabled = keepOn
    }
}

/// Fotozugriff: iOS fragen lassen; kam keine Frage oder wurde abgelehnt, die
/// iOS-Einstellungen von Picture Nest öffnen.
@MainActor
enum PhotoAccess {
    /// iOS hat die Frage nach dem Fotozugriff nicht angezeigt (Stand bleibt „nicht gefragt“).
    /// Die iOS-Einstellungen helfen dann nicht: Dort steht nur „Privater Zugriff“, bis die
    /// App gefragt hat. Die Startseite erklärt dann, was zu tun ist.
    static let state = PhotoAccessState()

    @discardableResult
    static func requestOrOpenSettings() async -> Bool {
        if PhotoLibrary.isAuthorized { return true }
        if PhotoLibrary.isUndetermined {
            if await PhotoLibrary.requestAuthorizationOnce() {
                state.promptMissing = false
                await SyncCoordinator.shared.refreshStats()
                return true
            }
            // Keine Frage erschienen: Einstellungen nicht öffnen, sondern erklären.
            if PhotoLibrary.isUndetermined {
                state.promptMissing = true
                return false
            }
        }
        if !PhotoLibrary.isAuthorized, let url = URL(string: UIApplication.openSettingsURLString) {
            await UIApplication.shared.open(url)
        }
        return PhotoLibrary.isAuthorized
    }
}

@MainActor
@Observable
final class PhotoAccessState {
    var promptMissing = false
}

/// Merkt sich die Kennung von `beginBackgroundTask`, damit sie genau einmal beendet wird.
@MainActor
private final class BackgroundTaskHolder {
    var id: UIBackgroundTaskIdentifier = .invalid
    /// iOS hat die Zeit im Hintergrund beendet.
    var interrupted = false

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

// MARK: - Statuskarte mit Fortschrittsring

private struct StatusHero: View {
    let sync: SyncCoordinator
    let mood: NestMood

    var body: some View {
        VStack(spacing: 16) {
            NestRing(fraction: fraction, mood: mood, isActive: sync.isRunning) {
                center
            }
            .padding(.top, 6)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Fortschritt")
            .accessibilityValue(ringAccessibilityValue)

            VStack(spacing: 6) {
                Text(headline)
                    .font(.system(.title, design: .rounded, weight: .bold))
                    .multilineTextAlignment(.center)
                    .contentTransition(.opacity)
                subline
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            if let message = sync.lastMessage, !sync.isRunning {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .glassEffect(.regular, in: Capsule())
            }
            if sync.lastRunFailed, !sync.isRunning {
                ReportProblemButton(context: sync.reportSummary) {
                    Label("Fehlerbericht senden", systemImage: "envelope")
                        .font(.caption.weight(.semibold))
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 4)
        .animation(.smooth, value: fraction)
        .animation(.smooth, value: headline)
    }

    private var fraction: Double {
        if let progress = sync.progress, sync.isRunning { return progress.fraction }
        if case let .uploading(done, total) = sync.phase, total > 0 {
            return Double(done) / Double(total)
        }
        return sync.savedFraction
    }

    private var ringAccessibilityValue: String {
        switch sync.phase {
        case .scanning: return String(localized: "Mediathek wird durchsucht")
        case let .uploading(done, total):
            var text = String(localized: "\(Int((fraction * 100).rounded(.down))) Prozent, \(done) von \(total) Dateien")
            if let remaining = sync.progress?.remainingSeconds { text += ", " + SpeedMemory.formatRemaining(remaining) }
            return text
        case .idle: return String(localized: "\(Int((fraction * 100).rounded(.down))) Prozent gesichert")
        }
    }

    private var allSaved: Bool {
        sync.stats.done > 0 && sync.stats.pending == 0 && sync.stats.failed == 0
    }

    @ViewBuilder
    private var center: some View {
        switch sync.phase {
        case .scanning:
            ProgressView().controlSize(.large)
        case let .uploading(done, total):
            VStack(spacing: 2) {
                Text("\(Int((fraction * 100).rounded(.down))) %")
                    .font(.system(size: 46, weight: .bold, design: .rounded))
                    .contentTransition(.numericText(value: fraction))
                Text("\(done.formatted()) von \(total.formatted())")
                    .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    .contentTransition(.numericText(value: Double(done)))
            }
        case .idle:
            if allSaved {
                Image(systemName: "checkmark")
                    .font(.system(size: 62, weight: .bold, design: .rounded))
                    .foregroundStyle(LinearGradient(colors: mood.ringColors.prefix(2).map { $0 },
                                                    startPoint: .topLeading, endPoint: .bottomTrailing))
                    .symbolEffect(.bounce, options: .nonRepeating, value: allSaved)
                    .transition(.scale.combined(with: .opacity))
            } else if sync.stats.done + sync.stats.pending == 0 {
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.system(size: 52, weight: .semibold))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(mood.glow)
            } else {
                VStack(spacing: 0) {
                    // Abrunden, damit nie "100 %" erscheint, solange noch etwas fehlt.
                    Text("\(Int((fraction * 100).rounded(.down))) %")
                        .font(.system(size: 46, weight: .bold, design: .rounded))
                    Text("gesichert").font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var headline: String {
        switch sync.phase {
        case .scanning: return String(localized: "Mediathek wird durchsucht")
        case .uploading: return String(localized: "Sicherung läuft")
        case .idle:
            if allSaved { return String(localized: "Alles gesichert") }
            if sync.stats.done + sync.stats.pending == 0 { return String(localized: "Bereit für die erste Sicherung") }
            let open = sync.stats.pending + sync.stats.failed
            return open == 1 ? String(localized: "1 Datei wartet") : String(localized: "\(open.formatted()) Dateien warten")
        }
    }

    @ViewBuilder
    private var subline: some View {
        if case .uploading = sync.phase {
            VStack(spacing: 4) {
                if let progress = sync.progress {
                    HStack(spacing: 6) {
                        if let remaining = progress.remainingSeconds {
                            // Zählt zwischen zwei Dateien weiter herunter (z. B. bei langen Videos).
                            TimelineView(.periodic(from: .now, by: 5)) { context in
                                let left = max(0, remaining - context.date.timeIntervalSince(sync.progressUpdatedAt))
                                Label(SpeedMemory.formatRemaining(left), systemImage: "hourglass")
                            }
                        } else {
                            Label("Restzeit wird berechnet …", systemImage: "hourglass")
                        }
                        if let speed = progress.bytesPerSecond {
                            Text("·")
                            Text(SpeedMemory.format(speed)).monospacedDigit()
                        }
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                }
                if let file = sync.lastFilename {
                    Text(file)
                        .font(.caption.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if sync.isStopping {
                    Text("Wird nach der aktuellen Datei angehalten.")
                }
            }
        } else if let last = sync.lastSuccess {
            Text("Zuletzt vollständig \(last, format: .relative(presentation: .named))")
        } else {
            Text("Tippe auf „Jetzt sichern“, am besten nachts am Ladegerät.")
        }
    }
}

// MARK: - Kacheln und Karten

private struct StatTile: View {
    let value: Int
    let label: String
    let symbol: String
    let tint: Color

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(tint)
                Text(value.formatted())
                    .font(.system(.title3, design: .rounded, weight: .bold).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .contentTransition(.numericText(value: Double(value)))
            }
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(value.formatted())
        .animation(.smooth, value: value)
    }
}

private struct NightlyCard: View {
    let settings: SyncSettings

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                Text("Automatische Sicherung")
                    .font(.headline)
                InfoRow(symbol: "moon.stars.fill", tint: .indigo,
                        title: String(localized: "\(settings.scheduleDescription), ab \(SyncSettings.hourText(settings.earliestHour))"),
                        detail: String(localized: "Frühestens \(settings.nextEarliestStart().formatted(.dateTime.weekday(.wide).day().month(.wide))), den genauen Zeitpunkt wählt iOS"))
                InfoRow(symbol: settings.onlyWhileCharging ? "bolt.fill" : "bolt.slash.fill",
                        tint: .green,
                        title: settings.onlyWhileCharging ? String(localized: "Nur beim Laden") : String(localized: "Auch ohne Ladegerät"),
                        detail: settings.syncAway
                            ? String(localized: "Im WLAN zu Hause und unterwegs per VPN.")
                            : String(localized: "Und nur im WLAN zu Hause."))
                InfoRow(symbol: "externaldrive.fill.badge.wifi", tint: Theme.accent,
                        title: settings.host,
                        detail: ([settings.share, settings.rootFolder, settings.ownerName]
                            .filter { !$0.isEmpty }).joined(separator: "/"))
                InfoRow(symbol: "clock.arrow.circlepath", tint: .gray,
                        title: String(localized: "Letzter Nachtlauf"),
                        detail: BackgroundSync.lastNightlyStart.map {
                            $0.formatted(.dateTime.weekday(.wide).day().month(.wide).hour().minute())
                        } ?? String(localized: "Noch keiner. iOS startet ihn meist erst nach ein paar Nächten."))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct InfoRow: View {
    let symbol: String
    let tint: Color
    let title: String
    let detail: String

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(tint.gradient, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct Card<Content: View>: View {
    var padding: CGFloat = 18
    @ViewBuilder let content: Content

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        content
            .padding(padding)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            .shadow(color: .black.opacity(colorScheme == .dark ? 0 : 0.05), radius: 14, y: 6)
            .accessibilityElement(children: .contain)
    }
}


// MARK: - Wach-Modus

/// Nachttisch-Ansicht während einer langen Sicherung: das iPhone sperrt nicht, die App bleibt
/// im Vordergrund und iOS hält die Sicherung nicht an.
///
/// Gestaltet für OLED-Bildschirme: fast nur schwarze Pixel, gedämpfte Farben, geringe
/// Helligkeit. Der Inhalt wandert jede Minute ein paar Punkte, damit sich nichts einbrennt.
/// Tippen beendet den Wach-Modus; endet die Sicherung, schliesst er sich von selbst.
private struct AwakeScreen: View {
    let sync: SyncCoordinator
    let close: () -> Void
    @State private var savedBrightness: CGFloat?
    @State private var drift = CGSize.zero
    @State private var showHint = true
    @State private var battery = BatteryState.current

    private static let dim = Color(white: 0.55)
    private static let faint = Color(white: 0.32)

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            TimelineView(.periodic(from: .now, by: 30)) { context in
                VStack(spacing: 0) {
                    // Uhrzeit wie bei einem Wecker: beim Aufwachen auf einen Blick.
                    Text(context.date, format: .dateTime.hour().minute())
                        .font(.system(size: 64, weight: .thin, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(Self.dim)
                    Text(context.date, format: .dateTime.weekday(.wide).day().month(.wide))
                        .font(.footnote)
                        .foregroundStyle(Self.faint)

                    Spacer(minLength: 32)

                    ring(now: context.date)

                    Spacer(minLength: 32)

                    footer
                }
                .padding(.vertical, 56)
                .padding(.horizontal, 32)
                .offset(drift)
            }

            if showHint {
                VStack {
                    Spacer()
                    Text("Das iPhone bleibt an, damit die Sicherung durchläuft. Zum Beenden tippen.")
                        .font(.caption)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(Self.faint)
                        .padding(.horizontal, 48)
                        .padding(.bottom, 20)
                }
                .transition(.opacity)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { close() }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .task { await driftLoop() }
        .task {
            try? await Task.sleep(for: .seconds(8))
            withAnimation(.easeOut(duration: 1.5)) { showHint = false }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryStateDidChangeNotification)) { _ in
            battery = .current
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryLevelDidChangeNotification)) { _ in
            battery = .current
        }
        .onAppear {
            UIDevice.current.isBatteryMonitoringEnabled = true
            battery = .current
            UIApplication.shared.isIdleTimerDisabled = true
            if let screen = Self.screen {
                savedBrightness = screen.brightness
                screen.brightness = 0.05
            }
        }
        .onDisappear {
            if let savedBrightness, let screen = Self.screen { screen.brightness = savedBrightness }
            UIDevice.current.isBatteryMonitoringEnabled = false
            ManualBackup.updateIdleTimer()
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(String(localized: "Tippen beendet den Wach-Modus"))
    }

    // MARK: Fortschritt

    private func ring(now: Date) -> some View {
        let progress = sync.progress
        let fraction = progress?.fraction ?? 0
        return ZStack {
            Circle()
                .stroke(Color(white: 0.12), lineWidth: 6)
            Circle()
                .trim(from: 0, to: max(0.002, fraction))
                .stroke(Theme.ringGradient, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .opacity(0.55)
            VStack(spacing: 6) {
                Text("\(progress?.percent ?? 0) %")
                    .font(.system(size: 52, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .foregroundStyle(Self.dim)
                if let progress {
                    Text("\(progress.done.formatted()) von \(progress.total.formatted())")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(Self.faint)
                }
            }
        }
        .frame(width: 230, height: 230)
        .animation(.smooth(duration: 1), value: fraction)
    }

    private var footer: some View {
        VStack(spacing: 10) {
            if let progress = sync.progress {
                HStack(spacing: 18) {
                    if let remaining = progress.remainingSeconds {
                        let left = max(0, remaining - Date().timeIntervalSince(sync.progressUpdatedAt))
                        Label(SpeedMemory.formatRemaining(left), systemImage: "hourglass")
                    }
                    if let speed = progress.bytesPerSecond {
                        Label(SpeedMemory.format(speed), systemImage: "arrow.up")
                            .monospacedDigit()
                    }
                }
                .font(.subheadline)
                .foregroundStyle(Self.dim)
            } else {
                Text(sync.phase == .scanning ? String(localized: "Mediathek wird durchsucht …") : String(localized: "Sicherung läuft …"))
                    .font(.subheadline)
                    .foregroundStyle(Self.dim)
            }
            if let file = sync.lastFilename {
                Text(file)
                    .font(.caption.monospaced())
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(Self.faint)
            }
            Label(battery.text, systemImage: battery.symbol)
                .font(.caption)
                .foregroundStyle(battery.isLowAndUnplugged ? Color.orange.opacity(0.7) : Self.faint)
                .padding(.top, 6)
        }
    }

    /// Verschiebt den Inhalt jede Minute leicht (Schutz vor Einbrennen bei OLED).
    private func driftLoop() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(60))
            withAnimation(.easeInOut(duration: 3)) {
                drift = CGSize(width: .random(in: -14...14), height: .random(in: -24...24))
            }
        }
    }

    private static var screen: UIScreen? {
        (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.screen
    }
}

/// Akkustand für den Wach-Modus.
private struct BatteryState: Equatable {
    var level: Float
    var state: UIDevice.BatteryState

    static var current: BatteryState {
        BatteryState(level: UIDevice.current.batteryLevel, state: UIDevice.current.batteryState)
    }

    var isCharging: Bool { state == .charging || state == .full }
    var isLowAndUnplugged: Bool { !isCharging && level >= 0 && level < 0.2 }

    var text: String {
        let percent = level >= 0 ? "\(Int((level * 100).rounded())) %" : ""
        if state == .full { return String(localized: "Am Ladegerät, voll") }
        if isCharging { return String(localized: "Lädt · \(percent)") }
        return percent.isEmpty ? String(localized: "Nicht am Ladegerät") : String(localized: "Nicht am Ladegerät · \(percent)")
    }

    var symbol: String {
        if isCharging { return "battery.100percent.bolt" }
        switch level {
        case ..<0: return "battery.0percent"
        case ..<0.2: return "battery.25percent"
        case ..<0.5: return "battery.50percent"
        case ..<0.8: return "battery.75percent"
        default: return "battery.100percent"
        }
    }
}


/// „Schnell“ gewählt: Verschlüsselung aus und eine laufende Sicherung neu starten,
/// damit die neue Einstellung sofort gilt. Offene Dateien gehen nicht verloren.
@MainActor
enum SpeedChoice {
    static func chooseFast(restart: Bool) {
        set(encrypted: false, restart: restart)
    }

    static func set(encrypted: Bool, restart: Bool) {
        var settings = SyncSettings.load()
        guard settings.encryptTransfer != encrypted else { return }
        settings.encryptTransfer = encrypted
        settings.save()
        let sync = SyncCoordinator.shared
        guard restart, sync.isRunning else { return }
        sync.stopRun()
        Task { @MainActor in
            for _ in 0..<120 where SyncCoordinator.shared.isRunning {
                try? await Task.sleep(for: .seconds(0.25))
            }
            guard !SyncCoordinator.shared.isRunning else { return }
            ManualBackup.start()
        }
    }
}


/// Schalter auf der Startseite: verschlüsselt (sicher) oder schnell übertragen.
/// Eine laufende Sicherung startet mit der neuen Einstellung neu.
private struct TransferModeCard: View {
    @State private var encrypted = SyncSettings.load().encryptTransfer
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Card(padding: 14) {
            Toggle(isOn: $encrypted) {
                HStack(spacing: 12) {
                    Image(systemName: encrypted ? "lock.fill" : "hare.fill")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background((encrypted ? Color.green : Theme.accent).gradient,
                                    in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Verschlüsselt übertragen").font(.subheadline.weight(.semibold))
                        Text(encrypted ? String(localized: "Sicher, aber langsamer") : String(localized: "Schnell, nur durchs WLAN geschützt"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .tint(.green)
        }
        .onChange(of: encrypted) { _, value in
            SpeedChoice.set(encrypted: value, restart: true)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { encrypted = SyncSettings.load().encryptTransfer }
        }
        .onAppear { encrypted = SyncSettings.load().encryptTransfer }
    }
}
