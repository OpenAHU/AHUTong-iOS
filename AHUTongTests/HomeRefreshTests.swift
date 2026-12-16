import XCTest
@testable import AHUTong

@MainActor
final class HomeRefreshTests: XCTestCase {
    func testManualRefreshBypassesCachedCoursesAndKeepsCacheIfNetworkFails() async throws {
        let store = InMemoryDataStore()
        let updated = [course(weekday: 2)]
        let api = HomeRefreshFixture(courses: updated)
        let scoped = UserScopedStore(store: store, userID: "home-refresh-fixture")
        let semester = Semester.current()
        try await JSONStore<[Course]>(store: scoped, key: "schedule.\(semester.rawValue)").save(ScheduleViewModel.demoCourses)
        let model = HomeViewModel(api: api, userID: "home-refresh-fixture", store: store)
        await model.load(demo: false)
        let initialRequests = await api.scheduleRequests
        XCTAssertEqual(initialRequests, 0)
        await model.load(demo: false, refresh: true)
        XCTAssertEqual(model.courses, updated)
        let refreshRequests = await api.scheduleRequests
        XCTAssertEqual(refreshRequests, 1)
        await api.fail()
        await model.load(demo: false, refresh: true)
        XCTAssertEqual(model.courses, updated)
        XCTAssertNotNil(model.errorMessage)
    }

    func testMissingCoursesBackOffBrieflyAcrossLaunchesThenReturnToDailySync() async {
        let api = HomeRefreshFixture(courses: [course(weekday: 1)])
        await api.fail()
        let clock = MutableTestClock()
        let store = InMemoryDataStore()
        func launch() -> HomeViewModel {
            HomeViewModel(api: api, userID: "foreground-fixture", store: store, now: { clock.now() })
        }
        await launch().refreshOnEntry(demo: false)
        clock.advance(seconds: 14)
        let model = launch()
        await model.refreshOnEntry(demo: false)
        let early = await api.scheduleRequests
        XCTAssertEqual(early, 1)
        clock.advance(seconds: 1)
        await model.refreshOnEntry(demo: false)
        clock.advance(seconds: 59)
        await model.refreshOnEntry(demo: false)
        let waiting = await api.scheduleRequests
        XCTAssertEqual(waiting, 2)
        await api.recover()
        clock.advance(seconds: 1)
        await model.refreshOnEntry(demo: false)
        XCTAssertEqual(model.courses, [course(weekday: 1)])
        clock.advance(seconds: 24 * 3600 - 1)
        await launch().refreshOnEntry(demo: false)
        let recovered = await api.scheduleRequests
        XCTAssertEqual(recovered, 3)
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
        await launch().refreshOnEntry(demo: false)
        let staleCalls = await api.scheduleRequests
        XCTAssertEqual(staleCalls, 2)
        XCTAssertEqual(model.courses, [course(weekday: 1)])
        XCTAssertNil(model.errorMessage)
        await model.load(demo: false, refresh: true)
        let manualCalls = await api.scheduleRequests
        XCTAssertEqual(manualCalls, 3)
        XCTAssertNotNil(model.errorMessage)
    }

    func testDailyDeadlineSurvivesDiskReopenAndCacheReads() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let start = try XCTUnwrap(DateComponents(calendar: ScheduleCalendar.campus,
                                                 year: 2026, month: 10, day: 26, hour: 8, minute: 15).date)
        let clock = MutableTestClock(start)
        let api = HomeRefreshFixture(courses: [course(weekday: 2)])
        func launch() -> HomeViewModel {
            HomeViewModel(api: api, userID: "reopen", store: GuiXuDataStore(databaseURL: root.appendingPathComponent("db")),
                          widgetStore: ScheduleWidgetSnapshotStore(fileURL: root.appendingPathComponent("widget.json")),
                          now: { clock.now() })
        }
        await launch().refreshOnEntry(demo: false)
        clock.advance(seconds: 24 * 3600 - 1)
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
                                               year: 2026, month: 10, day: 26, hour: 7, minute: 59).date)
        let clock = MutableTestClock(date)
        let store = InMemoryDataStore()
        let api = HomeRefreshFixture(courses: [course(weekday: 2)])
        await HomeViewModel(api: api, userID: "weak", store: store, now: { clock.now() }).refreshOnEntry(demo: false)
        clock.advance(seconds: 24 * 3600)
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

    func testTwoWeeksOfflineRecoverCoursesAndWeekFromMatchingLocalSnapshot() async throws {
        let date = try XCTUnwrap(DateComponents(calendar: ScheduleCalendar.campus,
                                               year: 2026, month: 10, day: 13, hour: 8, minute: 15).date)
        let clock = MutableTestClock(date)
        let store = InMemoryDataStore()
        let term = Semester.current(date: date)
        let cache = UserScopedStore(store: store, userID: "snapshot")
        try await JSONStore<[Course]>(store: cache, key: "schedule.\(term.rawValue)").save([])
        try await ScheduleShortcutStore(userID: "snapshot", dataStore: store).record(
            courses: [course(weekday: 2, week: 9)], semester: term, currentWeek: 7, source: .remote, at: date)
        clock.advance(seconds: 14 * 86400)
        let api = HomeRefreshFixture()
        let model = HomeViewModel(api: api, userID: "snapshot", store: store, now: { clock.now() })
        await model.refreshOnEntry(demo: false)
        XCTAssertEqual(model.currentWeek, 9)
        XCTAssertEqual(model.summary.title, "正在上课")
        XCTAssertEqual(model.summary.headline, "软件工程")
        let backup = try await ScheduleShortcutStore(userID: "snapshot", dataStore: store).load()
        XCTAssertEqual(backup?.updatedAt, date)
        let calls = await api.scheduleRequests
        XCTAssertEqual(calls, 1)
    }

    func testPreviousTermStaysReadableWithoutBecomingTodaysSchedule() async throws {
        let now = try XCTUnwrap(DateComponents(calendar: ScheduleCalendar.campus,
                                              year: 2027, month: 2, day: 2, hour: 8, minute: 15).date)
        let store = InMemoryDataStore()
        let api = HomeRefreshFixture()
        let previous = Semester.current(date: now).previous
        let cache = UserScopedStore(store: store, userID: "rollover")
        let courses = [course(weekday: 2)]
        try await JSONStore<[Course]>(store: cache, key: "schedule.\(previous.rawValue)").save(courses)
        let home = HomeViewModel(api: api, userID: "rollover", store: store, now: { now })
        await home.refreshOnEntry(demo: false)
        let schedule = ScheduleViewModel(api: api, userID: "rollover", store: store, now: { now })
        await schedule.load()
        XCTAssertTrue(home.todayCourses.isEmpty)
        XCTAssertTrue(schedule.showingPreviousSemester)
        XCTAssertEqual(schedule.state.value, courses)
        XCTAssertNil(schedule.date(weekday: 2, week: 7))
        let calls = await api.scheduleRequests
        XCTAssertEqual(calls, 1)
    }

    func testWeekTwentyOneDoesNotPollOrInventCurrentClasses() async throws {
        let date = try XCTUnwrap(DateComponents(calendar: ScheduleCalendar.campus,
                                               year: 2026, month: 12, day: 22, hour: 8, minute: 15).date)
        let clock = MutableTestClock(date)
        let store = InMemoryDataStore()
        let cache = UserScopedStore(store: store, userID: "term-end")
        let term = Semester.current(date: date)
        try await JSONStore<[Course]>(store: cache, key: "schedule.\(term.rawValue)").save([course(weekday: 2, week: 20)])
        try await JSONStore<ScheduleWeekSnapshot>(store: cache, key: "schedule.week.\(term.rawValue)")
            .save(.init(week: 19, referenceDate: date))
        clock.advance(seconds: 14 * 86400)
        let api = HomeRefreshFixture()
        await api.fail()
        let home = HomeViewModel(api: api, userID: "term-end", store: store, now: { clock.now() })
        for _ in 0..<4 {
            await home.refreshOnEntry(demo: false)
            clock.advance(seconds: 60)
        }
        XCTAssertEqual(home.summary.headline, "已过第 20 教学周")
        XCTAssertTrue(home.todayCourses.isEmpty)
        let calls = await api.weekRequests
        XCTAssertEqual(calls, 1)
    }

    func testOfflineWithoutAnyScheduleDoesNotClaimAllClassesAreFinished() async {
        let api = HomeRefreshFixture(courses: [course(weekday: 2)])
        await api.fail()
        let store = InMemoryDataStore()
        let model = HomeViewModel(api: api, userID: "empty-offline", store: store)
        await model.refreshOnEntry(demo: false)
        XCTAssertEqual(model.summary.headline, "课表待同步")
        XCTAssertNil(model.summary.focusedCourseID)
        await api.recover()
        let tab = ScheduleViewModel(api: api, userID: "empty-offline",
                                    experienceStore: ExperienceScheduleStore(store: store), store: store)
        await tab.refresh()
        XCTAssertEqual(model.courses, [course(weekday: 2)])
        XCTAssertEqual(model.currentWeek, 7)
        XCTAssertNotEqual(model.summary.headline, "课表待同步")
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
    func recover() { fails = false }
    private(set) var weekRequests = 0
    private var onFetch: (@Sendable () async throws -> Void)?
    func beforeFetch(_ handler: @escaping @Sendable () async throws -> Void) { onFetch = handler }
    func schedule() async throws -> [Course] {
        scheduleRequests += 1
        try await onFetch?()
        if fails { throw CampusCoreError.invalidResponse }
        return courses
    }
    func currentWeek() throws -> Int {
        weekRequests += 1
        if fails { throw URLError(.notConnectedToInternet) }
        return 7
    }
    func initialize(cookiesJSON: String) {}
    func dumpCookies() -> String { "[]" }
    func cookiesFlat() -> String { "[]" }
    func exams() -> [CampusExam] { [] }
    func grades() -> CampusGradeReport { CampusGradeReport(grades: [], gradePointAverage: nil, rank: nil, studentProfiles: []) }
    func cardBalance() -> Double { 0 }
    func cardQRCode() -> String { "FIXTURE" }
}
