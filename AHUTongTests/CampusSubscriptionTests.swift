import XCTest
import UserNotifications
@testable import AHUTong

private actor SubscriptionRecorder: NetworkTransport {
    var requests = [URLRequest]()
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        return (Data(), HTTPURLResponse(url: request.url!, statusCode: 204, httpVersion: nil, headerFields: nil)!)
    }
}

final class CampusSubscriptionTests: XCTestCase {
    func testTokenRotationAndUnsubscribeShareOneInstallationWithoutSendingAccountDetails() async throws {
        let recorder = SubscriptionRecorder()
        let store = InMemorySecureStore()
        let endpoint = "https://alerts.example.org/v1/subscriptions"
        let api = try XCTUnwrap(NoticeSubscriptions(endpoint: endpoint, secure: store, transport: recorder))
        try await api.sync([.academic, .campus], token: Data([0x03, 0xff, 0x00]))
        try await api.sync([.campus], token: Data([0xab, 0xcd]))
        try await api.sync([], token: nil)
        try await api.sync([], token: nil)
        let requests = await recorder.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["PUT", "PUT", "DELETE"])
        let authorizations = requests.compactMap { $0.value(forHTTPHeaderField: "Authorization") }
        XCTAssertEqual(authorizations.count, 3)
        XCTAssertEqual(Set(authorizations).count, 1)
        XCTAssertTrue(requests.allSatisfy { !$0.httpShouldHandleCookies && $0.url?.absoluteString == endpoint })
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: requests[0].httpBody!) as? [String:Any])
        XCTAssertEqual(Set(payload.keys), ["channels","deviceToken"])
        XCTAssertEqual(payload["deviceToken"] as? String, "03ff00")
        XCTAssertEqual(payload["channels"] as? [String], ["academic","campus"])
        XCTAssertNil(requests[2].httpBody)
        let removed = try await store.data(forAccount: endpoint)
        XCTAssertNil(removed)
    }

    func testPushDefaultsAllOnAndRestoresExplicitChoices() {
        let initial = PushSelection(nil, supportsUpdates: true)
        XCTAssertEqual(initial.values, ["academic", "campus", "graduate", "testflight"])
        let restored = PushSelection(["campus", "graduate"], supportsUpdates: true)
        XCTAssertFalse(restored.updates)
        XCTAssertFalse(restored.campuses.contains(.academic))
        XCTAssertTrue(PushSelection([], supportsUpdates: true).isEmpty)
        XCTAssertFalse(PushSelection(nil, supportsUpdates: false).updates)
    }

    func testAcademicIdentityFiltersTheWireSelectionWithoutOverwritingPreferences() {
        let defaults = PushSelection(nil, supportsUpdates: true)
        XCTAssertEqual(defaults.eligible(forPostgraduate: false).values, ["academic", "campus", "testflight"])
        XCTAssertEqual(defaults.eligible(forPostgraduate: true).values, ["academic", "campus", "graduate", "testflight"])
        let custom = PushSelection(["graduate", "campus"], supportsUpdates: true)
        XCTAssertEqual(custom.eligible(forPostgraduate: false).values, ["campus"])
        XCTAssertEqual(custom.eligible(forPostgraduate: true).values, ["campus", "graduate"])
        XCTAssertEqual(PushSelection(["academic"], supportsUpdates: true).eligible(forPostgraduate: true).values, ["academic"])
    }

    func testOnlyUpdateSubscribersSendTheirVersionAndBuild() async throws {
        let recorder = SubscriptionRecorder()
        let api = try XCTUnwrap(NoticeSubscriptions(endpoint: "https://updates.example/v1/subscriptions",
                                                    secure: InMemorySecureStore(), transport: recorder))
        try await api.sync([], token: Data([1, 2]), installed: .init(version: "1.0.0", build: "5"))
        try await api.sync([.academic], token: Data([1, 2]))
        let requests = await recorder.requests
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: requests[0].httpBody!) as? [String:Any])
        XCTAssertEqual(payload["channels"] as? [String], ["testflight"])
        XCTAssertEqual(payload["version"] as? String, "1.0.0")
        XCTAssertEqual(payload["build"] as? Int, 5)
        let campus = try XCTUnwrap(JSONSerialization.jsonObject(with: requests[1].httpBody!) as? [String:Any])
        XCTAssertEqual(Set(campus.keys), ["channels", "deviceToken"])
        XCTAssertEqual(api.manifestURL.absoluteString, "https://updates.example/v1/testflight.json")
    }

    func testUpdateRoutingOnlyAcceptsNewerBuildsAndIgnoresLinks() {
        let content = UNMutableNotificationContent()
        let current = ReleaseDiagnostics(version: "1.0.0", build: "5")
        content.categoryIdentifier = "ahu.testflight"
        content.userInfo = ["version":"1.0.0", "build": 5]
        XCTAssertNil(PushDestination(content, installed: current))
        content.userInfo = ["version":"1.0.0", "build": 6, "url":"https://example.org/"]
        XCTAssertEqual(PushDestination(content, installed: current), .testFlight([1,0,0,6]))
    }

    func testSchoolNoticeOnlyOpensTrustedArticle() {
        let content = UNMutableNotificationContent()
        content.categoryIdentifier = "ahu.campus-notice"
        let url = "https://jwc.ahu.edu.cn/2026/1201/c10314a55/page.htm"
        content.userInfo = ["channel":"academic","url":url]
        XCTAssertEqual(PushDestination(content), .notice(.academic, URL(string: url)))
        content.userInfo = ["channel":"academic","url":"https://unrelated.example/"]
        XCTAssertEqual(PushDestination(content), .notice(.academic, nil))
    }

    func testSubscriptionRequiresConfiguredHTTPSURL() {
        for invalid in ["", "http://example.org/path", "https://me@example.org/path", "https://example.org/?id=0", "$(ENDPOINT)"] {
            XCTAssertNil(NoticeSubscriptions(endpoint: invalid))
        }
    }

    func testOnlyKnownNoticeCategoriesAndChannelsNavigate() {
        let content = UNMutableNotificationContent()
        content.userInfo = ["channel": "graduate", "url": "https://unrelated.example/"]
        XCTAssertNil(PushDestination(content))
        content.categoryIdentifier = "ahu.campus-notice"
        XCTAssertEqual(PushDestination(content), .notice(.graduate, nil))
        content.userInfo = ["channel": "unknown"]
        XCTAssertNil(PushDestination(content))
    }
}
