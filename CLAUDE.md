# Picture Nest (intern FotoSync)

iOS-App, die Fotos auf das eigene NAS sichert. Überblick: `README.md`.

- Das Xcode-Projekt entsteht aus `project.yml` (`scripts/xcodegen.sh`), nie von Hand ändern.
- Kern und Tests liegen in `Packages/FotoSyncCore` (läuft auch unter Linux: `swift test`), die App in `App/`.
- Texte in der App sind Deutsch (Schweizer Schreibweise) und werden übersetzt, siehe `scripts/translations`.
- `Vendor/AMSMB2` ist eine angepasste Kopie (LGPL), nicht durch das Originalpaket ersetzen.

## Skills in `.claude/skills`

Fremde Anleitungen, Herkunft in `.claude/skills/README.md`. Bei Widerspruch gilt dieses Projekt:

- Ziel bleibt iOS 26 mit `SWIFT_VERSION` 5.0. Neuere Schnittstellen nur mit `#available` und passendem Xcode.
- Kein `asc` installieren: Store-Einträge laufen über `scripts/store-eintrag.py` und `scripts/einreichen.py`,
  die Texte stehen in `docs/app-store-texte.md`, die Prüfhinweise in `docs/app-pruefung.md`.
- Nichts bei Apple einreichen ohne Davids Freigabe.
