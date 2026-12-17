import XCTest
@testable import AHUTong

final class WidgetScheduleCodeTests: XCTestCase {
    private let start = ScheduleCalendar.monday(containing: DemoDataState.referenceDate)

    private func course(id: String = "original", teacher: String = "教师") -> Course {
        Course(weekday: 2, startWeek: 1, endWeek: 3, location: "博学南楼 A210", name: "数据库系统",
               teacher: teacher, duration: 2, startPeriod: 3, courseID: id, weekIndexes: [1, 3])
    }

    func testManualImportWorksWithoutAppGroupAndKeepsIrregularWeeks() throws {
        let code = try WidgetScheduleCode.encode(courses: [course()], semesterStart: start, now: start)
        let snapshot = WidgetScheduleCode.snapshot(for: "  " + code + "\n") {
            XCTFail("A manual widget should not read the shared container")
            return .unavailable(.sharingUnavailable)
        }
        let first = try XCTUnwrap(snapshot.courses.first)
        XCTAssertEqual(first.name, "数据库系统")
        XCTAssertEqual(first.location, "博学南楼 A210")
        XCTAssertEqual(first.weekday, 2)
        XCTAssertEqual(first.startPeriod...first.endPeriod, 3...4)
        XCTAssertEqual(snapshot.resolved(at: start.addingTimeInterval(7 * 86400)).status, .empty)
        XCTAssertEqual(snapshot.resolved(at: start.addingTimeInterval(14 * 86400)).courses, [first])
        XCTAssertEqual(snapshot.resolved(at: start.addingTimeInterval(140 * 86400)).status, .expired)
    }

    func testTeacherAndSourceIDsDoNotAffectExport() throws {
        let first = try WidgetScheduleCode.encode(courses: [course()], semesterStart: start, now: start)
        let second = try WidgetScheduleCode.encode(courses: [course(id: "other", teacher: "其他")],
                                                   semesterStart: start, now: start)
        XCTAssertEqual(first, second)
    }

    func testClearingCodeRestoresAutomaticUpdates() {
        let shared = ScheduleWidgetSnapshot.make(courses: [course()], currentWeek: 1, updatedAt: start)
        XCTAssertEqual(WidgetScheduleCode.snapshot(for: nil) { shared }, shared)
        XCTAssertEqual(WidgetScheduleCode.snapshot(for: " ") { shared }, shared)
    }

    func testInvalidImportsDoNotShowUnrelatedSharedCourses() throws {
        let valid = try WidgetScheduleCode.encode(courses: [course()], semesterStart: start, now: start)
        for value in [String(valid.dropLast(4)), "AHU1.invalid", "AHU2." + valid, String(repeating: "x", count: 8193)] {
            XCTAssertEqual(WidgetScheduleCode.snapshot(for: value) { .unavailable(.signedOut) }.status, .invalidImport)
        }
        XCTAssertThrowsError(try WidgetScheduleCode.encode(courses: [course()], semesterStart: start,
                                                          now: start.addingTimeInterval(140 * 86400)))
    }
}
