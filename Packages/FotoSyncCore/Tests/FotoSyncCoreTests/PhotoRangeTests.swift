import FotoSyncCore
import XCTest

final class PhotoRangeTests: XCTestCase {
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Zurich")!
        return c
    }()

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    func testCutoffs() {
        let now = date(2026, 12, 6, 17)
        XCTAssertNil(PhotoRange.all.cutoff(now: now, calendar: calendar))
        XCTAssertEqual(PhotoRange.hour.cutoff(now: now, calendar: calendar), date(2026, 12, 6, 16))
        XCTAssertEqual(PhotoRange.day.cutoff(now: now, calendar: calendar), date(2026, 12, 5, 17))
        XCTAssertEqual(PhotoRange.week.cutoff(now: now, calendar: calendar), date(2026, 11, 29, 17))
        XCTAssertEqual(PhotoRange.month.cutoff(now: now, calendar: calendar), date(2026, 11, 6, 17))
        XCTAssertEqual(PhotoRange.year.cutoff(now: now, calendar: calendar), date(2025, 12, 6, 17))
        XCTAssertEqual(PhotoRange.fiveYears.cutoff(now: now, calendar: calendar), date(2021, 12, 6, 17))
    }

    func testContains() {
        let now = date(2026, 12, 6, 17)
        XCTAssertTrue(PhotoRange.all.contains(date(1990, 1, 1), now: now, calendar: calendar))
        XCTAssertTrue(PhotoRange.week.contains(date(2026, 12, 1), now: now, calendar: calendar))
        XCTAssertFalse(PhotoRange.week.contains(date(2026, 11, 20), now: now, calendar: calendar))
        XCTAssertFalse(PhotoRange.hour.contains(date(2026, 12, 6, 15), now: now, calendar: calendar))
    }

    func testRawValuesAreStable() {
        // In UserDefaults gespeichert: nicht umbenennen.
        XCTAssertEqual(PhotoRange.allCases.map(\.rawValue),
                       ["all", "hour", "day", "week", "month", "year", "twoYears", "fiveYears"])
    }
}
