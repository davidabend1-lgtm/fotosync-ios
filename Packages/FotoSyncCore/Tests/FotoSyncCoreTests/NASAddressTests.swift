import XCTest
@testable import FotoSyncCore

final class NASAddressTests: XCTestCase {
    func testAcceptsUsualAddresses() {
        for host in ["fritz.nas", "FRITZ.NAS", "192.168.178.1", "nas", "my-nas.local", "127.0.0.1:4450",
                     "[fe80::1]", "[fd00::2]:445", "fritz.box"] {
            XCTAssertNil(NASAddress.hostProblem(host), host)
        }
    }

    func testRejectsAddressesThatChangeTheURL() {
        for host in ["", "fritz.nas@evil.example", "fritz.nas/other", "fritz nas", "fritz.nas?x=1",
                     "fritz.nas#a", "user:pw@fritz.nas", "fritz.nas:0", "fritz.nas:70000", "fritz.nas:",
                     "-nas", "nas..local", "[fe80::1", "[::1]x", "%2F", "fritz.nas\\x"] {
            XCTAssertNotNil(NASAddress.hostProblem(host), host)
        }
    }

    func testShareNames() {
        XCTAssertNil(NASAddress.shareProblem("FRITZ.NAS"))
        XCTAssertNil(NASAddress.shareProblem("Fotos Familie"))
        for share in ["", "FRITZ.NAS/../x", "a\\b", "a:b", "x@y", "a\nb"] {
            XCTAssertNotNil(NASAddress.shareProblem(share), share)
        }
    }

    func testHomeNetworkHint() {
        for host in ["fritz.nas", "FRITZ.BOX", "nas", "my-nas.local", "192.168.178.1", "10.0.0.5:445",
                     "172.20.1.1", "169.254.3.4", "[fe80::1]", "[fd00::2]:445", "nas.home.arpa", "fritz.nas."] {
            XCTAssertTrue(NASAddress.isLikelyHomeNetwork(host), host)
        }
        for host in ["evil.example", "nas.example.com", "8.8.8.8", "172.32.0.1", "192.169.1.1",
                     "[2001:db8::1]", "fritz.nas.example.com", "300.1.1.1"] {
            XCTAssertFalse(NASAddress.isLikelyHomeNetwork(host), host)
        }
    }
}
