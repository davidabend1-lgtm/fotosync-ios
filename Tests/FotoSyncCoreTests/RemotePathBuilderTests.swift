import XCTest
@testable import FotoSyncCore

final class RemotePathBuilderTests: XCTestCase {
    let utc = TimeZone(identifier: "UTC")!

    func testBuildsDatedPathWithShortID() {
        let builder = RemotePathBuilder(root: "/Fotos/", owner: "David", timeZone: utc)
        // 2026-12-04 09:30:05 UTC
        let asset = AssetDescriptor(id: "ABC/L0/001",
                                    creationDate: Date(timeIntervalSince1970: 1_796_376_605),
                                    originalFilename: "IMG_1234.HEIC")
        let path = builder.path(for: asset)
        let shortID = RemotePathBuilder.shortID("ABC/L0/001")

        XCTAssertEqual(path, "Fotos/David/2026/12/20261204_093005_IMG_1234_\(shortID).HEIC")
        XCTAssertEqual(shortID.count, 8)
    }

    func testSamePhotoAlwaysGetsSamePath() {
        let builder = RemotePathBuilder(root: "Fotos", owner: "Anna", timeZone: utc)
        let asset = makeAssets(1)[0]
        XCTAssertEqual(builder.path(for: asset), builder.path(for: asset))
    }

    func testDifferentPhotosWithSameNameAndTimeDoNotCollide() {
        let builder = RemotePathBuilder(root: "Fotos", owner: "Anna", timeZone: utc)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let a = AssetDescriptor(id: "A/L0/001", creationDate: date, originalFilename: "IMG_0001.JPG")
        let b = AssetDescriptor(id: "B/L0/001", creationDate: date, originalFilename: "IMG_0001.JPG")
        XCTAssertNotEqual(builder.path(for: a), builder.path(for: b))
    }

    func testSanitizesCharactersSMBDoesNotAllow() {
        XCTAssertEqual(RemotePathBuilder.sanitize("a/b:c*d?"), "a_b_c_d_")
        XCTAssertEqual(RemotePathBuilder.sanitize(" .. "), "_")
        XCTAssertEqual(RemotePathBuilder.sanitize("Oma & Opa"), "Oma & Opa")
    }

    func testFileWithoutExtension() {
        let builder = RemotePathBuilder(root: "Fotos", owner: "Anna", timeZone: utc)
        let asset = AssetDescriptor(id: "X", creationDate: Date(timeIntervalSince1970: 0),
                                    originalFilename: "Scan")
        XCTAssertTrue(builder.path(for: asset).hasPrefix("Fotos/Anna/1970/01/19700101_000000_Scan_"))
        XCTAssertFalse(builder.path(for: asset).contains("."))
    }
}
