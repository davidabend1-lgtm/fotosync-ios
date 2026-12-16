import SwiftUI
import UIKit

/// Datenschutz- und Hilfeseite, veröffentlicht mit GitHub Pages aus dem Ordner `docs/`
/// (Repository-Einstellungen > Pages > Branch `main`, Ordner `/docs`).
/// Deutsch für Deutsch, sonst die englische Fassung.
enum AppLinks {
    /// Adresse für Support, Anfragen und Fehlerberichte.
    static let supportEmail = "infoofficeswiss@gmail.com"
    static let base = "https://davidabend1-lgtm.github.io/fotosync-ios/"
    private static var german: Bool { AppLanguage.code == "de" }

    /// Datenschutzerklärung. Pflicht: muss auch in der App erreichbar sein.
    static var privacyPolicy: URL? { URL(string: base + (german ? "datenschutz.html" : "en/privacy.html")) }
    /// Support-Seite bzw. Kontakt. Pflicht in App Store Connect.
    static var support: URL? { URL(string: base + (german ? "support.html" : "en/support.html")) }
}

/// Abschnitt „Allgemein“ in den Einstellungen: Hilfe, Datenschutz, Impressum, Lizenzen,
/// darunter zentriert Name, Version und Build (antippen kopiert die Version).
/// Kein Konto löschen (SwissPhotoSafe hat keine Konten) und keine AGB (im App Store gilt Apples Standard-EULA).
struct AboutSection: View {
    var body: some View {
        Section {
            if let url = AppLinks.support {
                Link(destination: url) {
                    GeneralRow(title: "Hilfe und Kontakt", systemImage: "envelope", external: true)
                }
            }
            if let url = AppLinks.privacyPolicy {
                Link(destination: url) {
                    GeneralRow(title: "Datenschutzerklärung", systemImage: "checkmark.shield", external: true)
                }
            }
            ReportProblemButton {
                GeneralRow(title: "Problem melden", systemImage: "ladybug")
            }
            NavigationLink {
                ImprintView()
            } label: {
                GeneralRow(title: "Impressum", systemImage: "building.columns")
            }
            NavigationLink {
                LicensesView()
            } label: {
                GeneralRow(title: "Open-Source-Lizenzen", systemImage: "doc.text")
            }
        } header: {
            Text("Allgemein")
        } footer: {
            AppVersionFooter()
        }
    }
}

/// Zeile mit kleinem, getöntem Symbolfeld wie in den iOS-Einstellungen.
/// Weblinks zeigen rechts ein Pfeil-aus-dem-Kasten-Symbol, App-Seiten den üblichen Chevron.
struct GeneralRow: View {
    let title: LocalizedStringKey
    let systemImage: String
    var external = false

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Theme.accent)
                .frame(width: 32, height: 32)
                .background(Theme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .accessibilityHidden(true)
            Text(title)
                .foregroundStyle(.primary)
            Spacer(minLength: 8)
            if external {
                Image(systemName: "arrow.up.right.square")
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }
}

/// „SwissPhotoSafe 1.0.0 (72)“ zentriert unter dem Abschnitt. Antippen kopiert die Version
/// (praktisch für Support-Anfragen).
struct AppVersionFooter: View {
    @State private var copied = false

    static var versionText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    var body: some View {
        Button {
            UIPasteboard.general.string = "SwissPhotoSafe " + Self.versionText
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(2))
                copied = false
            }
        } label: {
            Group {
                if copied {
                    Label("Kopiert", systemImage: "checkmark")
                } else {
                    Text(verbatim: "SwissPhotoSafe \(Self.versionText)")
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.top, 16)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("App-Version: \(Self.versionText)"))
        .accessibilityHint(Text("Version kopieren"))
    }
}

/// Anbieterkennzeichnung. Steht auch auf der Support-Seite, hier zusätzlich offline lesbar.
struct ImprintView: View {
    private static let email = AppLinks.supportEmail

    var body: some View {
        List {
            Section("Anbieter") {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "David-Christopher Abend")
                    Text(verbatim: "Tempelhofer Str. 36")
                    Text(verbatim: "51375 Leverkusen")
                    Text("Deutschland")
                }
                .textSelection(.enabled)
            }
            Section("Kontakt") {
                if let url = URL(string: "mailto:\(Self.email)") {
                    Link(destination: url) { Label(Self.email, systemImage: "envelope") }
                }
                if let url = AppLinks.support {
                    Link(destination: url) { Label("Hilfe und Kontakt", systemImage: "questionmark.circle") }
                }
            }
            Section {
                Text("SwissPhotoSafe überträgt deine Fotos nur an dein eigenes NAS. Es gibt keine Konten, keine Werbung und keine Analyse.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text("SwissPhotoSafe wird über den App Store vertrieben. Für die Nutzung gilt der Standard-Lizenzvertrag für Apps von Apple.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Impressum")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Lizenzhinweise der verwendeten Bibliotheken.
struct LicensesView: View {
    private var lgpl: String {
        guard let url = Bundle.main.url(forResource: "LGPL-2.1", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        return text
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("AMSMB2 und libsmb2").font(.headline)
                Text("""
                    SwissPhotoSafe verwendet AMSMB2 (Amir Abbas Mousavian) und libsmb2 (Ronnie Sahlberg) \
                    für den Zugriff auf das NAS. Beide stehen unter der GNU Lesser General Public \
                    License, Version 2.1. Den Quelltext gibt es unter \
                    github.com/amosavian/AMSMB2 und github.com/sahlberg/libsmb2.
                    """)
                    .font(.subheadline)
                Text("""
                    Du darfst diese Bibliotheken verändern und SwissPhotoSafe mit deiner veränderten \
                    Fassung neu verlinken. Dafür stellen wir dir auf Anfrage die Objektdateien \
                    von SwissPhotoSafe und eine Anleitung kostenlos zur Verfügung. Dieses Angebot gilt \
                    drei Jahre ab der letzten Auslieferung der jeweiligen Version. \
                    Anfrage an: infoofficeswiss@gmail.com
                    """)
                    .font(.subheadline)
                Text(lgpl)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
            .padding()
        }
        .navigationTitle("Lizenzen")
        .navigationBarTitleDisplayMode(.inline)
    }
}
