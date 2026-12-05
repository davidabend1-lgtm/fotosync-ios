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
