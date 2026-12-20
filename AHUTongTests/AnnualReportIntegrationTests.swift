import XCTest
import SwiftUI
import WebKit
@testable import AHUTong

final class AnnualReportIntegrationTests: XCTestCase {
    func testAcademicDirectoryKeepsHistoricalIDsAndStartDates() throws {
        let html = """
        var currentSemester = {id: '142', name: '2026-2027-1', startDate: '2026-09-07'};
        var semesters = [{id: 103, nameZh:'2025-2026-1', startDate:'2025-09-08'},
                         {id: 121, name:'2025-2026-2', startDate:{year:2026,monthOfYear:2,dayOfMonth:23}}];
        """
        let value = try AnnualReportAcademicSource.terms(in: html, year: 2026)
        XCTAssertEqual(value.current, 142)
        XCTAssertEqual(value.terms.map(\.id), [142, 121])
        let url = AnnualReportAcademicSource.tableURL(id: value.terms[1].id)
        XCTAssertEqual(url.path, "/student/for-std/course-table/semester/121/print-data")
        XCTAssertEqual(url.query, "semesterId=121&hasExperiment=false")
    }

    func testOriginalCampusAndBuildingReachReport() throws {
        let json = #"{"studentTableVms":[{"activities":[{"weekday":3,"courseName":"课","startUnit":1,"endUnit":2,"startTime":"8:00","campus":"新校区","building":"南楼","weekIndexes":[1,3]}]}]}"#
        let term = AnnualReportAcademicSource.Term(id: 12, name: "春季", start: try XCTUnwrap(ReportDates.day("2026-02-23")))
        let item = try XCTUnwrap(AnnualReportAcademicSource.table(Data(json.utf8), term: term).activities.first)
        XCTAssertEqual(item.building, "新校区 南楼")
        XCTAssertEqual(item.weekIndexes, [1,3])
    }

    func testStudentRecordUsesOnlyAllowedFields() throws {
        let value = try XCTUnwrap(AnnualReportAcademicSource.facts(in: """
        <div id="baseInfo"><span class="darkGrey">2006-03-10</span>
        <tr><td>专业</td><td>软件工程</td><td>入学日期</td><td>2024-09-07</td></tr>
        <tr><td>毕业中学</td><td>示例中学</td><td>身份证号</td><td>ignore</td></tr></div>
        """))
        XCTAssertEqual(value.birthDate, ReportDates.day("2006-03-10"))
        XCTAssertEqual(value.admissionDate, ReportDates.day("2024-09-07"))
        XCTAssertEqual(value.major, "软件工程")
        XCTAssertEqual(value.highSchool, "示例中学")
    }

    func testExamDetailsUseSeatMap() throws {
        let exams = try AnnualReportAcademicSource.parseExams("""
        var studentExamList = [{id: 7,seatNo:"25"}];
        <tr data-finished='true'><td><span>考场</span><span id='seat-7'></span></td>
        <td><div class="time">2026-07-11 08:00-09:30</div><span style='font-weight: bold'>数学</span></td></tr>
        """)
        XCTAssertEqual(exams.first?.course, "数学")
        XCTAssertEqual(exams.first?.location, "考场")
        XCTAssertEqual(exams.first?.seatNumber, "25")
    }

    func testAnnualBoundsAreAllowedOnlyForExactFullYearsOnBillPage() {
        func check(_ to: String, summary: Bool = false) throws {
            let range = CardBillRange(from: "2026-01-01 00:00:00", to: to)
            let url = URL(string: "https://example.test/bills")!.appending(queryItems:
                CardBillingContract.query(page: 1, size: 100, range: range, type: nil))
            try CardBillingContract.authorize(URLRequest(url: url), summary: summary)
        }
        XCTAssertNoThrow(try check("2026-12-31 23:59:59"))
        XCTAssertThrowsError(try check("2027-12-31 23:59:59"))
        XCTAssertThrowsError(try check("2026-12-31 23:59:59", summary: true))
    }

    private struct Bills: CardBillingRemote {
        let fail: Bool
        func page(_ number: Int, size: Int, range: CardBillRange?, type: String?) async throws -> CardBillPage {
            if fail && number == 2 { throw CampusWebError.invalidResponse }
            let json = #"{"records":[{"orderId":"one","tranamt":700,"typeFrom":"2","toMerchant":"北二区食堂一楼-扫码支付","effectdateStr":"2026-03-03 07:32:08"}],"pages":2}"#
            return try JSONDecoder().decode(CardBillPage.self, from: Data(json.utf8))
        }
        func summary(range: CardBillRange) throws -> CardBillSummary { throw CampusWebError.invalidResponse }
    }

    private struct GraduateFixture: CampusCoreAPI, AttendanceRemote, CanteenCommunityRemote {
        func initialize(cookiesJSON: String) {}
        func dumpCookies() -> String { "[]" }
        func cookiesFlat() -> String { "[]" }
        func currentWeek() throws -> Int { throw GraduatePortalError.noTerm }
        func schedule() throws -> [Course] { throw GraduatePortalError.noTerm }
        func gradeProfiles() -> [CampusGradeStudentProfile] { XCTFail("Undergraduate profiles"); return [] }
        func exams() -> [CampusExam] { XCTFail("Undergraduate exams"); return [] }
        func grades() throws -> CampusGradeReport { throw CampusCoreError.invalidResponse }
        func cardBalance() -> Double { 0 }
        func cardQRCode() -> String { "" }
        func page(status: Int, page: Int) throws -> AttendancePage { throw CampusCoreError.credentialsUnavailable }
        var canContribute: Bool { false }
        func windowNames() -> [String: String] { [:] }
        func upload(_ transactions: [CanteenTransaction]) { XCTFail("Unexpected contribution") }
        func report(_ report: CanteenWindowReport) { XCTFail("Unexpected contribution") }
    }

    private struct ExpiredAcademicFixture: CampusCoreAPI, AttendanceRemote {
        func initialize(cookiesJSON: String) {}
        func dumpCookies() -> String { "[]" }
        func cookiesFlat() throws -> String { throw CampusWebError.unauthorized }
        func currentWeek() throws -> Int { throw CampusCoreError.sessionRefreshDeferred }
        func schedule() throws -> [Course] { throw CampusCoreError.sessionRefreshDeferred }
        func exams() throws -> [CampusExam] { throw CampusCoreError.sessionRefreshDeferred }
        func grades() throws -> CampusGradeReport { throw CampusCoreError.invalidResponse }
        func cardBalance() -> Double { 0 }
        func cardQRCode() -> String { "" }
        func page(status: Int, page: Int) -> AttendancePage { .init(totalCount: 0, records: []) }
    }

    func testAcademicExpiryKeepsCompletedBillsAndContinuesToAttendance() async throws {
        let api = ExpiredAcademicFixture()
        let report = try await AnnualReportRepository(api: api, user: User(name: "测试", studentID: "U"),
            scheduleStore: InMemoryDataStore(), store: InMemoryDataStore(), billing: Bills(fail: false),
            attendance: api, community: GraduateFixture()).load(year: 2026, force: false, onCheckpoint: { builder in
                XCTAssertEqual(builder.build().bill?.totalExpenseFen, 700)
            }) { progress in
                for stage in progress.stages where stage.state == .failed {
                    XCTAssertFalse(stage.reason?.contains("重新登录") == true)
                }
            }
        XCTAssertTrue(report.hasData)
        XCTAssertEqual(report.bill?.totalExpenseFen, 700)
        XCTAssertTrue(report.coverage.attendance.available)
        XCTAssertEqual(report.missingSources.map(\.id), ["exam", "timetable"])
        XCTAssertFalse(ReportReads.reason(CampusWebError.unauthorized).contains("登录"))
        XCTAssertTrue(ReportReads.reason(CampusCoreError.credentialsRejected).contains("重新登录"))
    }

    func testAcademicFallbackUsesOnlyOwnVerifiedTermsAndDoesNotCachePartialYear() async throws {
        let api = ExpiredAcademicFixture()
        let data = InMemoryDataStore()
        let scoped = UserScopedStore(store: data, userID: "U")
        let monday = ScheduleCalendar.monday(containing: Date())
        let year = ScheduleCalendar.campus.component(.year, from: monday)
        let term = Semester.current()
        let day = monday.formatted(Date.ISO8601FormatStyle(timeZone: ScheduleCalendar.campus.timeZone).year().month().day())
        let courses = ["real", "shared:0", "gmis|1"].map { id in
            Course(weekday: 1, startWeek: 1, endWeek: 1, location: "主楼", name: id, teacher: "",
                   duration: 2, startPeriod: 1, courseID: id, weekIndexes: [1])
        }
        try await ScheduleShortcutStore(cache: scoped).record(courses: courses, semester: term,
            currentWeek: 1, source: .remote, at: monday)
        let exam = CampusExam(course: "物理", time: day + " 08:00-09:30", seatNumber: "1", location: "主楼", isFinished: true)
        try await JSONStore<[CampusExam]>(store: scoped, key: "exams.v1").save([exam])
        let repo = AnnualReportRepository(api: api, user: User(name: "测试", studentID: "U"),
            scheduleStore: data, store: data, billing: Bills(fail: false), attendance: api, community: GraduateFixture())
        let report = try await repo.load(year: year, force: false) { _ in }
        XCTAssertEqual(report.timetable?.sessionCount, 1)
        XCTAssertEqual(report.coverage.timetable.semesters, [term.rawValue])
        XCTAssertEqual(report.exam?.count, 1)
        XCTAssertTrue(report.missingSources.isEmpty)
        let saved = try await JSONStore<AnnualReportRepository.Snapshot>(store: scoped, key: "annual.v2.\(year).default").load()
        XCTAssertNil(saved)
        let other = try await AnnualReportRepository(api: api, user: User(name: "他人", studentID: "B"),
            scheduleStore: data, store: data, billing: Bills(fail: false), attendance: api, community: GraduateFixture())
            .load(year: year, force: false) { _ in }
        XCTAssertNil(other.timetable)
        XCTAssertNil(other.exam)
    }

    func testSlowSharedLoginCannotHoldReportOrBeCancelledByItsDeadline() async throws {
        let shared = Task { try await Task.sleep(for: .seconds(3)) }
        defer { shared.cancel() }
        let before = ContinuousClock.now
        do {
            try await ReportReads.limited(.milliseconds(40)) { try await shared.value }
            XCTFail("Expected a deadline")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .timedOut)
            XCTAssertFalse(shared.isCancelled)
            XCTAssertLessThan(before.duration(to: .now), .seconds(2))
        }
    }

    func testReportDeadlineStopsRequestingMorePages() async throws {
        try await ReportReads.$deadline.withValue(.now.advanced(by: .seconds(-1))) {
            do {
                try await ReportReads.retry { XCTFail("The report is no longer waiting") }
                XCTFail("Expected a deadline")
            } catch let error as URLError {
                XCTAssertEqual(error.code, .timedOut)
            }
        }
    }

    func testGraduateCardOnlyReportSkipsUndergraduateServices() async throws {
        let fixture = GraduateFixture()
        let report = try await AnnualReportRepository(
            api: fixture, user: User(name: "测试", studentID: "G", isPostgraduate: true),
            scheduleStore: InMemoryDataStore(), store: InMemoryDataStore(), billing: Bills(fail: false),
            attendance: fixture, community: fixture
        ).load(year: 2026, force: false) { progress in
            XCTAssertEqual(progress.stages.map(\.id), ["card", "timetable", "attendance"])
        }
        XCTAssertTrue(report.hasData)
        XCTAssertEqual(report.bill?.totalExpenseFen, 700)
        XCTAssertEqual(report.missingSources.map(\.id), ["attendance", "timetable"])
        XCTAssertNil(report.exam)
        XCTAssertFalse(report.scenes.contains(.hardestDay))
        XCTAssertFalse(report.coverage.exam.available)
    }

    func testGraduateUnavailableSourcesFallBackWithoutOfferingExamBinding() {
        let report = AnnualReportBuilder(year: 2026, postgraduate: true).build()
        XCTAssertFalse(report.hasData)
        XCTAssertNil(report.coverage.dataStartAt)
        XCTAssertEqual(report.missingSources.map(\.id), ["card", "attendance", "timetable"])
    }

    func testGraduateTermKeepsOnlyOwnClassesWithinTheReportYear() throws {
        let semester = try XCTUnwrap(Semester.parse("2025-2026-1"))
        let monday = try XCTUnwrap(ReportDates.day("2025-09-01"))
        func course(_ id: String) -> Course {
            Course(weekday: 1, startWeek: 1, endWeek: 20, location: "实验楼", name: "研究方法", teacher: "",
                   duration: 2, startPeriod: 1, courseID: id, weekIndexes: [1, 18, 19],
                   startMinute: 490, endMinute: 590)
        }
        let table = try XCTUnwrap(AnnualReportRepository.personalTerm(semester, first: monday,
            courses: [course("gmis|a"), course("shared:0"), course("other")], year: 2026, postgraduate: true))
        XCTAssertEqual(table.activities.count, 1)
        XCTAssertEqual(table.activities.first?.startTime, "08:10")
        XCTAssertEqual(table.activities.first?.weekIndexes, [19])
        var builder = AnnualReportBuilder(year: 2026, postgraduate: true)
        builder.setTimetable([table])
        let report = builder.build()
        XCTAssertEqual(report.timetable?.sessionCount, 1)
        XCTAssertEqual(report.timetable?.earlyEightCount, 0)
        XCTAssertEqual(report.coverage.timetable.semesters, ["2025-2026-1"])
    }

    func testBillsDeduplicateOverlappingPages() async throws {
        var builder = AnnualReportBuilder(year: 2026)
        try await AnnualReportRepository.readBills(Bills(fail: false), year: 2026, into: &builder) { _ in }
        let payload = builder.build()
        XCTAssertEqual(payload.bill?.totalExpenseFen, 700)
        XCTAssertEqual(payload.bill?.maxDayMeals.first?.name, "榴园食堂一楼")
    }

    func testUnexpectedEmptyLastPageCannotMarkPartialYearComplete() async throws {
        struct Remote: CardBillingRemote {
            func page(_ page: Int, size: Int, range: CardBillRange?, type: String?) async throws -> CardBillPage {
                CardBillPage(records: [], total: 1, pages: 1)
            }
            func summary(range: CardBillRange) throws -> CardBillSummary { throw CampusWebError.invalidResponse }
        }
        var builder = AnnualReportBuilder(year: 2026)
        do {
            try await AnnualReportRepository.readBills(Remote(), year: 2026, into: &builder) { _ in }
            XCTFail("Expected incomplete page")
        } catch CampusWebError.invalidResponse {}
        XCTAssertFalse(builder.build().coverage.card.available)
    }

    func testInterruptedPaginationLeavesNoMealScene() async throws {
        var builder = AnnualReportBuilder(year: 2026)
        do {
            try await AnnualReportRepository.readBills(Bills(fail: true), year: 2026, into: &builder) { _ in }
            XCTFail("Expected interrupted page")
        } catch CampusWebError.invalidResponse {}
        let payload = builder.build()
        XCTAssertFalse(payload.coverage.card.available)
        XCTAssertNil(payload.meals)
    }

    func testProgressUsesExplicitNullKeysAndStableStageOrder() throws {
        let data = try JSONEncoder().encode(ReportProgress())
        let value = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: [[String: Any]]])
        XCTAssertEqual(value["stages"]?.compactMap { $0["id"] as? String }, ["card", "timetable", "exam", "attendance"])
        XCTAssertTrue(value["stages"]?[0]["reason"] is NSNull)
    }

    func testPackageBoundaryExcludesExternalAndEscapingPaths() {
        XCTAssertFalse(ReportManifest.safePath("../index.html"))
        XCTAssertFalse(ReportManifest.safePath("/index.html"))
        XCTAssertFalse(ReportManifest.safePath("a\\index.html"))
        XCTAssertFalse(ReportManifest.safePath("a//index.html"))
        XCTAssertTrue(ReportManifest.safePath("assets/index.html"))
        XCTAssertFalse(ReportManifest.allowed(URL(string: "https://ahutongassests.muxyang.com.example.org/a")!))
        XCTAssertThrowsError(try ReportManifest.verified(Data("{}".utf8), signature: Data(), build: 3))
    }

    func testOnlyKnownSourceRoutesAreAccepted() {
        XCTAssertEqual(ReportEvent.decode(#"{"type":"openSource","sourceId":"login"}"#)?.sourceId, .login)
        XCTAssertNil(ReportEvent.decode(#"{"type":"openSource","sourceId":"https://example.org"}"#))
        XCTAssertNil(ReportEvent.decode(#"{"type":"readCookie"}"#))
    }

    @MainActor
    func testLocalWebPageRequestsRefreshAfterReceivingV2() async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let entry = directory.appending(path: "index.html")
        let html = """
        <script>
        window.AHU_REPORT = {
          setProgress: function(progress) { window.stages = progress.stages; },
          render: function(encoded) {
            const report = JSON.parse(atob(encoded));
            if (report.schemaVersion === 2 && stages[0].state === 'done' &&
                stages[1].state === 'failed' && stages[2].state === 'failed' &&
                stages[3].state === 'failed') AHU_NATIVE.postEvent('{"type":"refresh"}');
          }
        };
        AHU_NATIVE.postEvent('{"type":"ready"}');
        </script>
        """
        try Data(html.utf8).write(to: entry)
        var builder = AnnualReportBuilder(year: 2026)
        builder.markCardAvailable()
        let partial = builder.build()
        var progress = ReportProgress()
        progress.stages[1].state = .running
        progress.finish(with: partial)
        let encoded = try JSONEncoder().encode(partial).base64EncodedString()
        var success = false
        var failed = false
        let view = AnnualReportWebView(page: .init(year: 2026, entry: entry, directory: directory), progress: progress,
            encoded: encoded, generation: 1, active: true, onEvent: { success = $0.type == .refresh }, onFailure: { failed = true })
        let host = UIHostingController(rootView: view)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        for _ in 0..<100 where !success && !failed { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertTrue(success)
        XCTAssertFalse(failed)
    }
}
