import Foundation

/// Baut den festen Zielpfad auf dem NAS:
/// `<root>/<owner>/<JJJJ>/<Monatsordner>/<JJJJMMTT_HHMMSS>_<Name>_<Kurz-ID>.<ext>`
///
/// Der Monatsordner heisst je nach `MonthFolderStyle` "01", "Jan2027" oder "01_Jan2027",
/// der Monatsname in der Sprache der App.
///
/// Der Pfad hängt nur vom Foto ab, nie vom Zeitpunkt des Uploads. Dadurch
/// landet dasselbe Foto immer am selben Ort, und Duplikate entstehen nicht.
public struct RemotePathBuilder: Sendable {
    public let root: String
    public let owner: String
    public let timeZone: TimeZone
    public let monthStyle: MonthFolderStyle
    /// Sprachcode für Monatsnamen ("de", "en", "fr", "es", "it").
    public let language: String
    /// Aufbau der Dateinamen von Fotos, siehe `FileNameStyle`.
    public let nameStyle: FileNameStyle

    public init(root: String, owner: String, timeZone: TimeZone = .current,
                monthStyle: MonthFolderStyle = .number, language: String = "de",
                nameStyle: FileNameStyle = .standard) {
        self.root = Self.sanitizePath(root)
        self.owner = Self.sanitize(owner)
        self.timeZone = timeZone
        self.monthStyle = monthStyle
        self.language = MonthNames.supportedLanguage(language)
        self.nameStyle = nameStyle
    }

    /// Wo dasselbe Foto mit einer anderen Ordner-Einstellung, Sprache oder Art der
    /// Dateinamen liegen würde (z. B. "2027/01" statt "2027/Jan2027", "Dateien" statt "Files").
    /// Liegt es dort schon, wird es nicht noch einmal hochgeladen.
    public func alternativePaths(for asset: AssetDescriptor) -> [String] {
        let primary = path(for: asset)
        guard case .photo(let variant) = asset.kind else {
            // Dateien und Kontakte: derselbe Pfad unter dem Ordnernamen einer anderen Sprache.
            var seen: Set<String> = [primary.lowercased()]
            return MonthNames.languages.compactMap { lang in
                let other = RemotePathBuilder(root: root, owner: owner, timeZone: timeZone,
                                              monthStyle: monthStyle, language: lang).path(for: asset)
                return seen.insert(other.lowercased()).inserted ? other : nil
            }
        }
        var seen: Set<String> = [primary.lowercased()]
        var result: [String] = []
        // Zuerst nur der Dateiname anders (gleicher Ordner), dann andere Ordner.
        for names in [nameStyle] + FileNameStyle.allCases.filter({ $0 != nameStyle }) {
            for style in [monthStyle] + MonthFolderStyle.allCases.filter({ $0 != monthStyle }) {
                for lang in [language] + MonthNames.languages.filter({ $0 != language }) {
                    let other = RemotePathBuilder(root: root, owner: owner, timeZone: timeZone,
                                                  monthStyle: style, language: lang, nameStyle: names)
                    let candidate = other.photoPath(for: asset, variant: variant)
                    if seen.insert(candidate.lowercased()).inserted { result.append(candidate) }
                }
            }
        }
        return result
    }

    public func path(for asset: AssetDescriptor) -> String {
        switch asset.kind {
        case .file:
            // Ordnerstruktur wie auf dem iPhone, jeder Teil bereinigt (kein "..").
            let parts = asset.originalFilename.split(separator: "/").map { Self.sanitize(String($0)) }
            return ([root, owner, FolderNames.files(language)] + parts).filter { !$0.isEmpty }.joined(separator: "/")
        case .contacts:
            return [root, owner, FolderNames.contacts(language), Self.sanitize(asset.originalFilename)]
                .filter { !$0.isEmpty }.joined(separator: "/")
        case .photo(let variant):
            return photoPath(for: asset, variant: variant)
        }
    }

    fileprivate func photoPath(for asset: AssetDescriptor, variant: PhotoVariant) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second],
                                        from: asset.creationDate)
        let year = Self.pad(c.year ?? 0, 4)
        let month = Self.pad(c.month ?? 0, 2)
        let day = Self.pad(c.day ?? 0, 2)
        let hms = (Self.pad(c.hour ?? 0, 2), Self.pad(c.minute ?? 0, 2), Self.pad(c.second ?? 0, 2))

        let (base, ext) = Self.splitExtension(asset.originalFilename)
        let edited = variant == .edit || variant == .editlive
        // Gleiche Kurz-ID für Foto, Live-Video und bearbeitete Fassung: gehören sichtbar zusammen.
        // Sie bleibt in jeder Art von Dateiname, damit nie zwei Fotos gleich heissen.
        let shortID = Self.shortID(asset.baseID)
        var parts: [String]
        switch nameStyle {
        case .standard:
            parts = [year + month + day, hms.0 + hms.1 + hms.2, Self.sanitize(base)]
        case .readableDate:
            parts = ["\(year)-\(month)-\(day)", "\(hms.0)-\(hms.1)-\(hms.2)", Self.sanitize(base)]
        case .originalName:
            parts = [Self.sanitize(base)]
        case .dateOnly:
            parts = ["\(year)-\(month)-\(day)", "\(hms.0)-\(hms.1)-\(hms.2)"]
        }
        if edited { parts.append("bearbeitet") }
        parts.append(shortID)
        var file = parts.joined(separator: "_")
        if !ext.isEmpty { file += "." + Self.sanitize(ext) }

        let folder = MonthNames.folder(month: c.month ?? 1, year: year, style: monthStyle, language: language)
        return [root, owner, year, folder, file].filter { !$0.isEmpty }.joined(separator: "/")
    }

    // MARK: - Hilfsfunktionen

    /// Stabile 8-stellige Hex-ID aus der Foto-ID (FNV-1a, 64 Bit, gekürzt).
    /// Bewusst ohne CryptoKit, damit der Kern auch unter Linux testbar ist.
    static func shortID(_ id: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in id.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        let hex = String(UInt32(truncatingIfNeeded: hash ^ (hash >> 32)), radix: 16)
        return String(repeating: "0", count: max(0, 8 - hex.count)) + hex
    }

    static func pad(_ n: Int, _ width: Int) -> String {
        let s = String(n)
        return String(repeating: "0", count: max(0, width - s.count)) + s
    }

    /// Ersetzt Zeichen, die auf SMB-Freigaben Ärger machen.
    public static func sanitize(_ s: String) -> String {
        let forbidden = Set<Character>(["/", "\\", ":", "*", "?", "\"", "<", ">", "|"])
        let cleaned = String(s.map { ch -> Character in
            if forbidden.contains(ch) || ch.isNewline || ch == "\t" { return "_" }
            return ch
        })
        let trimmed = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        return trimmed.isEmpty ? "_" : trimmed
    }

    static func splitExtension(_ filename: String) -> (String, String) {
        guard let dot = filename.lastIndex(of: "."), dot != filename.startIndex else {
            return (filename, "")
        }
        let base = String(filename[..<dot])
        let ext = String(filename[filename.index(after: dot)...])
        return (base, ext)
    }

    static func trimSlashes(_ s: String) -> String {
        s.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    /// Bereinigt einen mehrteiligen Ordnerpfad: jeder Teil wie `sanitize`, leere Teile sowie
    /// "." und ".." fallen weg. So kann kein Eintrag (auch kein Ordnername vom NAS) aus dem
    /// gewählten Ordner hinausführen.
    public static func sanitizePath(_ s: String) -> String {
        s.split(whereSeparator: { $0 == "/" || $0 == "\\" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0 != "." && $0 != ".." }
            .map { sanitize($0) }
            .joined(separator: "/")
    }
}

/// Namen der Ordner für Dateien und Kontakte, in der Sprache der App.
/// Fest hinterlegt, damit sich ein Name nie ändert (sonst entstünden doppelte Dateien).
public enum FolderNames {
    static let filesTable = ["de": "Dateien", "en": "Files", "fr": "Fichiers", "es": "Archivos", "it": "File"]
    static let contactsTable = ["de": "Kontakte", "en": "Contacts", "fr": "Contacts", "es": "Contactos", "it": "Contatti"]

    public static func files(_ language: String) -> String { filesTable[MonthNames.supportedLanguage(language)] ?? "Files" }
    public static func contacts(_ language: String) -> String { contactsTable[MonthNames.supportedLanguage(language)] ?? "Contacts" }
}

/// Wie die Dateien von Fotos auf dem NAS heissen. Die Kurz-ID am Ende bleibt immer.
public enum FileNameStyle: String, CaseIterable, Sendable {
    /// "20270301_101500_IMG_0001_a1b2c3d4.HEIC" (bis Dezember 2026 die einzige Möglichkeit)
    case standard
    /// "2027-03-01_10-15-00_IMG_0001_a1b2c3d4.HEIC"
    case readableDate
    /// "IMG_0001_a1b2c3d4.HEIC"
    case originalName
    /// "2027-03-01_10-15-00_a1b2c3d4.HEIC"
    case dateOnly

    /// Beispiel für die Einstellungen.
    public var example: String {
        switch self {
        case .standard: return "20270301_101500_IMG_0001_a1b2c3d4.HEIC"
        case .readableDate: return "2027-03-01_10-15-00_IMG_0001_a1b2c3d4.HEIC"
        case .originalName: return "IMG_0001_a1b2c3d4.HEIC"
        case .dateOnly: return "2027-03-01_10-15-00_a1b2c3d4.HEIC"
        }
    }
}

/// Wie der Monatsordner auf dem NAS heisst.
public enum MonthFolderStyle: String, CaseIterable, Sendable {
    /// "01", "02", … (bis Dezember 2026 die einzige Möglichkeit)
    case number
    /// "Jan2027", "Feb2027", … in der Sprache der App
    case name
    /// "01_Jan2027", … sortiert im Explorer nach Monat und ist trotzdem lesbar
    case numberAndName
}

/// Feste Monatsabkürzungen für Ordnernamen. Bewusst nicht vom System (DateFormatter):
/// ändert Apple dort eine Schreibweise, entstünden sonst neue Ordner und doppelte Fotos.
public enum MonthNames {
    public static let languages = ["de", "en", "fr", "es", "it"]

    static let table: [String: [String]] = [
        "de": ["Jan", "Feb", "Mär", "Apr", "Mai", "Jun", "Jul", "Aug", "Sep", "Okt", "Nov", "Dez"],
        "en": ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"],
        "fr": ["Janv", "Févr", "Mars", "Avr", "Mai", "Juin", "Juil", "Août", "Sept", "Oct", "Nov", "Déc"],
        "es": ["Ene", "Feb", "Mar", "Abr", "May", "Jun", "Jul", "Ago", "Sep", "Oct", "Nov", "Dic"],
        "it": ["Gen", "Feb", "Mar", "Apr", "Mag", "Giu", "Lug", "Ago", "Set", "Ott", "Nov", "Dic"],
    ]

    /// "de-CH" → "de"; unbekannte Sprachen → "en".
    public static func supportedLanguage(_ code: String) -> String {
        let base = code.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? ""
        return table[base] == nil ? "en" : base
    }

    public static func folder(month: Int, year: String, style: MonthFolderStyle, language: String) -> String {
        let m = min(max(month, 1), 12)
        let number = RemotePathBuilder.pad(m, 2)
        let name = (table[supportedLanguage(language)] ?? table["en"]!)[m - 1] + year
        switch style {
        case .number: return number
        case .name: return name
        case .numberAndName: return number + "_" + name
        }
    }
}
