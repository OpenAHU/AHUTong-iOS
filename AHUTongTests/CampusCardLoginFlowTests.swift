import UIKit
import XCTest
@testable import AHUTong

final class CampusCardLoginFlowTests: XCTestCase {
    override func tearDown() {
        LoginFlowURLProtocol.fixture = nil
        super.tearDown()
    }

    func testColdCardRenewalUsesNativeSessionAndPersistsOnlyValidatedCookiesForBothRoles() async throws {
        for graduate in [false, true] {
            let fixture = LoginFlowFixture()
            let secure = InMemorySecureStore()
            let credentials = CredentialStore(secureStore: secure)
            let store = CampusSessionStore(secureStore: secure)
            let user = User(name: "测试同学", studentID: fixture.credentials.studentID, isPostgraduate: graduate)
            try await credentials.save(fixture.credentials)
            try await store.save(.init(user: user, cookiesJSON: "[]"))
            let api = RustCampusCoreAPI(session: fixture.session, sessionStore: store, credentialStore: credentials,
                                        refreshCoordinator: SessionRefreshCoordinator(), campusCardLogin: fixture.flow)
            await api.configureAcademics(postgraduate: graduate, graduateClient: nil)
            try await api.refreshSession(scope: .campusCard)
            // A graduate session is seeded directly over FFI. The empty undergraduate
            // cookie jar is initialized through the loopback SDK endpoint.
            let initialization = graduate ? [] : ["/init"]
            XCTAssertEqual(fixture.paths, ["/remind/authcode", "/user/login"] + initialization + ["/ycard/qrcode", "/cookies/dump"])
            XCTAssertEqual(fixture.cookieHeaders.prefix(2), ["", "JSESSIONID=challenge-1"])
            let saved = try await store.load()
            XCTAssertEqual(saved?.user, user)
            let json = try XCTUnwrap(saved?.cookiesJSON)
            let cookies = try JSONDecoder().decode([CampusCookie].self, from: Data(json.utf8))
            XCTAssertEqual(cookies.map(\.value), ["validated"])
        }
    }

    func testRejectedCardRenewalLeavesAcademicAccountAndCredentialsIntact() async throws {
        let fixture = LoginFlowFixture(loginReplies: [#"{"code":10012}"#])
        let secure = InMemorySecureStore()
        let store = CampusSessionStore(secureStore: secure)
        let credentials = CredentialStore(secureStore: secure)
        try await credentials.save(fixture.credentials)
        let user = User(name: "测试同学", studentID: fixture.credentials.studentID, isPostgraduate: true)
        let snapshot = CampusSessionSnapshot(user: user, cookiesJSON: "[]")
        try await store.save(snapshot)
        let api = RustCampusCoreAPI(session: fixture.session, sessionStore: store, credentialStore: credentials,
                                    refreshCoordinator: SessionRefreshCoordinator(), campusCardLogin: fixture.flow)
        do {
            try await api.refreshSession(scope: .campusCard)
            XCTFail("Expected rejection")
        } catch { XCTAssertEqual(error as? CampusWebAuthenticationError, .campusCardSchoolRejected) }
        let retained = try await store.load()
        let saved = try await credentials.credentials(for: user.studentID)
        XCTAssertEqual(retained, snapshot)
        XCTAssertEqual(saved, fixture.credentials)
        XCTAssertEqual(fixture.paths, ["/remind/authcode", "/user/login"])
    }

    func testBackgroundCancelsBeforeAnyCredentialSubmission() async {
        let center = NotificationCenter()
        let fixture = LoginFlowFixture()
        let recognizer = SuspendedRecognizer {
            center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        }
        do {
            _ = try await fixture.flow(using: recognizer).renew(credentials: fixture.credentials,
                                                              timeout: .seconds(2), notifications: center)
            XCTFail("Background login must stop")
        } catch { XCTAssertEqual(error as? CampusWebAuthenticationError, .inactive) }
        XCTAssertEqual(fixture.paths, ["/remind/authcode"])
    }

    func testWholeFlowTimeoutCancelsTheOutstandingChallenge() async {
        let fixture = LoginFlowFixture()
        do {
            _ = try await fixture.flow(using: SuspendedRecognizer {}).renew(credentials: fixture.credentials, timeout: .milliseconds(150))
            XCTFail("Expected deadline")
        } catch { XCTAssertEqual(error as? CampusWebAuthenticationError, .timedOut) }
        XCTAssertFalse(fixture.paths.contains("/user/login"))
    }

    func testInvalidOCRFetchesFreshChallengeAndCarriesRotatedCookie() async throws {
        let fixture = LoginFlowFixture(ocr: [.failure(.invalidCode), .success("1234")])
        let cookies = try await fixture.flow.renew(credentials: fixture.credentials).cookies
        XCTAssertEqual(cookies.first?.value, "challenge-2")
        XCTAssertEqual(fixture.paths, ["/remind/authcode", "/remind/authcode", "/user/login"])
        XCTAssertEqual(fixture.cookieHeaders, ["", "JSESSIONID=challenge-1", "JSESSIONID=challenge-2"])
    }

    func testSchoolCaptchaRejectionFetchesAnotherImageBeforeResubmitting() async throws {
        let fixture = LoginFlowFixture(loginReplies: [#"{"code":10001,"msg":"验证码错误"}"#, #"{"code":10000}"#])
        _ = try await fixture.flow.renew(credentials: fixture.credentials)
        XCTAssertEqual(fixture.paths, ["/remind/authcode", "/user/login", "/remind/authcode", "/user/login"])
        XCTAssertEqual(fixture.cookieHeaders.last, "JSESSIONID=challenge-2")
    }

    func testUnusableOCRStopsAfterFiveImagesWithoutSendingCredentials() async {
        let fixture = LoginFlowFixture(ocr: Array(repeating: .failure(.invalidCode), count: 5))
        do {
            _ = try await fixture.flow.renew(credentials: fixture.credentials)
            XCTFail("Expected exhausted challenges")
        } catch { XCTAssertEqual(error as? CampusWebAuthenticationError, .campusCardOCRFailed(.invalidCode)) }
        XCTAssertEqual(fixture.paths, Array(repeating: "/remind/authcode", count: 5))
    }

    func testAmbiguousSchoolCodeOnlyRetriesAnExplicitImageError() async throws {
        let fixture = LoginFlowFixture(loginReplies: [#"{"code":10012,"msg":"验证码错误"}"#, #"{"code":10000}"#])
        _ = try await fixture.flow.renew(credentials: fixture.credentials)
        XCTAssertEqual(fixture.paths, ["/remind/authcode", "/user/login", "/remind/authcode", "/user/login"])
    }

    func testExplicitCredentialRejectionIsNeverRetriedEvenIfMessageMentionsCaptcha() async {
        let fixture = LoginFlowFixture(loginReplies: [#"{"code":10012,"msg":"密码错误，请重新输入验证码"}"#])
        do {
            _ = try await fixture.flow.renew(credentials: fixture.credentials)
            XCTFail("Expected credential rejection")
        } catch { XCTAssertEqual(error as? CampusWebAuthenticationError, .campusCardSchoolRejected) }
        XCTAssertEqual(fixture.paths, ["/remind/authcode", "/user/login"])
    }
}

private struct SuspendedRecognizer: CampusCaptchaRecognizing {
    let onStart: @Sendable () -> Void
    func recognize(_ image: Data) async throws -> String {
        onStart()
        try await Task.sleep(for: .seconds(5))
        throw CampusCaptchaRecognitionError.timedOut
    }
}

private final class LoginFlowFixture: @unchecked Sendable {
    let credentials = LoginCredentials(studentID: "TEST001", password: "fixture-only")
    private let lock = NSLock()
    private var requests: [URLRequest] = []
    private var replies: [String]
    private let recognizer: FixtureRecognizer
    let session: URLSession
    var paths: [String] { lock.withLock { requests.map { $0.url!.path } } }
    var cookieHeaders: [String] { lock.withLock { requests.map { $0.value(forHTTPHeaderField: "Cookie") ?? "" } } }
    var flow: CampusCardLoginFlow { flow(using: recognizer) }
    func flow(using recognizer: any CampusCaptchaRecognizing) -> CampusCardLoginFlow {
        .init(captchaClient: .init(session: session), recognizer: recognizer, loginClient: .init(session: session))
    }
    init(ocr: [Result<String, CampusCaptchaRecognitionError>] = [.success("1234"), .success("5678")], loginReplies: [String] = [#"{"code":10000}"#]) {
        replies = loginReplies; recognizer = FixtureRecognizer(values: ocr)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LoginFlowURLProtocol.self]
        configuration.httpCookieStorage = nil; configuration.httpShouldSetCookies = false
        session = URLSession(configuration: configuration)
        LoginFlowURLProtocol.fixture = self
    }
    func reply(_ request: URLRequest) -> (Data, [String: String]) {
        lock.withLock {
            requests.append(request)
            if request.url?.path == "/remind/authcode" {
                let count = requests.filter { $0.url?.path == "/remind/authcode" }.count
                return (Data([0xFF, 0xD8, 0xFF, 0x01]), ["Set-Cookie": "JSESSIONID=challenge-\(count); Path=/; Secure"])
            }
            if request.url?.path == "/init", request.url?.host == "127.0.0.1" {
                return (Data(#"{"ok":true}"#.utf8), [:])
            }
            if request.url?.path == "/ycard/qrcode" {
                return (Data(#"{"code":10000,"object":"TEST"}"#.utf8), [:])
            }
            if request.url?.path == "/cookies/dump" {
                let dump = #"{"cookies":"{\"raw_cookie\":\"JSESSIONID=validated; Path=/; Secure; HttpOnly\",\"path\":[\"/\",true],\"domain\":{\"HostOnly\":\"adwmh.ahu.edu.cn\"},\"expires\":\"SessionEnd\"}\n"}"#
                return (Data(dump.utf8), [:])
            }
            guard request.url == CampusCardLoginClient.endpoint, !replies.isEmpty else {
                XCTFail("Unexpected request or replay")
                return (Data(), [:])
            }
            return (Data(replies.removeFirst().utf8), [:])
        }
    }
}

private actor FixtureRecognizer: CampusCaptchaRecognizing {
    var values: [Result<String, CampusCaptchaRecognitionError>]
    init(values: [Result<String, CampusCaptchaRecognitionError>]) { self.values = values }
    func recognize(_ image: Data) throws -> String { try values.removeFirst().get() }
}

private final class LoginFlowURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var value: LoginFlowFixture?
    static var fixture: LoginFlowFixture? {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let (data, fields) = Self.fixture!.reply(request)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: fields)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
