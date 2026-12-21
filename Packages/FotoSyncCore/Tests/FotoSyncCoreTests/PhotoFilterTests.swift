import XCTest
@testable import FotoSyncCore

final class PhotoFilterTests: XCTestCase {
    func testEverythingAllowsAll() {
        let f = PhotoFilter.everything
        XCTAssertTrue(f.allows(isVideo: true, isScreenshot: true, isHidden: true, inSelectedAlbum: false))
        XCTAssertTrue(f.isEverything)
    }

    func testMediaScreenshotsHiddenAlbums() {
        var f = PhotoFilter(media: .photos, skipScreenshots: true)
        XCTAssertFalse(f.allows(isVideo: true, isScreenshot: false, isHidden: false, inSelectedAlbum: false))
        XCTAssertFalse(f.allows(isVideo: false, isScreenshot: true, isHidden: false, inSelectedAlbum: false))
        XCTAssertTrue(f.allows(isVideo: false, isScreenshot: false, isHidden: true, inSelectedAlbum: false))
        f.skipHidden = true
        XCTAssertFalse(f.allows(isVideo: false, isScreenshot: false, isHidden: true, inSelectedAlbum: false))
        f = PhotoFilter(media: .videos, albumIDs: ["A"])
        XCTAssertFalse(f.allows(isVideo: false, isScreenshot: false, isHidden: false, inSelectedAlbum: true))
        XCTAssertFalse(f.allows(isVideo: true, isScreenshot: false, isHidden: false, inSelectedAlbum: false))
        XCTAssertTrue(f.allows(isVideo: true, isScreenshot: false, isHidden: false, inSelectedAlbum: true))
    }

    func testSignatureIgnoresAlbumOrderAndRoundTrips() {
        let a = PhotoFilter(albumIDs: ["B", "A"])
        let b = PhotoFilter(albumIDs: ["A", "B"])
        XCTAssertEqual(a.signature, b.signature)
        XCTAssertNotEqual(a.signature, PhotoFilter.everything.signature)
        XCTAssertEqual(PhotoFilter.decode(a.encoded()), a)
        XCTAssertEqual(PhotoFilter.decode(nil), .everything)
    }

    func testExcludedAlbums() {
        let f = PhotoFilter(albumIDs: ["A"], excludedAlbumIDs: ["X"])
        XCTAssertFalse(f.isEverything)
        XCTAssertTrue(f.allows(isVideo: false, isScreenshot: false, isHidden: false, inSelectedAlbum: true))
        XCTAssertFalse(f.allows(isVideo: false, isScreenshot: false, isHidden: false, inSelectedAlbum: true, inExcludedAlbum: true))
        XCTAssertEqual(PhotoFilter.decode(f.encoded()), f)
        XCTAssertNotEqual(f.signature, PhotoFilter(albumIDs: ["A"]).signature)
        // Ohne ausgelassene Alben bleibt die Kennung wie in Version 1.0 (kein neuer Volldurchlauf).
        XCTAssertEqual(PhotoFilter(albumIDs: ["A"]).signature, "all;s0;h0;aA")
    }

    func testDecodesFilterFromOlderVersion() {
        let old = #"{"media":"photos","skipScreenshots":true,"skipHidden":false,"albumIDs":["A"]}"#
        XCTAssertEqual(PhotoFilter.decode(Data(old.utf8)),
                       PhotoFilter(media: .photos, skipScreenshots: true, albumIDs: ["A"]))
    }

    func testRemoveUnsentPhotosNotAllowed() async throws {
        let store = InMemoryQueueStore()
        let date = Date(timeIntervalSince1970: 1_600_000_000)
        func entry(_ id: String, _ state: EntryState = .pending) -> QueueEntry {
            QueueEntry(asset: AssetDescriptor(id: id, creationDate: date, originalFilename: "a.jpg"),
                       remotePath: "x/" + id, state: state)
        }
        _ = try await store.insertIfMissing([entry("keep"), entry("keep#live"), entry("drop"), entry("drop#edit"),
                                             entry("sent", .done), entry("file:k:1:2:a.pdf"), entry("contacts:1")])
        let removed = try await store.removeUnsentPhotos(notIn: ["keep"])
        XCTAssertEqual(removed, 2)
        for id in ["keep", "keep#live", "sent", "file:k:1:2:a.pdf", "contacts:1"] {
            let present = await store.entry(for: id) != nil
            XCTAssertTrue(present, id)
        }
        let gone = await store.entry(for: "drop#edit") == nil
        XCTAssertTrue(gone)
    }
}
