import XCTest
@testable import AHUTong

final class SessionRefreshCoordinatorTests: XCTestCase {
    func testConcurrentRefreshesShareOneLoginTask() async throws {
        let coordinator = SessionRefreshCoordinator()
        let login = SessionRefreshLoginProbe()

        async let first: Void = coordinator.refresh {
            try await login.perform()
        }
        async let second: Void = coordinator.refresh {
            try await login.perform()
        }
        async let third: Void = coordinator.refresh {
            try await login.perform()
        }
        _ = try await (first, second, third)

        let loginCount = await login.count()
        XCTAssertEqual(loginCount, 1)
    }

    func testFailedRefreshDoesNotCreateAnInfiniteLoop() async {
        let coordinator = SessionRefreshCoordinator()
        let attempts = SessionRefreshAttemptProbe()

        for _ in 0..<2 {
            do {
                try await coordinator.refresh {
                    await attempts.record()
                    throw CampusCoreError.credentialsRejected
                }
                XCTFail("Expected refresh failure")
            } catch {
                XCTAssertEqual(error as? CampusCoreError, .credentialsRejected)
            }
        }

        let attemptCount = await attempts.count()
        XCTAssertEqual(attemptCount, 2)
    }

    func testLateUnauthorizedResponseReusesTheCompletedRefresh() async throws {
        let coordinator = SessionRefreshCoordinator()
        let attempts = SessionRefreshAttemptProbe()
        let revision = await coordinator.revision()

        try await coordinator.refresh(observedRevision: revision) { await attempts.record() }
        try await coordinator.refresh(observedRevision: revision) { await attempts.record() }

        let attemptCount = await attempts.count()
        XCTAssertEqual(attemptCount, 1)
    }

    func testResponseFromOldRevisionCannotOverwriteRenewedCookies() async throws {
        let coordinator = SessionRefreshCoordinator()
        let writes = SessionRefreshAttemptProbe()
        let old = await coordinator.revision()
        try await coordinator.refresh(observedRevision: old) {}
        try await coordinator.updateCookies(scope: .academic, observed: old) { await writes.record() }
        let current = await coordinator.revision()
        try await coordinator.updateCookies(scope: .academic, observed: current) { await writes.record() }
        let count = await writes.count()
        XCTAssertEqual(count, 1)
    }

    func testOldAccountCannotTriggerRefreshAfterSignOut() async {
        let coordinator = SessionRefreshCoordinator()
        let old = await coordinator.revision()
        await coordinator.accountChanged()
        do {
            try await coordinator.refresh(observedRevision: old) { XCTFail("Unexpected login") }
            XCTFail("Expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }

    func testNewRequestCanRefreshAgainAfterACompletedRefresh() async throws {
        let coordinator = SessionRefreshCoordinator()
        let attempts = SessionRefreshAttemptProbe()
        let initialRevision = await coordinator.revision()
        try await coordinator.refresh(observedRevision: initialRevision) { await attempts.record() }

        let currentRevision = await coordinator.revision()
        try await coordinator.refresh(observedRevision: currentRevision) { await attempts.record() }

        let attemptCount = await attempts.count()
        XCTAssertEqual(attemptCount, 2)
    }

    func testDifferentScopesDoNotShareTheSameRefreshTask() async throws {
        let coordinator = SessionRefreshCoordinator()
        let login = SessionRefreshLoginProbe()

        async let academic: Void = coordinator.refresh(scope: .academic) {
            try await login.perform()
        }
        async let campusCard: Void = coordinator.refresh(scope: .campusCard) {
            try await login.perform()
        }
        _ = try await (academic, campusCard)

        let loginCount = await login.count()
        XCTAssertEqual(loginCount, 2)
    }

    func testAutomaticCooldownGrowsAndDoesNotBlockExplicitRetryOrAnotherScope() async throws {
        let clock = MutableTestClock()
        let coordinator = SessionRefreshCoordinator(now: { clock.now() })
        let logins = SessionRefreshAttemptProbe()
        try await SessionRefreshCoordinator.$isPassive.withValue(true) {
            for interval: TimeInterval in [30, 60, 120, 120] {
                do {
                    try await coordinator.refresh {
                        await logins.record()
                        throw URLError(.timedOut)
                    }
                    XCTFail("Missing timeout")
                } catch let error as URLError {
                    XCTAssertEqual(error.code, .timedOut)
                }
                clock.advance(seconds: interval - 1)
                do {
                    try await coordinator.refresh { XCTFail("Premature passive retry") }
                    XCTFail("Missing cooldown")
                } catch let error as CampusCoreError {
                    XCTAssertEqual(error, .sessionRefreshDeferred)
                }
                clock.advance(seconds: 1)
            }
            try await coordinator.refresh(scope: .campusCard) {}
        }
        let attempts = await logins.count()
        XCTAssertEqual(attempts, 4)
        do {
            try await coordinator.refresh { throw URLError(.notConnectedToInternet) }
        } catch is URLError {}
        try await coordinator.refresh { await logins.record() }
        try await SessionRefreshCoordinator.$isPassive.withValue(true) {
            try await coordinator.refresh { await logins.record() }
        }
        let recovered = await logins.count()
        XCTAssertEqual(recovered, 6)
    }

    func testAccountSwitchDoesNotInheritPreviousLoginCooldown() async throws {
        let coordinator = SessionRefreshCoordinator()
        try await SessionRefreshCoordinator.$isPassive.withValue(true) {
            do {
                try await coordinator.refresh { throw CampusWebAuthenticationError.timedOut }
                XCTFail("Expected a recoverable error")
            } catch let error as CampusCoreError {
                XCTAssertEqual(error, .sessionRefreshDeferred)
            }
            await coordinator.accountChanged()
            try await coordinator.refresh {}
        }
    }

    func testCookieCommitsForConcurrentScopesCannotOverwriteEachOther() async throws {
        let coordinator = SessionRefreshCoordinator()
        let writes = SessionRefreshAttemptProbe()
        let academic = await coordinator.revision()
        let card = await coordinator.revision(scope: .campusCard)
        async let first: Void = coordinator.serializeCookieWrite(observed: academic, scope: .academic) {
            try await writes.writeAcrossSuspension()
        }
        async let second: Void = coordinator.serializeCookieWrite(observed: card, scope: .campusCard) {
            try await writes.writeAcrossSuspension()
        }
        _ = try await (first, second)
        let committed = await writes.count()
        XCTAssertEqual(committed, 2)
    }

    func testOnlyGetAndHeadAreAutomaticallyRetryable() {
        XCTAssertTrue(CampusRequestRetryPolicy.automatic(forHTTPMethod: "GET").allowsAutomaticRetry)
        XCTAssertTrue(CampusRequestRetryPolicy.automatic(forHTTPMethod: "head").allowsAutomaticRetry)
        XCTAssertFalse(CampusRequestRetryPolicy.automatic(forHTTPMethod: "POST").allowsAutomaticRetry)
        XCTAssertFalse(CampusRequestRetryPolicy.automatic(forHTTPMethod: "PATCH").allowsAutomaticRetry)
    }
}

private actor SessionRefreshLoginProbe {
    private var loginCount = 0

    func perform() async throws {
        loginCount += 1
        try await Task.sleep(for: .milliseconds(50))
    }

    func count() -> Int { loginCount }
}

private actor SessionRefreshAttemptProbe {
    private var attempts = 0
    func record() { attempts += 1 }
    func writeAcrossSuspension() async throws {
        let previous = attempts
        try await Task.sleep(for: .milliseconds(20))
        attempts = previous + 1
    }
    func count() -> Int { attempts }
}
