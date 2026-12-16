import XCTest
@testable import FotoSyncCore

final class SetupLinkTests: XCTestCase {
    func testRoundTrip() {
        let link = SetupLink(host: "fritz.nas", share: "FRITZ.NAS", rootFolder: "Fotos/Familie Müller",
                             monthStyle: .numberAndName, encrypt: false)
        let url = link.url
        XCTAssertEqual(url.scheme, "picturenest")
        XCTAssertFalse(url.absoluteString.contains("password"))
        XCTAssertEqual(SetupLink(url: url), link)
    }

    func testRejectsForeignOrBrokenLinks() {
        XCTAssertNil(SetupLink(url: URL(string: "https://example.com/setup?host=fritz.nas&share=X")!))
        XCTAssertNil(SetupLink(url: URL(string: "picturenest://backup")!))
        XCTAssertNil(SetupLink(url: URL(string: "picturenest://setup?share=X")!))
        XCTAssertNil(SetupLink(url: URL(string: "picturenest://setup?host=fritz.nas")!))
    }

    func testAcceptsOldSwissPhotoSafeLinks() {
        // Vor der Umbenennung geteilte Links und QR-Codes müssen weiter funktionieren.
        let link = SetupLink(url: URL(string: "swissphotosafe://setup?v=1&host=fritz.nas&share=FRITZ.NAS&root=Fotos&months=number&enc=1")!)
        XCTAssertEqual(link?.host, "fritz.nas")
        XCTAssertEqual(link?.monthStyle, .number)
        XCTAssertTrue(SetupLink.isAppScheme("SwissPhotoSafe"))
        XCTAssertTrue(SetupLink.isAppScheme("picturenest"))
        XCTAssertFalse(SetupLink.isAppScheme("https"))
    }

    func testSanitizesRootAndDefaults() {
        let link = SetupLink(url: URL(string: "picturenest://setup?host=fritz.nas&share=FRITZ.NAS&root=../../etc")!)
        XCTAssertNotNil(link)
        XCTAssertFalse(link!.rootFolder.contains(".."))
        XCTAssertEqual(link!.monthStyle, .name)
        XCTAssertTrue(link!.encrypt)
    }
}
