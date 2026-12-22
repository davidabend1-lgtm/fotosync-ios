import XCTest
@testable import FotoSyncCore

final class TrialPolicyTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 86_400

    private func state(after seconds: TimeInterval, purchased: Bool = false, enforced: Bool = true) -> LicenseState {
        TrialPolicy.state(enforced: enforced, purchased: purchased, trialStart: start,
                          now: start.addingTimeInterval(seconds))
    }

    func testNotStartedBlocksBackup() {
        let s = TrialPolicy.state(enforced: true, purchased: false, trialStart: nil, now: start)
        XCTAssertEqual(s, .notStarted)
        XCTAssertFalse(s.allowsBackup)
    }

    func testTrialRunsExactlySevenDays() {
        let ends = start.addingTimeInterval(7 * day)
        XCTAssertEqual(state(after: 0), .trial(ends: ends, daysLeft: 7))
        XCTAssertEqual(state(after: day + 1), .trial(ends: ends, daysLeft: 6))
        XCTAssertEqual(state(after: 7 * day - 1), .trial(ends: ends, daysLeft: 1))
        XCTAssertTrue(state(after: 7 * day - 1).allowsBackup)
        XCTAssertEqual(state(after: 7 * day), .expired)
        XCTAssertFalse(state(after: 7 * day).allowsBackup)
    }

    func testPurchaseUnlocksBeforeAndAfterTrial() {
        XCTAssertEqual(state(after: day, purchased: true), .purchased)
        XCTAssertEqual(state(after: 100 * day, purchased: true), .purchased)
        XCTAssertEqual(TrialPolicy.state(enforced: true, purchased: true, trialStart: nil, now: start), .purchased)
    }

    func testBuildWithoutPurchaseNeverLocks() {
        XCTAssertEqual(state(after: 100 * day, enforced: false), .unlimited)
        XCTAssertTrue(state(after: 100 * day, enforced: false).allowsBackup)
    }

    func testClockSetBackNeverShowsMoreThanSevenDays() {
        XCTAssertEqual(state(after: -30 * day), .trial(ends: start.addingTimeInterval(7 * day), daysLeft: 7))
    }
}
