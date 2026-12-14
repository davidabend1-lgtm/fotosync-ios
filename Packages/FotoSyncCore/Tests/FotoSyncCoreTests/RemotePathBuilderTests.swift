import XCTest
@testable import FotoSyncCore

final class RemotePathBuilderTests: XCTestCase {
    let utc = TimeZone(identifier: "UTC")!

    func testBuildsDatedPathWithShortID() {
        let builder = RemotePathBuilder(root: "/Fotos/", owner: "Anna", timeZone: utc)
        // 2026-12-04 09:30:05 UTC
        let asset = AssetDescriptor(id: "ABC/L0/001",
                                    creationDate: Date(timeIntervalSince1970: 1_796_376_605),
                                    originalFilename: "IMG_1234.HEIC")
        let path = builder.path(for: asset)
        let shortID = RemotePathBuilder.shortID("ABC/L0/001")

        XCTAssertEqual(path, "Fotos/Anna/2026/12/20261204_093005_IMG_1234_\(shortID).HEIC")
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

final class RemotePathVariantTests: XCTestCase {
    private let builder = RemotePathBuilder(root: "Fotos", owner: "Anna", timeZone: TimeZone(identifier: "UTC")!)
    private let date = Date(timeIntervalSince1970: 1_764_000_000) // 2025-11-24 16:00:00 UTC

    func testLivePhotoAndEditShareShortID() {
        let photo = builder.path(for: .init(id: "ABC/L0/001", creationDate: date, originalFilename: "IMG_1.HEIC"))
        let live = builder.path(for: .init(id: "ABC/L0/001#live", creationDate: date, originalFilename: "IMG_1.MOV"))
        let edit = builder.path(for: .init(id: "ABC/L0/001#edit", creationDate: date, originalFilename: "IMG_1.JPG"))
        let id = String(photo.split(separator: "_").last!.split(separator: ".").first!)
        XCTAssertTrue(live.hasSuffix("_IMG_1_\(id).MOV"), live)
        XCTAssertTrue(edit.hasSuffix("_IMG_1_bearbeitet_\(id).JPG"), edit)
        XCTAssertTrue(photo.hasPrefix("Fotos/Anna/2025/11/"))
    }

    func testKinds() {
        XCTAssertEqual(AssetDescriptor(id: "X#live", creationDate: date, originalFilename: "a").kind, .photo(variant: .live))
        XCTAssertEqual(AssetDescriptor(id: "X#unknown", creationDate: date, originalFilename: "a").kind, .photo(variant: .original))
        XCTAssertEqual(AssetDescriptor(id: "file:k:1:2:a.pdf", creationDate: date, originalFilename: "a").kind, .file)
        XCTAssertEqual(AssetDescriptor(id: "contacts:2026-12-04", creationDate: date, originalFilename: "a").kind, .contacts)
        XCTAssertEqual(AssetDescriptor(id: "X#edit", creationDate: date, originalFilename: "a").baseID, "X")
    }

    func testFilePathKeepsFoldersAndBlocksTraversal() {
        let path = builder.path(for: .init(id: "file:k:1:2:x", creationDate: date,
                                           originalFilename: "Downloads/../Rechnungen/a:b.pdf"))
        XCTAssertEqual(path, "Fotos/Anna/Dateien/Downloads/_/Rechnungen/a_b.pdf")
        XCTAssertFalse(path.contains(".."))
    }

    func testContactsPath() {
        let path = builder.path(for: .init(id: "contacts:2026-12-04", creationDate: date,
                                           originalFilename: "Kontakte_2026-12-04.vcf"))
        XCTAssertEqual(path, "Fotos/Anna/Kontakte/Kontakte_2026-12-04.vcf")
    }

    func testFolderNamesFollowLanguage() {
        let utc = TimeZone(identifier: "UTC")!
        let contacts = AssetDescriptor(id: "contacts:x", creationDate: date, originalFilename: "c.vcf")
        let french = RemotePathBuilder(root: "Fotos", owner: "Anna", timeZone: utc, language: "fr")
        XCTAssertEqual(french.path(for: contacts), "Fotos/Anna/Contacts/c.vcf")
        let italian = RemotePathBuilder(root: "Fotos", owner: "Anna", timeZone: utc, language: "it")
        XCTAssertEqual(italian.path(for: .init(id: "file:k:1:2:x", creationDate: date, originalFilename: "D/a.pdf")),
                       "Fotos/Anna/File/D/a.pdf")
        // Unbekannte Sprache fällt auf Englisch zurück, Alternativen enthalten jede Sprache einmal.
        let alternatives = french.alternativePaths(for: contacts)
        XCTAssertTrue(alternatives.contains("Fotos/Anna/Kontakte/c.vcf"))
        XCTAssertTrue(alternatives.contains("Fotos/Anna/Contactos/c.vcf"))
        XCTAssertEqual(Set(alternatives.map { $0.lowercased() }).count, alternatives.count)
    }

    func testRootFolderCannotEscapeShare() {
        XCTAssertEqual(RemotePathBuilder.sanitizePath("../../etc"), "etc")
        XCTAssertEqual(RemotePathBuilder.sanitizePath("Fotos/../.."), "Fotos")
        XCTAssertEqual(RemotePathBuilder.sanitizePath("\\\\server\\Fotos\\Familie"), "server/Fotos/Familie")
        XCTAssertEqual(RemotePathBuilder.sanitizePath("/USB-Stick/Fotos/"), "USB-Stick/Fotos")
        XCTAssertEqual(RemotePathBuilder.sanitizePath("./Fotos/./2026"), "Fotos/2026")
        XCTAssertEqual(RemotePathBuilder.sanitizePath(""), "")
        let builder = RemotePathBuilder(root: "../Fotos", owner: "..", timeZone: TimeZone(identifier: "UTC")!)
        let path = builder.path(for: makeAssets(1)[0])
        XCTAssertFalse(path.split(separator: "/").contains(".."), path)
        XCTAssertTrue(path.hasPrefix("Fotos/_/"), path)
    }
}

final class MonthFolderTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!
    // 15. März 2027, 10:00 UTC
    private let asset = AssetDescriptor(id: "ABC/L0/001", creationDate: Date(timeIntervalSince1970: 1_805_191_200),
                                        originalFilename: "IMG_0001.HEIC")

    func testMonthNamesPerLanguage() {
        func folder(_ style: MonthFolderStyle, _ lang: String) -> String {
            let path = RemotePathBuilder(root: "Fotos", owner: "Anna", timeZone: utc,
                                         monthStyle: style, language: lang).path(for: asset)
            return path.split(separator: "/").dropLast().joined(separator: "/")
        }
        XCTAssertEqual(folder(.number, "de"), "Fotos/Anna/2027/03")
        XCTAssertEqual(folder(.name, "de"), "Fotos/Anna/2027/Mär2027")
        XCTAssertEqual(folder(.name, "de-CH"), "Fotos/Anna/2027/Mär2027")
        XCTAssertEqual(folder(.name, "en"), "Fotos/Anna/2027/Mar2027")
        XCTAssertEqual(folder(.name, "fr"), "Fotos/Anna/2027/Mars2027")
        XCTAssertEqual(folder(.name, "es"), "Fotos/Anna/2027/Mar2027")
        XCTAssertEqual(folder(.name, "it"), "Fotos/Anna/2027/Mar2027")
        XCTAssertEqual(folder(.name, "ja"), "Fotos/Anna/2027/Mar2027")
        XCTAssertEqual(folder(.numberAndName, "de"), "Fotos/Anna/2027/03_Mär2027")
    }

    func testAllMonthsHaveNamesInEveryLanguage() {
        for lang in MonthNames.languages {
            let names = (1...12).map { MonthNames.folder(month: $0, year: "2027", style: .name, language: lang) }
            XCTAssertEqual(Set(names).count, 12, lang)
        }
        XCTAssertEqual(MonthNames.folder(month: 1, year: "2027", style: .name, language: "de"), "Jan2027")
        XCTAssertEqual(MonthNames.folder(month: 12, year: "2027", style: .name, language: "it"), "Dic2027")
    }

    func testDefaultStaysNumbered() {
        let path = RemotePathBuilder(root: "Fotos", owner: "Anna", timeZone: utc).path(for: asset)
        XCTAssertTrue(path.hasPrefix("Fotos/Anna/2027/03/"), path)
    }

    func testAlternativesCoverOtherStylesButNotPrimary() {
        let builder = RemotePathBuilder(root: "Fotos", owner: "Anna", timeZone: utc, monthStyle: .name, language: "de")
        let primary = builder.path(for: asset)
        let alternatives = builder.alternativePaths(for: asset)
        XCTAssertFalse(alternatives.contains(primary))
        let file = (primary as NSString).lastPathComponent
        XCTAssertTrue(alternatives.contains("Fotos/Anna/2027/03/" + file))
        XCTAssertTrue(alternatives.contains("Fotos/Anna/2027/Mar2027/" + file))
        XCTAssertTrue(alternatives.contains("Fotos/Anna/2027/03_Mär2027/" + file))
        XCTAssertEqual(Set(alternatives.map { $0.lowercased() }).count, alternatives.count)
        // Zuerst alle Ordner-Varianten mit demselben Dateinamen, dann andere Arten von Dateinamen.
        let sameName = alternatives.prefix { ($0 as NSString).lastPathComponent == file }
        XCTAssertGreaterThanOrEqual(sameName.count, 4)
        XCTAssertTrue(alternatives.contains { ($0 as NSString).lastPathComponent.contains("-") && ($0 as NSString).lastPathComponent != file })
    }
}
