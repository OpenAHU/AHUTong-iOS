import XCTest
@testable import AHUTong

final class RefreshAnimationTests: XCTestCase {
    @MainActor
    func testRetryAndToolbarShareOneRequestAndFinishingAnimation() async throws {
        let refresh = ToolbarRefresh()
        var calls = 0
        refresh.start(disabled: true) { XCTFail("Disabled refresh") }
        XCTAssertNil(refresh.animation)
        let finished = expectation(description: "refresh")
        refresh.start(disabled: false) { calls += 1; finished.fulfill() }
        let started = try XCTUnwrap(refresh.animation?.start)
        refresh.start(disabled: false) { calls += 1 }
        XCTAssertTrue(refresh.isRunning)
        await fulfillment(of: [finished], timeout: 1)
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(refresh.animation?.start, started)
        XCTAssertNotNil(refresh.animation?.completion)
        XCTAssertFalse(refresh.isRunning)
    }

    func testImmediateResponseFillsHoldsAndFades() {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        let animation = RefreshAnimation(start: start, completion: start)
        func frame(_ seconds: Double) -> (offset: Double, length: Double, opacity: Double) {
            animation.frame(at: start.addingTimeInterval(seconds), reduceMotion: false)
        }
        XCTAssertEqual(frame(0).length, 0)
        XCTAssertEqual(frame(0.45).length, 0.5, accuracy: 0.01)
        XCTAssertEqual(frame(1).length, 1)
        XCTAssertEqual(frame(1).opacity, 1)
        XCTAssertEqual(frame(1.35).opacity, 0.5, accuracy: 0.01)
        XCTAssertEqual(frame(RefreshAnimation.finishDuration).opacity, 0)
    }

    func testFinishingPreservesTheMovingArcAndSupportsReducedMotion() {
        let start = Date.now
        let response = start.addingTimeInterval(3.8)
        var animation = RefreshAnimation(start: start)
        let running = animation.frame(at: response, reduceMotion: false)
        animation.completion = response
        let finishing = animation.frame(at: response, reduceMotion: false)
        XCTAssertEqual(running.offset, finishing.offset)
        XCTAssertEqual(running.length, finishing.length)
        let reduced = animation.frame(at: response, reduceMotion: true)
        XCTAssertEqual(reduced.offset, 0)
        XCTAssertEqual(reduced.length, 1)
    }
}
