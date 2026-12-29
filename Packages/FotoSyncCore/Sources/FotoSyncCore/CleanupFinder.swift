import Foundation

/// Ein Foto oder Video der Mediathek, so weit es fürs Aufräumen wichtig ist.
public struct CleanupPhoto: Sendable, Equatable, Identifiable {
    public let id: String
    public let date: Date?
    public let width: Int
    public let height: Int
    /// Dauer in Sekunden, bei Fotos 0.
    public let duration: Double
    public let isVideo: Bool
    public let isScreenshot: Bool
    public let isFavorite: Bool
    public let isEdited: Bool
    public let isLive: Bool

    public init(id: String, date: Date?, width: Int, height: Int, duration: Double = 0, isVideo: Bool = false,
                isScreenshot: Bool = false, isFavorite: Bool = false, isEdited: Bool = false, isLive: Bool = false) {
        self.id = id
        self.date = date
        self.width = width
        self.height = height
        self.duration = duration
        self.isVideo = isVideo
        self.isScreenshot = isScreenshot
        self.isFavorite = isFavorite
        self.isEdited = isEdited
        self.isLive = isLive
    }

    var pixels: Int { width * height }

    /// Grobe Schätzung der Dateigrösse eines Videos (iOS verrät sie nicht): Kameravideos des
    /// iPhones liegen bei 0,3 bis 0,5 Byte pro Pixel und Sekunde.
    public var estimatedVideoBytes: Int64 { Int64(Double(pixels) * duration * 0.4) }
}

/// Grober Bildinhalt eines kleinen Vorschaubilds: Hell-Dunkel-Verlauf (fein und grob) und
/// mittlere Farbe. Reicht, um gleiche und ähnliche Aufnahmen zu finden, ohne die Originale
/// zu laden.
public struct ImageFeatures: Sendable, Equatable, Codable {
    /// 16 x 16 Vergleiche benachbarter Felder.
    let fine: [UInt64]
    /// 8 x 8 Vergleiche, unempfindlicher gegen Verwackeln.
    let coarse: UInt64
    /// Mittlere Farbe (0 bis 255).
    let red: Float
    let green: Float
    let blue: Float

    /// `rgba`: 4 Byte pro Pixel, zeilenweise. `nil`, wenn die Grösse nicht passt.
    public init?(rgba: [UInt8], width: Int, height: Int) {
        guard width >= 17, height >= 16, rgba.count == width * height * 4 else { return nil }
        var gray = [Float](repeating: 0, count: width * height)
        var sum = (r: Float(0), g: Float(0), b: Float(0))
        for i in 0..<(width * height) {
            let r = Float(rgba[i * 4]), g = Float(rgba[i * 4 + 1]), b = Float(rgba[i * 4 + 2])
            gray[i] = 0.299 * r + 0.587 * g + 0.114 * b
            sum.r += r; sum.g += g; sum.b += b
        }
        let count = Float(width * height)
        (red, green, blue) = (sum.r / count, sum.g / count, sum.b / count)
        fine = Self.bits(gray, width, height, columns: 16, rows: 16)
        coarse = Self.bits(gray, width, height, columns: 8, rows: 8)[0]
    }

    /// Einfarbige oder gleichmässig verlaufende Bilder (schwarz, Himmel) sehen für diesen
    /// Vergleich alle gleich aus. Sie werden nie als doppelt oder ähnlich gemeldet.
    var isDistinctive: Bool {
        let ones = fine.reduce(0) { $0 + $1.nonzeroBitCount }
        return ones >= 16 && ones <= 240
    }

    func fineDistance(to other: ImageFeatures) -> Int {
        zip(fine, other.fine).reduce(0) { $0 + ($1.0 ^ $1.1).nonzeroBitCount }
    }

    func coarseDistance(to other: ImageFeatures) -> Int { (coarse ^ other.coarse).nonzeroBitCount }

    func colorDistance(to other: ImageFeatures) -> Float {
        max(abs(red - other.red), abs(green - other.green), abs(blue - other.blue))
    }

    /// Bit gesetzt: Das rechte Nachbarfeld ist heller.
    private static func bits(_ gray: [Float], _ width: Int, _ height: Int, columns: Int, rows: Int) -> [UInt64] {
        let cells = reduce(gray, width, height, columns: columns + 1, rows: rows)
        var result = [UInt64](repeating: 0, count: (columns * rows + 63) / 64)
        for y in 0..<rows {
            for x in 0..<columns where cells[y * (columns + 1) + x + 1] > cells[y * (columns + 1) + x] + 0.01 {
                let bit = y * columns + x
                result[bit / 64] |= 1 << UInt64(bit % 64)
            }
        }
        return result
    }

    /// Verkleinert auf `columns` x `rows` Felder (flächengewichteter Mittelwert).
    private static func reduce(_ gray: [Float], _ width: Int, _ height: Int, columns: Int, rows: Int) -> [Float] {
        func spans(_ size: Int, _ parts: Int) -> [[(index: Int, weight: Float)]] {
            (0..<parts).map { part in
                let from = Float(part) * Float(size) / Float(parts)
                let to = Float(part + 1) * Float(size) / Float(parts)
                return (Int(from)..<min(size, Int(to.rounded(.up)))).map {
                    ($0, min(to, Float($0 + 1)) - max(from, Float($0)))
                }
            }
        }
        let xs = spans(width, columns), ys = spans(height, rows)
        var result: [Float] = []
        result.reserveCapacity(columns * rows)
        for y in ys {
            for x in xs {
                var sum: Float = 0, weight: Float = 0
                for (row, wy) in y {
                    for (column, wx) in x {
                        sum += gray[row * width + column] * wx * wy
                        weight += wx * wy
                    }
                }
                result.append(sum / max(weight, 0.0001))
            }
        }
        return result
    }
}

/// Graustufenbild mit 256 x 256 Punkten für den genauen Vergleich zweier Bilder.
public struct ImageDetail: Sendable, Equatable {
    public static let side = 256
    private static let block = 8
    let gray: [UInt8]

    public init?(gray: [UInt8]) {
        guard gray.count == Self.side * Self.side else { return nil }
        self.gray = gray
    }

    /// Mittlere Abweichung im Feld (8 x 8 Punkte), das sich am stärksten unterscheidet.
    /// So fällt auch eine kleine Änderung auf, etwa ein anderes Wort auf derselben Seite.
    func largestDifference(to other: ImageDetail) -> Double {
        let blocks = Self.side / Self.block
        var sums = [Int](repeating: 0, count: blocks * blocks)
        for y in 0..<Self.side {
            for x in 0..<Self.side {
                let i = y * Self.side + x
                sums[y / Self.block * blocks + x / Self.block] += abs(Int(gray[i]) - Int(other.gray[i]))
            }
        }
        return Double(sums.max() ?? 0) / Double(Self.block * Self.block)
    }
}

/// Zusammengehörende Bilder. `keeper` ist der Vorschlag, welches bleibt.
public struct CleanupGroup: Sendable, Equatable, Identifiable {
    public let photos: [CleanupPhoto]
    public let keeper: String
    private let preferNewest: Bool

    public var id: String { photos[0].id }

    /// Vorschlag zum Löschen: alle ausser dem, das bleibt. Favoriten nie, und auch keine
    /// Fassung, die etwas hat, was der bleibenden fehlt (Bearbeitung, Live-Video).
    public var suggestedDeletions: [String] {
        guard let kept = photos.first(where: { $0.id == keeper }) else { return [] }
        return photos.filter {
            $0.id != keeper && !$0.isFavorite && !($0.isEdited && !kept.isEdited) && !($0.isLive && !kept.isLive)
        }.map(\.id)
    }

    /// Nur noch die Bilder, die es noch gibt. `nil`, wenn weniger als zwei übrig sind.
    public func keeping(_ existing: Set<String>) -> CleanupGroup? {
        let left = photos.filter { existing.contains($0.id) }
        guard left.count > 1 else { return nil }
        return CleanupGroup(left, preferNewest: preferNewest)
    }

    /// `photos` darf nicht leer sein. `preferNewest`: bei sonst gleichen Bildern bleibt das neueste.
    public init(_ photos: [CleanupPhoto], preferNewest: Bool) {
        self.preferNewest = preferNewest
        self.photos = photos
        keeper = photos.max { Self.isWorse($0, $1, preferNewest) }?.id ?? photos[0].id
    }

    private static func isWorse(_ a: CleanupPhoto, _ b: CleanupPhoto, _ preferNewest: Bool) -> Bool {
        if a.isFavorite != b.isFavorite { return b.isFavorite }
        if a.isEdited != b.isEdited { return b.isEdited }
        if a.pixels != b.pixels { return a.pixels < b.pixels }
        if a.isLive != b.isLive { return b.isLive }
        let (first, second) = (a.date ?? .distantFuture, b.date ?? .distantFuture)
        if first != second { return preferNewest ? first < second : first > second }
        return a.id > b.id
    }
}

/// Findet doppelte und ähnliche Aufnahmen. Die Schwellen sind an echten Fotos gemessen:
/// neu gespeicherte Kopien weichen fein um höchstens 18 von 256 Vergleichen ab, verschiedene
/// Motive um mehr als 100; aus der Hand wiederholte Aufnahmen grob meist um höchstens 12 von 64,
/// verschiedene Motive um mehr als 18.
public enum CleanupFinder {
    static let duplicateFine = 18
    static let duplicateCoarse = 6
    static let duplicateColor: Float = 8
    static let duplicateDetail = 16.0
    static let similarCoarse = 12
    /// So viel Zeit darf zwischen zwei ähnlichen Aufnahmen höchstens liegen.
    static let similarGap: TimeInterval = 60
    /// Zwei Aufnahmen kurz nacheinander sind Wiederholungen, keine Kopien.
    static let retakeGap: TimeInterval = 3600

    /// Erste Auswahl möglicher Kopien. Vor dem Anzeigen mit `DuplicateConfirmer` genau vergleichen.
    public static func duplicateCandidates(_ photos: [CleanupPhoto], features: [String: ImageFeatures],
                                           isCancelled: () -> Bool = { false }) -> [[CleanupPhoto]] {
        let list = photos.compactMap { photo in
            features[photo.id].flatMap { $0.isDistinctive ? (photo: photo, features: $0) : nil }
        }
        let coarse = list.map(\.features.coarse)
        var used = [Bool](repeating: false, count: list.count)
        var groups: [[CleanupPhoto]] = []
        for i in list.indices where !used[i] {
            if isCancelled() { return [] }
            var group = [list[i].photo]
            let mine = coarse[i]
            for j in (i + 1)..<max(list.count, i + 1)
            where (coarse[j] ^ mine).nonzeroBitCount <= duplicateCoarse && !used[j] {
                guard couldBeCopies(list[i].photo, list[j].photo),
                      list[i].features.fineDistance(to: list[j].features) <= duplicateFine,
                      list[i].features.colorDistance(to: list[j].features) <= duplicateColor else { continue }
                used[j] = true
                group.append(list[j].photo)
            }
            if group.count > 1 { groups.append(group) }
        }
        return groups
    }

    /// Fotos vom selben Motiv, kurz nacheinander aufgenommen. `excluding`: schon als doppelt gemeldet.
    public static func similar(_ photos: [CleanupPhoto], features: [String: ImageFeatures],
                               excluding: Set<String> = []) -> [CleanupGroup] {
        let list = photos
            .filter { !$0.isVideo && !$0.isScreenshot && $0.date != nil && !excluding.contains($0.id) }
            .sorted { ($0.date!, $0.id) < ($1.date!, $1.id) }
        var groups: [CleanupGroup] = []
        var current: [CleanupPhoto] = []
        func close() {
            if current.count > 1 { groups.append(CleanupGroup(current, preferNewest: true)) }
            current = []
        }
        for photo in list {
            guard let mine = features[photo.id], mine.isDistinctive else { close(); continue }
            if let first = current.first, let last = current.last, let reference = features[first.id],
               photo.date!.timeIntervalSince(last.date!) <= similarGap,
               mine.coarseDistance(to: reference) <= similarCoarse {
                current.append(photo)
            } else {
                close()
                current = [photo]
            }
        }
        close()
        return groups.reversed()
    }

    fileprivate static func couldBeCopies(_ a: CleanupPhoto, _ b: CleanupPhoto) -> Bool {
        guard a.isVideo == b.isVideo, a.isScreenshot == b.isScreenshot, a.height > 0, b.height > 0 else { return false }
        if a.isVideo && abs(a.duration - b.duration) > 0.2 { return false }
        let (ratioA, ratioB) = (Double(a.width) / Double(a.height), Double(b.width) / Double(b.height))
        guard abs(ratioA - ratioB) <= 0.02 * max(ratioA, ratioB) else { return false }
        let gap = a.date.flatMap { first in b.date.map { abs(first.timeIntervalSince($0)) } }
        if let gap, gap < 0.001 { return true }
        // Bildschirmfotos derselben App sehen sich sehr ähnlich: nur bei gleicher Aufnahmezeit.
        if a.isScreenshot { return false }
        return gap.map { $0 > retakeGap } ?? true
    }
}

/// Genauer Vergleich einer möglichen Gruppe, Bild für Bild. Im Speicher bleiben nur die
/// Vergleichsbilder, nicht alle Bilder der Gruppe (bei tausenden Kopien wären das hunderte MB).
public struct DuplicateConfirmer: Sendable {
    /// So viele verschiedene Vergleichsbilder werden höchstens behalten, danach fällt das älteste weg.
    static let maxReferences = 64

    private var found: [[CleanupPhoto]] = []
    private var references: [(group: Int, detail: ImageDetail)] = []

    public init() {}

    /// `detail` ist `nil`, wenn sich das Bild nicht laden liess: Dann zählt es nicht als Kopie.
    public mutating func add(_ photo: CleanupPhoto, detail: ImageDetail?) {
        guard let detail else { return }
        for reference in references where CleanupFinder.couldBeCopies(found[reference.group][0], photo)
            && reference.detail.largestDifference(to: detail) <= CleanupFinder.duplicateDetail {
            found[reference.group].append(photo)
            return
        }
        found.append([photo])
        references.append((found.count - 1, detail))
        if references.count > Self.maxReferences { references.removeFirst() }
    }

    public var groups: [CleanupGroup] {
        found.filter { $0.count > 1 }.map { CleanupGroup($0, preferNewest: false) }
    }
}
