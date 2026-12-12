import FotoSyncCore
@testable import NASStorage
import XCTest

/// Tests gegen einen echten Samba-Server. Werden übersprungen, wenn SMB_TEST_HOST fehlt.
final class SMBIntegrationTests: XCTestCase {
    private var config: SMBRemoteStorage.Configuration!
    private var work: URL!
    private let root = "IT-\(UUID().uuidString.prefix(8))"

    override func setUpWithError() throws {
        let env = ProcessInfo.processInfo.environment
        guard let host = env["SMB_TEST_HOST"] else {
            throw XCTSkip("Kein SMB-Testserver (SMB_TEST_HOST) gesetzt")
        }
        config = .init(host: host, share: env["SMB_TEST_SHARE"] ?? "FRITZ.NAS",
                       username: env["SMB_TEST_USER"] ?? "", password: env["SMB_TEST_PASSWORD"] ?? "",
                       encryption: EncryptionPolicy(requiresEncryption: false))
        work = FileManager.default.temporaryDirectory.appendingPathComponent("smbit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let work { try? FileManager.default.removeItem(at: work) }
    }

    /// Datei mit reproduzierbarem, nicht konstantem Inhalt (damit Versatzfehler auffallen).
    private func makeFile(_ size: Int, seed: UInt8 = 1) throws -> URL {
        let url = work.appendingPathComponent(UUID().uuidString)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        let block = 1 << 20
        var written = 0
        var counter = UInt32(seed)
        while written < size {
            let n = min(block, size - written)
            var chunk = Data(count: n)
            chunk.withUnsafeMutableBytes { raw in
                let p = raw.bindMemory(to: UInt8.self)
                for i in 0..<n {
                    counter = counter &* 1_664_525 &+ 1_013_904_223
                    p[i] = UInt8(truncatingIfNeeded: counter >> 24)
                }
            }
            try handle.write(contentsOf: chunk)
            written += n
        }
        return url
    }

    private func download(_ path: String) async throws -> Data {
        let storage = SMBRemoteStorage(config: config)
        defer { Task { await storage.disconnect() } }
        return try await storage.readAll(at: path)
    }

    func testConnectionAndEncryptionInfo() async throws {
        let storage = SMBRemoteStorage(config: config)
        let encrypted = try await storage.testConnection()
        // Der Testserver verlangt SMB3-Verschlüsselung: so laufen alle Tests über den AES-CCM-Weg.
        XCTAssertTrue(encrypted, "Verbindung sollte verschlüsselt sein")
        try await storage.checkConnection()
        await storage.disconnect()
    }

    /// Eine vorhandene Datei (Rest eines früheren Versuchs) wird beim Neuschreiben ersetzt.
    func testWriteReplacesExistingFile() async throws {
        let storage = SMBRemoteStorage(config: config)
        try await storage.createDirectory(at: root)
        let path = "\(root)/replace.bin"
        let first = try makeFile(3 * 1024 * 1024 + 17, seed: 3)
        let second = try makeFile(1024 * 1024 + 5, seed: 9)
        try await storage.write(from: first, to: path, offset: 0)
        try await storage.write(from: second, to: path, offset: 0)
        let size = try await storage.fileSize(at: path)
        XCTAssertEqual(size, Int64(1024 * 1024 + 5))
        let data = try await storage.readAll(at: path)
        XCTAssertTrue(data == (try Data(contentsOf: second)))
        await storage.disconnect()
    }

    /// Die Prüfsumme, die vom NAS gelesen wird, stimmt mit der lokal berechneten überein
    /// (über mehrere 8-MiB-Blöcke und bei einer Datei, die genau auf eine Blockgrenze fällt).
    /// Das Zeitlimit greift auch, wenn der Vorgang nie zurückkommt (wie ein hängendes
    /// Lesen auf der FRITZ!Box), und der Aufrufer läuft danach weiter.
    func testDeadlineAbandonsOperationThatNeverReturns() async throws {
        let started = Date()
        do {
            _ = try await SMBRemoteStorage.withDeadline(seconds: 0.5) { () async throws -> Int in
                await withCheckedContinuation { (_: CheckedContinuation<Void, Never>) in }
                return 1
            }
            XCTFail("Zeitlimit erwartet")
        } catch SMBRemoteStorage.SMBError.timedOut {}
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
        let quick = try await SMBRemoteStorage.withDeadline(seconds: 5) { 42 }
        XCTAssertEqual(quick, 42)
    }

    func testRemoteChecksumMatchesLocal() async throws {
        let storage = SMBRemoteStorage(config: config)
        try await storage.createDirectory(at: root)
        for (i, size) in [1234, 8 * 1024 * 1024, 17 * 1024 * 1024 + 3].enumerated() {
            let file = try makeFile(size, seed: UInt8(20 + i))
            let path = "\(root)/sum_\(i).bin"
            try await storage.write(from: file, to: path, offset: 0)
            let remote = try await storage.sha256(at: path)
            XCTAssertEqual(remote, try Checksum.sha256(of: file), "Grösse \(size)")
        }
        let missing = try? await storage.sha256(at: "\(root)/fehlt.bin")
        XCTAssertNil(missing)
        await storage.disconnect()
    }

    /// Grosse Videos prüfen darf den Speicher nicht füllen: In einem Test belegten zwei
    /// Videos 3 GB, bis iOS die App beendete. Hier: 300 MB dreimal lesen, der Speicher
    /// der App darf dabei kaum wachsen.
    func testRemoteChecksumOfLargeFileKeepsMemoryFlat() async throws {
        let storage = SMBRemoteStorage(config: config)
        try await storage.createDirectory(at: root)
        let file = try makeFile(300 * 1024 * 1024, seed: 42)
        let path = "\(root)/gross.bin"
        try await storage.write(from: file, to: path, offset: 0)
        let expected = try Checksum.sha256(of: file)
        let before = Self.footprintMB()
        for _ in 0..<3 {
            let sum = try await storage.sha256(at: path)
            XCTAssertEqual(sum, expected)
        }
        let after = Self.footprintMB()
        print("Speicher vor \(before) MB, nach \(after) MB")
        XCTAssertLessThan(after - before, 120, "Speicher wächst beim Lesen grosser Dateien")
        await storage.disconnect()
    }

    private static func footprintMB() -> Int {
        #if canImport(Darwin)
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint / 1_048_576) : 0
        #else
        return 0
        #endif
    }

    /// Misst, wie lange die einzelnen SMB-Schritte pro Datei dauern (nur Ausgabe).
    func testPerFileOperationTimings() async throws {
        let storage = SMBRemoteStorage(config: config)
        let dir = "\(root)/timing"
        try await storage.createDirectory(at: dir)
        let file = try makeFile(3 * 1024 * 1024, seed: 5)
        var t: [String: TimeInterval] = [:]
        func measure<T>(_ name: String, _ body: () async throws -> T) async rethrows -> T {
            let start = Date()
            let value = try await body()
            t[name, default: 0] += Date().timeIntervalSince(start)
            return value
        }
        let n = 40
        for i in 0..<n {
            let path = "\(dir)/IMG_\(i).HEIC"
            _ = try await measure("stat Ziel") { try await storage.fileSize(at: path) }
            _ = try await measure("stat partial") { try await storage.fileSize(at: path + ".partial") }
            try await measure("upload 3 MB") { try await storage.write(from: file, to: path + ".partial", offset: 0) }
            _ = try await measure("stat nachher") { try await storage.fileSize(at: path + ".partial") }
            try await measure("move") { try await storage.move(from: path + ".partial", to: path) }
        }
        for (name, total) in t.sorted(by: { $0.key < $1.key }) {
            print(String(format: "Zeit pro Datei: %@ %.1f ms", name, total / Double(n) * 1000))
        }
        await storage.disconnect()
    }

    func testFolderBrowsingAndCreation() async throws {
        let storage = SMBRemoteStorage(config: config)
        try await storage.createDirectory(at: "\(root)/Fotos/Anna")
        let top = try await storage.subfolders(of: root)
        XCTAssertEqual(top, ["Fotos"])
        let inner = try await storage.subfolders(of: "\(root)/Fotos")
        XCTAssertEqual(inner, ["Anna"])
        await storage.disconnect()
    }

    /// Grosses Video (200 MB) über den kompletten Sync-Kern, Inhalt Byte für Byte geprüft.
    func testLargeVideoThroughSyncEngine() async throws {
        let size = 200 * 1024 * 1024 + 4321
        let file = try makeFile(size)
        let asset = AssetDescriptor(id: "VIDEO-1/L0/001", creationDate: Date(timeIntervalSince1970: 1_764_000_000),
                                    originalFilename: "IMG_9088.MOV")
        let store = InMemoryQueueStore()
        let remote = SMBRemoteStorage(config: config)
        let builder = RemotePathBuilder(root: root, owner: "Anna")
        let engine = SyncEngine(store: store, remote: remote, exporter: CopyExporter(files: [asset.id: file]),
                                pathBuilder: builder)
        try await engine.enqueue([asset])
        let start = Date()
        let summary = try await engine.run()
        let seconds = Date().timeIntervalSince(start)
        print("200 MB in \(String(format: "%.1f", seconds)) s")
        await remote.disconnect()

        XCTAssertEqual(summary.uploaded, 1)
        XCTAssertEqual(summary.failed, 0)
        let path = builder.path(for: asset)
        let remoteData = try await download(path)
        XCTAssertEqual(remoteData.count, size)
        XCTAssertTrue(remoteData == (try Data(contentsOf: file)), "Inhalt auf dem NAS weicht ab")

        // Datei-Datum auf dem NAS = Aufnahmedatum (für Explorer und Sortierung).
        let checker = SMBRemoteStorage(config: config)
        let date = try await checker.modificationDate(at: path)
        await checker.disconnect()
        XCTAssertEqual(date?.timeIntervalSince1970 ?? 0, asset.creationDate.timeIntervalSince1970, accuracy: 2)
    }

    /// Abgebrochener Upload wird beim nächsten Lauf ab der Teildatei fortgesetzt.
    func testCancelledLargeUploadResumes() async throws {
        let size = 120 * 1024 * 1024
        let file = try makeFile(size, seed: 7)
        let asset = AssetDescriptor(id: "VIDEO-2/L0/001", creationDate: Date(timeIntervalSince1970: 1_764_100_000),
                                    originalFilename: "IMG_0001.MOV")
        let store = InMemoryQueueStore()
        let builder = RemotePathBuilder(root: root, owner: "Anna")
        let exporter = CopyExporter(files: [asset.id: file])

        let remote1 = SMBRemoteStorage(config: config)
        let engine1 = SyncEngine(store: store, remote: remote1, exporter: exporter, pathBuilder: builder)
        try await engine1.enqueue([asset])
        let run = Task { try await engine1.run() }
        // Warten, bis ein Teil angekommen ist, dann abbrechen (wie iOS beim Verlassen der App).
        let partial = builder.path(for: asset) + ".partial"
        let probe = SMBRemoteStorage(config: config)
        var seen: Int64 = 0
        for _ in 0..<300 {
            try await Task.sleep(nanoseconds: 50_000_000)
            seen = try await probe.fileSize(at: partial) ?? 0
            if seen > 5 * 1024 * 1024 { break }
        }
        run.cancel()
        _ = try? await run.value
        await remote1.disconnect()
        let afterCancel = try await probe.fileSize(at: partial) ?? 0
        print("Abgebrochen bei \(afterCancel / 1024 / 1024) MB von \(size / 1024 / 1024) MB")
        XCTAssertGreaterThan(seen, 0)
        XCTAssertLessThan(afterCancel, Int64(size))
        let statsAfterCancel = try await store.stats()
        XCTAssertEqual(statsAfterCancel.failed, 0, "Abbruch darf nicht als Fehler zählen")

        let remote2 = SMBRemoteStorage(config: config)
        let engine2 = SyncEngine(store: store, remote: remote2, exporter: exporter, pathBuilder: builder)
        let summary = try await engine2.run()
        await remote2.disconnect()
        await probe.disconnect()
        XCTAssertEqual(summary.uploaded, 1)
        XCTAssertEqual(summary.failed, 0)
        if afterCancel > 0 { XCTAssertEqual(summary.resumed, 1) }

        let remoteData = try await download(builder.path(for: asset))
        XCTAssertTrue(remoteData == (try Data(contentsOf: file)), "Fortgesetzte Datei weicht ab")
    }

    /// Messung wie in einer echten Fotomediathek: 150 Fotos à 2–4 MB, mit und ohne
    /// Verschlüsselung, mit einer und mit drei Verbindungen. Druckt die Zahlen ins Protokoll
    /// und prüft, dass alles vollständig und korrekt ankommt.
    func testThroughputVariants() async throws {
        var files: [String: URL] = [:]
        var assets: [AssetDescriptor] = []
        for i in 0..<150 {
            let a = AssetDescriptor(id: "TP-\(i)/L0/001", creationDate: Date(timeIntervalSince1970: 1_764_000_000 + Double(i)),
                                    originalFilename: "IMG_\(i).HEIC")
            files[a.id] = try makeFile(2_000_000 + (i % 7) * 300_000, seed: UInt8(i % 250))
            assets.append(a)
        }
        let totalBytes = try files.values.reduce(Int64(0)) {
            $0 + ((try FileManager.default.attributesOfItem(atPath: $1.path)[.size] as? NSNumber)?.int64Value ?? 0)
        }
        for encrypted in [true, false] {
            for connections in [1, 3] {
                var cfg = config!
                cfg.useEncryption = encrypted
                let remotes = (0..<connections).map { _ in SMBRemoteStorage(config: cfg) }
                let store = InMemoryQueueStore()
                let owner = "TP-\(encrypted ? "enc" : "plain")-\(connections)"
                let engine = SyncEngine(store: store, remote: remotes[0], extraRemotes: Array(remotes.dropFirst()),
                                        exporter: CopyExporter(files: files),
                                        pathBuilder: RemotePathBuilder(root: root, owner: owner))
                try await engine.enqueue(assets)
                let start = Date()
                let summary = try await engine.run()
                let seconds = Date().timeIntervalSince(start)
                let wasEncrypted = await remotes[0].lastConnectionEncrypted
                for r in remotes { await r.disconnect() }
                XCTAssertEqual(summary.uploaded, 150)
                XCTAssertEqual(summary.failed, 0)
                print(String(format: "Durchsatz %@, %d Verbindung(en): %.1f MB/s, %.0f Dateien/min",
                             (wasEncrypted ?? false) ? "verschlüsselt" : "unverschlüsselt", connections,
                             Double(totalBytes) / seconds / 1_000_000, 150 / seconds * 60))
            }
        }
        // Stichprobe: Inhalt stimmt.
        let sample = assets[77]
        let data = try await download(RemotePathBuilder(root: root, owner: "TP-plain-3").path(for: sample))
        XCTAssertTrue(data == (try Data(contentsOf: files[sample.id]!)))
    }

    /// Viele kleine und einige grosse Dateien gemischt.
    func testMixedBatch() async throws {
        var files: [String: URL] = [:]
        var assets: [AssetDescriptor] = []
        for i in 0..<40 {
            let size = i % 10 == 0 ? 30 * 1024 * 1024 : 200_000 + i * 1000
            let a = AssetDescriptor(id: "MIX-\(i)/L0/001", creationDate: Date(timeIntervalSince1970: 1_764_000_000 + Double(i) * 60),
                                    originalFilename: i % 10 == 0 ? "IMG_\(i).MOV" : "IMG_\(i).HEIC")
            files[a.id] = try makeFile(size, seed: UInt8(i))
            assets.append(a)
        }
        let store = InMemoryQueueStore()
        let remote = SMBRemoteStorage(config: config)
        let engine = SyncEngine(store: store, remote: remote, exporter: CopyExporter(files: files),
                                pathBuilder: RemotePathBuilder(root: root, owner: "Mix"))
        try await engine.enqueue(assets)
        let summary = try await engine.run()
        await remote.disconnect()
        XCTAssertEqual(summary.uploaded, 40)
        XCTAssertEqual(summary.failed, 0)
        let stats = try await store.stats()
        XCTAssertEqual(stats.done, 40)
    }

    func testSpeedMeasurement() async throws {
        let storage = SMBRemoteStorage(config: config)
        try await storage.createDirectory(at: root)
        let encrypted = try await storage.testConnection()
        let speed = try await storage.measureUploadSpeed(in: root, bytes: 64 * 1024 * 1024)
        await storage.disconnect()
        print("Gemessen (verschlüsselt: \(encrypted)): \(Int(speed / 1_000_000)) MB/s")
        // Vor der Umstellung auf CommonCrypto waren es lokal nur ca. 3 MB/s.
        XCTAssertGreaterThan(speed, 15_000_000, "Upload zu langsam, Verschlüsselung prüfen")
    }
}

/// Exportiert, indem eine Kopie der Testdatei geliefert wird (die Engine löscht sie danach).
actor CopyExporter: AssetExporter {
    let files: [String: URL]
    init(files: [String: URL]) { self.files = files }

    func exportOriginal(of asset: AssetDescriptor) async throws -> URL {
        guard let source = files[asset.id] else { throw URLError(.fileDoesNotExist) }
        let copy = source.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        try FileManager.default.copyItem(at: source, to: copy)
        return copy
    }
}
