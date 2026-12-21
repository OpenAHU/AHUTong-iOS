import XCTest
import WebKit
@testable import AHUTong

final class GraduateAcademicTests: XCTestCase {
    private let studentURL = URL(string: "https://gmis.ahu.edu.cn/gmis5/(S(fixture))/student/default/index")!

    func testLegacyUserRemainsUndergraduateWithoutHeuristic() throws {
        let user = try JSONDecoder().decode(User.self, from: Data(#"{"name":"测试","xh":"G20261234"}"#.utf8))
        XCTAssertFalse(user.isPostgraduate)
    }

    func testOnlyUndergraduateRejectionOffersGraduateFallback() {
        let rejected = URL(string: "https://jw.ahu.edu.cn/student/sso/error?errorMessage=fixture")!
        XCTAssertTrue(GraduatePortal.shouldTryAfterUndergraduate(rejected, status: 200))
        XCTAssertFalse(GraduatePortal.shouldTryAfterUndergraduate(rejected, status: 500))
        XCTAssertFalse(GraduatePortal.shouldTryAfterUndergraduate(URL(string: "https://one.ahu.edu.cn/cas/login")!, status: 403))
        XCTAssertFalse(GraduatePortal.shouldTryAfterUndergraduate(URL(string: "https://jw.ahu.edu.cn/student/home")!, status: 200))
    }

    func testOnlyGraduateCallbackCanUpgradePreservingTicket() {
        let callback = URL(string: "http://gmis.ahu.edu.cn/gmis5/oauthLogin/ahdx?ticket=fixture%2B1")!
        XCTAssertEqual(GraduatePortal.upgradedCallback(callback)?.absoluteString,
                       "https://gmis.ahu.edu.cn/gmis5/oauthLogin/ahdx?ticket=fixture%2B1")
        XCTAssertNil(GraduatePortal.upgradedCallback(URL(string: "http://gmis.ahu.edu.cn.evil.test/gmis5/oauthLogin/ahdx")))
        XCTAssertNil(GraduatePortal.upgradedCallback(URL(string: "http://gmis.ahu.edu.cn/gmis5/home/stulogin")))
    }

    func testSessionBearingGraduateRedirectsAreUpgradedWithoutChangingTicket() throws {
        for path in ["(S(abc-123))/oauthLogin/ahdx", "(S(abc-123))/student/default/index", "student/default/index/"] {
            let url = try XCTUnwrap(URL(string: "http://gmis.ahu.edu.cn/gmis5/\(path)?ticket=test%2B1%26%3D"))
            XCTAssertEqual(GraduatePortal.upgradedCallback(url)?.absoluteString,
                           "https://gmis.ahu.edu.cn/gmis5/\(path)?ticket=test%2B1%26%3D")
        }
        XCTAssertTrue(GraduatePortal.isCallback(try XCTUnwrap(URL(string: "https://gmis.ahu.edu.cn/gmis5/(S(example))/oauthLogin/ahdx"))))
        for address in ["http://gmis.ahu.edu.cn:9000/gmis5/oauthLogin/ahdx",
                        "http://user@gmis.ahu.edu.cn/gmis5/oauthLogin/ahdx",
                        "http://gmis.ahu.edu.cn/gmis5/(S(test))/teacher/default/index",
                        "http://gmis.ahu.edu.cn/gmis5/student/default/home",
                        "http://gmis.ahu.edu.cn/gmis5/(S(a%2Fb))/oauthLogin/ahdx",
                        "http://one.ahu.edu.cn/cas/login"] {
            XCTAssertNil(GraduatePortal.upgradedCallback(URL(string: address)))
        }
    }

    func testOnlyKnownPostLoginCASRoutesCanResumeGraduateSession() throws {
        for route in ["tp_tpass/h5?act=tpass%2Fguide", "tp_tpass/tpass/guide", "tp_up/portal/viewhome/"] {
            XCTAssertTrue(GraduatePortal.isCASLanding(try XCTUnwrap(URL(string: "https://one.ahu.edu.cn/\(route)"))))
        }
        for url in ["https://one.ahu.edu.cn/cas/login", "https://one.ahu.edu.cn/tp_tpass/h5?act=other",
                    "http://one.ahu.edu.cn/tp_up/view", "https://example.org/tp_up/view"] {
            XCTAssertFalse(GraduatePortal.isCASLanding(try XCTUnwrap(URL(string: url))))
        }
    }

    @MainActor
    func testReplacedNavigationCannotTerminateGraduateSignInButCurrentFailureDoes() throws {
        let engine = CampusWebLoginEngine(mode: .visibleGraduate)
        defer { engine.cancel() }
        let browser = RedirectFixtureBrowser()
        let first = try XCTUnwrap(browser.loadHTMLString("<html></html>", baseURL: nil))
        engine.webView(browser, didStartProvisionalNavigation: first)
        let callback = try XCTUnwrap(URL(string: "http://gmis.ahu.edu.cn/gmis5/oauthLogin/ahdx?ticket=test%2B1"))
        XCTAssertTrue(engine.followGraduateRedirect(URLRequest(url: callback), in: browser))
        let second = try XCTUnwrap(browser.lastLoad)
        let interrupted = NSError(domain: "WebKitErrorDomain", code: 102)
        engine.webView(browser, didFailProvisionalNavigation: first, withError: interrupted)
        XCTAssertNil(engine.errorMessage)
        XCTAssertNotNil(engine.webView.navigationDelegate)
        engine.webView(browser, didStartProvisionalNavigation: second)
        let next = try XCTUnwrap(URL(string: "http://gmis.ahu.edu.cn/gmis5/(S(example))/student/default/index"))
        XCTAssertTrue(engine.followGraduateRedirect(URLRequest(url: next), in: browser))
        let current = try XCTUnwrap(browser.lastLoad)
        engine.webView(browser, didStartProvisionalNavigation: current)
        engine.webView(browser, didFail: second, withError: interrupted)
        XCTAssertNil(engine.errorMessage)
        XCTAssertEqual(browser.requests.map(\.httpMethod), ["GET", "GET"])
        XCTAssertTrue(browser.requests.allSatisfy { $0.url?.scheme == "https" && $0.httpBody == nil })
        engine.webView(browser, didFailProvisionalNavigation: current, withError: interrupted)
        XCTAssertEqual(engine.errorMessage, GraduatePortalError.loadFailed(102).localizedDescription)
        XCTAssertNil(engine.webView.navigationDelegate)
    }

    @MainActor
    func testGraduateRedirectNeverResubmitsFormsOrReusesACallback() throws {
        let browser = RedirectFixtureBrowser()
        let engine = CampusWebLoginEngine(mode: .visibleGraduate)
        let ordinary = CampusWebLoginEngine(mode: .visibleAcademic)
        defer { engine.cancel(); ordinary.cancel() }
        var callback = URLRequest(url: try XCTUnwrap(URL(string: "http://gmis.ahu.edu.cn/gmis5/oauthLogin/ahdx?ticket=fixture")))
        XCTAssertFalse(ordinary.followGraduateRedirect(callback, in: browser))
        callback.httpMethod = "POST"
        XCTAssertFalse(engine.followGraduateRedirect(callback, in: browser))
        XCTAssertTrue(browser.requests.isEmpty)
        callback.httpMethod = "GET"
        XCTAssertTrue(engine.followGraduateRedirect(callback, in: browser))
        XCTAssertTrue(engine.followGraduateRedirect(callback, in: browser))
        XCTAssertEqual(browser.requests.count, 1)
        XCTAssertEqual(engine.errorMessage, GraduatePortalError.redirectFailed.localizedDescription)
    }

    func testGraduateStudentHomeRequiresTheSameProtectedSession() throws {
        let portal = try XCTUnwrap(GraduatePortal(index: studentURL))
        XCTAssertTrue(portal.accepts(home: URL(string: "https://gmis.ahu.edu.cn/gmis5/(S(fixture))/student/default/home")!))
        XCTAssertFalse(portal.accepts(home: URL(string: "https://gmis.ahu.edu.cn/gmis5/(S(other))/student/default/home")!))
        XCTAssertFalse(portal.accepts(home: URL(string: "https://gmis.ahu.edu.cn/gmis5/home/stulogin")!))
        XCTAssertNil(GraduatePortal(index: URL(string: "https://gmis.ahu.edu.cn/gmis5/teacher/default/index")!))
        XCTAssertNil(GraduatePortal(index: URL(string: "https://gmis.ahu.edu.cn.evil.test/gmis5/student/default/index")!))
    }

    func testScheduleReadIsScopedToTheVerifiedStudentPathAndCookies() async throws {
        let client = GraduateAcademicClient(portal: try XCTUnwrap(GraduatePortal(index: studentURL)), cookies: [
            CampusCookie(name: "CAS", value: "fixture", domain: "one.ahu.edu.cn", path: "/", secure: true, httpOnly: true),
            CampusCookie(name: "GMIS", value: "fixture", domain: "gmis.ahu.edu.cn", path: "/", secure: true, httpOnly: true)
        ])
        let request = try await client.request(.schedule("term-1"))
        XCTAssertEqual(request.url?.absoluteString, "https://gmis.ahu.edu.cn/gmis5/(S(fixture))/student/pygl/py_kbcx_ew")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "GMIS=fixture")
        XCTAssertEqual(request.httpBody, Data("kblx=xs&termcode=term-1".utf8))
        do {
            _ = try await client.request(.schedule("1&kblx=x"))
            XCTFail("Invalid semester code")
        } catch { XCTAssertEqual(error as? CampusCoreError, .invalidResponse) }
    }

    func testAndroidResponseFixtureIsDecoded() throws {
        let fixture = Data(#""rINHq4ZMdQDc9mT9wcyaNkf9IFNc65gwZRqy6eIaf2E=""#.utf8)
        let response = try GraduateResponseCodec.decode(fixture)
        XCTAssertTrue(try GraduateAcademicParser.courses(in: response).isEmpty)
    }

    func testLoginPageIsNotAnEmptyTimetable() {
        XCTAssertThrowsError(try GraduateResponseCodec.decode(Data("<html>登录</html>".utf8))) {
            XCTAssertEqual($0 as? CampusCoreError, .unauthorized)
        }
    }

    func testTermMatchesCurrentSeasonBeforeServerSelectionAndNextIsExplicit() throws {
        let data = Data(#"[{"termcode":87,"termname":"2026-2027学年秋学期"},{"termcode":"88","termname":"2026-2027学年春学期","selected":true}]"#.utf8)
        let now = ScheduleCalendar.campus.date(from: DateComponents(year: 2026, month: 12, day: 12))!
        XCTAssertEqual(try GraduateAcademicParser.term(in: data, next: false, now: now), "87")
        XCTAssertEqual(try GraduateAcademicParser.term(in: data, next: true, now: now), "88")
    }

    func testTeachingWeekUsesCalendarMondayRatherThanStaleWeekIndex() throws {
        let date = ScheduleCalendar.campus.date(from: DateComponents(year: 2026, month: 12, day: 19))!
        let week = try GraduateAcademicParser.week(in: Data(#"{"startDate":"2026-09-07","weeks":20,"weekIndex":1}"#.utf8), now: date)
        XCTAssertEqual(week, 15)
    }

    func testCellsMergeOnlyAcrossAdjacentSectionsInTheSameGroup() throws {
        let text = "<br/>研究方法[1-10周(单)] 王老师 [（江淮）教学主楼北阶208]"
        let rows = (1...3).map { period -> [String: Any] in
            ["jcid": period, "sjbz": period == 3 ? "下午" : "上午", "z2": text,
             "mc": period == 1 ? "第1节<br/>(08:10-08:55)" : "第2节<br/>(09:05-09:50)"]
        }
        let courses = try GraduateAcademicParser.courses(in: JSONSerialization.data(withJSONObject: ["rows": rows]))
        XCTAssertEqual(courses.map(\.duration), [2, 1])
        XCTAssertEqual(courses.first?.weekIndexes, [1, 3, 5, 7, 9])
        XCTAssertEqual(courses.first?.location, "主楼北阶208")
        XCTAssertEqual(courses.first?.startMinute, 490)
        XCTAssertEqual(courses.first?.endMinute, 590)
    }

    func testMPAWeekendBlocksPreserveBreaksAndDoNotMergeThroughLunch() throws {
        let labels = ["08:00-08:45", "08:50-09:35", "09:55-10:40", "10:45-11:30", "11:35-12:20", "14:00-14:45"]
        let rows = labels.enumerated().map { index, label -> [String: Any] in
            ["jcid": index + 1, "mc": label, "z7": "26级MPA公共管理学[14周] 教师 [文东401（多媒体）]"]
        }
        let courses = try GraduateAcademicParser.courses(in: JSONSerialization.data(withJSONObject: ["rows": rows]))
        XCTAssertEqual(courses.map(\.duration), [5, 1])
        XCTAssertEqual(courses.first?.weekday, 7)
        XCTAssertEqual(courses.first?.location, "文东401（多媒体）")
        let restored = try JSONDecoder().decode([Course].self, from: JSONEncoder().encode(courses))
        let times = ScheduleClock.periods(13, courses: restored)
        XCTAssertEqual(times[2], 595..<640)
        XCTAssertEqual(times[4], 695..<740)
        XCTAssertEqual(times[5], 840..<885)
    }

    func testWeekListsAreNotConcatenatedAndInvalidRangesAreRejected() {
        XCTAssertEqual(GraduateAcademicParser.weeks("1-3,6,8-10周"), [1, 2, 3, 6, 8, 9, 10])
        XCTAssertEqual(GraduateAcademicParser.weeks("第2、4、6周"), [2, 4, 6])
        XCTAssertEqual(GraduateAcademicParser.weeks("1-6(双)周"), [2, 4, 6])
        XCTAssertNil(GraduateAcademicParser.weeks("10-2周"))
        XCTAssertNil(GraduateAcademicParser.weeks("周次待定"))
    }

    func testGradeListsUsePublishedCoursesAndTermOrdinals() throws {
        let data = Data(#"{"xwklist":[{"xxxq":1,"kcmc":"研究方法","kcxf":2.5,"cj":"优秀"}],"fxwklist":[{"xxxq":"2","kcmc":"写作","kcxf":1,"cj":90}],"pyjhxwklist":[{"kcmc":"培养计划"}]}"#.utf8)
        let grades = try GraduateAcademicParser.grades(in: data).grades
        XCTAssertEqual(grades.map(\.semesterName), ["第2学期", "第1学期"])
        XCTAssertEqual(grades.map(\.score), ["90", "优秀"])
        XCTAssertEqual(grades.map(\.courseProperty), ["非学位课", "学位课"])
        XCTAssertEqual(grades.map(\.credit), [1, 2.5])
    }

    func testMalformedGradeListsDoNotReplaceValidCachedGrades() {
        XCTAssertThrowsError(try GraduateAcademicParser.grades(in: Data(#"{"xwklist":[]}"#.utf8)))
    }

    func testGraduateToolsRespectExistingSlotsAndKeepCampusServices() {
        let layout = HomeWidgetLayout(slots: ["exam", "grade", "attendance", "free_classroom", "program_completion"])
        XCTAssertEqual(layout.available(postgraduate: false), layout)
        XCTAssertEqual(Array(layout.available(postgraduate: true).slots.prefix(5)), [nil, "grade", "attendance", nil, nil])
        XCTAssertFalse(ToolItem.exam.isAvailable(postgraduate: true))
        XCTAssertTrue(ToolItem.cardBilling.isAvailable(postgraduate: true))
    }
}

@MainActor
private final class RedirectFixtureBrowser: WKWebView {
    private(set) var requests: [URLRequest] = []
    private(set) var lastLoad: WKNavigation?

    override func load(_ request: URLRequest) -> WKNavigation? {
        requests.append(request)
        lastLoad = loadHTMLString("<html></html>", baseURL: nil)
        return lastLoad
    }
}
