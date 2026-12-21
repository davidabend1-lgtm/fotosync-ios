import XCTest
@testable import FotoSyncCore

final class NetworkRulesTests: XCTestCase {
    private let off = AwayRules()
    private let wifiAway = AwayRules(enabled: true, allowCellular: false)
    private let cellular = AwayRules(enabled: true, allowCellular: true, cellularLimitMB: 1)

    func testWiFiAlwaysAllowed() {
        for rules in [off, wifiAway, cellular] {
            XCTAssertNil(NetworkRules.block(for: .init(kind: .wifi), rules: rules))
            XCTAssertNil(NetworkRules.block(for: .init(kind: .wired), rules: rules))
            XCTAssertEqual(NetworkRules.block(for: .init(kind: .none), rules: rules), .offline)
        }
    }

    func testCellularRules() {
        let mobile = NetworkSnapshot(kind: .cellular, vpnActive: true)
        XCTAssertEqual(NetworkRules.block(for: mobile, rules: off), .wifiOnly)
        XCTAssertEqual(NetworkRules.block(for: mobile, rules: wifiAway), .cellularNotAllowed)
        XCTAssertNil(NetworkRules.block(for: mobile, rules: cellular))
        let saver = NetworkSnapshot(kind: .cellular, isConstrained: true, vpnActive: true)
        XCTAssertEqual(NetworkRules.block(for: saver, rules: cellular), .lowDataMode)
    }

    func testLimitBytes() {
        XCTAssertEqual(AwayRules(cellularLimitMB: 500).cellularLimitBytes, 500_000_000)
        XCTAssertNil(AwayRules(cellularLimitMB: 0).cellularLimitBytes)
        XCTAssertNil(AwayRules(cellularLimitMB: -3).cellularLimitBytes)
    }

    func testUnreachableHints() {
        XCTAssertEqual(NetworkRules.unreachableHint(for: .init(kind: .wifi), rules: off), .home)
        XCTAssertEqual(NetworkRules.unreachableHint(for: .init(kind: .wifi), rules: wifiAway), .homeOrVPN)
        XCTAssertEqual(NetworkRules.unreachableHint(for: .init(kind: .cellular), rules: cellular), .needsVPN)
        XCTAssertEqual(NetworkRules.unreachableHint(for: .init(kind: .cellular, vpnActive: true), rules: cellular), .vpnNoAnswer)
    }

    func testGuardPausesWhenLeavingWiFi() {
        let guardian = NetworkGuard(rules: off, snapshot: .init(kind: .wifi))
        XCTAssertFalse(guardian.shouldPause(bytesTransferred: 10))
        guardian.update(.init(kind: .cellular))
        XCTAssertTrue(guardian.shouldPause(bytesTransferred: 20))
        XCTAssertEqual(guardian.pauseReason, .wifiOnly)
    }

    func testGuardCountsOnlyCellularBytes() {
        let guardian = NetworkGuard(rules: cellular, snapshot: .init(kind: .wifi))
        // 5 MB im WLAN zählen nicht zum Mobilfunk-Limit (1 MB).
        XCTAssertFalse(guardian.shouldPause(bytesTransferred: 5_000_000))
        guardian.update(.init(kind: .cellular, vpnActive: true))
        XCTAssertFalse(guardian.shouldPause(bytesTransferred: 5_600_000))
        guardian.update(.init(kind: .wifi))
        XCTAssertFalse(guardian.shouldPause(bytesTransferred: 9_000_000))
        guardian.update(.init(kind: .cellular, vpnActive: true))
        XCTAssertFalse(guardian.shouldPause(bytesTransferred: 9_300_000))
        XCTAssertEqual(guardian.cellularBytes, 900_000)
        XCTAssertTrue(guardian.shouldPause(bytesTransferred: 9_500_000))
        XCTAssertEqual(guardian.pauseReason, .cellularLimitReached)
    }

    func testGuardStartingOnCellular() {
        let guardian = NetworkGuard(rules: cellular, snapshot: .init(kind: .cellular, vpnActive: true))
        XCTAssertFalse(guardian.shouldPause(bytesTransferred: 999_999))
        XCTAssertTrue(guardian.shouldPause(bytesTransferred: 1_000_000))
    }

    func testEngineStopsWhenPauseRequested() async throws {
        let store = InMemoryQueueStore()
        let remote = FakeRemoteStorage()
        let builder = RemotePathBuilder(root: "Fotos", owner: "Test", timeZone: TimeZone(identifier: "UTC")!)
        let engine = SyncEngine(store: store, remote: remote, exporter: FakeExporter(), pathBuilder: builder)
        try await engine.enqueue(makeAssets(20))
        let counter = PauseCounter(after: 5)
        let summary = try await engine.run(pauseWhen: { _ in counter.next() })
        XCTAssertTrue(summary.stoppedEarly)
        XCTAssertLessThan(summary.uploaded, 20)
        let rest = try await engine.run()
        XCTAssertEqual(summary.uploaded + rest.uploaded, 20)
    }
}

/// Gibt nach `after` Aufrufen `true` zurück.
private final class PauseCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    private let after: Int
    init(after: Int) { self.after = after }
    func next() -> Bool {
        lock.lock(); defer { lock.unlock() }
        calls += 1
        return calls > after
    }
}
