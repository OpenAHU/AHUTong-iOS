import XCTest
import UserNotifications
@testable import AHUTong

private actor SubscriptionRecorder: NetworkTransport {
    var requests = [URLRequest]()
    private var failures: Int

    private let status: Int
    init(failures: Int = 0, status: Int = 204) {
        self.failures = failures
        self.status = status
    }
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        if failures > 0 {
            failures -= 1
            throw URLError(.notConnectedToInternet)
        }
        return (Data(), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

final class CampusSubscriptionTests: XCTestCase {
    @MainActor
    func testPendingOptOutBacksOffAndRecoversWithoutRegisteringAgain() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let endpoint = "https://push.example/v1/subscriptions"
        defaults.set(true, forKey: "campus-notices.pending-delete")
        defaults.set([String](), forKey: "campus-notices.subscriptions")
        let store = InMemorySecureStore()
        try await store.set(Data("fixture".utf8), forAccount: endpoint)
        let recorder = SubscriptionRecorder(failures: 2)
        let api = try XCTUnwrap(NoticeSubscriptions(endpoint: endpoint, secure: store, transport: recorder))
        var delays = [Int]()
        let push = CampusPush(subscriptions: api, store: defaults, waitToRetry: { seconds in
            delays.append(seconds)
            return true
        })
        push.restore(allowed: false)
        for _ in 0..<100 where defaults.bool(forKey: "campus-notices.pending-delete") {
            try await Task.sleep(for: .milliseconds(10))
        }
        let requests = await recorder.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["DELETE", "DELETE", "DELETE"])
        XCTAssertEqual(delays, [15, 30])
        XCTAssertFalse(defaults.bool(forKey: "campus-notices.pending-delete"))
        XCTAssertFalse(push.enabled)
        XCTAssertFalse(push.updating)
        XCTAssertFalse(push.needsRetry)
        XCTAssertFalse(push.accepts(.notice(.campus, nil)))
    }

    @MainActor
    func testOfflineRegistrationRetriesWithTheSameTokenAndLatestSelection() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["academic", "campus"], forKey: "campus-notices.subscriptions")
        let recorder = SubscriptionRecorder(failures: 1)
        let api = try XCTUnwrap(NoticeSubscriptions(endpoint: "https://push.example/v1/subscriptions",
                                                    secure: InMemorySecureStore(), transport: recorder))
        var registrations = 0
        let push = CampusPush(subscriptions: api, store: defaults, register: { registrations += 1 }, waitToRetry: { _ in false })
        push.restore(allowed: true)
        push.received(Data([0x01, 0x02]))
        for _ in 0..<100 where push.updating { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(push.needsRetry)
        var selection = push.selection
        selection[.academic] = false
        push.changeSelection(selection)
        for _ in 0..<100 where push.updating { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(push.needsRetry)
        XCTAssertEqual(registrations, 1)
        let requests = await recorder.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["PUT", "PUT"])
        XCTAssertEqual(Set(requests.compactMap { $0.value(forHTTPHeaderField: "Authorization") }).count, 1)
        let body = try XCTUnwrap(requests.last?.httpBody)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(payload["channels"] as? [String], ["campus"])
        XCTAssertEqual(payload["deviceToken"] as? String, "0102")
    }

    func testPlaceholderHTTP200CannotAcknowledgeRegistrationOrDiscardTheUnsubscribeCredential() async throws {
        let endpoint = "https://push.example/v1/subscriptions"
        let store = InMemorySecureStore()
        let api = try XCTUnwrap(NoticeSubscriptions(endpoint: endpoint, secure: store,
                                                    transport: SubscriptionRecorder(status: 200)))
        for channels: Set<NoticeChannel> in [[.campus], []] {
            do {
                try await api.sync(channels, token: channels.isEmpty ? nil : Data([1]))
                XCTFail("Expected an explicit 204 from the subscription service")
            } catch let error as NetworkError {
                XCTAssertEqual(error, .unacceptableStatusCode(200))
            }
        }
        let credential = try await store.data(forAccount: endpoint)
        XCTAssertNotNil(credential)
    }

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

    @MainActor
    func testUndergraduateOptInSurvivesRelaunchAndDoesNotChangeGraduateChoice() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let api = try XCTUnwrap(NoticeSubscriptions(endpoint: "https://push.example/v1/subscriptions",
                                                   secure: InMemorySecureStore(), transport: SubscriptionRecorder()))
        let push = CampusPush(subscriptions: api, store: defaults)
        push.restore(allowed: true)
        XCTAssertEqual(push.selection.campuses, [.academic, .campus])
        push.restore(allowed: true, postgraduate: true)
        XCTAssertTrue(push.selection[.graduate])
        var graduate = push.selection
        graduate[.graduate] = false
        push.changeSelection(graduate)
        push.restore(allowed: true)
        var undergraduate = push.selection
        undergraduate[.graduate] = true
        push.changeSelection(undergraduate)
        XCTAssertFalse(push.enabled)
        XCTAssertFalse(push.accepts(.notice(.graduate, nil)))

        let relaunched = CampusPush(subscriptions: api, store: defaults)
        relaunched.restore(allowed: true)
        XCTAssertTrue(relaunched.selection[.graduate])
        relaunched.restore(allowed: true, postgraduate: true)
        XCTAssertFalse(relaunched.selection[.graduate])
        relaunched.restore(allowed: true)
        undergraduate[.graduate] = false
        relaunched.changeSelection(undergraduate)
        relaunched.restore(allowed: true)
        XCTAssertFalse(relaunched.selection[.graduate])
    }

    @MainActor
    func testLegacyGraduateDefaultRequiresExplicitUndergraduateOptInForDelivery() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["academic", "campus", "graduate"], forKey: "push.preferences")
        defaults.set([String](), forKey: "campus-notices.subscriptions")
        let recorder = SubscriptionRecorder()
        let api = try XCTUnwrap(NoticeSubscriptions(endpoint: "https://push.example/v1/subscriptions",
                                                   secure: InMemorySecureStore(), transport: recorder))
        let push = CampusPush(subscriptions: api, store: defaults)
        push.restore(allowed: true)
        XCTAssertFalse(push.selection[.graduate])
        var choice = push.selection
        choice[.academic] = false
        push.changeSelection(choice)
        push.restore(allowed: true, postgraduate: true)
        XCTAssertEqual(push.selection.campuses, [.campus, .graduate])
        push.restore(allowed: true)
        choice[.graduate] = true
        push.changeSelection(choice)
        push.restore(allowed: true)
        try await api.sync(push.selection.campuses, token: Data([1, 2]))
        let requests = await recorder.requests
        XCTAssertEqual(requests.count, 1)
        let body = try XCTUnwrap(requests.first?.httpBody)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(payload["channels"] as? [String], ["campus", "graduate"])
    }

    @MainActor
    func testOptOutFailureKeepsLocalSwitchOffDuringSilentRetry() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let endpoint = "https://push.example/v1/subscriptions"
        defaults.set(true, forKey: "campus-notices.pending-delete")
        let store = InMemorySecureStore()
        try await store.set(Data("fixture".utf8), forAccount: endpoint)
        let recorder = SubscriptionRecorder(failures: 1)
        let api = try XCTUnwrap(NoticeSubscriptions(endpoint: endpoint, secure: store, transport: recorder))
        let push = CampusPush(subscriptions: api, store: defaults, waitToRetry: { _ in false })
        push.restore(allowed: true)
        XCTAssertTrue(push.updating)
        var choice = push.selection
        choice[.graduate] = true
        push.changeSelection(choice)
        XCTAssertTrue(push.selection[.graduate])
        for _ in 0..<100 where push.updating { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(push.enabled)
        XCTAssertTrue(defaults.bool(forKey: "campus-notices.pending-delete"))
        XCTAssertTrue(push.needsRetry)
        push.synchronize()
        for _ in 0..<100 where push.updating { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(push.needsRetry)
        XCTAssertFalse(push.enabled)
        XCTAssertTrue(push.selection[.graduate])
        XCTAssertFalse(defaults.bool(forKey: "campus-notices.pending-delete"))
        let requests = await recorder.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["DELETE", "DELETE"])
    }

    @MainActor
    func testRetiredUpdateOnlySubscriptionIsRemovedWithoutReenrolling() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["testflight"], forKey: "campus-notices.subscriptions")
        let endpoint = "https://push.example/v1/subscriptions"
        let secure = InMemorySecureStore()
        try await secure.set(Data("fixture".utf8), forAccount: endpoint)
        let recorder = SubscriptionRecorder()
        let api = try XCTUnwrap(NoticeSubscriptions(endpoint: endpoint, secure: secure, transport: recorder))
        let push = CampusPush(subscriptions: api, store: defaults, register: { XCTFail("No campus channels") })
        push.restore(allowed: true)
        for _ in 0..<100 where push.updating { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(push.enabled)
        XCTAssertFalse(push.needsRetry)
        let requests = await recorder.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["DELETE"])
        XCTAssertEqual(defaults.stringArray(forKey: "push.preferences"), ["testflight"])
    }

    @MainActor
    func testTestFlightToggleIsLocalEvenWithActiveCampusNotifications() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["campus"], forKey: "campus-notices.subscriptions")
        let recorder = SubscriptionRecorder()
        let api = try XCTUnwrap(NoticeSubscriptions(endpoint: "https://push.example/v1/subscriptions",
                                                    secure: InMemorySecureStore(), transport: recorder))
        let push = CampusPush(subscriptions: api, store: defaults, register: {})
        push.restore(allowed: true)
        push.received(Data([1, 2]))
        for _ in 0..<100 where push.updating { try await Task.sleep(for: .milliseconds(10)) }
        var choice = push.selection
        choice.updates = true
        push.changeSelection(choice)
        XCTAssertFalse(push.updating)
        XCTAssertEqual(defaults.stringArray(forKey: "push.preferences"), ["campus", "testflight"])
        XCTAssertEqual(defaults.stringArray(forKey: "campus-notices.subscriptions"), ["campus"])
        let requests = await recorder.requests
        XCTAssertEqual(requests.count, 1)
        let body = try XCTUnwrap(requests.first?.httpBody)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String:Any])
        XCTAssertEqual(Set(payload.keys), ["channels", "deviceToken"])
        XCTAssertEqual(payload["channels"] as? [String], ["campus"])
    }

    func testIgnoreRetiredTestFlightNotifications() {
        let content = UNMutableNotificationContent()
        content.categoryIdentifier = "ahu.testflight"
        content.userInfo = ["version":"1.0.0", "build": 6, "url":"https://example.org/"]
        XCTAssertNil(PushDestination(content))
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
        for invalid in ["", "https://openahu.org/v1/subscriptions", "https://www.openahu.org/ahutong/testflight.json",
                        "https://openahu.org./v1/subscriptions", "https://example.org/not-a-service", "http://example.org/path", "https://me@example.org/path", "https://example.org/?id=0", "$(ENDPOINT)"] {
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
