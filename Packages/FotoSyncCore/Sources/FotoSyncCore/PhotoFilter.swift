import Foundation

/// Welche Fotos und Videos aus der Mediathek gesichert werden (zusätzlich zum Zeitraum).
/// Von Hand ausgewählte Fotos werden immer gesichert, unabhängig vom Filter.
public struct PhotoFilter: Equatable, Sendable, Codable {
    public enum Media: String, CaseIterable, Sendable, Codable {
        case all, photos, videos

        public var title: String {
            switch self {
            case .all: return CoreText.t("Fotos und Videos")
            case .photos: return CoreText.t("Nur Fotos")
            case .videos: return CoreText.t("Nur Videos")
            }
        }
    }

    public var media: Media
    /// Bildschirmfotos auslassen.
    public var skipScreenshots: Bool
    /// Ausgeblendete Fotos (Album „Ausgeblendet“) auslassen.
    public var skipHidden: Bool
    /// Nur Fotos aus diesen Alben (PhotoKit-IDs). Leer = alle Fotos der Mediathek.
    public var albumIDs: [String]

    public init(media: Media = .all, skipScreenshots: Bool = false, skipHidden: Bool = false,
                albumIDs: [String] = []) {
        self.media = media
        self.skipScreenshots = skipScreenshots
        self.skipHidden = skipHidden
        self.albumIDs = albumIDs
    }

    public static let everything = PhotoFilter()

    public var isEverything: Bool { self == .everything }

    /// Ändert sich die Kennung, wird die Mediathek einmal ganz durchsucht.
    public var signature: String {
        let albums = albumIDs.sorted().joined(separator: "|")
        return "\(media.rawValue);s\(skipScreenshots ? 1 : 0);h\(skipHidden ? 1 : 0);a\(albums)"
    }

    /// Passt ein Foto bzw. Video zum Filter? `inSelectedAlbum` nur relevant, wenn Alben gewählt sind.
    public func allows(isVideo: Bool, isScreenshot: Bool, isHidden: Bool, inSelectedAlbum: Bool) -> Bool {
        switch media {
        case .photos where isVideo: return false
        case .videos where !isVideo: return false
        default: break
        }
        if skipScreenshots && isScreenshot { return false }
        if skipHidden && isHidden { return false }
        if !albumIDs.isEmpty && !inSelectedAlbum { return false }
        return true
    }

    // MARK: - Speichern

    public func encoded() -> Data? { try? JSONEncoder().encode(self) }

    public static func decode(_ data: Data?) -> PhotoFilter {
        guard let data, let filter = try? JSONDecoder().decode(PhotoFilter.self, from: data) else { return .everything }
        return filter
    }
}
