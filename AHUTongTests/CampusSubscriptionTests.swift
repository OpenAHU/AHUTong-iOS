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

    func testSubscriptionRequiresConfiguredHTTPSURL() {
        for invalid in ["", "http://example.org/path", "https://me@example.org/path", "https://example.org/?id=0", "$(ENDPOINT)"] {
            XCTAssertNil(NoticeSubscriptions(endpoint: invalid))
        }
    }

    func testOnlyKnownNoticeCategoriesAndChannelsNavigate() {
        let content = UNMutableNotificationContent()
        content.userInfo = ["channel": "graduate", "url": "https://unrelated.example/"]
        XCTAssertNil(CampusNotificationDelegate.channel(for: content))
        content.categoryIdentifier = "ahu.campus-notice"
        XCTAssertEqual(CampusNotificationDelegate.channel(for: content), .graduate)
        content.userInfo = ["channel": "unknown"]
        XCTAssertNil(CampusNotificationDelegate.channel(for: content))
    }
}
