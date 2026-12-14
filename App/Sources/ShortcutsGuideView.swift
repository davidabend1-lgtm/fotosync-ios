import SwiftUI

/// Erklärt, wie man „Jetzt sichern“ über Kurzbefehle, Siri, Kontrollzentrum und Widget auslöst.
struct ShortcutsGuideView: View {
    var body: some View {
        List {
            Section {
                Text("„Fotos jetzt sichern“ öffnet die App und startet die Sicherung. „Sicherungsstatus“ sagt, wann zuletzt vollständig gesichert wurde, ohne die App zu öffnen.")
            }
            Section("Siri") {
                Text("Sag z. B. „Fotos sichern mit SwissPhotoSafe“ oder „Sicherungsstatus von SwissPhotoSafe“.")
            }
            Section("Automatisch beim Heimkommen") {
                Label("Kurzbefehle-App öffnen, unten „Automation“ und dann „+“ antippen.", systemImage: "1.circle")
                Label("„WLAN“ wählen, dein WLAN zu Hause auswählen und „Sofort ausführen“ einstellen.", systemImage: "2.circle")
                Label("Als Aktion „Fotos jetzt sichern“ von SwissPhotoSafe hinzufügen.", systemImage: "3.circle")
            }
            Section("Kontrollzentrum und Widget") {
                Label("Kontrollzentrum öffnen, oben links „+“ antippen, „Steuerelement hinzufügen“ und „Fotos sichern“ wählen.", systemImage: "switch.2")
                Label("Auf dem Homescreen lange drücken, „Bearbeiten“, „Widget hinzufügen“ und SwissPhotoSafe wählen. Das Widget gibt es auch für den Sperrbildschirm.", systemImage: "square.grid.2x2")
            }
        }
        .navigationTitle("Kurzbefehle")
        .navigationBarTitleDisplayMode(.inline)
    }
}
