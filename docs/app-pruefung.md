# Local Picture Nest: App-Prüfung bei Apple

Apples Prüfer haben kein NAS im Heimnetz. Ohne Hinweise und Video lehnen sie Apps wie
Picture Nest oft mit „App funktioniert nicht“ (Richtlinie 2.1) ab. Darum in App Store Connect
unter *App-Prüfung > Hinweise* den englischen Text unten einfügen und das Video verlinken
oder anhängen. Ein Demo-Konto ist nicht nötig, die App hat keine Anmeldung: bei
„Anmeldung erforderlich“ das Häkchen weglassen.

## Hinweise für die Prüfer (Englisch, zum Einfügen)

```
Local Picture Nest (home screen name “Picture Nest”) backs up the user's photos and videos to their own NAS (network storage) on
their home network over SMB2/SMB3, for example the USB storage of a FRITZ!Box router.
There is no server, no account and no sign-in. Photos are never sent anywhere except
to the NAS address the user enters.

No VPN functionality: this is not a VPN app. It does not use the NetworkExtension framework, has no VPN
entitlement and does not create, configure or offer a VPN. It collects no user information using VPN, so nothing
is used, shared or stored. If the user turns on "back up on the go" (off by default), the app can reach the NAS
through a VPN set up separately in iOS or another app (e.g. WireGuard). It has a how-to text for that and checks
on the device whether a VPN is active, only for status and error messages. That yes/no leaves the iPhone only
in the log of an error report the user chooses to e-mail.

Testing without a NAS: the app needs an SMB share on the local network to back up.
A short video is attached, filmed on a physical iPhone with a FRITZ!Box router and a USB SSD:
setup, connection test, choosing the folder on the NAS, the purchase screen and a running backup.
No sound, some parts cut, private photos blurred.

If you have an SMB share available (e.g. macOS: System Settings > General > Sharing >
File Sharing, add a folder and a user), enter in Picture Nest:
  Address: the Mac's IP address, Share: the shared folder name,
  User and password: the macOS user, then tap "Test connection" and "Back up now".

Trial and purchase: the app is free to download. "7-day Trial" is a free non-consumable
in-app purchase; "Full Version" is a one-time non-consumable purchase. The screen shown
right after setup states the duration, the price and what stops after the trial (new backups).
Restoring photos from the NAS always stays available. No subscription. "Restore purchases" is
on the same screen, also reachable via Settings > Full version.

Permissions:
- Photos: to read and back up photos and videos (limited access is supported).
- Local Network: to reach the NAS on the home network.
- Notifications (optional): backup reminder, morning report, NAS nearly full, end of the 7-day trial.
- Contacts (optional, off by default): only if the user turns on "Contacts (vCard)".
- Location "Always" (optional, off by default): only for "Back up when I get home". The app
  monitors one region around the user's home so iOS can wake it on arrival and start the backup.
  The point is stored on the iPhone only and never transferred; no routes are recorded.
- Add photos (optional): only for "Restore", to put photos chosen on the NAS back into Photos.


Free up space (optional): the user can delete backed-up photos from the iPhone or replace
them with smaller copies. Before that, the app verifies on the NAS that every file exists
with the same size and, by default, the same SHA-256 checksum. "Delete without checking" relies on the
app's own backup record and shows a warning. Deletion always goes through the iOS system confirmation.

Background: backups run overnight with BGProcessingTask while charging, and
"Back up now" starts at once and uses BGContinuedProcessingTask so it can finish with system progress UI.
If iOS does not run that task, the app shows its own Live Activity with the progress instead.

Widget: the app stores backup counts and the last backup time in a shared App Group so the widget can show them.
Second destination (optional, off by default): copies the same files to a second NAS the user enters.
Family overview: after each backup the app writes a small status file (first name, device type, app version,
times, counts and the last status message) to the user's own NAS; family members using the same NAS see it in the app.

Encryption: SMB3 encryption (AES via Apple's CommonCrypto) to the user's own NAS only.
```

## Drehbuch fürs Prüfvideo (1 bis 2 Minuten)

Apple verlangt bei Apps, die ein Gerät voraussetzen, ein gefilmtes Video, ausdrücklich **keine
Bildschirmaufnahme**: Es muss die App auf einem echten Apple-Gerät zeigen, während sie sich mit
dem Gerät verbindet und damit arbeitet ([App Review Help, „Required hardware“](https://developer.apple.com/help/app-review/before-submitting-for-review/complete-review),
Stand Dezember 2026). Ob Apple die FRITZ!Box dazu zählt, steht dort nicht; wir gehen davon aus.

Darum mit einem zweiten Handy filmen, quer oder hoch, ohne Ton. Das iPhone liegt neben der
FRITZ!Box, beide sind im Bild. Bildschirm hell stellen, Spiegelungen vermeiden.

Vorher:

- Den Build aus TestFlight nehmen, nicht die Testversion: nur er zeigt die Kaufansicht.
- App-Sprache auf Englisch stellen (iOS-Einstellungen > Picture Nest > Sprache).
- App löschen und neu installieren, damit die Begrüssung kommt.
- Mitteilungen stumm schalten. Nur unverfängliche Fotos zeigen (notfalls beim Fotozugriff
  „Limited Access“ wählen und einige aussuchen).

Ablauf:

1. FRITZ!Box mit eingestecktem USB-Speicher zeigen, dann auf das iPhone schwenken.
2. Picture Nest frisch öffnen: Begrüssung, „Let's go“, Fotozugriff erlauben.
3. Einstellungen: Vorname, Adresse `fritz.nas`, Freigabe `FRITZ.NAS`, Benutzer und Passwort
   eintragen (beim Tippen des Passworts die Tastatur verdecken), „Test connection“ antippen,
   grünes Ergebnis zeigen, „Save“. Mitteilungen erlauben; fragt iOS, ob es das Passwort
   speichern soll, „Not Now“ antippen.
4. In der Kaufansicht „Try free for 7 days“ antippen und bestätigen. Dann „Back up now“
   antippen und den Fortschritt einige Sekunden zeigen, die FRITZ!Box mit im Bild.
5. In die Dateien-App wechseln, Netzlaufwerk der FRITZ!Box öffnen und den Ordner
   `Fotos/<Vorname>/<Jahr>/<Monat>` mit den gerade gesicherten Fotos zeigen.
6. Zurück in Picture Nest: „Everything backed up“.

Das Video nie ins Repository legen, es ist öffentlich. In App Store Connect bei den
Prüfhinweisen unter „Anhang“ hochladen. Private Fotos, Mails und Codes vorher unkenntlich machen.

### Simulierte Vorlage

`ReviewVideo/record.sh` spielt den Ablauf mit der echten App im iPhone-Simulator durch und nimmt
ihn auf (GitHub: *Actions > Prüfvideo (Simulation)*, Ergebnis im Zweig `review-video`). iPhone,
App Store und FRITZ!Box sind dabei nachgestellt. Auf langsamen Rechnern bricht der nachgebaute
Kauf manchmal ab („Unable to Complete Request“), dann neu starten. Der letzte Teil (Ordner in
„Wiederherstellen“) ist noch nie ganz durchgelaufen. Das Video ist nur eine Vorlage zum Nachfilmen und
darf nicht als Aufnahme mit echtem Gerät bei Apple eingereicht werden.
