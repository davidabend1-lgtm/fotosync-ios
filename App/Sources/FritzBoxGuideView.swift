import SwiftUI

/// Schritt-für-Schritt-Anleitung: FRITZ!Box (z. B. 7590) als NAS für Picture Nest einrichten.
/// Die Menünamen gelten für aktuelle FRITZ!OS-Versionen; je nach Version heissen sie leicht anders.
struct FritzBoxGuideView: View {
    private struct Step: Identifiable {
        let id: Int
        let title: String
        let symbol: String
        let lines: [String]
    }

    private let steps: [Step] = [
        Step(id: 1, title: String(localized: "Speicher anschliessen"), symbol: "externaldrive.fill", lines: [
            String(localized: "Einen USB-Stick oder eine USB-Festplatte an die FRITZ!Box anschliessen, am besten an den blauen USB-3-Anschluss."),
            String(localized: "Für viele Fotos und Videos eine SSD oder Festplatte nehmen, ein Stick ist schnell voll und langsam."),
            String(localized: "Die FRITZ!Box 7590 hat keinen eingebauten Speicher, der für eine Sicherung reicht."),
        ]),
        Step(id: 2, title: String(localized: "Benutzeroberfläche öffnen"), symbol: "safari", lines: [
            String(localized: "Im WLAN zu Hause im Browser http://fritz.box öffnen und mit dem FRITZ!Box-Kennwort anmelden."),
            String(localized: "Links unten „Ansicht: Erweitert“ einschalten, falls es angeboten wird."),
        ]),
        Step(id: 3, title: String(localized: "NAS-Funktion einschalten"), symbol: "switch.2", lines: [
            String(localized: "Heimnetz > USB / Speicher > Reiter „Geräte und Einstellungen“ (oder „Speicher (NAS)“)."),
            String(localized: "„Speicher (NAS) aktiv“ einschalten und „Übernehmen“ antippen."),
            String(localized: "Den USB-Speicher in der Liste aktivieren, falls er ausgeschaltet ist."),
        ]),
        Step(id: 4, title: String(localized: "Netzlaufwerk (SMB) erlauben"), symbol: "network", lines: [
            String(localized: "Heimnetz > USB / Speicher > Reiter „Heimnetzfreigabe“."),
            String(localized: "„Zugriff über ein Netzlaufwerk (SMB) aktiv“ einschalten."),
            String(localized: "„SMBv1 aktiv“ ausgeschaltet lassen (unsicher, Picture Nest braucht es nicht)."),
            String(localized: "Arbeitsgruppe und Name (meist „fritz.nas“) nicht ändern und „Übernehmen“ antippen."),
        ]),
        Step(id: 5, title: String(localized: "USB-Fernanschluss aus"), symbol: "cable.connector.slash", lines: [
            String(localized: "Heimnetz > USB / Speicher > Reiter „USB-Fernanschluss“."),
            String(localized: "Der Fernanschluss für Speicher muss aus sein, sonst ist der Speicher für das NAS gesperrt."),
        ]),
        Step(id: 6, title: String(localized: "Eigenen Benutzer anlegen"), symbol: "person.badge.plus", lines: [
            String(localized: "System > FRITZ!Box-Benutzer > „Benutzer hinzufügen“."),
            String(localized: "Einen Namen (z. B. „fotos“) und ein langes Kennwort vergeben. Jedes Familienmitglied kann denselben Benutzer nehmen, die Ordner trennt Picture Nest selbst."),
            String(localized: "Bei „Berechtigungen“ nur „Zugang zu NAS-Inhalten“ einschalten; „Zugang auch aus dem Internet erlaubt“ aus lassen."),
            String(localized: "Bei den Verzeichnissen „Lesen“ und „Schreiben“ erlauben, entweder für alle Speicher oder nur für einen eigenen Ordner."),
            String(localized: "Speichern. Die FRITZ!Box verlangt dafür eine Bestätigung am Gerät (Taste drücken) oder am Telefon."),
        ]),
        Step(id: 7, title: String(localized: "In Picture Nest eintragen"), symbol: "checkmark.seal", lines: [
            String(localized: "Adresse: fritz.nas (klappt es nicht, die IP-Adresse der FRITZ!Box nehmen, meist 192.168.178.1)."),
            String(localized: "Freigabe: FRITZ.NAS"),
            String(localized: "Benutzer und Kennwort aus Schritt 6."),
            String(localized: "„Verbindung testen“ antippen. Der Test prüft auch, ob Picture Nest schreiben darf, und misst die Geschwindigkeit."),
            String(localized: "Mit „Ordner auf dem NAS wählen“ den Zielordner aussuchen, z. B. einen Ordner auf der Festplatte."),
        ]),
    ]

    private let problems: [(String, String)] = [
        (String(localized: "„Anmeldung fehlgeschlagen“"), String(localized: "Benutzername und Kennwort prüfen. Beim Benutzer muss „Zugang zu NAS-Inhalten“ eingeschaltet sein.")),
        (String(localized: "„Keine Schreibrechte“"), String(localized: "Beim Benutzer bei den Verzeichnissen „Schreiben“ erlauben.")),
        (String(localized: "NAS nicht gefunden"), String(localized: "Ist das iPhone im WLAN der FRITZ!Box und nicht in einem Gastnetz? Statt fritz.nas die IP-Adresse probieren. In iOS unter Einstellungen > Datenschutz > Lokales Netzwerk muss Picture Nest erlaubt sein.")),
        (String(localized: "Sehr langsam"), String(localized: "Festplatte am USB-3-Anschluss verwenden. Im WLAN nahe an der FRITZ!Box ist die Sicherung deutlich schneller.")),
    ]

    var body: some View {
        List {
            Section {
                Text("So wird deine FRITZ!Box zum Ziel für Picture Nest. Dauert etwa 10 Minuten. Die Namen der Menüs können je nach FRITZ!OS-Version leicht abweichen.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            ForEach(steps) { step in
                Section {
                    ForEach(step.lines, id: \.self) { line in
                        Label {
                            Text(line).font(.subheadline)
                        } icon: {
                            Image(systemName: "circle.fill").font(.system(size: 5))
                                .foregroundStyle(.secondary)
                        }
                    }
                    if step.id == 1 { SSDRecommendation() }
                } header: {
                    Label("\(step.id). \(step.title)", systemImage: step.symbol)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .textCase(nil)
                }
            }
            Section {
                ForEach(problems, id: \.0) { problem in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(problem.0).font(.subheadline.weight(.semibold))
                        Text(problem.1).font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                Label("Wenn es nicht klappt", systemImage: "wrench.and.screwdriver")
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .textCase(nil)
            }
        }
        .navigationTitle("FRITZ!Box einrichten")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Kaufempfehlung für den Speicher an der FRITZ!Box samt passendem Kabel. Ohne Werbevergütung.
///
/// Gewählt, weil die SSD mit höchstens 500 mA auskommt (die FRITZ!Box liefert zusammen 900 mA), in exFAT
/// formatiert ist (liest die FRITZ!Box ohne Umformatieren) und ein Kabel USB-C auf USB-A beiliegt.
private struct SSDRecommendation: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Unsere Empfehlung: Samsung Portable SSD T7, 1 TB", systemImage: "star.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.accent)
            Text("Braucht kein Netzteil und muss nicht formatiert werden. 1 TB reicht für rund 200.000 Fotos mit je 5 MB.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        VStack(alignment: .leading, spacing: 8) {
            Label("Auf das richtige Kabel achten", systemImage: "cable.connector")
                .font(.subheadline.weight(.semibold))
            Text("Die FRITZ!Box hat meist den breiten USB-A-Anschluss, die SSD den kleinen USB-C-Anschluss. Nimm das Kabel „USB-C auf USB-A“, es liegt der T7 bei.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("Bei einer anderen SSD ohne dieses Kabel: ein Datenkabel „USB-A auf USB-C“ mit USB 3 (5 Gbit/s) dazukaufen. Viele Ladekabel übertragen Daten nur langsam.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        Link(destination: Self.shopURL) {
            VStack(alignment: .leading, spacing: 4) {
                Label("SSD bei Amazon ansehen", systemImage: "cart")
                    .font(.subheadline)
                Text("Unverbindliche Empfehlung. Wir verdienen nichts daran.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// Auf Deutsch direkt zum Produkt, sonst zur Suche im passenden Amazon-Shop.
    private static var shopURL: URL {
        let search = "s?k=Samsung+Portable+SSD+T7+1TB+MU-PC1T0T"
        switch AppLanguage.code {
        case "de": return URL(string: "https://www.amazon.de/dp/B087DFLF9S")!
        case "fr": return URL(string: "https://www.amazon.fr/" + search)!
        case "es": return URL(string: "https://www.amazon.es/" + search)!
        case "it": return URL(string: "https://www.amazon.it/" + search)!
        default: return URL(string: "https://www.amazon.com/" + search)!
        }
    }
}
