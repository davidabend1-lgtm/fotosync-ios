import XCTest
@testable import FotoSyncCore

final class EncryptionPolicyTests: XCTestCase {
    func testTriesEncryptedFirstWhileNotPinned() {
        XCTAssertEqual(EncryptionPolicy(requiresEncryption: false).attempts(), [true, false])
    }

    func testPinnedPolicyNeverFallsBackToPlain() {
        XCTAssertEqual(EncryptionPolicy(requiresEncryption: true).attempts(), [true])
    }

    func testConnectionTestMayReevaluateEvenWhenPinned() {
        XCTAssertEqual(EncryptionPolicy(requiresEncryption: true).attempts(reevaluating: true), [true, false])
    }

    func testEncryptedSuccessPinsEncryption() {
        let policy = EncryptionPolicy(requiresEncryption: false).after(successWithEncryption: true)
        XCTAssertTrue(policy.requiresEncryption)
    }

    func testPlainSuccessDoesNotPin() {
        let policy = EncryptionPolicy(requiresEncryption: false).after(successWithEncryption: false)
        XCTAssertFalse(policy.requiresEncryption)
    }

    func testSyncRunCannotUnpin() {
        let policy = EncryptionPolicy(requiresEncryption: true).after(successWithEncryption: false)
        XCTAssertTrue(policy.requiresEncryption)
    }

    func testConnectionTestCanUnpinForNewNAS() {
        let policy = EncryptionPolicy(requiresEncryption: true)
            .after(successWithEncryption: false, reevaluating: true)
        XCTAssertFalse(policy.requiresEncryption)
    }
}
