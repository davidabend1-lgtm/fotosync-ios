import FotoSyncCore
import StoreKit
import StoreKitTest
import XCTest
@testable import FotoSync

/// Testphase und Einmalkauf gegen den nachgebauten App Store von Xcode (kein Apple-Konto nötig).
@MainActor
final class PurchaseTests: XCTestCase {
    private var session: SKTestSession!
    private var defaults: UserDefaults!
    private let suite = "PurchaseTests"
    private var clock = Date()

    override func setUp() async throws {
        session = try SKTestSession(configurationFileNamed: "PictureNest")
        session.resetToDefaultState()
        session.disableDialogs = true
        session.clearTransactions()
        UserDefaults().removePersistentDomain(forName: suite)
        defaults = UserDefaults(suiteName: suite)
        clock = Date()
    }

    override func tearDown() async throws {
        session.clearTransactions()
    }

    private func makeLicense() -> License {
        License(enforced: true, defaults: defaults, now: { [unowned self] in self.clock })
    }

    func testTrialThenExpiryThenPurchase() async throws {
        let license = makeLicense()
        await license.refresh()
        XCTAssertEqual(license.state, .notStarted)
        let blockedBeforeTrial = await license.allowsBackup()
        XCTAssertFalse(blockedBeforeTrial)

        await license.loadProducts()
        XCTAssertNotNil(license.trialProduct)
        XCTAssertNotNil(license.fullPrice)

        let trial = await license.startTrial()
        XCTAssertEqual(trial, .success)
        guard case .trial(_, let days) = license.state else { return XCTFail("\(license.state)") }
        XCTAssertEqual(days, 7)

        clock = Date().addingTimeInterval(8 * 86_400)
        XCTAssertEqual(license.state, .expired)
        let allowedAfterExpiry = await license.allowsBackup()
        XCTAssertFalse(allowedAfterExpiry)

        let bought = await license.buyFullVersion()
        XCTAssertEqual(bought, .success)
        XCTAssertEqual(license.state, .purchased)
    }

    /// Neu installiert (leere Einstellungen): die Testphase beginnt nicht von vorn, der Kauf bleibt.
    func testReinstallKeepsTrialAndPurchase() async throws {
        let first = makeLicense()
        await first.loadProducts()
        _ = await first.startTrial()

        defaults.removePersistentDomain(forName: suite)
        clock = Date().addingTimeInterval(8 * 86_400)
        let second = makeLicense()
        XCTAssertEqual(second.state, .notStarted)
        await second.refresh()
        XCTAssertEqual(second.state, .expired)

        await second.loadProducts()
        _ = await second.buyFullVersion()
        defaults.removePersistentDomain(forName: suite)
        let third = makeLicense()
        await third.refresh()
        XCTAssertEqual(third.state, .purchased)
    }

    /// Ein im App Store eingelöster Code kommt als Kauf ausserhalb der Kaufansicht an.
    func testPurchaseFromOutsideTheAppUnlocks() async throws {
        let license = makeLicense()
        license.start()
        _ = try await session.buyProduct(identifier: License.ProductID.full)
        for _ in 0..<20 where !license.purchased {
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertEqual(license.state, .purchased)
    }

    /// Erstattet Apple den Kauf, endet die Freischaltung.
    func testRefundLocksAgain() async throws {
        let license = makeLicense()
        await license.loadProducts()
        _ = await license.buyFullVersion()
        XCTAssertEqual(license.state, .purchased)
        let transaction = try XCTUnwrap(session.allTransactions().first)
        try session.refundTransaction(identifier: transaction.identifier)
        for _ in 0..<20 where license.purchased {
            try await Task.sleep(for: .milliseconds(250))
            await license.refresh()
        }
        XCTAssertFalse(license.purchased)
    }

    /// Liefert StoreKit nichts, gilt ein bekannter Kauf weiter.
    func testKnownPurchaseSurvivesMissingStoreData() async throws {
        defaults.set(true, forKey: "licensePurchased")
        let license = makeLicense()
        await license.refresh()
        XCTAssertEqual(license.state, .purchased)
    }

    func testBuildsOutsideTheStoreAreUnlimited() {
        XCTAssertFalse(License.isStoreBuild)
        XCTAssertEqual(License(defaults: defaults).state, .unlimited)
    }
}
