import XCTest
@testable import AHUTong

final class ExamPredictionTests: XCTestCase {
    private static let semester = "2026-2027-1"
    private static let feed = Data(#"""
        {"schema_version":1,"semester":"2026-2027-1","generated_at":"2026-12-15T03:23:33+08:00","complete":false,
        "courses":[
          {"code":"GG61115-1","base_code":"GG61115","name":"大学英语","date":"2026-12-27","start":"14:00","end":"16:00"},
          {"code":"GG61115","name":"大学英语","date":"2026-12-27","start":"08:00","end":"10:00"},
          {"code":"GG61115","name":"大学英语","date":"2026-12-27","start":"08:00","end":"10:00"},
          {"code":"XX00000","name":"大学英语","date":"2026-12-28"},
          {"code":"GG61115","date":"2026-02-31"}]}
        """#.utf8)
    private static let now = Date(timeIntervalSince1970: 1_797_350_400)

    func testCourseTableUsesSemesterAndCourseNumberInsteadOfLessonID() throws {
        let html = #"const currentSemester = JSON.parse('{\"name\":\"2026-2027-1\",\"id\":\"101\"}');"#
        XCTAssertEqual(try OfficialExamPredictionSource.semesterID(in: html, semester: Self.semester), 101)
        XCTAssertThrowsError(try OfficialExamPredictionSource.semesterID(in: html, semester: "2025-2026-1"))
        let courses = Data(#"{"studentTableVms":[{"activities":[{"lessonId":42,"courseCode":"","lessonCode":"202620271-gg61115.026","courseName":"大学英语"},{"courseName":"其他","lessonId":19}]}]}"#.utf8)
        XCTAssertEqual(try OfficialExamPredictionSource.codes(in: courses), ["GG61115": "大学英语"])
    }

    func testMatchesOnlyOwnCodesAndGroupsSameDayBatches() throws {
        let feed = try ExamPredictionFeed.decode(Self.feed)
        let rows = ExamPrediction.match(feed, semester: Self.semester, codes: ["GG61115": "大学英语"], official: [], now: Self.now)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.times, ["08:00–10:00", "14:00–16:00"])
        XCTAssertTrue(ExamPrediction.match(feed, semester: "2025-2026-2", codes: ["GG61115": "英语"], official: [], now: Self.now).isEmpty)
        XCTAssertThrowsError(try ExamPredictionFeed.decode(Data(#"{"schema_version":2,"courses":[]}"#.utf8)))
    }

    func testOnlyUpcomingOfficialExamsReplaceEstimates() throws {
        let feed = try ExamPredictionFeed.decode(Self.feed)
        let exams = [
            CampusExam(course: "大学 英语（期末）", time: "2026-12-29 09:00~11:00", seatNumber: "", location: "", isFinished: false),
            CampusExam(course: "大学英语", time: "2026-12-30 12:00~14:00", seatNumber: "", location: "", isFinished: true)
        ]
        let rows = ExamPrediction.match(feed, semester: Self.semester, codes: ["GG61115": "大学英语"], official: exams, now: Self.now)
        XCTAssertEqual(rows, [.init(name: "大学英语", date: "2026-12-29", times: ["09:00–11:00"], confirmed: true)])
        let later = Self.now.addingTimeInterval(50 * 86400)
        XCTAssertFalse(try XCTUnwrap(ExamPrediction.match(feed, semester: Self.semester,
            codes: ["GG61115": "大学英语"], official: exams, now: later).first).confirmed)
    }

    @MainActor
    func testCacheExpiresAfterSixHoursAndNeverCrossesAccounts() async throws {
        let source = PredictionFixture(snapshot: try ExamPredictionFeed.decode(Self.feed))
        let store = InMemoryDataStore()
        let first = ExamPredictionModel(source: source, userID: "one", store: store)
        await first.load(now: Self.now)
        XCTAssertNotNil(first.saved)
        await first.load(now: Self.now.addingTimeInterval(1), refresh: true)
        let refreshCount = await source.calls
        let codeCount = await source.codeCalls
        XCTAssertEqual(refreshCount, 2)
        XCTAssertEqual(codeCount, 1, "手动刷新预测不应重新请求教务课表")
        await source.goOffline()
        let second = ExamPredictionModel(source: source, userID: "one", store: store)
        await second.load(now: Self.now.addingTimeInterval(21600))
        XCTAssertNotNil(second.saved)
        XCTAssertNil(second.message)
        let cachedCalls = await source.calls
        XCTAssertEqual(cachedCalls, refreshCount)
        await second.load(now: Self.now.addingTimeInterval(21601))
        XCTAssertNotNil(second.saved)
        XCTAssertNotNil(second.message)
        let expiredCalls = await source.calls
        let cachedCodeCalls = await source.codeCalls
        XCTAssertEqual(expiredCalls, refreshCount + 1)
        XCTAssertEqual(cachedCodeCalls, 1)
        let other = ExamPredictionModel(source: source, userID: "two", store: store)
        await other.load(now: Self.now)
        XCTAssertNil(other.saved)
        let accountCodeCalls = await source.codeCalls
        XCTAssertEqual(accountCodeCalls, 2, "新账号必须单独读取课程号")
    }
}

private actor PredictionFixture: ExamPredictionSource {
    let snapshot: ExamPredictionFeed
    var offline = false
    private(set) var calls = 0
    private(set) var codeCalls = 0
    init(snapshot: ExamPredictionFeed) { self.snapshot = snapshot }
    func goOffline() { offline = true }
    func courseCodes(semester: String) throws -> [String: String] {
        codeCalls += 1
        if offline { throw URLError(.notConnectedToInternet) }
        return ["GG61115": "大学英语"]
    }
    func feed() throws -> ExamPredictionFeed {
        calls += 1
        if offline { throw URLError(.notConnectedToInternet) }
        return snapshot
    }
}
