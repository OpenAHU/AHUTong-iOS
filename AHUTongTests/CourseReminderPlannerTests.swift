import XCTest
@testable import AHUTong

final class CourseReminderPlannerTests: XCTestCase {
    func testLiveActivityAloneTriggersForegroundMaintenanceWithoutNotificationPreference() {
        XCTAssertTrue(CourseReminderMaintenancePolicy.shouldRefresh(
            isDemoSession: false, remindersEnabled: false, isAuthenticated: true, liveActivityEnabled: true
        ))
        XCTAssertFalse(CourseReminderMaintenancePolicy.shouldRefresh(
            isDemoSession: true, remindersEnabled: false, isAuthenticated: true, liveActivityEnabled: true
        ))
    }


    func testDeviceTimeZoneDoesNotMoveCampusReminderTime() throws {
        let previous = NSTimeZone.default
        NSTimeZone.default = TimeZone(secondsFromGMT: 0)!
        defer { NSTimeZone.default = previous }
        let campus = ScheduleCalendar.campus
        let now = try XCTUnwrap(campus.date(from: DateComponents(year: 2026, month: 10, day: 19, hour: 7)))
        let request = try XCTUnwrap(CourseReminderPlanner().requests(courses: [course()], currentWeek: 1, now: now).first)
        XCTAssertEqual(campus.component(.hour, from: request.date), 7)
        XCTAssertEqual(campus.component(.minute, from: request.date), 50)
    }

    func testGraduateCourseTimeSurvivesCacheRoundTripAndSupersedesPeriodClock() throws {
        let day = date(year: 2026, month: 7, day: 13, hour: 0)
        let original = Course(weekday: 1, startWeek: 1, endWeek: 1, location: "主楼", name: "研讨课", teacher: "",
                              duration: 1, startPeriod: 14, courseID: "test", weekIndexes: [1],
                              startMinute: 1_280, endMinute: 1_325)
        let course = try JSONDecoder().decode(Course.self, from: JSONEncoder().encode(original))
        XCTAssertEqual(ScheduleCalendar.startTime(course: course, on: day), day.addingTimeInterval(1_280 * 60))
        XCTAssertEqual(ScheduleCalendar.endTime(course: course, on: day), day.addingTimeInterval(1_325 * 60))
    }

    func testFourteenthPeriodEndsAt2215WhenCourseHasNoOverride() {
        let calendar = ScheduleCalendar.campus
        let day = calendar.startOfDay(for: Date())
        XCTAssertEqual(ScheduleCalendar.endTime(period: 14, on: day), day.addingTimeInterval(1_335 * 60))
    }

    func testCourseEndUsesActualFinalPeriodAcrossLunchBreak() throws {
        let calendar = ScheduleCalendar.campus
        let day = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 10, day: 19)))
        let end = try XCTUnwrap(ScheduleCalendar.endTime(period: 6, on: day))
        XCTAssertEqual(calendar.component(.hour, from: end), 14)
        XCTAssertEqual(calendar.component(.minute, from: end), 45)
        XCTAssertNil(ScheduleCalendar.endTime(period: 15, on: day))
    }

    func testForegroundMaintenanceSkipsDemoSessionEvenWhenReminderPreferencePersists() {
        XCTAssertFalse(
            CourseReminderMaintenancePolicy.shouldRefresh(
                isDemoSession: true,
                remindersEnabled: true,
                isAuthenticated: true
            )
        )
    }

    func testForegroundMaintenanceRequiresPreferenceAndAuthenticatedProductionSession() {
        XCTAssertTrue(
            CourseReminderMaintenancePolicy.shouldRefresh(
                isDemoSession: false,
                remindersEnabled: true,
                isAuthenticated: true
            )
        )
        XCTAssertFalse(
            CourseReminderMaintenancePolicy.shouldRefresh(
                isDemoSession: false,
                remindersEnabled: false,
                isAuthenticated: true
            )
        )
        XCTAssertFalse(
            CourseReminderMaintenancePolicy.shouldRefresh(
                isDemoSession: false,
                remindersEnabled: true,
                isAuthenticated: false
            )
        )
    }

    func testPlansTenMinutesBeforeActiveCourseInCurrentTimeZone() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 7, day: 13, hour: 7))!
        let course = Course(
            weekday: 1, startWeek: 1, endWeek: 16, location: "博学南楼101",
            name: "高等数学", teacher: "李老师", duration: 2, startPeriod: 1,
            courseID: "42", weekIndexes: Array(1...16)
        )

        let requests = CourseReminderPlanner().requests(courses: [course], currentWeek: 2, now: now, calendar: calendar)

        XCTAssertEqual(requests.count, 3)
        XCTAssertEqual(calendar.component(.hour, from: requests[0].date), 7)
        XCTAssertEqual(calendar.component(.minute, from: requests[0].date), 50)
        XCTAssertEqual(requests[0].body, "高等数学 · 博学南楼101")
    }

    func testSkipsInactiveAndPastCourses() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 7, day: 13, hour: 9))!
        let course = Course(
            weekday: 1, startWeek: 1, endWeek: 1, location: "A101",
            name: "课程", teacher: "教师", duration: 1, startPeriod: 1,
            courseID: "1", weekIndexes: [1]
        )
        XCTAssertTrue(CourseReminderPlanner().requests(courses: [course], currentWeek: 2, now: now, calendar: calendar).isEmpty)
        XCTAssertTrue(CourseReminderPlanner().requests(courses: [course], currentWeek: 1, now: now, calendar: calendar).isEmpty)
    }

    func testCoordinatorRequestsPermissionAndReplacesPendingCourses() async throws {
        let scheduler = NotificationSchedulerStub(status: .notDetermined, grantsPermission: true)
        let coordinator = CourseReminderCoordinator(scheduler: scheduler)
        let now = date(year: 2026, month: 7, day: 13, hour: 7)
        let enabled = try await coordinator.setEnabled(true, courses: [course()], currentWeek: 1, now: now, calendar: calendar())
        let authorizationRequests = await scheduler.authorizationRequests()
        let replacements = await scheduler.replacements()
        XCTAssertTrue(enabled)
        XCTAssertEqual(authorizationRequests, 1)
        XCTAssertEqual(replacements.first?.count, 3)
    }

    func testCoordinatorDoesNotScheduleWhenPermissionIsDenied() async throws {
        let scheduler = NotificationSchedulerStub(status: .denied, grantsPermission: false)
        let enabled = try await CourseReminderCoordinator(scheduler: scheduler)
            .setEnabled(true, courses: [course()], currentWeek: 1, now: date(year: 2026, month: 7, day: 13, hour: 7), calendar: calendar())
        let replacements = await scheduler.replacements()
        XCTAssertFalse(enabled)
        XCTAssertTrue(replacements.isEmpty)
    }

    func testPlansAcrossTheFollowingWeeks() {
        let requests = CourseReminderPlanner().requests(
            courses: [course()],
            currentWeek: 1,
            now: date(year: 2026, month: 7, day: 13, hour: 7),
            calendar: calendar()
        )
        XCTAssertEqual(
            Set(requests.map { $0.identifier.split(separator: ".")[1] }),
            Set<Substring>(["1", "2", "3"])
        )
    }

    func testCoordinatorDisablingClearsOnlyManagedReminderSet() async throws {
        let scheduler = NotificationSchedulerStub(status: .authorized, grantsPermission: true)
        let enabled = try await CourseReminderCoordinator(scheduler: scheduler)
            .setEnabled(false, courses: [course()], currentWeek: 1)
        let replacements = await scheduler.replacements()
        XCTAssertFalse(enabled)
        XCTAssertEqual(replacements, [[]])
    }

    private func course() -> Course {
        Course(weekday: 1, startWeek: 1, endWeek: 16, location: "博学南楼101", name: "高等数学", teacher: "李老师", duration: 2, startPeriod: 1, courseID: "42", weekIndexes: Array(1...16))
    }

    private func calendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }

    private func date(year: Int, month: Int, day: Int, hour: Int) -> Date {
        calendar().date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }
}

private actor NotificationSchedulerStub: NotificationScheduling {
    private let status: ReminderAuthorization
    private let grantsPermission: Bool
    private var requestCount = 0
    private var values: [[CourseReminderRequest]] = []

    init(status: ReminderAuthorization, grantsPermission: Bool) {
        self.status = status
        self.grantsPermission = grantsPermission
    }

    func authorization() -> ReminderAuthorization { status }
    func requestAuthorization() -> Bool {
        requestCount += 1
        return grantsPermission
    }
    func replaceCourseReminders(with requests: [CourseReminderRequest]) { values.append(requests) }
    func authorizationRequests() -> Int { requestCount }
    func replacements() -> [[CourseReminderRequest]] { values }
}
