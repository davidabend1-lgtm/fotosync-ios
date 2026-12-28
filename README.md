# Local Picture Nest

Im App Store heisst die App **Local Picture Nest**, Untertitel «Foto-Backup aufs eigene NAS». Unter dem Symbol auf dem iPhone steht **Picture Nest**. Frühere Namen: FotoNest (bis 12. Dezember 2026), SwissPhotoSafe (bis 15. Dezember 2026). Die Adresse `picturenest://` öffnet die App; alte Links mit `swissphotosafe://` funktionieren weiter. Intern (Repository, Xcode-Ziel, Code) heisst sie weiter FotoSync; die Bundle-ID bleibt `ch.davidabend.fotonest`.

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

- Gesichert wird nur im WLAN, auf Wunsch auch unterwegs über das eigene VPN. Ist das NAS nicht erreichbar (unterwegs, Fritzbox aus), bricht der Lauf sofort ab, ohne Dateien als fehlerhaft zu markieren.
- Reißt die Verbindung mitten im Lauf ab, bleibt die aktuelle Datei offen und wird beim nächsten Mal fortgesetzt.
- Gelöschte Fotos werden übersprungen statt endlos wiederholt.
- Beendet iOS die Hintergrundzeit, stoppt auch ein laufender Video-Upload sofort und die App meldet sich rechtzeitig zurück.

Gesichert wird pro Foto bzw. Video die Originaldatei, bei RAW+JPEG beide Dateien. Videos von Live Photos und bearbeitete Fassungen lassen sich in den Einstellungen dazuschalten. Von Serienbildern wird das ausgewählte Bild gesichert; Serien mit mehreren Aufnahmen löscht „Speicher freigeben“ deshalb nie.

„Aufräumen“ findet doppelte und ähnliche Fotos, Bildschirmfotos und grosse Videos anhand kleiner Vorschaubilder, alles auf dem iPhone (`CleanupFinder` im Kern, `App/Sources/Cleanup.swift`). Gelöscht wird über denselben Weg wie bei „Speicher freigeben“, also nur, was auf dem NAS liegt. Neu nach Version 1.0.0: Store-Texte und Webseite erwähnen es erst, wenn das Update im App Store ist.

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

## Sicherheit und Datenschutz

- **Passwort** nur im Schlüsselbund (`AfterFirstUnlockThisDeviceOnly`: nachts lesbar, nicht in Backups, nicht auf anderen Geräten). Nie in UserDefaults, nie im Protokoll.
- **SMB**: AMSMB2/libsmb2 spricht nur SMB2/SMB3, nie SMB1. Anmeldung per NTLMv2, Signieren wenn das NAS es anbietet. SMB3-Verschlüsselung wird immer zuerst versucht. Hat sie einmal geklappt, verbindet die App danach nur noch verschlüsselt (Schutz gegen Herabstufen im WLAN). „Verbindung testen“ bestimmt das neu, z. B. nach einem NAS-Wechsel.
- **Fotos**: auch „Ausgewählte Fotos“ wird unterstützt, dann werden nur diese gesichert.
- **Keine Datenerhebung**: kein Server, keine Analyse, keine Werbung. Datenschutz-Manifest: `App/Privacy/PrivacyInfo.xcprivacy`.
- **Empfehlung für die Fritzbox**: pro Person ein eigener FRITZ!Box-Benutzer mit starkem Passwort und NAS-Zugriff nur auf den Fotoordner, SMB1 in der Fritzbox aus.

## Testphase und Einmalkauf

Die App ist im Store gratis, 7 Tage voll nutzbar und danach per Einmalkauf freizuschalten (kein Abo). Nach Ablauf sind nur **neue Sicherungen** gesperrt, Wiederherstellen und alles andere bleiben offen. Code: `App/Sources/Purchase.swift`, Regeln: `TrialPolicy.swift`.

In App Store Connect unter **In-App-Käufe** zwei Produkte vom Typ **Nicht verbrauchbar** anlegen und zusammen mit der ersten Version einreichen (je mit Bildschirmfoto der Kaufansicht):

| Referenzname | Produkt-ID | Preis | Anzeigename |
|---|---|---|---|
| 7-day Trial | `ch.davidabend.fotonest.trial7days` | 0,00 € | 7-Tage-Testphase (en: 7-day Trial) |
| Full Version | `ch.davidabend.fotonest.fullversion` | 9,99 € | Vollversion (en: Full Version) |

- Den Testphasen-Kauf mit Preis 0 und einem Namen nach dem Muster „XX-day Trial“ verlangt Apples Richtlinie 3.1.1. So beginnt die Testphase nach einer Neuinstallation nicht von vorn.
- Voraussetzung ist der angenommene Vertrag für bezahlte Apps mit Bank- und Steuerangaben, sonst liefert Apple keine Preise und niemand kann die Testphase starten.
- Familienfreigabe lässt sich beim Produkt „Full Version“ einschalten, danach aber nicht mehr ausschalten. Für „7-day Trial“ aus lassen.
- Der Kauf gilt nur im Store-Build. `testflight.yml` setzt dafür `PICTURENEST_SALE=STORE_BUILD` und bricht ab, wenn es fehlt. Die Testversion (.ipa) und Builds aus Xcode sind unbegrenzt nutzbar. **Einen Store-Build deshalb nur über den Workflow hochladen**, oder in Xcode vorher diese Build-Einstellung setzen.
- In TestFlight sind Käufe gratis (Sandbox).

### Gratis-Codes verteilen

Eigene Lizenzschlüssel erlaubt Apple nicht (Richtlinie 3.1.1). Der erlaubte Weg sind **Angebotscodes** für „Full Version“; sie gehen erst, wenn App und Kauf freigegeben sind:

Schnellster Weg: **Actions > Gratis-Code > Run workflow** mit Code und Anzahl (`scripts/gratis-code.py`, Code ohne Ablauf). Der Code gehört nie ins öffentliche Repository. Von Hand:

1. App Store Connect > App > **In-App-Käufe** > **Full Version** > **Angebotscodes** > Angebot erstellen: alle drei Kundengruppen, alle Länder, **kostenloses Angebot**.
2. Codes dazu erstellen:
   - **Eigener Code** mit selbst gewähltem Wort und Höchstzahl an Einlösungen, z. B. für Familie und Freunde.
   - **Einmal-Codes**, jeder nur einmal gültig, mindestens 500 pro Paket, höchstens 6 Monate gültig.
3. Einlösen: in der App unter **Einstellungen > Vollversion > Code einlösen** oder über den Link aus App Store Connect. Pro Apple-Konto einmal je Angebot. Die Freischaltung bleibt wie nach einem Kauf.

## Verkauf im App Store: noch offen

- Bundle-ID ist `ch.davidabend.fotonest` (in `project.yml`). Vor dem ersten Hochladen ggf. ändern, danach nie mehr.
- Datenschutzerklärung und Support-Seite: GitHub Pages für dieses Repository einschalten (Settings > Pages > Branch `main`, Ordner `/docs`). Die App verlinkt bereits auf `https://davidabend1-lgtm.github.io/fotosync-ios/datenschutz.html` bzw. `en/privacy.html` (`AppLinks` in `App/Sources/AboutView.swift`); dieselben Adressen in App Store Connect eintragen. Store-Texte: `docs/app-store-texte.md`, Prüfhinweise und Drehbuch fürs Prüfvideo: `docs/app-pruefung.md`.
- Lizenz: AMSMB2 und libsmb2 stehen unter LGPL 2.1. Erfüllt durch Hinweis, Lizenztext und schriftliches Angebot der Objektdateien in der App (Einstellungen > Open-Source-Lizenzen) und das Paket aus dem TestFlight-Workflow; siehe `docs/LGPL-Neuverlinken.md`. Paket jeder ausgelieferten Version 3 Jahre aufbewahren.
- Exportkontrolle (Verschlüsselung): Die App verschlüsselt nur die SMB3-Verbindung zum eigenen NAS, und zwar ausschliesslich mit CommonCrypto von iOS (seit Dezember 2026 auch der einzelne AES-Block in libsmb2, siehe `Vendor/AMSMB2/README.md`). In App Store Connect bei der Frage nach den Algorithmen deshalb voraussichtlich „Keiner der oben genannten Algorithmen“ (nur Verschlüsselung des Betriebssystems) wählen; dann ist keine Dokumentation und keine Erklärung für Frankreich nötig. Erst nach dieser Bestätigung `ITSAppUsesNonExemptEncryption: false` in `project.yml` setzen. Im Zweifel fachlich bestätigen lassen (US-Exportrecht EAR).
- App-Prüfung: Apple hat kein FRITZ!NAS. In den Prüfhinweisen ein kurzes Video vom echten Ablauf verlinken.

## Veröffentlichen (TestFlight und App Store)

1. In [App Store Connect](https://appstoreconnect.apple.com) unter **Apps > +** eine neue App mit der Bundle-ID oben anlegen.
2. **Hochladen**, eine der beiden Arten:
   - **Xcode**: Ziel „Any iOS Device“, **Product > Archive**, dann im Organizer **Distribute App > App Store Connect**. Vorher in `project.yml` `CURRENT_PROJECT_VERSION` erhöhen und `xcodegen` ausführen.
   - **GitHub Actions**: einmalig die Secrets aus `.github/workflows/testflight.yml` hinterlegen (API-Schlüssel unter App Store Connect > Benutzer und Zugriff > Integrationen). Dann **Actions > TestFlight > Run workflow**. Die Build-Nummer zählt automatisch hoch.
3. Nach ca. 15 Minuten erscheint der Build unter **TestFlight**. Erst intern mit der Familie testen.
4. Store-Eintrag ausfüllen: **Actions > Store-Eintrag > Run workflow** trägt Texte, Bilder, Preise und In-App-Käufe ein (`scripts/store-eintrag.py`, nur für die erste Version). Von Hand bleiben App-Datenschutz, Altersfreigabe und die Kontaktdaten für die Prüfung. Dann Build auswählen, Prüfvideo anhängen und App-Datenschutz veröffentlichen. **Store-Eintrag** mit `pruefung: stand` zeigt, was fehlt, mit `pruefung: einreichen` gehen Version und beide Käufe zusammen an Apple (`scripts/einreichen.py`).
5. Neue Version: `MARKETING_VERSION` in `project.yml` erhöhen (z. B. 1.0.1), dann wieder ab Schritt 2.

Bildschirmfotos für den Store in voller Auflösung (6,9 Zoll) legt die CI bei jedem Pull Request im Zweig `screenshots` unter `store/<sprache>/` ab (de, en, fr, es, it).

## Webseite und Suchmaschinen

`docs/` ist die öffentliche Webseite (GitHub Pages): Produktseite `index.html`, Anleitung `iphone-fotos-auf-fritzbox-sichern.html`, Hilfe und Datenschutz, je mit englischer Fassung unter `docs/en/`.

- Neue Seite: in `docs/sitemap.xml` eintragen, bei Änderungen dort `lastmod` anpassen. Der Workflow `indexnow.yml` meldet die Adressen danach automatisch an Bing und weitere Suchmaschinen. Google liest die Sitemap über die Search Console.
- Eine `robots.txt` wirkt nur im Wurzelverzeichnis der Domain, unter `/fotosync-ios/` wäre sie wirkungslos.
- **Sobald Apple die App freigibt:** in den vier Seiten (Produktseite und Anleitung, de und en) «Bald im App Store» durch den Link `https://apps.apple.com/app/id6850576997` ersetzen und `<meta name="apple-itunes-app" content="app-id=6850576997">` in den Kopf setzen.
- Keine Bewertungen in die strukturierten Daten schreiben, die es nicht wirklich gibt.

## Vorführmodus

Startargument `-demoScreen done|uploading|errors|empty|onboarding|settings|trial-start|trial|trial-over` zeigt Beispieldaten (nur in Debug-Builds). Damit erzeugt GitHub Actions bei jedem Pull Request Bildschirmfotos (hell und dunkel) im Zweig `screenshots`.

## Tests

- Sync-Kern: im Ordner `Packages/FotoSyncCore` `swift test` ausführen oder `Package.swift` in Xcode öffnen und ⌘U.
- Bei jedem Pull Request laufen automatisch die Tests unter Linux und macOS, und die App wird für iOS gebaut (`.github/workflows/tests.yml`).
