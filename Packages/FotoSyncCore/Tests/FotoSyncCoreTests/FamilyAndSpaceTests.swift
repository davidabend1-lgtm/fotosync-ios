import XCTest
@testable import FotoSyncCore

final class NASSpaceTests: XCTestCase {
    private let gb: Int64 = 1_000_000_000
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testLevels() {
        XCTAssertEqual(NASSpaceInfo(freeBytes: 500 * gb, totalBytes: 1000 * gb, checkedAt: now).level(), .ok)
        XCTAssertEqual(NASSpaceInfo(freeBytes: 80 * gb, totalBytes: 1000 * gb, checkedAt: now).level(), .low)
        XCTAssertEqual(NASSpaceInfo(freeBytes: 4 * gb, totalBytes: 32 * gb, checkedAt: now).level(), .low)
        XCTAssertEqual(NASSpaceInfo(freeBytes: gb / 2, totalBytes: 32 * gb, checkedAt: now).level(), .critical)
        XCTAssertEqual(NASSpaceInfo(freeBytes: 15 * gb, totalBytes: 1000 * gb, checkedAt: now).level(), .critical)
        // Genug Platz, aber nicht für die offenen Dateien.
        XCTAssertEqual(NASSpaceInfo(freeBytes: 200 * gb, totalBytes: 1000 * gb, checkedAt: now)
            .level(pendingBytes: 300 * gb), .low)
    }

    func testUsedFractionAndPhotosLeft() {
        let info = NASSpaceInfo(freeBytes: 250 * gb, totalBytes: 1000 * gb, checkedAt: now)
        XCTAssertEqual(info.usedFraction, 0.75, accuracy: 0.0001)
        XCTAssertEqual(info.photosLeft(averageBytes: 5_000_000), 50_000)
        XCTAssertNil(info.photosLeft(averageBytes: 0))
        XCTAssertEqual(NASSpaceInfo(freeBytes: 1, totalBytes: 0, checkedAt: now).usedFraction, 0)
    }

    func testWarnOnlyWhenWorseOrAfterPause() {
        XCTAssertFalse(NASSpaceInfo.shouldWarn(level: .ok, lastWarnedLevel: nil, lastWarnedAt: nil, now: now))
        XCTAssertTrue(NASSpaceInfo.shouldWarn(level: .low, lastWarnedLevel: nil, lastWarnedAt: nil, now: now))
        let hourAgo = now.addingTimeInterval(-3600)
        XCTAssertFalse(NASSpaceInfo.shouldWarn(level: .low, lastWarnedLevel: .low, lastWarnedAt: hourAgo, now: now))
        XCTAssertTrue(NASSpaceInfo.shouldWarn(level: .critical, lastWarnedLevel: .low, lastWarnedAt: hourAgo, now: now))
        let fourDaysAgo = now.addingTimeInterval(-4 * 86_400)
        XCTAssertTrue(NASSpaceInfo.shouldWarn(level: .low, lastWarnedLevel: .low, lastWarnedAt: fourDaysAgo, now: now))
    }
}

final class FamilyStatusTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func status(lastSuccessDaysAgo: Double?, failed: Int = 0) -> FamilyStatus {
        FamilyStatus(owner: "Anna", device: "iPhone", appVersion: "1.0", lastRun: now,
                     lastSuccess: lastSuccessDaysAgo.map { now.addingTimeInterval(-$0 * 86_400) },
                     done: 100, pending: 0, failed: failed)
    }

    func testRoundTrip() throws {
        let original = FamilyStatus(owner: "Zoë", device: "iPhone", appVersion: "1.2 (40)", lastRun: now,
                                    lastSuccess: now.addingTimeInterval(-60), done: 1234, pending: 5, failed: 1,
                                    lastMessage: "Nachtlauf: 5 gesichert")
        let decoded = FamilyStatus.decode(try original.encoded())
        XCTAssertEqual(decoded, original)
        XCTAssertNil(FamilyStatus.decode(Data("kein json".utf8)))
    }

    func testFileNameAndFolder() {
        XCTAssertEqual(FamilyStatus.fileName(owner: "Anna"), "Anna.json")
        XCTAssertEqual(FamilyStatus.fileName(owner: "../böse/Name"), "___böse_Name.json")
        XCTAssertEqual(FamilyStatus.fileName(owner: "  "), "Unbekannt.json")
        XCTAssertEqual(FamilyStatus.folder(root: "Fotos"), "Fotos/.picturenest")
        XCTAssertEqual(FamilyStatus.folder(root: ""), ".picturenest")
    }

    func testHealth() {
        XCTAssertEqual(status(lastSuccessDaysAgo: 1).health(now: now), .good)
        XCTAssertEqual(status(lastSuccessDaysAgo: 1, failed: 2).health(now: now), .attention)
        XCTAssertEqual(status(lastSuccessDaysAgo: 5).health(now: now), .attention)
        XCTAssertEqual(status(lastSuccessDaysAgo: 9).health(now: now), .overdue)
        XCTAssertEqual(status(lastSuccessDaysAgo: nil).health(now: now), .overdue)
    }
}

final class MorningReportTests: XCTestCase {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Zurich")!
        return c
    }

    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2027, month: 3, day: day, hour: hour, minute: minute))!
    }

    func testNightRunIsReportedInTheMorning() {
        XCTAssertEqual(MorningReport.deliveryDate(for: date(10, 2, 30), hour: 7, calendar: calendar), date(10, 7))
    }

    func testDaytimeRunIsReportedSoon() {
        let run = date(10, 9, 15)
        XCTAssertEqual(MorningReport.deliveryDate(for: run, hour: 7, calendar: calendar), run.addingTimeInterval(60))
    }

    func testEveningIsReportedNextMorning() {
        XCTAssertEqual(MorningReport.deliveryDate(for: date(10, 22), hour: 7, calendar: calendar), date(11, 7))
    }
}
