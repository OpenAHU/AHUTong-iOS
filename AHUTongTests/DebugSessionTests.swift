import XCTest
import QuartzCore
import UserNotifications
@testable import AHUTong

#if DEBUG || AHUTONG_ALPHA
final class DebugSessionTests: XCTestCase {
    func testTenContiguousTapsOpenOnceAndIdleGapResetsSequence() {
        var taps = VersionTapSequence()
        for i in 0..<9 { XCTAssertFalse(taps.register(at: Double(i) / 5)) }
        XCTAssertFalse(taps.register(at: 4))
        for i in 1...8 { XCTAssertFalse(taps.register(at: 4 + Double(i) / 5)) }
        XCTAssertTrue(taps.register(at: 6))
        XCTAssertEqual(taps.remaining, 10)
        XCTAssertFalse(taps.register(at: 6.2))
    }

    func testProMotionOptInAndMeterRespectScreenCapability() {
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "CADisableMinimumFrameDurationOnPhone") as? Bool, true)
        XCTAssertEqual(FrameRateSample.requestedRange(maximumFPS: 60), .default)
        let range = FrameRateSample.requestedRange(maximumFPS: 120)
        XCTAssertLessThan(range.minimum, 60)
        XCTAssertEqual(range.maximum, 120)
        XCTAssertEqual(range.preferred, 120)
    }

    func testFrameRateMeasuresElapsedTimeAndDropsInactiveIntervals() {
        var sample = FrameRateSample()
        XCTAssertNil(sample.record(at: 0))
        for tick in 1..<60 { XCTAssertNil(sample.record(at: Double(tick) / 120)) }
        XCTAssertEqual(sample.record(at: 0.5), 120)
        XCTAssertNil(sample.record(at: 5))
        for tick in 1..<30 { XCTAssertNil(sample.record(at: 5 + Double(tick) / 60)) }
        XCTAssertEqual(sample.record(at: 5.5), 60)
    }

    @MainActor
    func testSimulatedNotificationIsLocalAndLeavesRealUpdateMarkerAlone() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let update = try XCTUnwrap(TestFlightUpdate.preview(installed: .init(version: "1.0.0", build: "3")))
        XCTAssertEqual(update.number, [1, 0, 0, 4])
        let request = DebugSession.request(for: update)
        XCTAssertEqual(request.identifier, DebugSession.notificationID)
        XCTAssertTrue(request.content.body.contains("【模拟】"))
        XCTAssertEqual((request.trigger as? UNTimeIntervalNotificationTrigger)?.timeInterval, 5)
        XCTAssertEqual(request.trigger?.repeats, false)
        let monitor = TestFlightUpdateMonitor(defaults: defaults)
        monitor.markPresented(update)
        XCTAssertNil(defaults.object(forKey: "updates.last-presented-testflight"))
    }

    @MainActor
    func testGraduateSampleKeepsAnIndependentIdentityAndProvidesCustomHours() throws {
        let sample = GraduateSample(week: 8)
        let model = AppModel(graduatePreview: sample)
        XCTAssertEqual(model.sessionState, .authenticated(GraduateSample.user))
        XCTAssertTrue(model.isPostgraduate)
        XCTAssertTrue(model.scheduleStore is InMemoryDataStore)
        XCTAssertEqual(try sample.grades().grades.first?.semesterName, "第2学期")
        XCTAssertEqual(sample.page(status: 2, page: 1).totalCount, 1)
        XCTAssertEqual(sample.schedule().first?.startMinute, 490)
        XCTAssertFalse(ToolItem.exam.isAvailable(postgraduate: model.isPostgraduate))
    }

    func testPreviewClockChangesCurrentLessonOnlyWithinTheSample() {
        let morning = GraduateSample(week: 8)
        let duringClass = GraduateSample(week: 8, clock: GraduateSample.morning.addingTimeInterval(20 * 60))
        let courses = GraduateSample.courses.filter { $0.weekday == 1 }
        XCTAssertEqual(HomeCourseSummary.make(courses: courses, now: morning.date, calendar: ScheduleCalendar.campus).title, "下节课是")
        XCTAssertEqual(HomeCourseSummary.make(courses: courses, now: duringClass.date, calendar: ScheduleCalendar.campus).title, "正在上课")
    }

    func testGraduateSampleContainsOnlySupportedSources() {
        let sample = GraduateSample(week: 8)
        let report = sample.report()
        XCTAssertNil(report.exam)
        XCTAssertNotNil(report.attendance)
        XCTAssertNotNil(report.timetable)
        XCTAssertEqual(report.bill?.expenseCount, 40)
        XCTAssertTrue(report.hasData)
        XCTAssertTrue(report.missingSources.isEmpty)
    }
}
#endif
