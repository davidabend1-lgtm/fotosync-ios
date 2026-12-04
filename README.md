# FotoSync

iOS-App, die die Fotos und Videos der Familien-iPhones automatisch auf das FRITZ!NAS sichert: nachts beim Laden und sofort per Knopf.

Konzept: [Foto-Sync-App für Fritzbox-NAS](https://claude.ai/artifact/NzvyijgaeuHvce5q988AL1)

## Aufbau

| Ordner | Inhalt |
| --- | --- |
| `Packages/FotoSyncCore` | Sync-Kern als Swift-Paket: Warteschlange (Speicher und SQLite), Fortsetzen, Duplikatschutz, Zielpfade. Unabhängig von iOS, mit Tests. |
| `App/Sources` | Die iOS-App: Fotomediathek (PhotoKit), NAS-Zugriff (SMB über [AMSMB2](https://github.com/amosavian/AMSMB2)), Hintergrund-Aufgaben, Oberfläche. |
| `project.yml` | Beschreibung des Xcode-Projekts für [XcodeGen](https://github.com/yonaskolb/XcodeGen). |

Ablauf eines Laufs: Neue Fotos über die PhotoKit-Änderungshistorie finden → in die Warteschlange → Originaldatei exportieren (auch aus iCloud) → per SMB als `.partial` hochladen → umbenennen → als gesichert markieren.

Auslöser:

- **Nachtlauf** (`BGProcessingTask`): iOS startet ihn frühestens zur eingestellten Uhrzeit, wenn das iPhone lädt und im Netz ist.
- **Jetzt sichern** (`BGContinuedProcessingTask`, ab iOS 26): läuft mit Fortschritt als Live-Aktivität weiter, wenn man die App verlässt.
- **Erinnerung**: Mitteilung, wenn mehrere Tage keine vollständige Sicherung gelang.

Robustheit:

- Gesichert wird nur im WLAN. Ist das NAS nicht erreichbar (unterwegs, Fritzbox aus), bricht der Lauf sofort ab, ohne Dateien als fehlerhaft zu markieren.
- Reißt die Verbindung mitten im Lauf ab, bleibt die aktuelle Datei offen und wird beim nächsten Mal fortgesetzt.
- Gelöschte Fotos werden übersprungen statt endlos wiederholt.
- Beendet iOS die Hintergrundzeit, stoppt auch ein laufender Video-Upload sofort und die App meldet sich rechtzeitig zurück.

Version 1 sichert pro Foto bzw. Video die Originaldatei. Bei Live Photos ist das nur das Foto; bearbeitete Fassungen werden noch nicht gesichert.

## Auf dem Mac einrichten

1. Xcode aus dem Mac App Store installieren und einmal starten.
2. [Homebrew](https://brew.sh) installieren, dann im Terminal: `brew install xcodegen`
3. Repository klonen und im Projektordner `xcodegen` ausführen. Das erzeugt `FotoSync.xcodeproj`.
4. In `project.yml` die eigene Bundle-ID (`PRODUCT_BUNDLE_IDENTIFIER`, z. B. `de.deinname.fotosync`) eintragen, `xcodegen` erneut ausführen.
5. `FotoSync.xcodeproj` öffnen, beim Ziel **FotoSync** unter **Signing & Capabilities** dein Team (Apple-Developer-Konto) wählen.
6. iPhone per Kabel anschließen, als Ziel auswählen und auf ▶︎ klicken.

Hinweis: Die SMB-Verbindung und die Hintergrund-Aufgaben funktionieren nur auf einem echten iPhone im Heimnetz, nicht im Simulator.

## Fritzbox vorbereiten

1. **Heimnetz > USB / Speicher**: „Zugriff über ein Netzlaufwerk (SMB) aktiv“ einschalten.
2. **System > FRITZ!Box-Benutzer**: pro Familienmitglied einen Benutzer mit „Zugang zu NAS-Inhalten“ (Lesen und Schreiben).
3. In der App: Adresse `fritz.nas`, Freigabe `FRITZ.NAS`, Benutzer und Passwort eintragen, „Verbindung testen“.

## Vorführmodus

Startargument `-demoScreen done|uploading|errors|empty|onboarding|settings` zeigt Beispieldaten. Damit erzeugt GitHub Actions bei jedem Pull Request Bildschirmfotos (hell und dunkel) im Zweig `screenshots`.

## Tests

- Sync-Kern: im Ordner `Packages/FotoSyncCore` `swift test` ausführen oder `Package.swift` in Xcode öffnen und ⌘U.
- Bei jedem Pull Request laufen automatisch die Tests unter Linux und macOS, und die App wird für iOS gebaut (`.github/workflows/tests.yml`).
