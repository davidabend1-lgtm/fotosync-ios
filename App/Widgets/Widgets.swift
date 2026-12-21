import ActivityKit
import AppIntents
import SwiftUI
import UIKit
import WidgetKit

/// Knopf im Kontrollzentrum (und auf dem Sperrbildschirm bzw. der Aktionstaste), ein
/// Widget mit dem Stand der Sicherung für Home- und Sperrbildschirm und die Live-Aktivität
/// „Fotos werden gesichert“. Antippen öffnet die App über `picturenest://backup`.
///
/// Den Stand liest das Widget aus der App Group (`NestStatusSnapshot`). Fehlt er (z. B. in
/// einer Testversion ohne App Group), zeigt es den Knopf „Fotos sichern“.
@main
struct BackupWidgets: WidgetBundle {
    var body: some Widget {
        BackupControl()
        BackupWidget()
        BackupLiveActivityWidget()
    }
}

private let backupURL = URL(string: "picturenest://backup")!

/// Öffnet die App und startet die Sicherung.
struct OpenBackupIntent: AppIntent {
    static let title: LocalizedStringResource = "Fotos jetzt sichern"
    static let description = IntentDescription("Öffnet die App und sichert neue Fotos und Videos auf dein NAS.")
    static let isDiscoverable = false

    func perform() async throws -> some IntentResult & OpensIntent {
        .result(opensIntent: OpenURLIntent(backupURL))
    }
}

struct BackupControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "backup-control") {
            ControlWidgetButton(action: OpenBackupIntent()) {
                Label("Fotos sichern", systemImage: "arrow.up.circle")
            }
        }
        .displayName("Fotos sichern")
        .description("Öffnet die App und sichert neue Fotos und Videos auf dein NAS.")
    }
}

struct BackupEntry: TimelineEntry {
    let date: Date
    let status: NestStatusSnapshot?
}

struct StatusProvider: TimelineProvider {
    func placeholder(in context: Context) -> BackupEntry {
        BackupEntry(date: Date(), status: .sample)
    }

    func getSnapshot(in context: Context, completion: @escaping (BackupEntry) -> Void) {
        completion(BackupEntry(date: Date(), status: context.isPreview ? (NestStatusSnapshot.load() ?? .sample) : NestStatusSnapshot.load()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<BackupEntry>) -> Void) {
        // Die App lässt das Widget neu zeichnen, wenn sich etwas ändert. Zur Sicherheit
        // stündlich neu lesen (z. B. damit „Zuletzt …“ stimmt).
        let entry = BackupEntry(date: Date(), status: NestStatusSnapshot.load())
        completion(Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(3600))))
    }
}

extension NestStatusSnapshot {
    /// Beispiel für die Widget-Galerie.
    static let sample = NestStatusSnapshot(done: 18_342, pending: 0, failed: 0,
                                           lastSuccess: Date().addingTimeInterval(-7 * 3600),
                                           isRunning: false, fraction: 1, updated: Date())
}

struct BackupWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: NestShared.widgetKind, provider: StatusProvider()) { entry in
            BackupWidgetView(status: entry.status)
                .widgetURL(backupURL)
        }
        .configurationDisplayName("Picture Nest")
        .description("Zeigt, ob alles gesichert ist. Ein Tippen öffnet die App und sichert neue Fotos und Videos.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular])
    }
}

/// Farben je Zustand, passend zur Startseite der App.
enum WidgetMood {
    case safe, working, attention

    init(_ status: NestStatusSnapshot) {
        if status.isRunning { self = .working }
        else if status.failed > 0 { self = .attention }
        else if status.pending > 0 { self = .working }
        else { self = .safe }
    }

    var colors: [Color] {
        switch self {
        case .safe: return [Color(red: 0.20, green: 0.78, blue: 0.62), Color(red: 0.10, green: 0.56, blue: 0.80)]
        case .working: return [Color(red: 0.25, green: 0.80, blue: 0.95), Color(red: 0.16, green: 0.42, blue: 0.95)]
        case .attention: return [Color(red: 1.00, green: 0.72, blue: 0.25), Color(red: 0.98, green: 0.45, blue: 0.30)]
        }
    }

    var background: LinearGradient {
        LinearGradient(colors: colors.map { $0.opacity(0.22) }, startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

struct BackupWidgetView: View {
    let status: NestStatusSnapshot?
    @Environment(\.widgetFamily) private var family

    var body: some View {
        if let status {
            StatusWidgetView(status: status, family: family)
                .containerBackground(for: .widget) {
                    ZStack {
                        Color(uiColor: .systemBackground)
                        WidgetMood(status).background
                    }
                }
        } else {
            ButtonWidgetView(family: family)
                .containerBackground(.fill.tertiary, for: .widget)
        }
    }
}

/// Ohne Daten aus der App: Knopf „Fotos sichern“.
private struct ButtonWidgetView: View {
    let family: WidgetFamily

    var body: some View {
        switch family {
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: "arrow.up.circle")
                    .font(.title2)
            }
            .accessibilityLabel(Text("Fotos sichern"))
        case .accessoryRectangular:
            Label("Fotos sichern", systemImage: "arrow.up.circle")
                .font(.headline)
        default:
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(.tint)
                Spacer()
                Text("Fotos sichern")
                    .font(.headline)
                Text("Tippen, um jetzt zu sichern")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }
}

private struct StatusWidgetView: View {
    let status: NestStatusSnapshot
    let family: WidgetFamily

    private var mood: WidgetMood { WidgetMood(status) }

    private var headline: String {
        if status.isRunning { return String(localized: "Sicherung läuft") }
        if status.allSaved { return String(localized: "Alles gesichert") }
        if status.done + status.pending == 0 { return String(localized: "Bereit für die erste Sicherung") }
        let open = status.pending + status.failed
        return open == 1 ? String(localized: "1 Datei wartet") : String(localized: "\(open.formatted()) Dateien warten")
    }

    var body: some View {
        switch family {
        case .accessoryCircular:
            Gauge(value: status.fraction) {
                Image(systemName: "photo.stack")
            } currentValueLabel: {
                if status.allSaved {
                    Image(systemName: "checkmark")
                } else {
                    Text(verbatim: "\(Int((status.fraction * 100).rounded(.down)))")
                }
            }
            .gaugeStyle(.accessoryCircularCapacity)
            .accessibilityLabel(Text(headline))
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 1) {
                Label("Picture Nest", systemImage: "photo.stack")
                    .font(.caption.weight(.semibold))
                Text(headline)
                    .font(.headline)
                    .lineLimit(1)
                lastLine
                    .font(.caption)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .systemMedium:
            HStack(spacing: 16) {
                ring.frame(width: 112, height: 112)
                VStack(alignment: .leading, spacing: 6) {
                    Text(headline)
                        .font(.system(.headline, design: .rounded, weight: .bold))
                        .lineLimit(2)
                    lastLine
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    HStack(spacing: 12) {
                        number(status.done, String(localized: "Gesichert"), "checkmark.circle.fill", .green)
                        number(status.pending, String(localized: "Offen"), "clock.fill", .blue)
                        number(status.failed, String(localized: "Fehler"), "exclamationmark.triangle.fill",
                               status.failed > 0 ? .orange : .secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        default:
            VStack(alignment: .leading, spacing: 6) {
                ring.frame(width: 70, height: 70)
                Spacer(minLength: 0)
                Text(headline)
                    .font(.system(.subheadline, design: .rounded, weight: .bold))
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                lastLine
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }

    private var ring: some View {
        ZStack {
            Circle().stroke(.quaternary, lineWidth: 8)
            Circle()
                .trim(from: 0, to: max(0.001, min(status.fraction, 1)))
                .stroke(AngularGradient(colors: mood.colors + [mood.colors[0]], center: .center,
                                        startAngle: .degrees(0), endAngle: .degrees(360)),
                        style: StrokeStyle(lineWidth: 8, lineCap: .round))
                .rotationEffect(.degrees(-90))
            if status.allSaved && !status.isRunning {
                Image(systemName: "checkmark")
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                    .foregroundStyle(LinearGradient(colors: mood.colors, startPoint: .topLeading, endPoint: .bottomTrailing))
            } else {
                Text(verbatim: "\(Int((status.fraction * 100).rounded(.down))) %")
                    .font(.system(.callout, design: .rounded, weight: .bold).monospacedDigit())
                    .minimumScaleFactor(0.7)
            }
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var lastLine: some View {
        if let last = status.lastSuccess {
            Text("Zuletzt vollständig \(last, format: .relative(presentation: .named))")
        } else {
            Text("Tippen, um jetzt zu sichern")
        }
    }

    private func number(_ value: Int, _ label: String, _ symbol: String, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 3) {
                Image(systemName: symbol).font(.caption2).foregroundStyle(tint)
                Text(value.formatted())
                    .font(.system(.footnote, design: .rounded, weight: .bold).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            Text(label).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Live-Aktivität

struct BackupLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: BackupActivityAttributes.self) { context in
            LiveActivityLockScreen(state: context.state)
                .padding(16)
                .activityBackgroundTint(Color.black.opacity(0.55))
                .activitySystemActionForegroundColor(.white)
                .widgetURL(URL(string: "picturenest://open"))
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    LiveRing(state: state, lineWidth: 5)
                        .frame(width: 44, height: 44)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(verbatim: "\(state.percent) %")
                        .font(.system(.title2, design: .rounded, weight: .bold).monospacedDigit())
                        .foregroundStyle(LiveRing.tint(state))
                        .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(state.finished ? String(localized: "Alles gesichert") : String(localized: "Sicherung läuft"))
                        .font(.headline)
                        .lineLimit(1)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    LiveDetails(state: state)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } compactLeading: {
                Image(systemName: state.finished ? "checkmark.circle.fill" : "arrow.up.circle.fill")
                    .foregroundStyle(LiveRing.tint(state))
            } compactTrailing: {
                Text(verbatim: "\(state.percent) %")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(LiveRing.tint(state))
            } minimal: {
                LiveRing(state: state, lineWidth: 3)
            }
            .keylineTint(LiveRing.tint(state))
        }
    }
}

private struct LiveActivityLockScreen: View {
    let state: BackupActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 16) {
            LiveRing(state: state, lineWidth: 7)
                .frame(width: 58, height: 58)
                .overlay {
                    Text(verbatim: "\(state.percent)")
                        .font(.system(.callout, design: .rounded, weight: .bold).monospacedDigit())
                        .foregroundStyle(.white)
                }
            VStack(alignment: .leading, spacing: 4) {
                Label("Picture Nest", systemImage: "photo.stack")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.7))
                Text(state.finished ? String(localized: "Alles gesichert") : String(localized: "Sicherung läuft"))
                    .font(.system(.headline, design: .rounded, weight: .bold))
                    .foregroundStyle(.white)
                LiveDetails(state: state)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.75))
            }
            Spacer(minLength: 0)
        }
    }
}

private struct LiveDetails: View {
    let state: BackupActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 6) {
            Text("\(state.done.formatted()) von \(state.total.formatted())")
                .monospacedDigit()
            if !state.finished, let end = state.estimatedEnd, end > Date() {
                Text(verbatim: "·")
                Image(systemName: "hourglass")
                Text(timerInterval: Date()...end, countsDown: true)
                    .monospacedDigit()
            }
            if state.failed > 0 {
                Text(verbatim: "·")
                Label {
                    Text(verbatim: state.failed.formatted())
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                }
                .foregroundStyle(.orange)
            }
        }
        .lineLimit(1)
    }
}

private struct LiveRing: View {
    let state: BackupActivityAttributes.ContentState
    let lineWidth: CGFloat

    static func tint(_ state: BackupActivityAttributes.ContentState) -> Color {
        state.finished ? Color(red: 0.20, green: 0.78, blue: 0.62) : Color(red: 0.25, green: 0.70, blue: 1.0)
    }

    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.2), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(0.01, state.finished ? 1 : state.fraction))
                .stroke(Self.tint(state), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .accessibilityLabel(Text("Fortschritt"))
        .accessibilityValue(Text(verbatim: "\(state.percent) %"))
    }
}
