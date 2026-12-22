import XCTest
@testable import FotoSyncCore

final class RestoreCatalogTests: XCTestCase {
    let utc = TimeZone(identifier: "UTC")!

    func testGroupsLivePhotosEditsAndVideos() {
        let files: [String: Int64] = [
            "20270301_101500_IMG_0001_a1b2c3d4.HEIC": 100,
            "20270301_101500_IMG_0001_a1b2c3d4.MOV": 50,
            "20270301_101500_IMG_0001_bearbeitet_a1b2c3d4.HEIC": 120,
            "20270302_080000_IMG_0002_deadbeef.MOV": 900,
            "20270301_090000_IMG_0003_0badf00d.JPG": 10,
            "20270301_090000_IMG_0004_0badf00e.JPG.partial": 5,
            "notiz.txt": 1,
            ".DS_Store": 1,
        ]
        let items = RestoreCatalog.items(from: files, timeZone: utc)
        XCTAssertEqual(items.map(\.mainFile), [
            "20270301_090000_IMG_0003_0badf00d.JPG",
            "20270301_101500_IMG_0001_a1b2c3d4.HEIC",
            "20270301_101500_IMG_0001_bearbeitet_a1b2c3d4.HEIC",
            "20270302_080000_IMG_0002_deadbeef.MOV",
        ])
        let live = items[1]
        XCTAssertEqual(live.kind, .livePhoto)
        XCTAssertEqual(live.pairedVideo, "20270301_101500_IMG_0001_a1b2c3d4.MOV")
        XCTAssertEqual(live.size, 150)
        XCTAssertEqual(live.displayName, "IMG_0001.HEIC")
        XCTAssertFalse(live.isEdited)
        XCTAssertTrue(items[2].isEdited)
        XCTAssertEqual(items[2].kind, .photo)
        XCTAssertEqual(items[3].kind, .video)
        XCTAssertEqual(items[0].captureDate, Date(timeIntervalSince1970: 1_803_891_600))
    }

    func testNamesWithUnderscoresAndForeignFiles() {
        let items = RestoreCatalog.items(from: ["20270301_101500_Mein_Bild_12345678.png": 1, "Urlaub.jpg": 2], timeZone: utc)
        XCTAssertEqual(items.count, 2)
        let mine = items.first { $0.mainFile.hasPrefix("2027") }!
        XCTAssertEqual(mine.displayName, "Mein_Bild.png")
        let foreign = items.first { $0.mainFile == "Urlaub.jpg" }!
        XCTAssertNil(foreign.captureDate)
        XCTAssertEqual(foreign.displayName, "Urlaub.jpg")
    }

    func testAllFileNameStylesRoundTrip() {
        let asset = AssetDescriptor(id: "ABC-123/L0/001", creationDate: Date(timeIntervalSince1970: 1_803_891_600),
                                    originalFilename: "IMG_0001.HEIC")
        for style in FileNameStyle.allCases {
            let builder = RemotePathBuilder(root: "Fotos", owner: "Anna", timeZone: utc, nameStyle: style)
            let name = (builder.path(for: asset) as NSString).lastPathComponent
            let item = RestoreCatalog.items(from: [name: 1], timeZone: utc).first
            XCTAssertNotNil(item, "\(style)")
            if style == .originalName {
                XCTAssertNil(item?.captureDate)
            } else {
                XCTAssertEqual(item?.captureDate, asset.creationDate, "\(style)")
            }
            if style != .dateOnly { XCTAssertEqual(item?.displayName, "IMG_0001.HEIC", "\(style)") }
        }
    }

    func testFileNameStylesAreAlternatives() {
        let asset = AssetDescriptor(id: "ABC", creationDate: Date(timeIntervalSince1970: 1_803_891_600),
                                    originalFilename: "IMG_0001.HEIC")
        let standard = RemotePathBuilder(root: "Fotos", owner: "Anna", timeZone: utc)
        let readable = RemotePathBuilder(root: "Fotos", owner: "Anna", timeZone: utc, nameStyle: .readableDate)
        XCTAssertTrue(readable.alternativePaths(for: asset).contains(standard.path(for: asset)))
        XCTAssertEqual(readable.path(for: asset),
                       "Fotos/Anna/2027/03/2027-03-01_09-00-00_IMG_0001_" + RemotePathBuilder.shortID("ABC") + ".HEIC")
    }

    func testRawPlusJPEGKeepsBothFiles() {
        let builder = RemotePathBuilder(root: "", owner: "Anna", timeZone: utc)
        let date = Date(timeIntervalSince1970: 1_803_891_600)
        let jpeg = builder.path(for: AssetDescriptor(id: "ABC", creationDate: date, originalFilename: "IMG_1.JPG"))
        let raw = builder.path(for: AssetDescriptor(id: AssetDescriptor.photoID("ABC", .raw), creationDate: date,
                                                    originalFilename: "IMG_1.DNG"))
        XCTAssertNotEqual(jpeg, raw)
        let names = [jpeg, raw].map { ($0 as NSString).lastPathComponent }
        let items = RestoreCatalog.items(from: [names[0]: 10, names[1]: 20], timeZone: utc)
        XCTAssertEqual(Set(items.map(\.mainFile)), Set(names))
        XCTAssertEqual(Set(items.map(\.size)), [10, 20])
        // ProRAW ohne JPEG bleibt ein einzelnes Foto.
        XCTAssertEqual(RestoreCatalog.items(from: [names[1]: 20], timeZone: utc).count, 1)
    }
}
