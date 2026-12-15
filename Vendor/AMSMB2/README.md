# AMSMB2 (eingebettete Kopie)

Kopie von [AMSMB2](https://github.com/amosavian/AMSMB2) 3.4.0 mit
[libsmb2](https://github.com/sahlberg/libsmb2) (Stand `1c7d607`), Lizenz LGPL 2.1.

## Änderung

libsmb2 verschlüsselt (SMB3) und signiert mit einer einfachen AES-Implementierung, die für
jeden 16-Byte-Block den Schlüssel neu aufbereitet. Auf dem iPhone ergab das nur ca. 1,5 MB/s.
Unter Apple-Systemen rechnen jetzt CBC-MAC und CTR (AES-CCM) sowie AES-CMAC über
CommonCrypto (Hardware-AES) in grossen Stücken. Ergebnis bitgleich, geprüft durch die
SMB-Integrationstests gegen Samba mit Verschlüsselung.

Geänderte Dateien: `Dependencies/libsmb2/lib/aes128ccm.c`, `Dependencies/libsmb2/lib/smb2-signing.c`,
`Dependencies/libsmb2/lib/aes.c` (Abschnitte mit `FotoNest` markiert). Seit Dezember 2026 rechnet auf
Apple-Systemen auch der einzelne AES-Block (`AES128_ECB_encrypt/decrypt`) über CommonCrypto; die
eigene AES-Umsetzung von libsmb2 wird dort nicht mehr mitkompiliert. Die App verschlüsselt damit
nur noch mit der Kryptografie von iOS (wichtig für die Exportkontrolle, siehe README der App). Entfernt wurden nur Dateien für andere Plattformen.
- `AMSMB2/AMSMB2.swift`: kein `fsync` nach jedem Upload (FotoNest prüft die Grösse auf dem NAS).
- `AMSMB2/AMSMB2.swift`: `uploadItem(at:toPath:fileDate:progress:)` setzt nach dem Schreiben über die
  noch offene Datei Erstell- und Änderungsdatum (Aufnahmedatum), eine Rückfrage statt drei.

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
- `lib/smb2-data-filesystem-info.c`: feste Felder der Volume-Info erst nach der Längenprüfung lesen
  (CVE-2026-110713).
- `lib/smb2-data-security-descriptor.c`: `AclSize` unter 8 wird abgewiesen, vorher lief die Länge
  unter (CVE-2026-110714).
- CVE-2026-115505 (`lib/dcerpc.c`, Freigaben auflisten) betrifft FotoNest nicht: Die App listet keine
  Freigaben auf, `smb2_share_enum_async` wird nie aufgerufen.
- `lib/ntlmssp.c`, `lib/smb2-cmd-negotiate.c` (nur Server-Modus, von FotoNest nicht genutzt):
  Längenprüfungen.
