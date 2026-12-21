import Foundation
@testable import FotoSyncCore

struct TestFailure: Error {}
struct AssetGone: PermanentAssetError {}
struct NotReachable: Error {}

/// NAS im Arbeitsspeicher. Kann zufällige Fehler und Abbrüche mitten im Upload simulieren.
actor FakeRemoteStorage: RemoteStorage {
    private(set) var files: [String: Data] = [:]
    private(set) var directories: Set<String> = []
    private(set) var writeCalls = 0
    private(set) var bytesWritten = 0

    /// Wahrscheinlichkeit, dass ein `write` scheitert. Ein Teil der Daten
    /// bleibt dann als halbe Datei liegen, wie bei einem echten Verbindungsabbruch.
    var writeFailureRate: Double = 0
    private var rng: SeededRandom

    init(seed: UInt64 = 1) {
        rng = SeededRandom(seed: seed)
    }

    func setWriteFailureRate(_ rate: Double) { writeFailureRate = rate }

    /// false simuliert: nicht im Heimnetz bzw. NAS aus.
    private(set) var available = true
    /// Nach so vielen Schreibvorgängen bricht die Verbindung ab (nil = nie).
    var disconnectAfterWrites: Int?

    /// Schreibt bei jedem n-ten Aufruf nur die Hälfte, ohne Fehler zu melden
    /// (wie ein abgebrochener Upload, den AMSMB2 still beendet).
    var silentTruncateEvery: Int?
    func setSilentTruncateEvery(_ n: Int?) { silentTruncateEvery = n }

    func setAvailable(_ value: Bool) { available = value }
    func setDisconnectAfterWrites(_ value: Int?) { disconnectAfterWrites = value }

    func checkConnection() async throws {
        guard available else { throw NotReachable() }
    }
    func put(_ data: Data, at path: String) { files[path] = data }

    private(set) var statCalls = 0
    /// false simuliert ein NAS ohne Ordnerliste.
    var supportsListing = true
    func setSupportsListing(_ value: Bool) { supportsListing = value }

    /// So viele der nächsten Lese-Anfragen schlagen mit einem Verbindungsfehler fehl
    /// (wie nach einer Pause im Hintergrund, bis die Verbindung neu steht).
    private(set) var readFailuresLeft = 0
    func setReadFailures(_ n: Int) { readFailuresLeft = n }
    private func failIfAsked() throws {
        if readFailuresLeft > 0 {
            readFailuresLeft -= 1
            throw NotReachable()
        }
    }

    func fileSize(at path: String) async throws -> Int64? {
        try failIfAsked()
        statCalls += 1
        return files[path].map { Int64($0.count) }
    }

    private(set) var checksumReads = 0
    private(set) var maxInFlight = 0
    private var inFlight = 0
    var readDelayNanos: UInt64 = 0
    func setReadDelay(_ nanos: UInt64) { readDelayNanos = nanos }
    /// Diese Dateien lassen sich nie zurücklesen (Fehler statt Inhalt).
    private(set) var unreadablePaths: Set<String> = []
    func setUnreadable(_ paths: Set<String>) { unreadablePaths = paths }

    func sha256(at path: String) async throws -> String? {
        guard available else { throw NotReachable() }
        try failIfAsked()
        if unreadablePaths.contains(path) { throw NotReachable() }
        checksumReads += 1
        // Gleichzeitige Zugriffe sichtbar machen (das echte NAS hat nur eine Sitzung).
        inFlight += 1
        maxInFlight = max(maxInFlight, inFlight)
        defer { inFlight -= 1 }
        if readDelayNanos > 0 { try? await Task.sleep(nanoseconds: readDelayNanos) }
        return files[path].map(Checksum.sha256)
    }

    func fileNames(inDirectory path: String) async throws -> Set<String>? {
        guard supportsListing else { return nil }
        guard available else { throw NotReachable() }
        let prefix = path + "/"
        // Dateien und Unterordner, wie beim echten NAS.
        return Set(files.keys.filter { $0.hasPrefix(prefix) }
            .map { String($0.dropFirst(prefix.count)) }
            .compactMap { $0.split(separator: "/").first.map(String.init) })
    }

    private(set) var fileDates: [String: Date] = [:]
    func setFileDate(_ date: Date, at path: String) async throws { fileDates[path] = date }

    func createDirectory(at path: String) async throws {
        directories.insert(path)
    }

    /// Kein Platz mehr auf dem NAS.
    private var storageFull = false
    func setStorageFull(_ value: Bool) { storageFull = value }

    /// Simulierte Netzwerk-Latenz pro Schreibvorgang (wie WLAN zur FRITZ!Box).
    var writeDelayNanos: UInt64 = 0
    func setWriteDelay(milliseconds: UInt64) { writeDelayNanos = milliseconds * 1_000_000 }

    func write(from localFile: URL, to path: String, offset: Int64) async throws {
        if writeDelayNanos > 0 { try await Task.sleep(nanoseconds: writeDelayNanos) }
        guard available else { throw NotReachable() }
        if storageFull { throw POSIXError(.ENOSPC) }
        writeCalls += 1
        if let limit = disconnectAfterWrites, writeCalls > limit {
            available = false
            throw NotReachable()
        }
        let data = try Data(contentsOf: localFile)
        let remaining = data.subdata(in: Int(offset)..<data.count)
        var existing = offset == 0 ? Data() : (files[path] ?? Data())
        precondition(existing.count == Int(offset), "offset passt nicht zur Teildatei")

        if writeFailureRate > 0 && rng.nextDouble() < writeFailureRate {
            let partialCount = Int(rng.nextDouble() * Double(remaining.count))
            existing.append(remaining.prefix(partialCount))
            bytesWritten += partialCount
            files[path] = existing
            throw TestFailure()
        }
        if let n = silentTruncateEvery, writeCalls % n == 0, remaining.count > 1 {
            let half = remaining.prefix(remaining.count / 2)
            existing.append(half)
            bytesWritten += half.count
            files[path] = existing
            return
        }
        existing.append(remaining)
        bytesWritten += remaining.count
        files[path] = existing
    }

    func move(from: String, to: String) async throws {
        guard let data = files.removeValue(forKey: from) else { throw TestFailure() }
        files[to] = data
        fileDates[to] = fileDates.removeValue(forKey: from)
    }

    func remove(at path: String) async throws {
        files[path] = nil
    }
}

/// Liefert für jedes Foto eine temporäre Datei mit festem Inhalt.
actor FakeExporter: AssetExporter {
    private let directory: URL
    private var failingIDs: Set<String>
    private let goneIDs: Set<String>
    private(set) var exportCount = 0

    init(failingIDs: Set<String> = [], goneIDs: Set<String> = []) {
        self.failingIDs = failingIDs
        self.goneIDs = goneIDs
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FotoSyncTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func stopFailing(_ id: String) { failingIDs.remove(id) }

    /// Exportdateien, die noch nicht gelöscht wurden (sollte nach jedem Lauf 0 sein).
    nonisolated func leftoverFiles() -> Int {
        (try? FileManager.default.contentsOfDirectory(atPath: directory.path).count) ?? 0
    }

    static func content(for asset: AssetDescriptor) -> Data {
        // Unterschiedliche Größen, damit Fortsetzen an verschiedenen Stellen getestet wird.
        let size = 100 + abs(asset.id.hashValue % 900)
        return Data(repeating: UInt8(truncatingIfNeeded: asset.id.utf8.count), count: size)
    }

    /// Feste Grösse für bestimmte IDs, z. B. für grosse Videos.
    private var sizes: [String: Int] = [:]
    func setSize(_ size: Int, for id: String) { sizes[id] = size }

    func exportOriginal(of asset: AssetDescriptor) async throws -> URL {
        exportCount += 1
        if failingIDs.contains(asset.id) { throw TestFailure() }
        if goneIDs.contains(asset.id) { throw AssetGone() }
        let url = directory.appendingPathComponent(UUID().uuidString)
        if let size = sizes[asset.id] {
            try Data(repeating: 7, count: size).write(to: url)
        } else {
            try Self.content(for: asset).write(to: url)
        }
        return url
    }
}

/// Uhr, die sich in Tests vorstellen lässt.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date = Date(timeIntervalSince1970: 1_700_000_000)) { current = start }

    func now() -> Date {
        lock.lock(); defer { lock.unlock() }
        return current
    }

    func advance(_ seconds: TimeInterval) {
        lock.lock(); current = current.addingTimeInterval(seconds); lock.unlock()
    }
}

/// Reproduzierbarer Zufall (SplitMix64).
struct SeededRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func nextDouble() -> Double {
        Double(next() >> 11) / Double(1 << 53)
    }
}

func makeAssets(_ count: Int, start: Date = Date(timeIntervalSince1970: 1_600_000_000)) -> [AssetDescriptor] {
    (0..<count).map { i in
        AssetDescriptor(id: "asset-\(i)/L0/001",
                        creationDate: start.addingTimeInterval(Double(i) * 60),
                        originalFilename: "IMG_\(i).HEIC")
    }
}
