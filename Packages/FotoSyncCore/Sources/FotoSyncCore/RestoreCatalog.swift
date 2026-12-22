import Foundation

/// Fasst die Dateien eines Monatsordners auf dem NAS zu Fotos zusammen, die man
/// zurück aufs iPhone holen kann: Foto und Video eines Live Photos gehören zusammen,
/// eine bearbeitete Fassung ist ein eigener Eintrag.
///
/// Dateinamen wie von `RemotePathBuilder`: `JJJJMMTT_HHMMSS_<Name>_<Kurz-ID>.<ext>`,
/// bearbeitete Fassung `…_<Name>_bearbeitet_<Kurz-ID>.<ext>`. Andere Dateien (von Hand
/// abgelegt) werden einzeln angeboten, wenn sie Bild oder Video sind.
public struct RestoreItem: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case photo, video, livePhoto }

    /// Name der Hauptdatei (Foto bzw. Video), eindeutig im Ordner.
    public var id: String { mainFile }
    public let kind: Kind
    public let mainFile: String
    /// Video eines Live Photos.
    public let pairedVideo: String?
    public let isEdited: Bool
    /// Aufnahmezeit aus dem Dateinamen (Ortszeit), falls erkennbar.
    public let captureDate: Date?
    /// Name, unter dem die Datei auf dem iPhone erscheint, z. B. "IMG_1234.HEIC".
    public let displayName: String
    public let size: Int64

    public init(kind: Kind, mainFile: String, pairedVideo: String?, isEdited: Bool,
                captureDate: Date?, displayName: String, size: Int64) {
        self.kind = kind
        self.mainFile = mainFile
        self.pairedVideo = pairedVideo
        self.isEdited = isEdited
        self.captureDate = captureDate
        self.displayName = displayName
        self.size = size
    }
}

public enum RestoreCatalog {
    public static let imageExtensions: Set<String> = ["heic", "heif", "jpg", "jpeg", "png", "dng", "gif", "tif", "tiff", "webp", "avif"]
    public static let videoExtensions: Set<String> = ["mov", "mp4", "m4v", "3gp", "avi"]

    /// `files`: Name → Grösse in Bytes. Ergebnis nach Aufnahmezeit sortiert (älteste zuerst).
    public static func items(from files: [String: Int64], timeZone: TimeZone = .current) -> [RestoreItem] {
        var images: [String: String] = [:]   // Stamm → Datei
        var videos: [String: String] = [:]
        var raws: [(stem: String, file: String)] = []
        for name in files.keys.sorted() where !name.hasPrefix(".") && !name.hasSuffix(".partial") {
            let (stem, ext) = RemotePathBuilder.splitExtension(name)
            let e = ext.lowercased()
            if e == "dng" { raws.append((stem, name)) }
            else if imageExtensions.contains(e) { images[stem] = name }
            else if videoExtensions.contains(e) { videos[stem] = name }
        }
        var result: [RestoreItem] = []
        for raw in raws {
            if images[raw.stem] == nil {
                images[raw.stem] = raw.file
            } else {
                // RAW+JPEG: beide liegen unter demselben Namen, die RAW-Datei ist ein eigener Eintrag.
                result.append(make(stem: raw.stem, main: raw.file, paired: nil, kind: .photo,
                                   files: files, timeZone: timeZone))
            }
        }
        for (stem, image) in images {
            let video = videos.removeValue(forKey: stem)
            result.append(make(stem: stem, main: image, paired: video, kind: video == nil ? .photo : .livePhoto,
                               files: files, timeZone: timeZone))
        }
        for (stem, video) in videos {
            result.append(make(stem: stem, main: video, paired: nil, kind: .video, files: files, timeZone: timeZone))
        }
        return result.sorted {
            switch ($0.captureDate, $1.captureDate) {
            case let (a?, b?) where a != b: return a < b
            default: return $0.mainFile < $1.mainFile
            }
        }
    }

    private static func make(stem: String, main: String, paired: String?, kind: RestoreItem.Kind,
                             files: [String: Int64], timeZone: TimeZone) -> RestoreItem {
        let parsed = parse(stem: stem, timeZone: timeZone)
        let ext = RemotePathBuilder.splitExtension(main).1
        let base = parsed.map { $0.name.isEmpty ? stem : $0.name } ?? stem
        let display = base + (ext.isEmpty ? "" : "." + ext)
        let size = (files[main] ?? 0) + (paired.flatMap { files[$0] } ?? 0)
        return RestoreItem(kind: kind, mainFile: main, pairedVideo: paired, isEdited: parsed?.edited ?? false,
                           captureDate: parsed?.date ?? nil, displayName: display, size: size)
    }

    /// Zerlegt die Dateinamen aller `FileNameStyle`:
    /// `JJJJMMTT_HHMMSS_<Name>`, `JJJJ-MM-TT_HH-MM-SS_<Name>`, `<Name>` oder `JJJJ-MM-TT_HH-MM-SS`,
    /// jeweils mit optionalem `_bearbeitet` und der Kurz-ID (8 Hex) am Ende.
    /// `nil`, wenn der Name nicht von Picture Nest stammt.
    static func parse(stem: String, timeZone: TimeZone) -> (date: Date?, name: String, edited: Bool)? {
        var parts = stem.split(separator: "_", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2, let last = parts.last, last.count == 8, last.allSatisfy(\.isHexDigit) else { return nil }
        parts.removeLast()
        var date: Date?
        if parts.count >= 2, let d = Self.date(day: parts[0], time: parts[1], timeZone: timeZone) {
            date = d
            parts.removeFirst(2)
        }
        var edited = false
        if parts.last == "bearbeitet" {
            parts.removeLast()
            edited = true
        }
        if date == nil && parts.isEmpty { return nil }
        return (date, parts.joined(separator: "_"), edited)
    }

    /// "20270301" + "101500" oder "2027-03-01" + "10-15-00".
    private static func date(day: String, time: String, timeZone: TimeZone) -> Date? {
        let d = day.replacingOccurrences(of: "-", with: "")
        let t = time.replacingOccurrences(of: "-", with: "")
        let dashed = day.contains("-")
        guard d.count == 8, t.count == 6, d.allSatisfy(\.isNumber), t.allSatisfy(\.isNumber),
              dashed ? (day.count == 10 && time.count == 8) : (day.count == 8 && time.count == 6) else { return nil }
        var c = DateComponents()
        c.year = Int(d.prefix(4)); c.month = Int(d.dropFirst(4).prefix(2)); c.day = Int(d.suffix(2))
        c.hour = Int(t.prefix(2)); c.minute = Int(t.dropFirst(2).prefix(2)); c.second = Int(t.suffix(2))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.date(from: c)
    }
}
