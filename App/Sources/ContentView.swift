import FotoSyncCore
import SwiftUI

struct ContentView: View {
    @State private var showSettings = false
    @State private var showOnboarding = !SyncSettings.load().isComplete
    @State private var showErrors = SyncCoordinator.Demo.screen == "errors"
    @State private var showAwakeScreen = false
    private var sync: SyncCoordinator { SyncCoordinator.shared }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    StatusHero(sync: sync)
                    statTiles
                    backupButton
                    NightlyCard(settings: SyncSettings.load())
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
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("FotoNest")
            .toolbar {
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
                BackgroundSync.scheduleNightly()
            }) {
                SettingsView()
            }
            .fullScreenCover(isPresented: $showOnboarding) {
                OnboardingView {
                    showOnboarding = false
                }
            }
            .onAppear {
                if SyncCoordinator.Demo.screen == "settings" { showSettings = true }
            }
            .onChange(of: sync.isRunning) { _, running in
                ManualBackup.updateIdleTimer()
                if !running { showAwakeScreen = false }
            }
            .fullScreenCover(isPresented: $showAwakeScreen) {
                AwakeScreen(sync: sync) { showAwakeScreen = false }
            }
        }
    }

    // MARK: - Bausteine

    private var statTiles: some View {
        HStack(spacing: 12) {
            StatTile(value: sync.stats.done, label: "Gesichert",
                     symbol: "checkmark.circle.fill", tint: Theme.success)
            StatTile(value: sync.stats.pending + sync.stats.uploading, label: "Offen",
                     symbol: "clock.fill", tint: Theme.accent)
            StatTile(value: sync.stats.failed, label: "Fehler",
                     symbol: "exclamationmark.triangle.fill",
                     tint: sync.stats.failed > 0 ? Theme.warning : .secondary)
        }
    }

    @ViewBuilder
    private var backupButton: some View {
        if sync.isRunning {
            // Anhalten: der Lauf endet nach der aktuellen Datei, offene Dateien bleiben in der
            // Warteschlange und es geht beim nächsten Mal dort weiter.
            Button(role: .destructive) {
                sync.stopRun()
            } label: {
                Label(sync.isStopping ? "Wird angehalten …" : "Anhalten", systemImage: "stop.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .disabled(sync.isStopping)

            Button {
                showAwakeScreen = true
            } label: {
                Label("Wach-Modus: iPhone bleibt an", systemImage: "moon.zzz.fill")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
        } else {
            Button {
                startBackup()
            } label: {
                Label("Jetzt sichern", systemImage: "arrow.up.circle.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
        }
    }

    /// Testversion mit geänderter Bundle-ID: iOS lässt keine Hintergrund-Aufgaben zu.
    private var backgroundHintCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                Label("Sicherung nur bei offener App", systemImage: "iphone.slash")
                    .font(.subheadline.weight(.semibold))
                Text("Diese Installation hat eine geänderte App-Kennung (\(Bundle.main.bundleIdentifier ?? "?")). Deshalb lässt iOS FotoNest nicht im Hintergrund oder nachts sichern. Für grosse Sicherungen die App offen lassen, der Bildschirm bleibt dabei an. Am besten am Ladegerät.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Hinweis bei „Ausgewählte Fotos“: gesichert wird nur, was freigegeben ist.
    private var limitedAccessCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                Label("Nur ausgewählte Fotos freigegeben", systemImage: "photo.badge.exclamationmark")
                    .font(.subheadline.weight(.semibold))
                Text("FotoNest sichert nur die Fotos, die du freigegeben hast. Für eine vollständige Sicherung in den iOS-Einstellungen unter FotoNest > Fotos „Voller Zugriff“ wählen.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("iOS-Einstellungen öffnen") {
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
                                Text(entry.lastError.map(ErrorText.readable) ?? "Unbekannter Fehler")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Text("Diese Dateien werden automatisch erneut versucht.")
                        .font(.caption).foregroundStyle(.secondary)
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
            if !PhotoLibrary.isAuthorized {
                guard await PhotoLibrary.requestAuthorization() else {
                    sync.show(message: "Ohne Zugriff auf deine Fotos kann FotoNest nichts sichern. "
                        + "Bitte in den iOS-Einstellungen unter FotoNest > Fotos „Voller Zugriff“ wählen.")
                    return
                }
            }
            sync.resumeWhenActive = false
            let work = sync.startManualRun()
            BackgroundSync.requestContinuedProcessing()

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
                sync.show(message: "iOS hat die Sicherung im Hintergrund angehalten. "
                    + "Sie geht automatisch weiter, sobald FotoNest wieder offen ist.")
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

    var body: some View {
        Card {
            VStack(spacing: 18) {
                ProgressRing(fraction: fraction, isActive: sync.isRunning) {
                    center
                }
                .frame(width: 190, height: 190)
                .padding(.top, 6)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Fortschritt")
                .accessibilityValue(ringAccessibilityValue)

                VStack(spacing: 6) {
                    Text(headline)
                        .font(.title2.weight(.bold))
                        .multilineTextAlignment(.center)
                    subline
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                if let message = sync.lastMessage, !sync.isRunning {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.quaternary.opacity(0.5), in: Capsule())
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        }
        .animation(.smooth, value: fraction)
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
        case .scanning: return "Mediathek wird durchsucht"
        case let .uploading(done, total):
            var text = "\(Int((fraction * 100).rounded(.down))) Prozent, \(done) von \(total) Dateien"
            if let remaining = sync.progress?.remainingSeconds { text += ", " + SpeedMemory.formatRemaining(remaining) }
            return text
        case .idle: return "\(Int((fraction * 100).rounded(.down))) Prozent gesichert"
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
                    .font(.system(size: 44, weight: .bold, design: .rounded))
                    .contentTransition(.numericText())
                Text("\(done.formatted()) von \(total.formatted())")
                    .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
            }
        case .idle:
            if allSaved {
                Image(systemName: "checkmark")
                    .font(.system(size: 64, weight: .bold))
                    .foregroundStyle(Theme.success)
            } else if sync.stats.done + sync.stats.pending == 0 {
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.system(size: 52, weight: .semibold))
                    .foregroundStyle(Theme.accent)
            } else {
                VStack(spacing: 0) {
                    // Abrunden, damit nie "100 %" erscheint, solange noch etwas fehlt.
                    Text("\(Int((fraction * 100).rounded(.down))) %")
                        .font(.system(size: 44, weight: .bold, design: .rounded))
                    Text("gesichert").font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var headline: String {
        switch sync.phase {
        case .scanning: return "Mediathek wird durchsucht"
        case .uploading: return "Sicherung läuft"
        case .idle:
            if allSaved { return "Alles gesichert" }
            if sync.stats.done + sync.stats.pending == 0 { return "Bereit für die erste Sicherung" }
            let open = sync.stats.pending + sync.stats.failed
            return open == 1 ? "1 Datei wartet" : "\(open.formatted()) Dateien warten"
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
                Text(sync.isStopping ? "Wird nach der aktuellen Datei angehalten."
                     : "Du kannst die App verlassen, es geht im Hintergrund weiter.")
            }
        } else if let last = sync.lastSuccess {
            Text("Zuletzt vollständig \(last, format: .relative(presentation: .named))")
        } else {
            Text("Tippe auf „Jetzt sichern“, am besten nachts am Ladegerät.")
        }
    }
}

private struct ProgressRing<Center: View>: View {
    let fraction: Double
    let isActive: Bool
    @ViewBuilder let center: Center

    var body: some View {
        ZStack {
            Circle()
                .stroke(Theme.ringTrack, lineWidth: 18)
            Circle()
                .trim(from: 0, to: min(fraction, 1))
                .stroke(Theme.ringGradient, style: StrokeStyle(lineWidth: 18, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .shadow(color: Theme.accent.opacity(isActive ? 0.35 : 0.15), radius: 8)
                .opacity(fraction > 0 ? 1 : 0)
            center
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
        Card(padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: symbol)
                    .font(.title3)
                    .foregroundStyle(tint)
                Text(value.formatted())
                    .font(.title3.weight(.bold).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .contentTransition(.numericText())
                Text(label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(value.formatted())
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
                        title: "\(settings.scheduleDescription), ab \(String(format: "%02d:00", settings.earliestHour)) Uhr",
                        detail: "Frühestens \(settings.nextEarliestStart().formatted(.dateTime.weekday(.wide).day().month(.wide))), den genauen Zeitpunkt wählt iOS")
                InfoRow(symbol: settings.onlyWhileCharging ? "bolt.fill" : "bolt.slash.fill",
                        tint: .green,
                        title: settings.onlyWhileCharging ? "Nur beim Laden" : "Auch ohne Ladegerät",
                        detail: "Und nur im WLAN zu Hause.")
                InfoRow(symbol: "externaldrive.fill.badge.wifi", tint: Theme.accent,
                        title: settings.host,
                        detail: ([settings.share, settings.rootFolder, settings.ownerName]
                            .filter { !$0.isEmpty }).joined(separator: "/"))
                InfoRow(symbol: "clock.arrow.circlepath", tint: .gray,
                        title: "Letzter Nachtlauf",
                        detail: BackgroundSync.lastNightlyStart.map {
                            $0.formatted(.dateTime.weekday(.wide).day().month(.wide).hour().minute())
                        } ?? "Noch keiner. iOS startet ihn meist erst nach ein paar Nächten.")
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

    var body: some View {
        content
            .padding(padding)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .accessibilityElement(children: .contain)
    }
}


// MARK: - Wach-Modus

/// Schwarzer, abgedunkelter Bildschirm während einer langen Sicherung: das iPhone sperrt
/// nicht, die App bleibt im Vordergrund und iOS hält die Sicherung nicht an. Spart Akku
/// (dunkle Pixel, geringe Helligkeit). Tippen beendet ihn; endet die Sicherung, schliesst er sich.
private struct AwakeScreen: View {
    let sync: SyncCoordinator
    let close: () -> Void
    @State private var savedBrightness: CGFloat?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 14) {
                Image(systemName: "moon.zzz.fill")
                    .font(.system(size: 34))
                if let progress = sync.progress {
                    Text("\(progress.percent) %")
                        .font(.system(size: 54, weight: .bold, design: .rounded))
                        .contentTransition(.numericText())
                    Text("\(progress.done.formatted()) von \(progress.total.formatted()) Dateien")
                        .font(.subheadline.monospacedDigit())
                    if let remaining = progress.remainingSeconds {
                        Text(SpeedMemory.formatRemaining(remaining))
                            .font(.subheadline)
                    }
                } else {
                    Text("Sicherung läuft …").font(.title3.weight(.semibold))
                }
                Text("Wach-Modus: Das iPhone bleibt an, damit die Sicherung nicht unterbrochen wird. Am besten ans Ladegerät. Zum Beenden tippen.")
                    .font(.caption)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 40)
                    .padding(.top, 8)
            }
            .foregroundStyle(Color(white: 0.45))
        }
        .contentShape(Rectangle())
        .onTapGesture { close() }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            if let screen = Self.screen {
                savedBrightness = screen.brightness
                screen.brightness = 0.05
            }
        }
        .onDisappear {
            if let savedBrightness, let screen = Self.screen { screen.brightness = savedBrightness }
            ManualBackup.updateIdleTimer()
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Tippen beendet den Wach-Modus")
    }

    private static var screen: UIScreen? {
        (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.screen
    }
}
