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
        for name in files.keys where !name.hasPrefix(".") && !name.hasSuffix(".partial") {
            let (stem, ext) = RemotePathBuilder.splitExtension(name)
            let e = ext.lowercased()
            if imageExtensions.contains(e) { images[stem] = name }
            else if videoExtensions.contains(e) { videos[stem] = name }
        }
        var result: [RestoreItem] = []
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
        let display = (parsed?.name ?? stem) + (ext.isEmpty ? "" : "." + ext)
        let size = (files[main] ?? 0) + (paired.flatMap { files[$0] } ?? 0)
        return RestoreItem(kind: kind, mainFile: main, pairedVideo: paired, isEdited: parsed?.edited ?? false,
                           captureDate: parsed?.date, displayName: display, size: size)
    }

    /// Zerlegt `JJJJMMTT_HHMMSS_<Name>[_bearbeitet]_<8 Hex>`.
    static func parse(stem: String, timeZone: TimeZone) -> (date: Date, name: String, edited: Bool)? {
        let parts = stem.split(separator: "_", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 4,
              parts[0].count == 8, parts[0].allSatisfy(\.isNumber),
              parts[1].count == 6, parts[1].allSatisfy(\.isNumber),
              let last = parts.last, last.count == 8, last.allSatisfy(\.isHexDigit) else { return nil }
        var middle = Array(parts[2..<(parts.count - 1)])
        var edited = false
        if middle.count > 1, middle.last == "bearbeitet" {
            middle.removeLast()
            edited = true
        }
        let d = parts[0], t = parts[1]
        var c = DateComponents()
        c.year = Int(d.prefix(4)); c.month = Int(d.dropFirst(4).prefix(2)); c.day = Int(d.suffix(2))
        c.hour = Int(t.prefix(2)); c.minute = Int(t.dropFirst(2).prefix(2)); c.second = Int(t.suffix(2))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard let date = calendar.date(from: c) else { return nil }
        return (date, middle.joined(separator: "_"), edited)
    }
}
