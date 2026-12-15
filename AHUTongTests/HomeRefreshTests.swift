import XCTest
@testable import AHUTong

@MainActor
final class HomeRefreshTests: XCTestCase {
    func testManualRefreshBypassesCachedCoursesAndKeepsCacheIfNetworkFails() async throws {
        let store = InMemoryDataStore()
        let api = HomeRefreshFixture()
        let scoped = UserScopedStore(store: store, userID: "home-refresh-fixture")
        let semester = Semester.current()
        try await JSONStore<[Course]>(store: scoped, key: "schedule.\(semester.rawValue)").save(ScheduleViewModel.demoCourses)
        let model = HomeViewModel(api: api, userID: "home-refresh-fixture", store: store)
        await model.load(demo: false)
        let initialRequests = await api.scheduleRequests
        XCTAssertEqual(initialRequests, 0)
        await model.load(demo: false, refresh: true)
        XCTAssertEqual(model.courses, [])
        let refreshRequests = await api.scheduleRequests
        XCTAssertEqual(refreshRequests, 1)
        await api.fail()
        await model.load(demo: false, refresh: true)
        XCTAssertEqual(model.courses, [])
        XCTAssertNotNil(model.errorMessage)
    }

    func testAutomaticRefreshThrottlesFailedAttemptsAndRetriesAtInterval() async {
        let api = HomeRefreshFixture()
        await api.fail()
        let clock = MutableTestClock()
        let model = HomeViewModel(api: api, userID: "foreground-fixture", store: InMemoryDataStore(), now: { clock.now() })
        await model.refreshOnEntry(demo: false)
        clock.advance(seconds: 59)
        await model.refreshOnEntry(demo: false)
        let calls = await api.scheduleRequests
        XCTAssertEqual(calls, 1)
        clock.advance(seconds: 1)
        await model.refreshOnEntry(demo: false)
        let retriedCalls = await api.scheduleRequests
        XCTAssertEqual(retriedCalls, 2)
    }

    func testForegroundRefreshRespectsPreviousSyncAcrossLaunchesAndBacksOffWhenOffline() async {
        let api = HomeRefreshFixture(courses: [course(weekday: 1)])
        let clock = MutableTestClock()
        let store = InMemoryDataStore()
        func launch() -> HomeViewModel {
            HomeViewModel(api: api, userID: "sync-fixture", store: store, now: { clock.now() })
        }
        await launch().refreshOnEntry(demo: false)
        clock.advance(seconds: HomeViewModel.automaticRefreshInterval - 1)
        let model = launch()
        await model.refreshOnEntry(demo: false)
        let freshCalls = await api.scheduleRequests
        XCTAssertEqual(freshCalls, 1)
        await api.fail()
        clock.advance(seconds: 1)
        await model.refreshOnEntry(demo: false)
        clock.advance(seconds: 60)
        await model.refreshOnEntry(demo: false)
        let staleCalls = await api.scheduleRequests
        XCTAssertEqual(staleCalls, 2)
        XCTAssertEqual(model.courses, [course(weekday: 1)])
        XCTAssertNil(model.errorMessage)
        await model.load(demo: false, refresh: true)
        let manualCalls = await api.scheduleRequests
        XCTAssertEqual(manualCalls, 3)
        XCTAssertNotNil(model.errorMessage)
    }

    func testSixHourDeadlineSurvivesDiskReopenAndCacheReads() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let start = try XCTUnwrap(DateComponents(calendar: ScheduleCalendar.campus,
                                                 year: 2026, month: 10, day: 27, hour: 2, minute: 15).date)
        let clock = MutableTestClock(start)
        let api = HomeRefreshFixture(courses: [course(weekday: 2)])
        func launch() -> HomeViewModel {
            HomeViewModel(api: api, userID: "reopen", store: GuiXuDataStore(databaseURL: root.appendingPathComponent("db")),
                          widgetStore: ScheduleWidgetSnapshotStore(fileURL: root.appendingPathComponent("widget.json")),
                          now: { clock.now() })
        }
        await launch().refreshOnEntry(demo: false)
        clock.advance(seconds: 6 * 3600 - 1)
        let offline = launch()
        await offline.refreshOnEntry(demo: false)
        let before = await api.scheduleRequests
        let beforeWeek = await api.weekRequests
        XCTAssertEqual(before, 1)
        XCTAssertEqual(beforeWeek, 1)
        XCTAssertEqual(offline.summary.title, "正在上课")
        clock.advance(seconds: 1)
        await launch().refreshOnEntry(demo: false)
        await launch().refreshOnEntry(demo: false)
        let after = await api.scheduleRequests
        let afterWeek = await api.weekRequests
        XCTAssertEqual(after, 2)
        XCTAssertEqual(afterWeek, 2)
    }

    func testLocalCountdownRemainsLiveWhileOverdueRenewalIsPendingAndAfterItFails() async throws {
        let date = try XCTUnwrap(DateComponents(calendar: ScheduleCalendar.campus,
                                               year: 2026, month: 10, day: 27, hour: 1, minute: 59).date)
        let clock = MutableTestClock(date)
        let store = InMemoryDataStore()
        let api = HomeRefreshFixture(courses: [course(weekday: 2)])
        await HomeViewModel(api: api, userID: "weak", store: store, now: { clock.now() }).refreshOnEntry(demo: false)
        clock.advance(seconds: 6 * 3600)
        let model = HomeViewModel(api: api, userID: "weak", store: store, now: { clock.now() })
        await api.beforeFetch { [weak model] in
            await MainActor.run {
                XCTAssertEqual(model?.summary.title, "下节课是")
                clock.advance(seconds: 60)
                model?.advanceDate()
                XCTAssertEqual(model?.summary.title, "正在上课")
            }
            throw CampusCoreError.sessionRefreshDeferred
        }
        await model.refreshOnEntry(demo: false)
        XCTAssertEqual(model.summary.headline, "软件工程")
        XCTAssertEqual(model.summary.detail, "距下课还有 1小时35分钟")
        XCTAssertNil(model.errorMessage)
        let weeks = await api.weekRequests
        XCTAssertEqual(weeks, 1)
    }

    func testOfflineWithoutAnyScheduleDoesNotClaimAllClassesAreFinished() async {
        let api = HomeRefreshFixture()
        await api.fail()
        let model = HomeViewModel(api: api, userID: "empty-offline", store: InMemoryDataStore())
        await model.refreshOnEntry(demo: false)
        XCTAssertEqual(model.summary.headline, "课表待同步")
        XCTAssertNil(model.summary.focusedCourseID)
    }

    func testCountdownAdvancesWithoutAnotherNetworkRequest() async throws {
        let date = try XCTUnwrap(DateComponents(calendar: ScheduleCalendar.campus,
                                               year: 2026, month: 10, day: 27, hour: 5, minute: 52).date)
        let clock = MutableTestClock(date)
        let api = HomeRefreshFixture(courses: [course(weekday: 2)])
        let model = HomeViewModel(api: api, userID: "clock-fixture", store: InMemoryDataStore(), now: { clock.now() })
        await model.load(demo: false)
        XCTAssertEqual(model.summary.detail, "还有 2小时8分钟，在 教室")

        clock.advance(seconds: 60)
        model.advanceDate()

        XCTAssertEqual(model.summary.detail, "还有 2小时7分钟，在 教室")
        let calls = await api.scheduleRequests
        XCTAssertEqual(calls, 1)
    }

    func testLocalClockRollsTeachingWeekAndTodayCoursesOverAtMidnight() async throws {
        let date = try XCTUnwrap(DateComponents(calendar: ScheduleCalendar.campus,
                                               year: 2026, month: 10, day: 25, hour: 23, minute: 59).date)
        let clock = MutableTestClock(date)
        let monday = course(weekday: 1, week: 8)
        let model = HomeViewModel(api: HomeRefreshFixture(courses: [monday]), userID: "midnight-fixture",
                                  store: InMemoryDataStore(), now: { clock.now() })
        await model.load(demo: false)
        XCTAssertTrue(model.todayCourses.isEmpty)

        clock.advance(seconds: 120)
        model.advanceDate()

        XCTAssertEqual(model.currentWeek, 8)
        XCTAssertEqual(model.todayCourses, [monday])
    }

    private func course(weekday: Int, week: Int = 7) -> Course {
        Course(weekday: weekday, startWeek: week, endWeek: week, location: "教室", name: "软件工程",
               teacher: "老师", duration: 2, startPeriod: 1, courseID: "clock-course", weekIndexes: [week])
    }
}

private actor HomeRefreshFixture: CampusCoreAPI {
    private(set) var scheduleRequests = 0
    private var fails = false
    private let courses: [Course]
    init(courses: [Course] = []) { self.courses = courses }
    func fail() { fails = true }
    private(set) var weekRequests = 0
    private var onFetch: (@Sendable () async throws -> Void)?
    func beforeFetch(_ handler: @escaping @Sendable () async throws -> Void) { onFetch = handler }
    func schedule() async throws -> [Course] {
        scheduleRequests += 1
        try await onFetch?()
        if fails { throw CampusCoreError.invalidResponse }
        return courses
    }
    func currentWeek() -> Int { weekRequests += 1; return 7 }
    func initialize(cookiesJSON: String) {}
    func dumpCookies() -> String { "[]" }
    func cookiesFlat() -> String { "[]" }
    func exams() -> [CampusExam] { [] }
    func grades() -> CampusGradeReport { CampusGradeReport(grades: [], gradePointAverage: nil, rank: nil, studentProfiles: []) }
    func cardBalance() -> Double { 0 }
    func cardQRCode() -> String { "FIXTURE" }
}
