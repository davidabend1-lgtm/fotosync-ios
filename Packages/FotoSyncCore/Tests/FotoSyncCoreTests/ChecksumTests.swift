import XCTest
@testable import FotoSyncCore

final class ChecksumTests: XCTestCase {
    private let vectors: [(String, String)] = [
        ("", "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"),
        ("abc", "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"),
        ("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq",
         "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"),
    ]

    func testKnownVectors() {
        for (input, expected) in vectors {
            XCTAssertEqual(Checksum.sha256(Data(input.utf8)), expected)
            var portable = PortableSHA256()
            portable.update(data: Data(input.utf8))
            XCTAssertEqual(portable.finalize().map { String(format: "%02x", $0) }.joined(), expected)
        }
    }

    func testMillionAsInPieces() {
        // FIPS-Testvektor: eine Million Mal "a", in ungeraden Stücken eingegeben.
        var portable = PortableSHA256()
        var remaining = 1_000_000
        while remaining > 0 {
            let n = min(remaining, 9_973)
            portable.update(data: Data(repeating: 0x61, count: n))
            remaining -= n
        }
        XCTAssertEqual(portable.finalize().map { String(format: "%02x", $0) }.joined(),
                       "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
    }

    func testFileChecksumMatchesData() throws {
        let data = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(try Checksum.sha256(of: url, chunkSize: 4097), Checksum.sha256(data))
    }

    func testEngineStoresFingerprintOfUploadedFile() async throws {
        let store = InMemoryQueueStore()
        let remote = FakeRemoteStorage()
        let asset = makeAssets(1)[0]
        let engine = SyncEngine(store: store, remote: remote, exporter: FakeExporter(),
                                pathBuilder: RemotePathBuilder(root: "Fotos", owner: "Test"))
        try await engine.enqueue([asset])
        _ = try await engine.run()
        let prints = try await store.fingerprints(for: [asset.id])
        let content = FakeExporter.content(for: asset)
        XCTAssertEqual(prints[asset.id], Fingerprint(id: asset.id, size: Int64(content.count),
                                                    sha256: Checksum.sha256(content)))
    }
}
