import FotoSyncCore
import XCTest

final class BackupScheduleTests: XCTestCase {
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Zurich")!
        return c
    }()

    /// 2026-12-07 ist ein Montag.
    private func date(_ day: Int, _ hour: Int = 1, month: Int = 12, year: Int = 2026) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    func testDailyIsDueNextNight() {
        let s = BackupSchedule.daily
        XCTAssertTrue(s.isDue(at: date(7), lastSuccess: nil, calendar: calendar))
        XCTAssertFalse(s.isDue(at: date(7, 23), lastSuccess: date(7, 1), calendar: calendar))
        XCTAssertTrue(s.isDue(at: date(8, 1), lastSuccess: date(7, 23), calendar: calendar))
    }

    func testEveryThreeDays() {
        let s = BackupSchedule.everyDays(3)
        let last = date(7, 2)
        XCTAssertFalse(s.isDue(at: date(9, 1), lastSuccess: last, calendar: calendar))
        XCTAssertTrue(s.isDue(at: date(10, 1), lastSuccess: last, calendar: calendar))
        XCTAssertEqual(s.nextRun(after: date(7, 3), lastSuccess: last, hour: 1, calendar: calendar), date(10, 1))
    }

    func testMissedNightStaysDue() {
        // Fällig am 10., in der Nacht nicht geklappt: am 11. weiterhin fällig.
        let s = BackupSchedule.everyDays(3)
        XCTAssertTrue(s.isDue(at: date(11, 1), lastSuccess: date(7, 2), calendar: calendar))
        XCTAssertEqual(s.nextRun(after: date(10, 12), lastSuccess: date(7, 2), hour: 1, calendar: calendar),
                       date(10, 12).addingTimeInterval(15 * 60))
    }

    func testEveryTwoMonths() {
        let s = BackupSchedule.everyMonths(2)
        let last = date(31, 3, month: 1, year: 2027)
        XCTAssertFalse(s.isDue(at: date(27, 1, month: 3, year: 2027), lastSuccess: last, calendar: calendar))
        // 31. Januar + 2 Monate = 31. März
        XCTAssertTrue(s.isDue(at: date(31, 1, month: 3, year: 2027), lastSuccess: last, calendar: calendar))
    }

    func testWeekdays() {
        // Montag (2) und Donnerstag (5)
        let s = BackupSchedule.weekdays([2, 5])
        // Montag 1 Uhr, letzte Sicherung Freitag davor: fällig
        XCTAssertTrue(s.isDue(at: date(7, 1), lastSuccess: date(4, 1), calendar: calendar))
        // Montag gesichert, Dienstag und Mittwoch nicht fällig
        XCTAssertFalse(s.isDue(at: date(8, 1), lastSuccess: date(7, 1), calendar: calendar))
        XCTAssertFalse(s.isDue(at: date(9, 1), lastSuccess: date(7, 1), calendar: calendar))
        // Donnerstag wieder fällig
        XCTAssertTrue(s.isDue(at: date(10, 1), lastSuccess: date(7, 1), calendar: calendar))
        // Montag verpasst: Dienstag noch fällig
        XCTAssertTrue(s.isDue(at: date(8, 1), lastSuccess: date(4, 1), calendar: calendar))
        XCTAssertEqual(s.nextRun(after: date(7, 3), lastSuccess: date(7, 2), hour: 1, calendar: calendar), date(10, 1))
    }

    func testLongestGap() {
        XCTAssertEqual(BackupSchedule.daily.longestGapDays, 1)
        XCTAssertEqual(BackupSchedule.everyDays(14).longestGapDays, 14)
        XCTAssertEqual(BackupSchedule.everyMonths(1).longestGapDays, 31)
        XCTAssertEqual(BackupSchedule.weekdays([2, 5]).longestGapDays, 4)
        XCTAssertEqual(BackupSchedule.weekdays([1]).longestGapDays, 7)
    }
}
