import WebKit
import XCTest
@testable import AHUTong

/// The school page and each HTTP response are local fixtures. No form is sent.
@MainActor private final class SchoolFormFixture: WKWebView {
    private(set) var loads = 0
    private(set) var original: WKNavigation?

    override func load(_ request: URLRequest) -> WKNavigation? {
        loads += 1
        original = loadHTMLString("""
            <html><body><input id="un" value="GRAD01"><input id="pd" type="password" value="test-only">
            <button id="index_login_btn" type="button">确认</button>
            <script>document.getElementById('index_login_btn').click()</script></body></html>
            """, baseURL: URL(string: AcademicPortalFixture.cas))
        return original
    }
}

@MainActor
final class GraduateHandoffTests: XCTestCase {
    func testCampusPageToNativeCallbackDoesNotCloseOnOldNavigationCancellation() async throws {
        let network = AcademicPortalFixture(Array(AcademicPortalFixture.signIn.suffix(3)))
        let engine = CampusWebLoginEngine(mode: .visibleGraduate, academicSSO: .init(transport: network),
            makeWebView: { SchoolFormFixture(frame: .zero, configuration: $0) })
        let browser = try XCTUnwrap(engine.webView as? SchoolFormFixture)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let host = UIViewController()
        window.rootViewController = host
        host.view.addSubview(browser)
        browser.frame = window.bounds
        window.isHidden = false
        let login = Task { try await engine.start() }
        defer { engine.cancel(); window.isHidden = true; login.cancel() }
        for _ in 0..<80 {
            try await Task.sleep(for: .milliseconds(50))
            if browser.loads == 1, !browser.isLoading, engine.progress == 1 { break }
        }
        let url = try XCTUnwrap(URL(string: "http://gmis.ahu.edu.cn/gmis5/oauthLogin/ahdx?ticket=fixture%2B1"))
        let original = try XCTUnwrap(browser.original)
        engine.webView(browser, didStartProvisionalNavigation: original)
        XCTAssertTrue(engine.followGraduateRedirect(URLRequest(url: url), in: browser))
        engine.webView(browser, didFailProvisionalNavigation: original, withError: NSError(domain: "WebKitErrorDomain", code: 102))
        engine.webView(browser, didFailProvisionalNavigation: nil, withError: NSError(domain: "WebKitErrorDomain", code: 102))
        XCTAssertTrue(engine.verifyingGraduate)
        let timeout = Task {
            try await Task.sleep(for: .seconds(4))
            engine.cancel()
        }
        defer { timeout.cancel() }
        let completed = try await login.value
        XCTAssertEqual(completed.credentials?.studentID, "GRAD01")
        XCTAssertNotNil(completed.graduatePortal)
        XCTAssertEqual(browser.loads, 1)
        let requests = await network.requests
        XCTAssertEqual(requests.first?.url?.absoluteString, AcademicPortalFixture.callback)
        XCTAssertEqual(requests.count, 3)
        XCTAssertFalse(requests.contains { $0.httpBody != nil })
    }
}
