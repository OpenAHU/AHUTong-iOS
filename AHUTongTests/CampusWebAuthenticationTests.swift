import Foundation
import XCTest
@testable import AHUTong

final class CampusWebAuthenticationTests: XCTestCase {
    @MainActor
    func testBothSilentLoginModesUseOneMinuteWithoutExtendingVisibleNavigation() {
        let credentials = LoginCredentials(studentID: "fixture", password: "test-only")
        XCTAssertEqual(CampusWebLoginEngine.Mode.hiddenAcademic(credentials).timeout, 60)
        XCTAssertEqual(CampusWebLoginEngine.Mode.hiddenCampusCard(credentials).timeout, 60)
        XCTAssertEqual(CampusWebLoginEngine.Mode.visibleAcademic.timeout, 30)
    }

    func testCampusServiceDialogsOnlySurfaceFromTrustedMainFrame() {
        XCTAssertEqual(
            CampusWebDialogPolicy.message(
                " 请输入正确的图形验证码 ", scheme: "https", host: "adwmh.ahu.edu.cn",
                isMainFrame: true, scope: .campusCard
            ),
            "请输入正确的图形验证码"
        )
        XCTAssertNil(CampusWebDialogPolicy.message(
            "test-only", scheme: "http", host: "adwmh.ahu.edu.cn",
            isMainFrame: true, scope: .campusCard
        ))
        XCTAssertNil(CampusWebDialogPolicy.message(
            "test-only", scheme: "https", host: "example.com",
            isMainFrame: true, scope: .campusCard
        ))
        XCTAssertNil(CampusWebDialogPolicy.message(
            "test-only", scheme: "https", host: "adwmh.ahu.edu.cn",
            isMainFrame: false, scope: .campusCard
        ))
    }

    func testFirstCampusCardLoginNeedsCredentialsButNotPriorCardCookie() throws {
        let academicOnly = [CampusCookie(
            name: "SESSION", value: "test-only", domain: "jw.ahu.edu.cn",
            path: "/", secure: true, httpOnly: true
        )]
        let academicJSON = String(decoding: try JSONEncoder().encode(academicOnly), as: UTF8.self)
        let snapshot = CampusSessionSnapshot(
            user: User(name: "测试同学", studentID: "AB220001"), cookiesJSON: academicJSON
        )
        let credentials = LoginCredentials(studentID: "AB220001", password: "test-only")

        XCTAssertTrue(CampusCardAutomaticLoginPolicy.canAttempt(
            snapshot: snapshot, credentials: credentials, isActive: true
        ))
        XCTAssertFalse(CampusCardAutomaticLoginPolicy.canAttempt(
            snapshot: snapshot, credentials: nil, isActive: true
        ))
        XCTAssertFalse(CampusCardAutomaticLoginPolicy.canAttempt(
            snapshot: nil, credentials: credentials, isActive: true
        ))
        XCTAssertFalse(CampusCardAutomaticLoginPolicy.canAttempt(
            snapshot: snapshot, credentials: credentials, isActive: false
        ))
    }

    func testCredentialCaptureOnlyAcceptsMainFrameOnSchoolCASPage() {
        XCTAssertTrue(CampusCredentialCapturePolicy.isTrusted(
            scheme: "https", host: "one.ahu.edu.cn", path: "/cas/login", isMainFrame: true
        ))
        XCTAssertFalse(CampusCredentialCapturePolicy.isTrusted(
            scheme: "https", host: "one.ahu.edu.cn", path: "/other", isMainFrame: true
        ))
        XCTAssertFalse(CampusCredentialCapturePolicy.isTrusted(
            scheme: "https", host: "example.com", path: "/cas/login", isMainFrame: true
        ))
        XCTAssertFalse(CampusCredentialCapturePolicy.isTrusted(
            scheme: "https", host: "one.ahu.edu.cn", path: "/cas/login", isMainFrame: false
        ))
    }

    @MainActor
    func testSuccessfulNavigationWaitsForSubmittedCredentials() async {
        let collector = SubmittedCredentialsCollector()
        let expected = LoginCredentials(studentID: "AB220001", password: "test-only")
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(20))
            collector.capture(expected)
        }

        let captured = await collector.wait(timeout: .seconds(1))

        XCTAssertEqual(captured, expected)
    }

    func testNavigationPolicyAllowsOnlyExpectedHTTPSHosts() throws {
        XCTAssertTrue(CampusWebNavigationPolicy.isAllowed(
            try XCTUnwrap(URL(string: "https://one.ahu.edu.cn/cas/login")),
            scope: .academic
        ))
        XCTAssertTrue(CampusWebNavigationPolicy.isAllowed(
            try XCTUnwrap(URL(string: "https://jw.ahu.edu.cn/student/home")),
            scope: .academic
        ))
        XCTAssertFalse(CampusWebNavigationPolicy.isAllowed(
            try XCTUnwrap(URL(string: "http://one.ahu.edu.cn/cas/login")),
            scope: .academic
        ))
        XCTAssertFalse(CampusWebNavigationPolicy.isAllowed(
            try XCTUnwrap(URL(string: "https://example.com/cas/login")),
            scope: .academic
        ))
        XCTAssertTrue(CampusWebNavigationPolicy.isAllowed(
            try XCTUnwrap(URL(string: "https://adwmh.ahu.edu.cn/index/tologin")),
            scope: .campusCard
        ))
    }

    func testSuccessRoutesAreExactSchoolDestinations() throws {
        XCTAssertTrue(CampusWebNavigationPolicy.isSuccess(
            try XCTUnwrap(URL(string: "https://jw.ahu.edu.cn/student/home")),
            scope: .academic
        ))
        XCTAssertTrue(CampusWebNavigationPolicy.isSuccess(
            try XCTUnwrap(URL(string: "https://adwmh.ahu.edu.cn/index/user/success")),
            scope: .campusCard
        ))
        XCTAssertFalse(CampusWebNavigationPolicy.isSuccess(
            try XCTUnwrap(URL(string: "https://jw.ahu.edu.cn/student/sso/login")),
            scope: .academic
        ))
    }

    func testCookiePolicyRejectsExternalCookiesAndPromotesSchoolCookiesToSecure() throws {
        let allowed = try XCTUnwrap(HTTPCookie(properties: [
            .name: "SESSION",
            .value: "test-only",
            .domain: "jw.ahu.edu.cn",
            .path: "/",
            .secure: "TRUE"
        ]))
        let external = try XCTUnwrap(HTTPCookie(properties: [
            .name: "TRACK",
            .value: "test-only",
            .domain: "example.com",
            .path: "/",
            .secure: "TRUE"
        ]))
        let insecure = try XCTUnwrap(HTTPCookie(properties: [
            .name: "PLAIN",
            .value: "test-only",
            .domain: "jw.ahu.edu.cn",
            .path: "/"
        ]))

        let cookies = CampusWebCookiePolicy.cookies(
            from: [allowed, external, insecure],
            scope: .academic
        )

        XCTAssertEqual(cookies.map(\.name), ["SESSION", "PLAIN"])
        XCTAssertTrue(cookies.allSatisfy { $0.secure == true })
    }

    func testLegacyStudentSessionBeatsRootOnlyOnAcademicHostRegardlessOfOrder() throws {
        func session(_ host: String, _ path: String, _ value: String) -> CampusCookie {
            CampusCookie(name: "SESSION", value: value, domain: host, path: path, secure: true, httpOnly: true)
        }
        let student = session("jw.ahu.edu.cn", "/student/", "current")
        let root = session(".JW.AHU.EDU.CN", "/", "stale")
        let card = session("ycard.ahu.edu.cn", "/", "wallet")
        let graduate = session("gmis.ahu.edu.cn", "/", "graduate")
        let separate = session("jw.ahu.edu.cn", "/another", "other")
        let report = try XCTUnwrap(URL(string: "https://jw.ahu.edu.cn/student/for-std/course-table"))
        for pair in [[root, student], [student, root]] {
            let input = pair + [card, graduate, separate]
            let clean = try XCTUnwrap(CampusCookieMerger.normalizedStudentCookies(input))
            XCTAssertEqual(clean.filter { $0.matches(report) }, [student])
            XCTAssertTrue([card, graduate, separate].allSatisfy(clean.contains))
            XCTAssertEqual(CampusCookieMerger.normalizedStudentCookies(clean), clean)
        }
        XCTAssertNil(CampusCookieMerger.normalizedStudentCookies([root, card, graduate]))
    }

    func testRenewalReplacesLegacyAcademicIdentityAndKeepsUnrelatedSessions() throws {
        func cookie(_ path: String, _ value: String) -> CampusCookie {
            CampusCookie(name: "SESSION", value: value, domain: "jw.ahu.edu.cn", path: path, secure: true, httpOnly: true)
        }
        let original = [cookie("/", "old"), cookie("/student", "expired")]
        let incoming = cookie("/student/", "new")
        let renewed = CampusCookieMerger.merge(existing: original, incoming: [incoming])
        XCTAssertEqual(CampusCookieMerger.normalizedStudentCookies(renewed), [incoming])
        XCTAssertEqual(CampusCookieMerger.normalizedStudentCookies(original), [original[1]])
    }

    func testNativeSnapshotUsesActualHostsAndPathsAfterCampusCardRequests() throws {
        let rows = [
            #"{"raw_cookie":"SESSION=campus==; HttpOnly; Secure","path":["/",false],"domain":{"HostOnly":"ycard.ahu.edu.cn"},"expires":"SessionEnd"}"#,
            #"{"raw_cookie":"SESSION=student; Secure; Path=/student/","path":["/student/",true],"domain":{"Suffix":"jw.ahu.edu.cn"},"expires":{"AtUtc":"2099-01-01T00:00:00Z"}}"#,
            #"{"raw_cookie":"OTHER=stale","path":["/",false],"domain":{"HostOnly":"jw.ahu.edu.cn"},"expires":{"AtUtc":"2000-01-01T00:00:00Z"}}"#,
            #"{"raw_cookie":"PORTAL=ok; Secure","path":["/cas",false],"domain":{"HostOnly":"one.ahu.edu.cn"},"expires":"SessionEnd"}"#
        ]
        let data = try JSONEncoder().encode(["cookies": rows.joined(separator: "\n") + "\n"])
        let cookies = try RustCookieSnapshot.decode(data)
        XCTAssertEqual(cookies.count, 3)
        let card = try XCTUnwrap(URL(string: "https://ycard.ahu.edu.cn/bill"))
        let academic = try XCTUnwrap(URL(string: "https://jw.ahu.edu.cn/student/for-std/course-table"))
        XCTAssertEqual(cookies.filter { $0.matches(card) }.map(\.value), ["campus=="])
        XCTAssertEqual(cookies.filter { $0.matches(academic) }.map(\.value), ["student"])
        XCTAssertEqual(cookies.first { $0.name == "PORTAL" }?.path, "/cas")
        XCTAssertEqual(cookies.first { $0.matches(card) }?.httpOnly, true)
    }

    func testNativeSnapshotRejectsMissingOriginInsteadOfGuessingAcademicDomain() throws {
        let raw = #"{"raw_cookie":"SESSION=other","path":["/",false],"expires":"SessionEnd"}"#
        XCTAssertThrowsError(try RustCookieSnapshot.decode(JSONEncoder().encode(["cookies": raw])))
        XCTAssertEqual(try RustCookieSnapshot.decode(JSONEncoder().encode(["cookies": ""])), [])
    }

    func testCookieMergerReplacesOnlySameIdentity() {
        let existing = [
            CampusCookie(name: "SESSION", value: "old", domain: "jw.ahu.edu.cn", path: "/", secure: true, httpOnly: true),
            CampusCookie(name: "CARD", value: "keep", domain: "adwmh.ahu.edu.cn", path: "/", secure: true, httpOnly: true)
        ]
        let incoming = [
            CampusCookie(name: "SESSION", value: "new", domain: ".jw.ahu.edu.cn", path: "/", secure: true, httpOnly: true)
        ]

        let merged = CampusCookieMerger.merge(existing: existing, incoming: incoming)

        XCTAssertEqual(merged.first { $0.name == "SESSION" }?.value, "new")
        XCTAssertEqual(merged.first { $0.name == "CARD" }?.value, "keep")
    }
}
