# Local Picture Nest neu verlinken (LGPL 2.1)

Local Picture Nest (auf dem iPhone «Picture Nest») verwendet die Bibliotheken [AMSMB2](https://github.com/amosavian/AMSMB2) und [libsmb2](https://github.com/sahlberg/libsmb2). Beide stehen unter der GNU Lesser General Public License 2.1. Du darfst sie verändern und Picture Nest mit deiner veränderten Fassung neu verlinken.

Dieses Paket enthält dafür die Objektdateien (`objects/*.o`) von Picture Nest ohne AMSMB2/libsmb2 sowie die Liste der gelinkten Dateien (`*.LinkFileList`).

## So geht's (macOS mit Xcode)

1. Die passende Version von AMSMB2 (siehe `VERSION.txt` und `project.yml` des Commits) klonen und nach Wunsch verändern.
2. AMSMB2 für `arm64-apple-ios` bauen, z. B. als statische Bibliothek.
3. Die Objektdateien aus `objects/` zusammen mit deiner Bibliothek und den iOS-Frameworks (`Photos`, `BackgroundTasks`, `Network`, `Security`, `UserNotifications`, `SwiftUI`) für `arm64-apple-ios26.0` linken.
4. Das Ergebnis mit deinem eigenen Apple-Entwicklerzertifikat signieren und auf dein Gerät laden.

Fragen: infoofficeswiss@gmail.com

## Für den Anbieter

- Bei jedem Lauf des Workflows **TestFlight** entsteht das Paket `lgpl-kit-build-<Nr>` als Artefakt (90 Tage).
- Das Paket jeder Version, die im App Store ausgeliefert wird, herunterladen und **mindestens drei Jahre** aufbewahren, um Anfragen zu beantworten.
- Der Hinweis mit dem Angebot steht in der App unter Einstellungen > Open-Source-Lizenzen.
