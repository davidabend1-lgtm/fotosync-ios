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
        let report = try await DeletionVerifier(remote: remote, pathBuilder: builder)
            .verify([candidate(1), candidate(2), candidate(3), candidate(4)])
        XCTAssertEqual(report.safeIDs, ["P1"])
        XCTAssertEqual(report.safeBytes, 100)
        XCTAssertEqual(report.notBackedUp, ["P2", "P3", "P4"])
    }

    func testUnknownSizeIsNeverDeleted() async throws {
        let remote = FakeRemoteStorage()
        await remote.put(Data(count: 100), at: builder.path(for: asset(1)))
        let report = try await DeletionVerifier(remote: remote, pathBuilder: builder)
            .verify([candidate(1, size: nil)])
        XCTAssertEqual(report.safeIDs, [])
        XCTAssertEqual(report.notBackedUp, ["P1"])
    }

    func testLiveVideoMustAlsoBeOnNAS() async throws {
        let remote = FakeRemoteStorage()
        await remote.put(Data(count: 100), at: builder.path(for: asset(1)))
        await remote.put(Data(count: 100), at: builder.path(for: asset(2)))
        await remote.put(Data(count: 50), at: builder.path(for: asset(2, variant: .live)))
        let report = try await DeletionVerifier(remote: remote, pathBuilder: builder)
            .verify([candidate(1, live: true), candidate(2, live: true)])
        XCTAssertEqual(report.safeIDs, ["P2"])
        XCTAssertEqual(report.safeBytes, 150)
    }

    func testFindsPhotosInOldFolderOrRecordedPath() async throws {
        let remote = FakeRemoteStorage()
        let numbered = RemotePathBuilder(root: "Fotos", owner: "Test", timeZone: utc, monthStyle: .number)
        await remote.put(Data(count: 100), at: numbered.path(for: asset(1)))
        await remote.put(Data(count: 100), at: "Alt/Name/IMG_2.HEIC")
        let report = try await DeletionVerifier(remote: remote, pathBuilder: builder)
            .verify([candidate(1), candidate(2)], recordedPaths: ["P2": "Alt/Name/IMG_2.HEIC"])
        XCTAssertEqual(report.safeIDs, ["P1", "P2"])
    }

    func testUnreachableNASDeletesNothing() async throws {
        let remote = FakeRemoteStorage()
        await remote.put(Data(count: 100), at: builder.path(for: asset(1)))
        await remote.setAvailable(false)
        do {
            _ = try await DeletionVerifier(remote: remote, pathBuilder: builder).verify([candidate(1)])
            XCTFail("Ohne NAS darf die Prüfung nicht gelingen")
        } catch {}
    }
}
