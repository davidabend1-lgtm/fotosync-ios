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

Testing without a NAS: the app needs an SMB share on the local network to back up.
A short screen recording of the full flow on a real iPhone with a FRITZ!Box is
attached / available here: <LINK ZUM VIDEO>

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
- Notifications (optional): reminder if no backup ran for several days, optional morning report,
  warning when the NAS is nearly full, and a notice before and when the 7-day trial ends.
- Contacts (optional, off by default): only if the user turns on "Contacts (vCard)".
- Location "Always" (optional, off by default): only for "Back up when I get home". The app
  monitors one region around the user's home so iOS can wake it on arrival and start the backup.
  The point is stored on the iPhone only and never transferred; no routes are recorded.
- Add photos (optional): only for "Restore", to put photos chosen on the NAS back into Photos.

Away from home (optional, off by default): the app can back up through a VPN the user has set up
in iOS or in another app. Picture Nest contains no VPN itself; cellular use needs a separate switch.

Free up space (optional): the user can delete backed-up photos from the iPhone or replace
them with smaller copies. Before that, the app verifies on the NAS that every file exists
with the same size and, by default, the same SHA-256 checksum (read back from the NAS). The user can explicitly choose "Delete without checking", which
relies on the app's own backup record and shows a warning. Deletion always goes through the iOS system confirmation.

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

Mit der Bildschirmaufnahme des iPhones (Kontrollzentrum) aufnehmen, ohne Ton.
App-Sprache vorher auf Englisch stellen (iOS-Einstellungen > Picture Nest > Sprache),
damit die Prüfer alles lesen können. Passwort nicht zeigen.

1. Picture Nest frisch öffnen: Begrüssung, „Los geht's“, Fotozugriff erlauben.
2. Einstellungen: Vorname, Adresse `fritz.nas`, Freigabe `FRITZ.NAS`, Benutzer,
   Passwort eintragen, „Verbindung testen“ antippen, grünes Ergebnis zeigen.
3. Zurück zur Startseite: In der Kaufansicht „7 Tage kostenlos testen“ antippen und bestätigen.
   Dann „Jetzt sichern“ antippen, Fortschritt einige Sekunden zeigen.
4. In die Dateien-App wechseln, Netzlaufwerk der FRITZ!Box öffnen und den Ordner
   `Fotos/<Vorname>/<Jahr>/<Monat>` mit den gerade gesicherten Fotos zeigen.
5. Zurück in Picture Nest: „Alles gesichert“.

Das Video z. B. als nicht gelistetes YouTube-Video hochladen und den Link oben einsetzen,
oder in App Store Connect bei den Prüfhinweisen als Anhang hinzufügen.
