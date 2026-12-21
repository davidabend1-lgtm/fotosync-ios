import FotoSyncCore
import SwiftUI

/// Einstellungen: «Auch unterwegs per VPN sichern» mit Regeln für Mobilfunk.
struct AwaySyncSection: View {
    @Binding var settings: SyncSettings
    @State private var network: NetworkSnapshot?
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Section {
            Toggle(isOn: $settings.syncAway) {
                Label("Auch unterwegs per VPN sichern", systemImage: "lock.shield")
            }
            if settings.syncAway {
                Toggle(isOn: $settings.awayCellular) {
                    Label("Auch über Mobilfunk", systemImage: "antenna.radiowaves.left.and.right")
                }
                if settings.awayCellular {
                    Picker(selection: $settings.awayCellularLimitMB) {
                        ForEach(AwayRules.limitChoices, id: \.self) { mb in
                            Text(Self.limitText(mb)).tag(mb)
                        }
                    } label: {
                        Label("Mobilfunk pro Sicherung", systemImage: "gauge.with.dots.needle.33percent")
                    }
                }
                if let network {
                    LabeledContent {
                        Text(Self.statusText(network))
                    } label: {
                        Label("VPN jetzt", systemImage: network.vpnActive ? "checkmark.shield.fill" : "shield.slash")
                    }
                }
            }
            NavigationLink {
                VPNGuideView()
            } label: {
                Label("Anleitung: VPN mit WireGuard", systemImage: "book.pages")
            }
        } header: {
            Label("Unterwegs", systemImage: "airplane")
        } footer: {
            if settings.syncAway {
                Text("Unterwegs erreicht Picture Nest dein NAS nur über ein VPN zur FRITZ!Box, z. B. mit der kostenlosen WireGuard-App. Alles zwischen iPhone und FRITZ!Box ist dann verschlüsselt. Über Mobilfunk gilt das Limit pro Sicherung ungefähr, eine angefangene Datei wird fertig übertragen. Im Datensparmodus wird über Mobilfunk nicht gesichert.")
            } else {
                Text("Aus: Gesichert wird nur im WLAN. Ein: auch in fremden WLANs und auf Wunsch über Mobilfunk, sobald ein VPN zur FRITZ!Box verbunden ist. Das NAS bleibt dabei aus dem Internet unsichtbar.")
            }
        }
        .task(id: settings.syncAway) { await refresh() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await refresh() } }
        }
    }

    private func refresh() async {
        guard settings.syncAway else { return }
        network = await HomeNetwork.snapshot()
    }

    static func limitText(_ mb: Int) -> String {
        guard mb > 0 else { return String(localized: "Unbegrenzt") }
        return ByteCountFormatter.string(fromByteCount: Int64(mb) * 1_000_000, countStyle: .decimal)
    }

    static func statusText(_ network: NetworkSnapshot) -> String {
        let via: String
        switch network.kind {
        case .wifi, .wired: via = String(localized: "WLAN")
        case .cellular: via = String(localized: "Mobilfunk")
        case .none: return String(localized: "Offline")
        }
        return network.vpnActive ? String(localized: "Verbunden (\(via))") : String(localized: "Nicht verbunden (\(via))")
    }
}

/// Schritt-für-Schritt-Anleitung: WireGuard-VPN der FRITZ!Box auf dem iPhone einrichten.
/// Menünamen für aktuelle FRITZ!OS-Versionen (ab 7.50); je nach Version leicht anders.
struct VPNGuideView: View {
    private struct Step: Identifiable {
        let id: Int
        let title: String
        let symbol: String
        let lines: [String]
    }

    private let steps: [Step] = [
        Step(id: 1, title: String(localized: "FRITZ!OS aktualisieren"), symbol: "arrow.down.circle", lines: [
            String(localized: "Im WLAN zu Hause http://fritz.box öffnen und anmelden."),
            String(localized: "System > Update: WireGuard gibt es ab FRITZ!OS 7.50. Die FRITZ!Box 7590 bekommt aktuelle Versionen."),
        ]),
        Step(id: 2, title: String(localized: "VPN-Verbindung anlegen"), symbol: "lock.shield", lines: [
            String(localized: "Internet > Freigaben > Reiter „VPN (WireGuard)“ > „Verbindung hinzufügen“."),
            String(localized: "„Vereinfachte Einrichtung“ und dann „Einzelnes Gerät verbinden“ wählen."),
            String(localized: "Einen Namen eingeben, z. B. „iPhone Anna“, und mit „Fertigstellen“ abschliessen. Die FRITZ!Box verlangt eine Bestätigung am Gerät (Taste drücken)."),
            String(localized: "Die FRITZ!Box zeigt danach einen QR-Code. Die Seite offen lassen."),
            String(localized: "Für jedes iPhone der Familie eine eigene Verbindung anlegen."),
        ]),
        Step(id: 3, title: String(localized: "WireGuard-App einrichten"), symbol: "qrcode.viewfinder", lines: [
            String(localized: "Die kostenlose App „WireGuard“ aus dem App Store laden."),
            String(localized: "„Tunnel hinzufügen“ > „Aus QR-Code erstellen“ und den QR-Code der FRITZ!Box scannen."),
            String(localized: "Einen Namen vergeben (z. B. „Zuhause“) und das Hinzufügen der VPN-Konfiguration in iOS erlauben."),
        ]),
        Step(id: 4, title: String(localized: "Automatisch verbinden"), symbol: "wand.and.stars", lines: [
            String(localized: "In der WireGuard-App den Tunnel antippen > „Bearbeiten“ > „Bei Bedarf aktivieren“."),
            String(localized: "„Mobilfunk“ einschalten und bei „WLAN“ „Ausser diese SSIDs“ mit dem Namen deines WLANs zu Hause wählen."),
            String(localized: "So ist das VPN unterwegs immer an und zu Hause aus. Der Akku merkt davon kaum etwas."),
        ]),
        Step(id: 5, title: String(localized: "In Picture Nest einschalten"), symbol: "checkmark.seal", lines: [
            String(localized: "Einstellungen > Unterwegs > „Auch unterwegs per VPN sichern“ einschalten, auf Wunsch auch „Auch über Mobilfunk“."),
            String(localized: "Zum Ausprobieren das WLAN ausschalten, in WireGuard verbinden und „Verbindung testen“ antippen."),
            String(localized: "Die Adresse fritz.nas funktioniert auch über VPN. Sonst 192.168.178.1 eintragen."),
        ]),
    ]

    private let problems: [(String, String)] = [
        (String(localized: "VPN verbindet nicht"), String(localized: "Manche Anschlüsse (DS-Lite, oft bei Kabel und Glasfaser) haben keine eigene IPv4-Adresse. Dann klappt das VPN nur über IPv6 oder gar nicht. Den Anbieter nach einer öffentlichen IPv4-Adresse fragen.")),
        (String(localized: "VPN an, aber NAS nicht erreichbar"), String(localized: "In der FRITZ!Box prüfen, ob die Verbindung aktiv ist. Statt fritz.nas die Adresse 192.168.178.1 eintragen.")),
        (String(localized: "Langsam unterwegs"), String(localized: "Unterwegs bremst der Upload des Mobilfunks oder des Hotel-WLANs. Grosse Videos am besten zu Hause sichern lassen oder ein Mobilfunk-Limit wählen.")),
        (String(localized: "Ist das sicher?"), String(localized: "Ja. WireGuard verschlüsselt alles zwischen iPhone und FRITZ!Box. Das NAS selbst bleibt aus dem Internet unsichtbar. Bei FRITZ!Box-Benutzern „Zugang auch aus dem Internet erlaubt“ ausgeschaltet lassen, das braucht es dafür nicht.")),
    ]

    var body: some View {
        List {
            Section {
                Text("So sicherst du auch im Urlaub oder unterwegs auf dein NAS zu Hause. Einmal einrichten, etwa 10 Minuten. Die Namen der Menüs können je nach FRITZ!OS-Version leicht abweichen.")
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
        .navigationTitle("VPN einrichten")
        .navigationBarTitleDisplayMode(.inline)
    }
}
