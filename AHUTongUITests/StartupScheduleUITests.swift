import XCTest

final class StartupScheduleUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    @MainActor
    func testLaunchPerformance() {
        let app = XCUIApplication()
        app.launchEnvironment["AHUTONG_CI_DISABLE_LIVE_PAYMENT"] = "1"
        app.launchArguments = ["--demo-consent", "--demo-session"]
        let options = XCTMeasureOptions()
        options.iterationCount = 5
        // Time the same user-visible milestone on each run. XCUIApplication.launch()
        // alone can return before the first useful screen or lose a simulator signpost.
        options.invocationOptions = [.manuallyStart, .manuallyStop]
        measure(metrics: [XCTClockMetric()], options: options) {
            app.terminate()
            startMeasuring()
            app.launch()
            let title = app.staticTexts["screen.home"]
            let home = title.exists || title.waitForExistence(timeout: 8)
            let schedule = app.tabBars.buttons["课表"]
            let ready = schedule.isHittable || schedule.wait(for: \.isHittable, toEqual: true, timeout: 5)
            stopMeasuring()
            XCTAssertTrue(home)
            XCTAssertTrue(ready)
        }
    }

    @MainActor
    func testScheduleHeaderStaysFixedWhileCoursesScroll() {
        let app = XCUIApplication()
        app.launchEnvironment["AHUTONG_CI_DISABLE_LIVE_PAYMENT"] = "1"
        app.launchArguments = ["--demo-consent", "--demo-session", "-schedule.preview-next", "NO", "-schedule.show-all", "NO"]
        app.launch()
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 8))
        app.tabBars.buttons["课表"].tap()
        let settings = app.buttons["schedule.settings"]
        let week = app.buttons["schedule.week.2"]
        XCTAssertTrue(settings.waitForExistence(timeout: 4))
        let settingsY = settings.frame.midY
        let weekY = week.frame.midY
        let date = app.staticTexts["schedule.date.week.1.day.1"]
        XCTAssertTrue(date.waitForExistence(timeout: 4))
        let dateY = date.frame.midY
        let scroll = app.scrollViews["schedule.scroll"]
        scroll.swipeUp()
        XCTAssertLessThan(date.frame.midY, dateY - 30)
        XCTAssertEqual(settings.frame.midY, settingsY, accuracy: 1)
        XCTAssertEqual(week.frame.midY, weekY, accuracy: 1)
        scroll.swipeDown()
        XCTAssertEqual(settings.frame.midY, settingsY, accuracy: 1)
        week.tap()
        XCTAssertTrue(app.staticTexts["schedule.date.week.2.day.1"].waitForExistence(timeout: 4))
        settings.tap()
        XCTAssertTrue(app.switches["schedule.settings.sunday-first"].waitForExistence(timeout: 4))
    }

    @MainActor
    func testSlowValidationDoesNotKeepSplashVisible() {
        let app = XCUIApplication()
        app.launchEnvironment["AHUTONG_CI_DISABLE_LIVE_PAYMENT"] = "1"
        app.launchArguments = ["--demo-consent", "--demo-session", "--demo-slow-session-validation"]
        app.launch()
        XCTAssertTrue(app.staticTexts["screen.home"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.otherElements["splash.android-parity"].exists)
        XCTAssertTrue(app.tabBars.firstMatch.exists)
    }

    @MainActor
    func testSelectedWeekSurvivesTabReentry() {
        let app = XCUIApplication()
        app.launchEnvironment["AHUTONG_CI_DISABLE_LIVE_PAYMENT"] = "1"
        app.launchArguments = ["--demo-consent", "--demo-session", "-schedule.preview-next", "NO", "-schedule.show-all", "NO"]
        app.launch()
        XCTAssertTrue(app.staticTexts["screen.home"].waitForExistence(timeout: 5))
        app.tabBars.buttons["课表"].tap()
        let secondWeek = app.buttons["schedule.week.2"]
        XCTAssertTrue(secondWeek.waitForExistence(timeout: 4))
        secondWeek.tap()
        XCTAssertTrue(secondWeek.isSelected)
        app.tabBars.buttons["设置"].tap()
        XCTAssertTrue(app.buttons["settings.preferences"].waitForExistence(timeout: 4))
        app.tabBars.buttons["课表"].tap()
        XCTAssertTrue(app.staticTexts["schedule.date.week.2.day.1"].waitForExistence(timeout: 4))
        XCTAssertTrue(secondWeek.isSelected)
        XCTAssertTrue(app.staticTexts["schedule.date.week.2.day.1"].exists)
        app.buttons["回到当前周"].tap()
        XCTAssertTrue(app.buttons["schedule.week.1"].isSelected)
    }

    @MainActor
    func testScheduleWeekSelectionUpdatesMatchingMondayDate() throws {
        let app = XCUIApplication()
        app.launchEnvironment["AHUTONG_CI_DISABLE_LIVE_PAYMENT"] = "1"
        // A preceding settings test can leave next-semester preview enabled.
        // This test needs the current semester's known date anchor.
        app.launchArguments = ["--demo-consent", "--demo-session", "-schedule.preview-next", "NO"]
        app.launch()
        XCTAssertTrue(app.staticTexts["screen.home"].waitForExistence(timeout: 5))
        app.tabBars.buttons["课表"].tap()
        let firstMonday = app.staticTexts["schedule.date.week.1.day.1"]
        XCTAssertTrue(firstMonday.waitForExistence(timeout: 4))
        let originalDate = firstMonday.label
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "MM-dd"
        let monday = try XCTUnwrap(formatter.date(from: originalDate))
        app.buttons["schedule.week.2"].tap()
        let nextMonday = app.staticTexts["schedule.date.week.2.day.1"]
        XCTAssertTrue(nextMonday.waitForExistence(timeout: 4))
        XCTAssertEqual(nextMonday.label, formatter.string(from: monday.addingTimeInterval(7 * 86400)))
        app.buttons["回到当前周"].tap()
        XCTAssertTrue(firstMonday.waitForExistence(timeout: 4))
        XCTAssertEqual(firstMonday.label, originalDate)
    }
}
