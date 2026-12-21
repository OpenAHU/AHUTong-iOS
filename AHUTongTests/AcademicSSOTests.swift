import Foundation
import XCTest
@testable import AHUTong

actor AcademicPortalFixture: NetworkTransport {
    struct Page: Sendable {
        var status: Int
        var headers: [String: String]
        var body: String

        init(_ body: String = "", status: Int = 200, location: String? = nil, cookie: String? = nil) {
            self.body = body
            self.status = status
            headers = [:]
            headers["Location"] = location
            headers["Set-Cookie"] = cookie
        }
    }

    static let root = "https://gmis.ahu.edu.cn/gmis5/(S(fixture))/student"
    static let callback = "https://gmis.ahu.edu.cn/gmis5/oauthLogin/ahdx?ticket=fixture%2B1"
    static let cas = "https://one.ahu.edu.cn/cas/login?service=http%3A%2F%2Fgmis.ahu.edu.cn%2Fgmis5%2FoauthLogin%2Fahdx"
    static let shell = """
        <html><head><title>学生端</title></head><body>
        <iframe src='/gmis5/(S(fixture))/student/default/home'></iframe></body></html>
        """
    static let home = "<html><body>学生首页</body></html>"
    static let signIn: [Page] = [
        Page(status: 302, location: "/gmis5/(S(start))/oauthLogin/ahdx"),
        Page(status: 302, location: cas),
        Page(status: 302, location: "http://gmis.ahu.edu.cn/gmis5/oauthLogin/ahdx?ticket=fixture%2B1"),
        Page(status: 302, location: root + "/default/index", cookie: "GMIS=initial; Path=/gmis5; Secure"),
        Page(shell), Page(home, cookie: "GMIS=verified; Path=/gmis5; Secure")
    ]
    static let terms = Page(#"[{"termcode":"87","termname":"本学期","selected":true}]"#, cookie: "GMIS=rotated; Path=/gmis5; Secure")
    static let courses = Page(#"{"rows":[{"jcid":"1","mc":"08:10-08:55","z1":"矩阵分析[1-8周(单)] 教师 [主楼]"}]}"#)
    static let grades = Page(#"{"xwklist":[{"xxxq":1,"kcmc":"矩阵分析","kcxf":2.5,"cj":90}],"fxwklist":[]}"#)

    private var pages: [Page]
    private(set) var requests: [URLRequest] = []

    private let onFirstRequest: (@Sendable () async -> Void)?

    init(_ pages: [Page], onFirstRequest: (@Sendable () async -> Void)? = nil) {
        self.pages = pages
        self.onFirstRequest = onFirstRequest
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        if requests.count == 1 { await onFirstRequest?() }
        guard !pages.isEmpty, let url = request.url else { throw URLError(.badURL) }
        let page = pages.removeFirst()
        let response = HTTPURLResponse(url: url, statusCode: page.status, httpVersion: nil, headerFields: page.headers)!
        return (Data(page.body.utf8), response)
    }
}

final class AcademicSSOTests: XCTestCase {
    typealias Fixture = AcademicPortalFixture
    private let cas = CampusCookie(name: "CASTGC", value: "fixture", domain: "one.ahu.edu.cn",
                                   path: "/cas", secure: true, httpOnly: true)

    func testCallbackUsesVerifiedFrameAndCarriesRotatedCookiesIntoQueries() async throws {
        let fixture = Fixture(Array(Fixture.signIn.suffix(3)) + [Fixture.terms, Fixture.courses, Fixture.grades])
        let callback = try XCTUnwrap(URL(string: Fixture.callback))
        let result = try await AcademicSSOClient(transport: fixture).open(.graduate, from: callback, cookies: [cas])
        let portal = try XCTUnwrap(result?.graduatePortal)
        let client = GraduateAcademicClient(portal: portal, cookies: try XCTUnwrap(result?.cookies), transport: fixture)
        let courses = try await client.courses(next: false)
        let grades = try await client.grades()
        XCTAssertEqual(courses.first?.weekIndexes, [1,3,5,7])
        XCTAssertEqual(grades.grades.first?.score, "90")
        let requests = await fixture.requests
        XCTAssertEqual(requests.count, 6)
        XCTAssertEqual(requests.map(\.httpMethod), ["GET","GET","GET","GET","POST","GET"])
        XCTAssertTrue(requests.allSatisfy { $0.url?.scheme == "https" && !$0.httpShouldHandleCookies })
        XCTAssertEqual(requests.map { $0.value(forHTTPHeaderField: "Cookie") },
                       [nil, "GMIS=initial", "GMIS=initial", "GMIS=verified", "GMIS=rotated", "GMIS=rotated"])
        XCTAssertEqual(requests.last?.url?.absoluteString, Fixture.root + "/pygl/xscjcx_list")
    }

    func testVerifiedCookielessSessionCanReadGradesWithoutPersistingTheSessionPath() async throws {
        let fixture = Fixture([.init(Fixture.shell), .init(Fixture.home), Fixture.grades])
        let index = try XCTUnwrap(URL(string: Fixture.root + "/default/index"))
        let result = try await AcademicSSOClient(transport: fixture).open(.graduate, from: index, cookies: [])
        let session = try XCTUnwrap(result)
        let client = GraduateAcademicClient(portal: try XCTUnwrap(session.graduatePortal), cookies: session.cookies, transport: fixture)
        let grades = try await client.grades()
        XCTAssertEqual(grades.grades.first?.score, "90")
        XCTAssertTrue(session.sessionCookies(merging: []).isEmpty)
        let requests = await fixture.requests
        XCTAssertEqual(requests.last?.url?.absoluteString, Fixture.root + "/pygl/xscjcx_list")
    }

    func testUnauthenticatedOrUnrelatedFramesNeverProduceGraduateIdentity() async throws {
        let index = try XCTUnwrap(URL(string: Fixture.root + "/default/index"))
        for shell in [Fixture.shell.replacingOccurrences(of: "fixture", with: "other"),
                      Fixture.shell.replacingOccurrences(of: "学生端", with: "教师端"),
                      "<title>学生端</title><iframe src='https://example.test/student/default/home'></iframe>"] {
            let fixture = Fixture([.init(shell)])
            let session = try await AcademicSSOClient(transport: fixture).open(.graduate, from: index, cookies: [cas])
            XCTAssertNil(session)
            let requests = await fixture.requests
            XCTAssertEqual(requests.count, 1)
        }
        for home in [Fixture.Page("<input type=password>"), .init("<body>请选择角色</body>"),
                     .init("<body><script>let x = 1</script></body>"), .init(status: 302, location: Fixture.cas)] {
            let fixture = Fixture([.init(Fixture.shell), home])
            let session = try await AcademicSSOClient(transport: fixture).open(.graduate, from: index, cookies: [cas])
            XCTAssertNil(session)
        }
    }

    func testLandingResumesEntryOnceAndDoesNotSubmitCredentials() async throws {
        let guide = Fixture.Page(status: 302, location: "https://one.ahu.edu.cn/tp_tpass/h5?act=tpass%2Fguide")
        let fixture = Fixture([guide, guide])
        let result = try await AcademicSSOClient(transport: fixture).open(.graduate, from: GraduatePortal.entry, cookies: [cas])
        XCTAssertNil(result)
        let requests = await fixture.requests
        XCTAssertEqual(requests.map(\.url), [GraduatePortal.entry, GraduatePortal.entry])
        XCTAssertTrue(requests.allSatisfy { $0.httpBody == nil && $0.value(forHTTPHeaderField: "Cookie") == nil })
    }

    func testRedirectsBlockUnknownHostsAndNeverReplayTickets() async throws {
        for location in ["https://one.ahu.edu.cn.invalid.test/cas/login", "http://one.ahu.edu.cn/cas/login",
                         "https://gmis.ahu.edu.cn:8443/gmis5/oauthLogin/ahdx", Fixture.callback] {
            let fixture = Fixture([.init(status: 302, location: location)])
            do {
                _ = try await AcademicSSOClient(transport: fixture).open(.graduate, from: URL(string: Fixture.callback)!, cookies: [cas])
                XCTFail("Accepted an unsafe redirect")
            } catch let error as CampusWebAuthenticationError {
                XCTAssertEqual(error, .blockedNavigation)
            } catch let error as GraduatePortalError {
                XCTAssertEqual(error, .redirectFailed)
            }
            let requests = await fixture.requests
            XCTAssertEqual(requests.count, 1)
        }
    }

    func testChallengeAndServiceOutageRemainDistinct() async throws {
        for status in [412, 503] {
            let fixture = Fixture([.init(status: status)])
            do {
                _ = try await AcademicSSOClient(transport: fixture).open(.graduate, from: GraduatePortal.entry, cookies: [cas])
                XCTFail("Expected a challenge or service error")
            } catch {
                if status == 412 { XCTAssertEqual(error as? CampusWebAuthenticationError, .interactionRequired) }
                else { XCTAssertEqual(error as? NetworkError, .unacceptableStatusCode(503)) }
            }
        }
    }

    func testValidatedGraduateSessionReplacesOldCookiesAndKeepsCardAndSessionPathSeparate() throws {
        let card = CampusCookie(name: "CARD", value: "fixture", domain: "adwmh.ahu.edu.cn", path: "/", secure: true, httpOnly: true)
        let old = CampusCookie(name: "GMIS", value: "old", domain: GraduatePortal.host, path: "/", secure: true, httpOnly: true)
        let scoped = CampusCookie(name: "GMIS", value: "fresh", domain: GraduatePortal.host,
                                  path: "/gmis5/(S(fixture))/student", secure: true, httpOnly: true)
        let index = try XCTUnwrap(URL(string: Fixture.root + "/default/index"))
        let result = CampusWebAuthenticationResult(credentials: nil, cookies: [scoped], graduatePortal: try XCTUnwrap(GraduatePortal(index: index)))
        XCTAssertEqual(result.sessionCookies(merging: [card, old, cas]), [card])
        XCTAssertEqual(result.cookies, [scoped])
    }

    func testCASCookieDeletionSurvivesRedirectAndIsNotForwardedToGMIS() async throws {
        let root = CampusCookie(name: "CASTGC", value: "fixture", domain: ".ahu.edu.cn", path: "/", secure: true, httpOnly: true)
        var pages = Fixture.signIn
        pages[2].headers["Set-Cookie"] = "CASTGC=; Max-Age=0; Domain=.ahu.edu.cn; Path=/"
        let fixture = Fixture(pages)
        let session = try await AcademicSSOClient(transport: fixture).open(.graduate, from: GraduatePortal.entry, cookies: [root])
        let requests = await fixture.requests
        XCTAssertEqual(requests[2].value(forHTTPHeaderField: "Cookie"), "CASTGC=fixture")
        XCTAssertTrue(requests.filter { $0.url?.host == GraduatePortal.host }.allSatisfy {
            $0.value(forHTTPHeaderField: "Cookie")?.contains("CASTGC") != true
        })
        XCTAssertEqual(session?.cookies.map(\.name), ["GMIS"])
    }

    func testUndergraduateUsesOnlyItsOwnPortalWithoutForwardingCardOrCASCookies() async throws {
        let card = CampusCookie(name: "CARD", value: "test", domain: "adwmh.ahu.edu.cn", path: "/", secure: true, httpOnly: true)
        let fixture = Fixture([.init(status: 302, location: "/student/home", cookie: "SESSION=ok; Path=/student/; Secure"),
                               .init("<body>教务系统</body>")])
        let result = try await AcademicSSOClient(transport: fixture).open(.undergraduate,
            from: CampusWebNavigationPolicy.academicEntryURL, cookies: [cas,card])
        XCTAssertNotNil(result)
        XCTAssertNil(result?.graduatePortal)
        let requests = await fixture.requests
        XCTAssertEqual(requests.map { $0.value(forHTTPHeaderField: "Cookie") }, [nil, "SESSION=ok"])
        XCTAssertTrue(requests.allSatisfy { $0.url?.host == "jw.ahu.edu.cn" })
    }
}
