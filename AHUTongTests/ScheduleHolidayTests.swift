import XCTest
@testable import AHUTong

final class ScheduleHolidayTests: XCTestCase {
    func testHolidayAndMakeupDaysUseCampusMidnightAndKeepCourseReminders() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-04-30T17:00:00Z"))
        let may = ScheduleHolidayCalendar.bundled[now]
        XCTAssertEqual(may?.badge, "休")
        let work = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-10T01:00:00Z"))
        XCTAssertEqual(ScheduleHolidayCalendar.bundled[work]?.badge, "调")
        let course = Course(weekday: 5, startWeek: 1, endWeek: 1, location: "教室", name: "数学", teacher: "",
                            duration: 2, startPeriod: 1, courseID: "test", weekIndexes: [1])
        let requests = CourseReminderPlanner().requests(courses: [course], currentWeek: 1, now: now)
        XCTAssertEqual(requests.count, 1)
        XCTAssertTrue(requests.first?.body.contains("放假") == true)
    }

    func testCrossYearAndInvalidCalendars() throws {
        let date = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-30T17:00:00Z"))
        XCTAssertEqual(ScheduleHolidayCalendar.years(for: [date]), [2026, 2027])
        let holiday = ScheduleHoliday(date: "2026-12-31", name: "元旦", isOffDay: false)
        var calendar = ScheduleHolidayCalendar()
        XCTAssertFalse(calendar.insert(.init(year: 2027, papers: [], days: [holiday]), expected: 2027))
        XCTAssertFalse(calendar.insert(.init(year: 2027, papers: ["official"], days: [holiday, holiday]), expected: 2027))
        XCTAssertTrue(calendar.insert(.init(year: 2027, papers: ["official"], days: [holiday]), expected: 2027))
        XCTAssertEqual(calendar[date], holiday)
        XCTAssertNil(calendar[nil])
    }
}
