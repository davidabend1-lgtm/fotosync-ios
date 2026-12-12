import SwiftUI

/// Datenschutz- und Hilfeseite, veröffentlicht mit GitHub Pages aus dem Ordner `docs/`
/// (Repository-Einstellungen > Pages > Branch `main`, Ordner `/docs`).
/// Deutsch für Deutsch, sonst die englische Fassung.
enum AppLinks {
    static let base = "https://davidabend1-lgtm.github.io/fotosync-ios/"
    private static var german: Bool { AppLanguage.code == "de" }

    /// Datenschutzerklärung. Pflicht: muss auch in der App erreichbar sein.
    static var privacyPolicy: URL? { URL(string: base + (german ? "datenschutz.html" : "en/privacy.html")) }
    /// Support-Seite bzw. Kontakt. Pflicht in App Store Connect.
    static var support: URL? { URL(string: base + (german ? "support.html" : "en/support.html")) }
}

/// Abschnitt „Über SwissPhotoSafe“ in den Einstellungen.
struct AboutSection: View {
    var body: some View {
        Section {
            if let url = AppLinks.privacyPolicy {
                Link(destination: url) { Label("Datenschutzerklärung", systemImage: "hand.raised.fill") }
            }
            if let url = AppLinks.support {
                Link(destination: url) { Label("Hilfe und Kontakt", systemImage: "questionmark.circle") }
            }
            NavigationLink {
                LicensesView()
            } label: {
                Label("Open-Source-Lizenzen", systemImage: "doc.text")
            }
        } header: {
            Label("Über SwissPhotoSafe", systemImage: "info.circle")
        } footer: {
            Text("SwissPhotoSafe überträgt deine Fotos nur an dein eigenes NAS. Es gibt keine Konten, keine Werbung und keine Analyse.")
        }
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
                    Anfrage an: DavidAbend1@gmail.com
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
