import XCTest
@testable import FotoSyncCore

final class SetupLinkTests: XCTestCase {
    func testRoundTrip() {
        let link = SetupLink(host: "fritz.nas", share: "FRITZ.NAS", rootFolder: "Fotos/Familie Müller",
                             monthStyle: .numberAndName, encrypt: false)
        let url = link.url
        XCTAssertEqual(url.scheme, "swissphotosafe")
        XCTAssertFalse(url.absoluteString.contains("password"))
        XCTAssertEqual(SetupLink(url: url), link)
    }

    func testRejectsForeignOrBrokenLinks() {
        XCTAssertNil(SetupLink(url: URL(string: "https://example.com/setup?host=fritz.nas&share=X")!))
        XCTAssertNil(SetupLink(url: URL(string: "swissphotosafe://backup")!))
        XCTAssertNil(SetupLink(url: URL(string: "swissphotosafe://setup?share=X")!))
        XCTAssertNil(SetupLink(url: URL(string: "swissphotosafe://setup?host=fritz.nas")!))
    }

    func testSanitizesRootAndDefaults() {
        let link = SetupLink(url: URL(string: "swissphotosafe://setup?host=fritz.nas&share=FRITZ.NAS&root=../../etc")!)
        XCTAssertNotNil(link)
        XCTAssertFalse(link!.rootFolder.contains(".."))
        XCTAssertEqual(link!.monthStyle, .name)
        XCTAssertTrue(link!.encrypt)
    }
}
