import Foundation

/// Baut den festen Zielpfad auf dem NAS:
/// `<root>/<owner>/<JJJJ>/<MM>/<JJJJMMTT_HHMMSS>_<Name>_<Kurz-ID>.<ext>`
///
/// Der Pfad hängt nur vom Foto ab, nie vom Zeitpunkt des Uploads. Dadurch
/// landet dasselbe Foto immer am selben Ort, und Duplikate entstehen nicht.
public struct RemotePathBuilder: Sendable {
    public let root: String
    public let owner: String
    public let timeZone: TimeZone

    public init(root: String, owner: String, timeZone: TimeZone = .current) {
        self.root = Self.trimSlashes(root)
        self.owner = Self.sanitize(owner)
        self.timeZone = timeZone
    }

    public func path(for asset: AssetDescriptor) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second],
                                        from: asset.creationDate)
        let year = Self.pad(c.year ?? 0, 4)
        let month = Self.pad(c.month ?? 0, 2)
        let stamp = year + month + Self.pad(c.day ?? 0, 2) + "_"
            + Self.pad(c.hour ?? 0, 2) + Self.pad(c.minute ?? 0, 2) + Self.pad(c.second ?? 0, 2)

        let (base, ext) = Self.splitExtension(asset.originalFilename)
        let name = Self.sanitize(base)
        let shortID = Self.shortID(asset.id)
        var file = "\(stamp)_\(name)_\(shortID)"
        if !ext.isEmpty { file += "." + Self.sanitize(ext) }

        return [root, owner, year, month, file].filter { !$0.isEmpty }.joined(separator: "/")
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
    static func sanitize(_ s: String) -> String {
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
}
