import XCTest
@testable import FotoSyncCore

final class DeletionVerifierTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!
    private var builder: RemotePathBuilder {
        RemotePathBuilder(root: "Fotos", owner: "Test", timeZone: utc, monthStyle: .name, language: "de")
    }

    private func asset(_ n: Int, variant: PhotoVariant = .original) -> AssetDescriptor {
        AssetDescriptor(id: AssetDescriptor.photoID("P\(n)", variant),
                        creationDate: Date(timeIntervalSince1970: 1_500_000_000 + Double(n) * 86_400),
                        originalFilename: variant == .live ? "IMG_\(n).MOV" : "IMG_\(n).HEIC")
    }

    private func candidate(_ n: Int, size: Int64? = 100, live: Bool = false) -> DeletionCandidate {
        var files = [DeletionCandidate.File(asset: asset(n), size: size)]
        if live { files.append(.init(asset: asset(n, variant: .live), size: 50)) }
        return DeletionCandidate(id: "P\(n)", files: files)
    }

    func testOnlyCompleteBackupsAreSafe() async throws {
        let remote = FakeRemoteStorage()
        // 1: vollständig. 2: falsche Grösse. 3: fehlt. 4: nur Teildatei.
        await remote.put(Data(count: 100), at: builder.path(for: asset(1)))
        await remote.put(Data(count: 60), at: builder.path(for: asset(2)))
        await remote.put(Data(count: 100), at: builder.path(for: asset(4)) + ".partial")
        let report = try await DeletionVerifier(remote: remote, pathBuilder: builder, mode: .quick)
            .verify([candidate(1), candidate(2), candidate(3), candidate(4)])
        XCTAssertEqual(report.safeIDs, ["P1"])
        XCTAssertEqual(report.safeBytes, 100)
        XCTAssertEqual(report.notBackedUp, ["P2", "P3", "P4"])
    }

    func testUnknownSizeIsNeverDeleted() async throws {
        let remote = FakeRemoteStorage()
        await remote.put(Data(count: 100), at: builder.path(for: asset(1)))
        let report = try await DeletionVerifier(remote: remote, pathBuilder: builder, mode: .quick)
            .verify([candidate(1, size: nil)])
        XCTAssertEqual(report.safeIDs, [])
        XCTAssertEqual(report.notBackedUp, ["P1"])
    }

    func testLiveVideoMustAlsoBeOnNAS() async throws {
        let remote = FakeRemoteStorage()
        await remote.put(Data(count: 100), at: builder.path(for: asset(1)))
        await remote.put(Data(count: 100), at: builder.path(for: asset(2)))
        await remote.put(Data(count: 50), at: builder.path(for: asset(2, variant: .live)))
        let report = try await DeletionVerifier(remote: remote, pathBuilder: builder, mode: .quick)
            .verify([candidate(1, live: true), candidate(2, live: true)])
        XCTAssertEqual(report.safeIDs, ["P2"])
        XCTAssertEqual(report.safeBytes, 150)
    }

    func testFindsPhotosInOldFolderOrRecordedPath() async throws {
        let remote = FakeRemoteStorage()
        let numbered = RemotePathBuilder(root: "Fotos", owner: "Test", timeZone: utc, monthStyle: .number)
        await remote.put(Data(count: 100), at: numbered.path(for: asset(1)))
        await remote.put(Data(count: 100), at: "Alt/Name/IMG_2.HEIC")
        let report = try await DeletionVerifier(remote: remote, pathBuilder: builder, mode: .quick)
            .verify([candidate(1), candidate(2)], recordedPaths: ["P2": "Alt/Name/IMG_2.HEIC"])
        XCTAssertEqual(report.safeIDs, ["P1", "P2"])
    }

    func testContentCheckUsesStoredChecksum() async throws {
        let remote = FakeRemoteStorage()
        let good = Data((0..<100).map { UInt8($0) })
        var bad = good
        bad[50] = 0xFF // gleich gross, anderer Inhalt
        await remote.put(good, at: builder.path(for: asset(1)))
        await remote.put(bad, at: builder.path(for: asset(2)))
        let prints = [
            "P1": Fingerprint(id: "P1", size: 100, sha256: Checksum.sha256(good)),
            "P2": Fingerprint(id: "P2", size: 100, sha256: Checksum.sha256(good)),
        ]
        let report = try await DeletionVerifier(remote: remote, pathBuilder: builder)
            .verify([candidate(1), candidate(2), candidate(3)], fingerprints: prints)
        XCTAssertEqual(report.safeIDs, ["P1"])
        XCTAssertEqual(report.contentMismatch, ["P2"])
        XCTAssertEqual(report.notBackedUp, ["P2", "P3"])
    }

    func testContentCheckWithoutStoredChecksumComputesLocally() async throws {
        let remote = FakeRemoteStorage()
        let data = Data(repeating: 7, count: 100)
        await remote.put(data, at: builder.path(for: asset(1)))
        await remote.put(data, at: builder.path(for: asset(2)))
        // Ohne lokale Berechnung und ohne gespeicherte Prüfsumme: nichts löschen.
        let none = try await DeletionVerifier(remote: remote, pathBuilder: builder)
            .verify([candidate(1)])
        XCTAssertEqual(none.safeIDs, [])
        // Mit lokaler Berechnung, auch wenn die Grösse vorher unbekannt war.
        let verifier = DeletionVerifier(remote: remote, pathBuilder: builder) { asset in
            Fingerprint(id: asset.id, size: 100, sha256: Checksum.sha256(asset.id == "P1" ? data : Data(count: 100)))
        }
        let report = try await verifier.verify([candidate(1, size: nil), candidate(2)])
        XCTAssertEqual(report.safeIDs, ["P1"])
        XCTAssertEqual(report.contentMismatch, ["P2"])
    }

    func testQuickModeFallsBackToStoredSize() async throws {
        let remote = FakeRemoteStorage()
        await remote.put(Data(count: 100), at: builder.path(for: asset(1)))
        let report = try await DeletionVerifier(remote: remote, pathBuilder: builder, mode: .quick)
            .verify([candidate(1, size: nil)],
                    fingerprints: ["P1": Fingerprint(id: "P1", size: 100, sha256: "x")])
        XCTAssertEqual(report.safeIDs, ["P1"])
        let reads = await remote.checksumReads
        XCTAssertEqual(reads, 0)
    }

    func testUnreachableNASDeletesNothing() async throws {
        let remote = FakeRemoteStorage()
        await remote.put(Data(count: 100), at: builder.path(for: asset(1)))
        await remote.setAvailable(false)
        do {
            _ = try await DeletionVerifier(remote: remote, pathBuilder: builder, mode: .quick).verify([candidate(1)])
            XCTFail("Ohne NAS darf die Prüfung nicht gelingen")
        } catch {}
    }

    /// Viele Fotos, parallel geprüft: Reihenfolge, Fortschritt und Ergebnis stimmen.
    func testManyPhotosInParallelKeepOrderAndProgress() async throws {
        let remote = FakeRemoteStorage()
        for n in 0..<300 where n % 3 != 0 {
            await remote.put(Data(count: 100), at: builder.path(for: asset(n)))
        }
        let counter = ProgressCounter()
        let report = try await DeletionVerifier(remote: remote, pathBuilder: builder, mode: .quick)
            .verify((0..<300).map { candidate($0) }, parallel: 4) { done in counter.set(done) }
        XCTAssertEqual(report.safeIDs, (0..<300).filter { $0 % 3 != 0 }.map { "P\($0)" })
        XCTAssertEqual(report.notBackedUp, (0..<300).filter { $0 % 3 == 0 }.map { "P\($0)" })
        XCTAssertEqual(report.safeBytes, 200 * 100)
        XCTAssertEqual(counter.value, 300)
    }

    /// Abbrechen beendet die Prüfung mit einem Fehler statt mit einem halben Ergebnis.
    func testCancelStopsVerification() async throws {
        let remote = FakeRemoteStorage()
        let verifier = DeletionVerifier(remote: remote, pathBuilder: builder, mode: .quick)
        let task = Task { try await verifier.verify((0..<2000).map { candidate($0) }) }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Abbruch erwartet")
        } catch is CancellationError {}
    }
}

final class ProgressCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var highest = 0
    var value: Int { lock.withLock { highest } }
    func set(_ v: Int) { lock.withLock { highest = max(highest, v) } }
}
