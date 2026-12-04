import FotoSyncCore
import XCTest

final class ProgressEstimatorTests: XCTestCase {
    let start = Date(timeIntervalSince1970: 1_000_000)

    func testUsesKnownSpeedBeforeMeasuring() {
        let e = ProgressEstimator(start: start, total: 100, knownBytesPerSecond: 3_000_000)
        let p = e.estimate(done: 0, bytesTransferred: 0, now: start)
        XCTAssertEqual(p.percent, 0)
        // 100 Dateien à 3 MB bei 3 MB/s = 100 s
        XCTAssertEqual(p.remainingSeconds ?? 0, 100, accuracy: 0.001)
        XCTAssertEqual(p.bytesPerSecond, 3_000_000)
    }

    func testNoEstimateWithoutData() {
        let e = ProgressEstimator(start: start, total: 100, knownBytesPerSecond: nil)
        XCTAssertNil(e.estimate(done: 1, bytesTransferred: 0, now: start.addingTimeInterval(1)).remainingSeconds)
    }

    func testMeasuredTimePerFile() {
        let e = ProgressEstimator(start: start, total: 100, knownBytesPerSecond: 1)
        let p = e.estimate(done: 10, bytesTransferred: 40_000_000, now: start.addingTimeInterval(20))
        XCTAssertEqual(p.percent, 10)
        // 2 s pro Datei, 90 übrig
        XCTAssertEqual(p.remainingSeconds ?? 0, 180, accuracy: 0.001)
        XCTAssertEqual(p.bytesPerSecond ?? 0, 2_000_000, accuracy: 0.001)
    }

    func testPercentRoundsDownAndFinishes() {
        let e = ProgressEstimator(start: start, total: 1000, knownBytesPerSecond: nil)
        XCTAssertEqual(e.estimate(done: 999, bytesTransferred: 1, now: start.addingTimeInterval(60)).percent, 99)
        let done = e.estimate(done: 1000, bytesTransferred: 1, now: start.addingTimeInterval(60))
        XCTAssertEqual(done.percent, 100)
        XCTAssertEqual(done.remainingSeconds, 0)
    }
}
