# AMSMB2 (eingebettete Kopie)

Kopie von [AMSMB2](https://github.com/amosavian/AMSMB2) 3.4.0 mit
[libsmb2](https://github.com/sahlberg/libsmb2) (Stand `1c7d607`), Lizenz LGPL 2.1.

## Änderung

libsmb2 verschlüsselt (SMB3) und signiert mit einer einfachen AES-Implementierung, die für
jeden 16-Byte-Block den Schlüssel neu aufbereitet. Auf dem iPhone ergab das nur ca. 1,5 MB/s.
Unter Apple-Systemen rechnen jetzt CBC-MAC und CTR (AES-CCM) sowie AES-CMAC über
CommonCrypto (Hardware-AES) in grossen Stücken. Ergebnis bitgleich, geprüft durch die
SMB-Integrationstests gegen Samba mit Verschlüsselung.

Geänderte Dateien: `Dependencies/libsmb2/lib/aes128ccm.c`, `Dependencies/libsmb2/lib/smb2-signing.c`
(Abschnitte mit `FotoNest` markiert). Entfernt wurden nur Dateien für andere Plattformen.
- `AMSMB2/AMSMB2.swift`: kein `fsync` nach jedem Upload (FotoNest prüft die Grösse auf dem NAS).

## Sicherheitskorrekturen (Dezember 2026)

Schutz gegen einen bösartigen SMB-Server oder einen Angreifer im selben Netz, der Antworten
fälscht. Alle Stellen sind mit `FotoNest` markiert.

- `lib/init.c`, `lib/socket.c`: Obergrenze für verkettete Antworten (CVE-2025-57632,
  Schreiben über das Feld `iov[SMB2_MAX_VECTORS]` hinaus).
- `lib/smb2-data-file-info.c`, `lib/smb2-data-filesystem-info.c`,
  `lib/smb2-cmd-query-directory.c`, `lib/libsmb2.c`: Namenslängen und Eintragsabstände werden
  gegen die empfangenen Daten geprüft (Lesen über das Ende, doppeltes `free` bei fehlerhaften
  Ordnerlisten, vgl. CVE-2026-110712).
- `lib/socket.c`: Ist die Verbindung verschlüsselt, werden nach der Anmeldung nur noch
  verschlüsselte Antworten angenommen; ist sie signiert, nur noch signierte. Vorher genügte es,
  eine Antwort unverschlüsselt bzw. ohne Signatur-Flag einzuschleusen.
- `lib/smb3-seal.c`: Nonce der Verschlüsselung aus `arc4random_buf` statt `random()`.
- `lib/ntlmssp.c`, `lib/smb2-cmd-negotiate.c` (nur Server-Modus, von FotoNest nicht genutzt):
  Längenprüfungen.
- `AMSMB2.swift`: `uploadItem(at:toPath:fileDate:progress:)` setzt nach dem Schreiben über die noch offene Datei Erstell- und Änderungsdatum (Aufnahmedatum). Eine Rückfrage statt drei mit `setAttributes` danach. Markiert mit „FotoNest“.
