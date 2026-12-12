import AppIntents
import SwiftUI
import WidgetKit

/// Knopf im Kontrollzentrum (und auf dem Sperrbildschirm bzw. der Aktionstaste) sowie ein
/// Widget für Home- und Sperrbildschirm. Beide öffnen die App über
/// `swissphotosafe://backup`, die App startet dann „Jetzt sichern“.
/// Bewusst ohne gemeinsamen Speicher (App Group): die Erweiterung liest keine Daten.
@main
struct BackupWidgets: WidgetBundle {
    var body: some Widget {
        BackupControl()
        BackupWidget()
    }
}

private let backupURL = URL(string: "swissphotosafe://backup")!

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
}

struct StaticProvider: TimelineProvider {
    func placeholder(in context: Context) -> BackupEntry { BackupEntry(date: Date()) }
    func getSnapshot(in context: Context, completion: @escaping (BackupEntry) -> Void) {
        completion(BackupEntry(date: Date()))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<BackupEntry>) -> Void) {
        completion(Timeline(entries: [BackupEntry(date: Date())], policy: .never))
    }
}

struct BackupWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "backup-widget", provider: StaticProvider()) { _ in
            BackupWidgetView()
                .widgetURL(backupURL)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Fotos sichern")
        .description("Ein Tippen öffnet die App und sichert neue Fotos und Videos.")
        .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryRectangular])
    }
}

struct BackupWidgetView: View {
    @Environment(\.widgetFamily) private var family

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
