# SwissPhotoSafe ohne Mac testen (Windows-PC + kostenlose Apple-ID)

So kommt SwissPhotoSafe auf dein iPhone, ohne Mac und ohne bezahltes Entwicklerkonto. GitHub baut die App, du installierst sie mit dem Gratis-Programm **Sideloadly** und deiner normalen Apple-ID.

## Was du wissen solltest

| Punkt | Mit kostenloser Apple-ID |
| --- | --- |
| Laufzeit | Die App startet **7 Tage** lang. Danach einfach erneut mit Sideloadly installieren. Einstellungen und Warteschlange bleiben erhalten. |
| Anzahl Apps | Höchstens 3 selbst installierte Apps gleichzeitig, höchstens 10 neue App-IDs pro 7 Tage. |
| Nachtlauf (Hintergrund) | Funktioniert, braucht keine besondere Berechtigung. Ist die App abgelaufen, läuft aber auch der Nachtlauf nicht mehr. |
| „Jetzt sichern“ mit Live-Aktivität | Funktioniert (ab iOS 26). |
| Erinnerungs-Mitteilung | Funktioniert (lokale Mitteilung, kein Push nötig). |
| Zugriff auf Fotos und Heimnetz (NAS) | Funktioniert, iOS fragt wie gewohnt nach. |
| Familie | Jedes iPhone muss an den PC und alle 7 Tage erneuert werden. Für die ganze Familie ist später TestFlight mit dem bezahlten Konto bequemer. |

## Einmalig: PC vorbereiten

1. **iTunes und iCloud in der Web-Version** installieren, nicht aus dem Microsoft Store. Falls die Store-Versionen schon drauf sind, zuerst deinstallieren. Die richtigen Download-Links stehen auf [sideloadly.io](https://sideloadly.io).
2. **Sideloadly** von [sideloadly.io](https://sideloadly.io) herunterladen und installieren.
3. iPhone per Kabel anschließen, entsperren und bei „Diesem Computer vertrauen?“ auf **Vertrauen** tippen.

## Einmalig: iPhone vorbereiten

1. **Einstellungen > Datenschutz & Sicherheit > Entwicklermodus** einschalten. Das iPhone startet neu, danach „Einschalten“ bestätigen.
   (Der Schalter erscheint oft erst, nachdem Sideloadly einmal versucht hat, eine App zu installieren. Dann Schritt 3 unten machen und hierher zurückkommen.)

## App herunterladen

1. Auf GitHub im Repository rechts auf **Releases** und dort **Testversion** öffnen.
2. **SwissPhotoSafe.ipa** herunterladen. Dort liegt immer der neueste Stand von `main`.

(Alternativ: **Actions > Testversion (.ipa)** > neuester Lauf > Artefakt **SwissPhotoSafe-ipa**. Das ist eine ZIP-Datei, darin liegt die .ipa.)

## Installieren

1. Sideloadly öffnen. Oben sollte dein iPhone stehen.
2. Die Datei **SwissPhotoSafe.ipa** in das Sideloadly-Fenster ziehen.
3. Bei **Apple account** deine Apple-ID eintragen und auf **Start** klicken. Passwort eingeben, bei Zwei-Faktor-Code den Code vom iPhone eintragen.
   Sideloadly meldet sich damit bei Apple an, um die App für dein Gerät zu signieren. Wer vorsichtig ist, legt dafür eine zweite, kostenlose Apple-ID an.
4. Warten bis „Done“ erscheint.
5. Auf dem iPhone: **Einstellungen > Allgemein > VPN und Geräteverwaltung**, deine Apple-ID antippen und **Vertrauen**.
6. SwissPhotoSafe öffnen, Zugriff auf alle Fotos und aufs lokale Netzwerk erlauben, Mitteilungen erlauben, NAS-Daten eintragen und „Verbindung testen“.

## Nach 7 Tagen erneuern

- iPhone anschließen, in Sideloadly dieselbe .ipa (oder eine neuere) mit **derselben Apple-ID** installieren. Die Daten in der App bleiben erhalten.
- Bequemer: In Sideloadly die automatische Erneuerung („Sideloadly Daemon“) einschalten. Dann erneuert der PC die App selbst, wenn das iPhone im selben WLAN oder am Kabel ist und der PC läuft.

## Testen

- **Jetzt sichern**: Knopf drücken, App verlassen. Oben bzw. auf dem Sperrbildschirm erscheint der Fortschritt.
- **Nachtlauf**: In den Einstellungen eine Uhrzeit wählen, iPhone abends ans Ladegerät, App nicht aus der App-Übersicht wegwischen. Am Morgen in der App nachsehen. iOS entscheidet selbst, wann genau es losgeht; in den ersten Nächten kann es auch einmal ausfallen.
- Auf dem NAS liegen die Dateien unter `Fotos/<Name>/<Jahr>/<Monat>`.

## Häufige Probleme

| Meldung | Lösung |
| --- | --- |
| iPhone wird nicht erkannt, `NP_E_CONN_FAILED`, `AFC_E_MUX_ERROR` | iTunes aus dem Microsoft Store deinstallieren und die Web-Version installieren. Kabel und „Vertrauen“ prüfen. |
| „Maximum number of apps“ | Eine andere selbst installierte App löschen (höchstens 3). |
| „You can create up to 10 App IDs every 7 days“ | Ein paar Tage warten oder dieselbe Bundle-ID weiterverwenden (nicht ändern). |
| App startet nicht mehr / ist ausgegraut | Die 7 Tage sind um: erneut installieren. |
| „Nicht vertrauenswürdiger Entwickler“ | Schritt 5 unter „Installieren“. |
