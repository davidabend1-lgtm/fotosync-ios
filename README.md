# FotoSync

iOS-App, die die Fotos und Videos der Familien-iPhones automatisch auf das FRITZ!NAS sichert: nachts beim Laden und sofort beim Öffnen der App.

Konzept: [Foto-Sync-App für Fritzbox-NAS](https://claude.ai/artifact/NzvyijgaeuHvce5q988AL1)

## Stand

Dieses Repository enthält bisher den **Sync-Kern** (`FotoSyncCore`) als Swift-Paket. Er ist unabhängig von iOS und läuft auch unter macOS und Linux, damit er sich gut testen lässt:

| Datei | Aufgabe |
| --- | --- |
| `SyncEngine.swift` | Arbeitet die Warteschlange ab: Export, Upload als `.partial`, Umbenennen, Fortsetzen, Fehler mit Wartezeit |
| `RemotePathBuilder.swift` | Fester Zielpfad pro Foto: `Fotos/<Name>/<Jahr>/<Monat>/<Datum_Zeit>_<Name>_<ID>.<ext>` |
| `Protocols.swift` | Schnittstellen zu Warteschlange (Datenbank), NAS (SMB) und Fotomediathek (PhotoKit) |
| `InMemoryQueueStore.swift` | Warteschlange im Speicher, für Tests und als Vorlage für die SQLite-Variante |

Die Tests unter `Tests/` prüfen unter anderem 20.000 Fotos mit 10 % Verbindungsabbrüchen: Am Ende liegt jedes Foto genau einmal und vollständig auf dem NAS.

## Noch nicht enthalten

- Die iOS-App selbst (Xcode-Projekt, Oberfläche, Hintergrund-Aufgaben)
- SMB-Anbindung (`RemoteStorage` mit AMSMB2 oder SMBClient)
- PhotoKit-Anbindung (`AssetExporter`, Änderungserkennung)
- Dauerhafte Warteschlange (SQLite)

Diese Teile brauchen einen Mac mit Xcode und kommen als Nächstes.

## Auf dem Mac einrichten

1. Xcode aus dem Mac App Store installieren und einmal starten.
2. Repository klonen: In Xcode **Integrate > Clone…** und die GitHub-Adresse dieses Repositorys eingeben.
3. Tests ausführen: `Package.swift` in Xcode öffnen und **Product > Test** (⌘U) wählen. Oder im Terminal im Projektordner `swift test` ausführen.

Die Tests laufen außerdem automatisch bei jedem Push über GitHub Actions (siehe `.github/workflows/tests.yml`).
