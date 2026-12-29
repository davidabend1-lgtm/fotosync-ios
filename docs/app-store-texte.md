# Local Picture Nest: Texte für App Store Connect

Zum Einfügen in App Store Connect unter *App-Informationen* und *Version* je Sprache
(Deutsch ist die Hauptsprache; Englisch, Französisch, Spanisch und Italienisch als weitere
Lokalisierungen hinzufügen). Grenzen von Apple: Name und Untertitel je 30 Zeichen,
Werbetext 170, Schlüsselwörter 100 (mit Komma getrennt, ohne Leerzeichen).

URLs (nach dem Einrichten von GitHub Pages anpassen):

- Datenschutz: `…/datenschutz.html` (Deutsch), `…/en/privacy.html` (alle anderen Sprachen)
- Support: `…/support.html` (Deutsch), `…/en/support.html` (alle anderen Sprachen)

Name auf dem Home-Bildschirm (unter dem Symbol): **Picture Nest** (`CFBundleDisplayName`, alle Sprachen).
Im App Store heisst die App **Local Picture Nest**. In der App und in Kurzbefehlen/Siri erscheint «Picture Nest».

Bildschirmfotos: Zweig `screenshots`, Ordner `store/<sprache>/` (6,9 Zoll).

## Angaben in App Store Connect (Stand 21. Dezember 2026)

- **App-Datenschutz (Datenschutz-Etiketten):** „Nein, wir erfassen keine Daten von dieser App.“
  Begründung: Fotos, Kontakte, Standort und Zugangsdaten verlassen das iPhone nur Richtung eigenes NAS
  der Nutzerin bzw. des Nutzers. Fehlerberichte schickt die Person freiwillig per eigener Mail-App,
  das fällt unter Apples Ausnahme für optionale, selbst ausgelöste Rückmeldungen. Kommt später
  Analyse, ein Server oder ein Konto dazu, müssen die Etiketten und `PrivacyInfo.xcprivacy` angepasst werden.
- **Preis:** Die App ist im Store **gratis**. 7 Tage Testphase, danach einmalig 9,99 € als In-App-Kauf
  (nicht verbrauchbar), kein Abo (Davids Vorgabe vom 21. Dezember 2026). Den Betrag nicht in die Beschreibung
  schreiben, Apple zeigt ihn je Land selbst an.
  Voraussetzung ist der angenommene Vertrag für bezahlte Apps samt Bank- und Steuerangaben.
  Danach fürs App Store Small Business Program anmelden (15 % statt 30 % Anteil für Apple).
- **Datenschutz-URL / Support-URL:** siehe oben.
- **Exportkontrolle:** siehe README, Abschnitt „Verkauf im App Store“ (nur Verschlüsselung von iOS).
- **Altersfreigabe:** alle Fragen mit „Keine“ beantworten (kein Web-Zugang, keine Nutzerinhalte für andere) → 4+.
- **EU-Digital Services Act (DSA):** Beim Verkauf in der EU muss der Händlerstatus angegeben werden.
  Als Händler zeigt Apple Name, Adresse, Telefonnummer und E-Mail im EU-Storefront öffentlich an.
  **Achtung:** Wir geben bewusst nirgends eine Telefonnummer an (Kontakt nur per E-Mail). Apple verlangt
  für den Händlerstatus aber eine verifizierte Telefonnummer; ohne sie lässt sich die DSA-Angabe ggf.
  nicht abschliessen, und die App erscheint dann nicht in den EU-Storefronts, also auch nicht in
  Deutschland (Schweiz und Rest der Welt sind nicht betroffen). Ausweg später: eine separate Nummer nur für Apple/DSA.
- **Anbieteradresse (Impressum, Datenschutz, App Store Connect):** David-Christopher Abend,
  Tempelhofer Str. 36, 51375 Leverkusen, Deutschland; E-Mail infoofficeswiss@gmail.com, keine Telefonnummer.
  Wegen der deutschen Adresse: Impressum nach § 5 DDG (Support-Seite und App unter „Impressum“),
  Datenschutzerklärung nach DSGVO (zuständige Aufsicht: LDI NRW), für Schweizer Nutzer zusätzlich DSG.
  Hinweis: Nach EuGH (C-298/07) braucht ein Impressum neben der E-Mail einen zweiten schnellen
  Kontaktweg, der aber kein Telefon sein muss (z. B. ein Kontaktformular). Bei Abmahnrisiko später ein
  Kontaktformular auf der Support-Seite ergänzen.
- **Marken:** „FRITZ!Box“ nur beschreibend verwenden (kompatibel mit …), nie im App-Namen, Untertitel
  oder Symbol. Keine fremden Marken wie „Synology“ in den Schlüsselwörtern (Richtlinie 2.3.7).
  „FRITZ!Box“ in den Schlüsselwörtern ist ein kleines Risiko: Beanstandet Apple es, dort ersatzlos streichen.

---

## Deutsch (de-DE, auch für de-CH)

**Name:** Local Picture Nest
**Untertitel:** Foto-Backup aufs eigene NAS

**Werbetext:**
Deine Fotos sicher zu Hause: Local Picture Nest kopiert Fotos und Videos nachts beim Laden auf dein eigenes NAS. Ohne Cloud, ohne Abo, ohne Konto.

**Beschreibung:**
Local Picture Nest sichert die Fotos und Videos deines iPhones auf das NAS deiner FRITZ!Box oder ein anderes Netzlaufwerk (SMB) in deinem Heimnetz. Deine Bilder bleiben bei dir: keine Cloud, kein Konto, keine Werbung, kein Tracking.

• Automatisch: nachts am Ladegerät, nach deinem Zeitplan, oder jederzeit mit „Jetzt sichern“
• Originale: jedes Foto und Video unverändert, mit Aufnahmedatum, Ort und Kameradaten. Auf Wunsch auch die Videos von Live Photos und bearbeitete Fassungen
• Ordentlich abgelegt: nach Jahr und Monat, z. B. 2027/Jan2027, für jede Person der Familie ein eigener Ordner
• Für grosse Mediatheken gebaut: Zehntausende Fotos, lange Videos, Unterbrechungen. Es geht immer dort weiter, wo es aufgehört hat, ohne doppelte Dateien
• Schnell: mehrere Verbindungen gleichzeitig, Anzeige von Fortschritt, MB/s und Restzeit
• Sicher: SMB3-Verschlüsselung, Passwort nur im iOS-Schlüsselbund
• Wach-Modus: dunkler Nachttisch-Bildschirm mit Uhr und Fortschritt für die erste grosse Sicherung
• Zusätzlich: Ordner aus der Dateien-App und deine Kontakte (vCard) mitsichern
• Speicher freigeben: Gesichertes vom iPhone löschen oder durch kleinere Kopien ersetzen, nach Jahren, einzeln, nur Fotos, Videos, Bildschirmfotos oder lange Videos. Vor dem Löschen vergleicht die App jede Datei mit der Kopie auf dem NAS (Prüfung abschaltbar)
• Sicherung prüfen: schaut nach, ob jedes gesicherte Foto wirklich noch auf dem NAS liegt, und sichert fehlende auf Wunsch neu. Dazu ein Verlauf der letzten Sicherungen
• Wiederherstellen: Fotos und Videos vom NAS zurück aufs iPhone holen
• Auch unterwegs: auf Wunsch über dein eigenes VPN sichern
• Doppelt sicher: auf Wunsch zusätzlich auf ein zweites NAS sichern
• Alles im Blick: Widget, Zeitreise nach Jahren, freier Speicher auf dem NAS und der Stand der ganzen Familie
• 7 Tage kostenlos testen, danach einmal freischalten (In-App-Kauf). Kein Abo
• Wähle selbst: alle Fotos, nur die letzten Tage, Monate oder Jahre, oder einzelne Fotos
• Anleitung für die FRITZ!Box direkt in der App

Voraussetzung: ein NAS mit SMB2 oder SMB3 im eigenen WLAN, z. B. eine FRITZ!Box mit USB-Speicher.

Entwickelt in der Schweiz. Deine Fotos werden nirgends hochgeladen, auch in keine Cloud: Sie bleiben auf deinem eigenen NAS.

FRITZ!Box ist eine Marke der FRITZ! GmbH. Local Picture Nest ist ein unabhängiges Produkt und steht in keiner Verbindung zur FRITZ! GmbH.

**Schlüsselwörter:**
Backup,NAS,FRITZ!Box,Fritzbox,SMB,Sicherung,Foto,Video,Netzlaufwerk,Mediathek,Heimnetz,offline

**Neu in dieser Version:**
Erste Version im App Store.

---

## English (en-US, en-GB)

**Name:** Local Picture Nest
**Subtitle:** Photo backup to your own NAS

**Promotional text:**
Keep your photos safe at home: Local Picture Nest copies photos and videos to your own NAS overnight while charging. No cloud, no subscription, no account.

**Description:**
Local Picture Nest backs up your iPhone's photos and videos to the NAS of your FRITZ!Box or any other SMB network drive on your home network. Your pictures stay with you: no cloud, no account, no ads, no tracking.

• Automatic: overnight while charging, on your own schedule, or any time with “Back up now”
• Originals: every photo and video unchanged, with capture date, location and camera data. Optionally also Live Photo videos and edited versions
• Neatly organised: by year and month, e.g. 2027/Jan2027, with a separate folder for each family member
• Built for large libraries: tens of thousands of photos, long videos, interruptions. It always continues where it stopped, without duplicates
• Fast: several connections at once, with progress, MB/s and time remaining
• Secure: SMB3 encryption, password kept only in the iOS Keychain
• Awake mode: a dark bedside screen with clock and progress for the first big backup
• Also: back up folders from the Files app and your contacts (vCard)
• Free up space: delete backed-up items from the iPhone or replace them with smaller copies, by year, one by one, photos, videos, screenshots or long videos. Before deleting, the app compares every file with the copy on the NAS (check can be skipped)
• Check backup: verifies that every backed-up photo is really still on the NAS and backs up missing ones again if you wish. Plus a history of recent backups
• Restore: bring photos and videos back from the NAS to your iPhone
• Away from home: optionally back up through your own VPN
• Doubly safe: optionally back up to a second NAS as well
• Everything in view: widget, coverage by year, free space on the NAS and the status of the whole family
• Try it free for 7 days, then unlock it once (in-app purchase). No subscription
• Your choice: all photos, only the last days, months or years, or selected photos
• FRITZ!Box setup guide right in the app

Requires a NAS with SMB2 or SMB3 on your own Wi‑Fi, e.g. a FRITZ!Box with USB storage.

Developed in Switzerland. Your photos are not uploaded anywhere, not even to a cloud: they stay on your own NAS.

FRITZ!Box is a trademark of FRITZ! GmbH. Local Picture Nest is an independent product and is not affiliated with FRITZ! GmbH.

**Keywords:**
backup,NAS,FRITZ!Box,Fritzbox,SMB,photo,video,network drive,family,home,storage,library,offline

**What's new:**
First release on the App Store.

---

## Français (fr-FR, fr-CA)

**Nom :** Local Picture Nest
**Sous-titre :** Sauvegarde photo sur votre NAS

**Texte promotionnel :**
Vos photos en sécurité chez vous : Local Picture Nest copie photos et vidéos sur votre NAS la nuit pendant la recharge. Sans cloud, sans abonnement, sans compte.

**Description :**
Local Picture Nest sauvegarde les photos et vidéos de votre iPhone sur le NAS de votre FRITZ!Box ou tout autre lecteur réseau SMB de votre réseau domestique. Vos images restent chez vous : pas de cloud, pas de compte, pas de publicité, pas de suivi.

• Automatique : la nuit pendant la recharge, selon votre planning, ou à tout moment avec « Sauvegarder »
• Originaux : chaque photo et vidéo intacte, avec date de prise de vue, lieu et données de l'appareil. En option, les vidéos des Live Photos et les versions modifiées
• Bien rangées : par année et par mois, p. ex. 2027/Janv2027, un dossier par membre de la famille
• Conçu pour les grandes photothèques : des dizaines de milliers de photos, de longues vidéos, des interruptions. La sauvegarde reprend toujours là où elle s'est arrêtée, sans doublons
• Rapide : plusieurs connexions simultanées, avec progression, Mo/s et temps restant
• Sûr : chiffrement SMB3, mot de passe uniquement dans le trousseau iOS
• Mode veille : écran de chevet sombre avec horloge et progression pour la première grande sauvegarde
• En plus : sauvegarde de dossiers de l'app Fichiers et de vos contacts (vCard)
• Libérer de l'espace : supprimer de l'iPhone ce qui est sauvegardé ou le remplacer par des copies réduites, par année, une à une, photos, vidéos, captures d'écran ou longues vidéos. Avant de supprimer, l'app compare chaque fichier avec la copie sur le NAS (vérification désactivable)
• Vérifier la sauvegarde : contrôle que chaque photo sauvegardée est vraiment encore sur le NAS et sauvegarde à nouveau les absentes si vous le souhaitez. Avec un historique des dernières sauvegardes
• Restaurer : récupérez photos et vidéos du NAS sur votre iPhone
• En déplacement : sauvegarde possible via votre propre VPN
• Double sécurité : sauvegarde possible sur un deuxième NAS
• Tout en un coup d'œil : widget, aperçu par année, espace libre sur le NAS et état des sauvegardes de toute la famille
• Essai gratuit de 7 jours, puis déblocage par un achat intégré unique. Sans abonnement
• À vous de choisir : toutes les photos, seulement les derniers jours, mois ou années, ou une sélection
• Guide de configuration FRITZ!Box intégré

Nécessite un NAS SMB2 ou SMB3 sur votre propre Wi‑Fi, p. ex. une FRITZ!Box avec stockage USB.

Développée en Suisse. Vos photos ne sont envoyées nulle part, pas même dans un cloud : elles restent sur votre propre NAS.

FRITZ!Box est une marque de FRITZ! GmbH. Local Picture Nest est un produit indépendant, sans lien avec FRITZ! GmbH.

**Mots-clés :**
sauvegarde,NAS,FRITZ!Box,SMB,photo,vidéo,lecteur réseau,famille,maison,stockage,photothèque

**Nouveautés :**
Première version sur l'App Store.

---

## Español (es-ES, es-MX)

**Nombre:** Local Picture Nest
**Subtítulo:** Copia de fotos en tu NAS

**Texto promocional:**
Tus fotos seguras en casa: Local Picture Nest copia fotos y vídeos a tu propio NAS por la noche mientras se carga. Sin nube, sin suscripción, sin cuenta.

**Descripción:**
Local Picture Nest hace copias de seguridad de las fotos y vídeos de tu iPhone en el NAS de tu FRITZ!Box o en cualquier otra unidad de red SMB de tu red doméstica. Tus imágenes se quedan contigo: sin nube, sin cuenta, sin anuncios, sin rastreo.

• Automático: por la noche mientras se carga, según tu horario o en cualquier momento con «Guardar ahora»
• Originales: cada foto y vídeo sin cambios, con fecha de captura, ubicación y datos de la cámara. Opcionalmente también los vídeos de Live Photos y las versiones editadas
• Bien ordenado: por año y mes, p. ej. 2027/Ene2027, con una carpeta para cada miembro de la familia
• Hecho para fototecas grandes: decenas de miles de fotos, vídeos largos, interrupciones. Siempre continúa donde se quedó, sin duplicados
• Rápido: varias conexiones a la vez, con progreso, MB/s y tiempo restante
• Seguro: cifrado SMB3, contraseña solo en el llavero de iOS
• Modo vigilia: pantalla oscura de mesita con reloj y progreso para la primera copia grande
• Además: copia carpetas de la app Archivos y tus contactos (vCard)
• Liberar espacio: elimina del iPhone lo ya guardado o sustitúyelo por copias reducidas, por años, una a una, fotos, vídeos, capturas o vídeos largos. Antes de eliminar, la app compara cada archivo con la copia del NAS (la comprobación se puede omitir)
• Comprobar la copia: verifica que cada foto guardada sigue realmente en el NAS y, si quieres, vuelve a guardar las que falten. Con un historial de las últimas copias
• Restaurar: recupera fotos y vídeos del NAS en tu iPhone
• Fuera de casa: copia opcional a través de tu propia VPN
• Doble seguridad: copia opcional en un segundo NAS
• Todo a la vista: widget, resumen por años, espacio libre en el NAS y el estado de toda la familia
• Pruébala gratis 7 días y desbloquéala con una única compra integrada. Sin suscripción
• Tú eliges: todas las fotos, solo los últimos días, meses o años, o fotos seleccionadas
• Guía de configuración de la FRITZ!Box en la app

Requiere un NAS con SMB2 o SMB3 en tu propia red Wi‑Fi, p. ej. una FRITZ!Box con almacenamiento USB.

Desarrollada en Suiza. Tus fotos no se suben a ningún sitio, ni siquiera a una nube: se quedan en tu propio NAS.

FRITZ!Box es una marca de FRITZ! GmbH. Local Picture Nest es un producto independiente y no está vinculado a FRITZ! GmbH.

**Palabras clave:**
copia,seguridad,NAS,FRITZ!Box,SMB,foto,vídeo,unidad de red,familia,casa,almacenamiento,fototeca

**Novedades:**
Primera versión en el App Store.

---

## Italiano (it)

**Nome:** Local Picture Nest
**Sottotitolo:** Backup foto sul tuo NAS

**Testo promozionale:**
Le tue foto al sicuro a casa: Local Picture Nest copia foto e video sul tuo NAS di notte mentre l'iPhone è in carica. Senza cloud, senza abbonamento, senza account.

**Descrizione:**
Local Picture Nest esegue il backup di foto e video del tuo iPhone sul NAS della tua FRITZ!Box o su qualsiasi altra unità di rete SMB della tua rete domestica. Le tue immagini restano con te: niente cloud, niente account, niente pubblicità, nessun tracciamento.

• Automatico: di notte in carica, secondo la tua pianificazione o in qualsiasi momento con «Salva ora»
• Originali: ogni foto e video invariati, con data di scatto, luogo e dati della fotocamera. A scelta anche i video delle Live Photo e le versioni modificate
• In ordine: per anno e mese, ad es. 2027/Gen2027, con una cartella per ogni membro della famiglia
• Pensato per librerie grandi: decine di migliaia di foto, video lunghi, interruzioni. Riprende sempre da dove si era fermato, senza duplicati
• Veloce: più connessioni contemporanee, con avanzamento, MB/s e tempo rimanente
• Sicuro: crittografia SMB3, password solo nel portachiavi di iOS
• Modalità veglia: schermo scuro da comodino con orologio e avanzamento per il primo grande backup
• In più: backup di cartelle dell'app File e dei tuoi contatti (vCard)
• Libera spazio: elimina dall'iPhone ciò che è già salvato o sostituiscilo con copie ridotte, per anno, singolarmente, foto, video, screenshot o video lunghi. Prima di eliminare, l'app confronta ogni file con la copia sul NAS (verifica disattivabile)
• Verifica del backup: controlla che ogni foto salvata sia davvero ancora sul NAS e, se vuoi, salva di nuovo quelle mancanti. Con una cronologia degli ultimi backup
• Ripristina: riporta foto e video dal NAS sul tuo iPhone
• Fuori casa: backup facoltativo tramite la tua VPN
• Doppia sicurezza: backup facoltativo anche su un secondo NAS
• Tutto sott'occhio: widget, panoramica per anno, spazio libero sul NAS e stato di tutta la famiglia
• 7 giorni di prova gratuita, poi sblocco con un unico acquisto in-app. Senza abbonamento
• Scegli tu: tutte le foto, solo gli ultimi giorni, mesi o anni, oppure foto selezionate
• Guida alla configurazione della FRITZ!Box nell'app

Richiede un NAS con SMB2 o SMB3 sulla tua rete Wi‑Fi, ad es. una FRITZ!Box con memoria USB.

Sviluppata in Svizzera. Le tue foto non vengono caricate da nessuna parte, nemmeno in un cloud: restano sul tuo NAS.

FRITZ!Box è un marchio di FRITZ! GmbH. Local Picture Nest è un prodotto indipendente e non è collegato a FRITZ! GmbH.

**Parole chiave:**
backup,NAS,FRITZ!Box,SMB,foto,video,unità di rete,famiglia,casa,archivio,libreria,offline

**Novità:**
Prima versione sull'App Store.

---

## Nächstes Update: neue Schlüsselwörter

Erst mit dem Update nach 1.0.0 in die Sprachabschnitte oben übernehmen, zusammen mit der Funktion
„Aufräumen“ (Duplikate). `scripts/store-eintrag.py` liest diesen Abschnitt nicht.

Grund: Apple rät, Wörter aus Name, Untertitel und Kategorie („Foto und Video“) nicht zu wiederholen und
Mehrzahlformen wegzulassen ([App Store Search](https://developer.apple.com/app-store/search/)). Darum fallen
Backup, NAS, Foto und Video weg. Von „FRITZ!Box,Fritzbox“ bleibt eine Schreibweise (Markenrisiko siehe oben).
Die neuen Begriffe sind nach den Funktionen der App gewählt, Suchzahlen lagen nicht vor.

| Sprache | Schlüsselwörter |
|---|---|
| Deutsch | `Fritzbox,SMB,Sicherung,Netzlaufwerk,Speicher,Duplikat,aufräumen,Bilder,übertragen,Festplatte,Familie` |
| English | `Fritzbox,SMB,network drive,storage,duplicate,cleaner,transfer,sync,family,private,offline,library` |
| Français | `Fritzbox,SMB,lecteur réseau,stockage,doublon,nettoyer,transfert,image,famille,privé,disque dur,copie` |
| Español | `Fritzbox,SMB,seguridad,respaldo,disco duro,red,duplicado,limpiar,transferir,imagen,familia,privado` |
| Italiano | `Fritzbox,SMB,disco,rete,archivio,duplicato,pulizia,trasferire,immagine,famiglia,privato,copia,salva` |

## iPhone Duo (ab April 2027 Pflicht)

Ab April 2027 verlangt Apple bei jeder Einreichung auch Bildschirmfotos für das iPhone Duo
([Apple, News](https://developer.apple.com/news/?id=kkphp5qo)). Dafür braucht es Xcode 27.1. Vorher die App
auf dem aufgeklappten Bildschirm prüfen und die Aufnahmen in `tests.yml` und `store-eintrag.py` ergänzen.
