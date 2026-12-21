import XCTest
@testable import AHUTong

final class AppUpdateCheckerTests: XCTestCase {
    private let service = NoticeSubscriptions(endpoint: "https://push.example/v1/subscriptions")

    @MainActor
    func testUnconfiguredTestFlightNeverReadsTheWebsite() async throws {
        let transport = UpdateTransportStub(responses: [])
        let monitor = TestFlightUpdateMonitor(transport: transport, service: nil)
        await monitor.check(installed: .init(version: "1.0.0", build: "4"))
        do {
            _ = try await monitor.fetchManifest()
            XCTFail("Missing service should disable update requests")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .unsupportedURL)
        }
        let urls = await transport.urls
        XCTAssertTrue(urls.isEmpty)
    }

    @MainActor
    func testUnconfirmedReleaseClearsDeferredPromptUntilServiceRecovers() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let data = Data(#"{"version":"1.0.0","build":5,"joinCode":"aBC123xy"}"#.utf8)
        let transport = UpdateTransportStub(responses: [(data, 200), (Data(), 503), (data, 200)])
        let monitor = TestFlightUpdateMonitor(transport: transport, defaults: defaults, service: service)
        let current = ReleaseDiagnostics(version: "1.0.0", build: "4")
        await monitor.check(installed: current, now: now)
        XCTAssertNotNil(monitor.available)
        await monitor.check(installed: current, now: now.addingTimeInterval(3600))
        XCTAssertNil(monitor.available)
        await monitor.check(installed: current, now: now.addingTimeInterval(3900))
        XCTAssertEqual(monitor.available?.number, [1,0,0,5])
        let urls = await transport.urls
        XCTAssertEqual(urls, Array(repeating: "https://push.example/v1/testflight.json", count: 3))
    }

    private let installed = InstalledBuild(actionsRun: 147, builtAt: nil)
    private let now = Date(timeIntervalSince1970: 1_793_318_400)

    @MainActor
    func testTestFlightNotifiesOncePerPublishedBuildAcrossLaunches() async throws {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let installed = ReleaseDiagnostics(version: "1.0.9", build: "8")
        func manifest(_ version: String, _ build: Int) -> (Data, Int) {
            (Data(#"{"version":"\#(version)","build":\#(build),"joinCode":"aBC123xy"}"#.utf8), 200)
        }
        let next = manifest("1.0.9", 10)
        let monitor = TestFlightUpdateMonitor(transport: UpdateTransportStub(responses: [next]), defaults: defaults, service: service)
        await monitor.check(installed: installed, now: now)
        let update = try XCTUnwrap(monitor.available)
        XCTAssertEqual(update.destination.absoluteString, "https://testflight.apple.com/join/aBC123xy")
        monitor.markPresented(update)
        XCTAssertNil(monitor.available)

        let transport = UpdateTransportStub(responses: [next, manifest("1.0.10", 1)])
        let reopened = TestFlightUpdateMonitor(transport: transport, defaults: defaults, service: service)
        await reopened.check(installed: installed, now: now)
        XCTAssertNil(reopened.available)
        await reopened.check(installed: installed, now: now.addingTimeInterval(60))
        XCTAssertNil(reopened.available)
        await reopened.check(installed: installed, now: now.addingTimeInterval(3600))
        XCTAssertEqual(reopened.available?.message, "安大通 1.0.10 build 1 已发布。")
    }

    @MainActor
    func testMissingOrBrokenTestFlightManifestUsesShortRetryAndDoesNotLoseNextRelease() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let data = Data(#"{"version":"1.0.0","build":4,"joinCode":"abcdefgh"}"#.utf8)
        let monitor = TestFlightUpdateMonitor(transport: UpdateTransportStub(responses: [
            (Data(), 404), (Data("unavailable".utf8), 200), (data, 200)
        ]), defaults: defaults, service: service)
        let current = ReleaseDiagnostics(version: "1.0.0", build: "3")
        for seconds in [0, 240, 300, 590] {
            await monitor.check(installed: current, now: now.addingTimeInterval(Double(seconds)))
            XCTAssertNil(monitor.available)
        }
        await monitor.check(installed: current, now: now.addingTimeInterval(600))
        XCTAssertEqual(monitor.available?.number, [1, 0, 0, 4])
        XCTAssertNil(defaults.array(forKey: "updates.last-presented-testflight"))
    }

    @MainActor
    func testLateAcknowledgementCannotLowerTestFlightMarker() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let monitor = TestFlightUpdateMonitor(defaults: defaults)
        for build in [6, 4] {
            let data = Data(#"{"version":"1.0.0","build":\#(build),"joinCode":"abcdefgh"}"#.utf8)
            monitor.markPresented(try XCTUnwrap(TestFlightUpdate(data: data, installed: .init(version: "1", build: "3"))))
        }
        XCTAssertEqual(defaults.array(forKey: "updates.last-presented-testflight") as? [Int], [1, 0, 0, 6])
    }

    func testTestFlightIgnoresSameOlderAndInvalidBuilds() {
        let installed = ReleaseDiagnostics(version: "1.0.0", build: "3")
        for json in [
            #"{"version":"1.0.0","build":3,"joinCode":"aBC123xy"}"#,
            #"{"version":"0.9.9","build":99,"joinCode":"aBC123xy"}"#,
            #"{"version":"2..0","build":1,"joinCode":"aBC123xy"}"#,
            #"{"version":"2.0.0","build":0,"joinCode":"aBC123xy"}"#,
            #"{"version":"2.0.0","build":3,"joinCode":"bad/path"}"#,
            #"{"version":"2.0.0","build":3,"joinCode":""}"#,
            "<html>Unavailable</html>"
        ] {
            XCTAssertNil(TestFlightUpdate(data: Data(json.utf8), installed: installed))
        }
    }

    @MainActor
    func testPushRechecksAvailabilityAndSharesTheForegroundMarker() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let body = Data(#"{"version":"1.0.0","build":6,"joinCode":"abcdefgh"}"#.utf8)
        let transport = UpdateTransportStub(responses: Array(repeating: (body, 200), count: 4))
        let monitor = TestFlightUpdateMonitor(transport: transport, defaults: defaults, service: service)
        let installed = ReleaseDiagnostics(version: "1.0.0", build: "5")
        let outdated = try await monitor.resolvePush([1,0,0,7], installed: installed, userTapped: true)
        XCTAssertNil(outdated)
        let next = try await monitor.resolvePush([1,0,0,6], installed: installed, userTapped: false)
        monitor.markPresented(try XCTUnwrap(next))
        let repeated = try await monitor.resolvePush([1,0,0,6], installed: installed, userTapped: false)
        XCTAssertNil(repeated)
        let tapped = try await monitor.resolvePush([1,0,0,6], installed: installed, userTapped: true)
        XCTAssertEqual(tapped?.destination.absoluteString, "https://testflight.apple.com/join/abcdefgh")
    }

    func testSemanticVersionComparison() {
        XCTAssertEqual(AppUpdateChecker.compare("3.2.0", "3.1.9"), .orderedDescending)
        XCTAssertEqual(AppUpdateChecker.compare("3.1.9", "3.1.9"), .orderedSame)
        XCTAssertEqual(AppUpdateChecker.compare("3.1", "3.1.1"), .orderedAscending)
    }

    func testReportsNewGitHubRelease() async throws {
        let transport = UpdateTransportStub(responses: [
            (Data(#"{"tag_name":"v3.2.0","name":"新版","html_url":"https://github.com/OpenAHU/AHUTong-iOS/releases/tag/v3.2.0"}"#.utf8), 200)
        ])
        let result = try await AppUpdateChecker(transport: transport).check(currentVersion: "3.1.9")
        XCTAssertTrue(result.message.contains("v3.2.0"))
        XCTAssertEqual(result.destination?.host, "github.com")
    }

    func testFallsBackToNewerDownloadableActionsBuild() async throws {
        let transport = UpdateTransportStub(responses: [(Data(), 404), runs(), artifacts()])
        let result = try await AppUpdateChecker(transport: transport).check(currentVersion: "1.0.7", installed: installed)
        XCTAssertTrue(result.message.contains("#148"))
        XCTAssertEqual(result.destination?.lastPathComponent, "1480")
    }

    func testSameInstalledBuildDoesNotFetchArtifacts() async throws {
        let transport = UpdateTransportStub(responses: [runs(number: 147)])
        let result = try await AppUpdateChecker(transport: transport).availableActionsUpdate(installed: installed, now: now)
        XCTAssertNil(result)
    }

    func testLocalBuildRejectsEarlierActionsIncludingReruns() async throws {
        let local = InstalledBuild(actionsRun: 0, builtAt: Date(timeIntervalSince1970: 1_800_000_000))
        let result = try await AppUpdateChecker(transport: UpdateTransportStub(responses: [runs()]))
            .availableActionsUpdate(installed: local, now: now)
        XCTAssertNil(result)
    }

    func testFailedWorkflowIsNeverOffered() async throws {
        let result = try await AppUpdateChecker(transport: UpdateTransportStub(responses: [runs(conclusion: "failure")]))
            .availableActionsUpdate(installed: installed, now: now)
        XCTAssertNil(result)
    }

    func testExpiredIPAIsNotOffered() async throws {
        let result = try await AppUpdateChecker(transport: UpdateTransportStub(responses: [runs(), artifacts(expired: true)]))
            .availableActionsUpdate(installed: installed, now: now)
        XCTAssertNil(result)
    }

    func testDebugSymbolsAloneAreNotAnIPAUpdate() async throws {
        let result = try await AppUpdateChecker(transport: UpdateTransportStub(responses: [runs(), artifacts(name: "AHUTong-dSYMs-148")]))
            .availableActionsUpdate(installed: installed, now: now)
        XCTAssertNil(result)
    }

    @MainActor
    func testPromptMarkerPersistsAndOnlyANewerRunPromptsAgain() async {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let first = AppUpdateMonitor(checker: AppUpdateChecker(transport: UpdateTransportStub(responses: [runs(), artifacts()])), defaults: defaults)
        await first.check(installed: installed, now: now)
        guard let candidate = first.available else { return XCTFail("Missing first update") }
        first.markPresented(candidate)
        let relaunched = AppUpdateMonitor(checker: AppUpdateChecker(transport: UpdateTransportStub(responses: [runs(), artifacts(), runs(number: 149), artifacts(name: "AHUTong-unsigned-ipa-149")])), defaults: defaults)
        await relaunched.check(installed: installed, now: now)
        XCTAssertNil(relaunched.available)
        await relaunched.check(installed: installed, now: now.addingTimeInterval(3_600))
        XCTAssertEqual(relaunched.available?.runNumber, 149)
    }

    @MainActor
    func testAutomaticFailureDoesNotConsumePromptAndChecksAreThrottled() async {
        let monitor = AppUpdateMonitor(checker: AppUpdateChecker(transport: UpdateTransportStub(responses: [(Data(), 503), runs(), artifacts()])), defaults: UserDefaults(suiteName: UUID().uuidString)!)
        await monitor.check(installed: installed, now: now)
        await monitor.check(installed: installed, now: now.addingTimeInterval(60))
        XCTAssertNil(monitor.available)
        await monitor.check(installed: installed, now: now.addingTimeInterval(3_600))
        XCTAssertEqual(monitor.available?.runNumber, 148)
    }

    @MainActor
    func testDeferredPresentationDoesNotConsumePrompt() async {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let first = AppUpdateMonitor(checker: AppUpdateChecker(transport: UpdateTransportStub(responses: [runs(), artifacts()])), defaults: defaults)
        await first.check(installed: installed, now: now)
        let second = AppUpdateMonitor(checker: AppUpdateChecker(transport: UpdateTransportStub(responses: [runs(), artifacts()])), defaults: defaults)
        await second.check(installed: installed, now: now)
        XCTAssertEqual(second.available?.runNumber, first.available?.runNumber)
        XCTAssertNotNil(second.available)
    }

    private func runs(number: Int = 148, conclusion: String = "success") -> (Data, Int) {
        (Data("""
        {"workflow_runs":[{"id":1480,"run_number":\(number),"conclusion":"\(conclusion)","created_at":"2026-10-30T01:00:00Z"}]}
        """.utf8), 200)
    }
    private func artifacts(name: String = "AHUTong-unsigned-ipa-148", expired: Bool = false) -> (Data, Int) {
        (Data("""
        {"artifacts":[{"name":"\(name)","expired":\(expired),"size_in_bytes":6000000,"expires_at":"2099-01-01T00:00:00Z"}]}
        """.utf8), 200)
    }
}

private actor UpdateTransportStub: NetworkTransport {
    private(set) var urls: [String] = []
    private var responses: [(Data, Int)]
    init(responses: [(Data, Int)]) { self.responses = responses }
    func data(for request: URLRequest) throws -> (Data, HTTPURLResponse) {
        urls.append(request.url!.absoluteString)
        guard !responses.isEmpty else { throw URLError(.badServerResponse) }
        let value = responses.removeFirst()
        return (value.0, HTTPURLResponse(url: request.url!, statusCode: value.1, httpVersion: nil, headerFields: nil)!)
    }
}
