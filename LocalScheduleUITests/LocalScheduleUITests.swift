import XCTest

@MainActor
final class LocalScheduleUITests: XCTestCase {
    private func launch() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SCHEDULE_TEST_ID"] = UUID().uuidString
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["课表"].waitForExistence(timeout: 10))
        return app
    }

    private func capture(_ app: XCUIApplication, _ title: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = title
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testFirstCoursePersistsAndCanBeEdited() {
        let app = launch()
        app.tabBars.buttons["课表"].tap()
        let add = app.buttons["schedule.first"]
        XCTAssertTrue(add.waitForExistence(timeout: 6))
        add.tap()
        let name = app.textFields["course.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Math")
        app.buttons["course.save"].tap()
        let course = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Math'")).firstMatch
        XCTAssertTrue(course.waitForExistence(timeout: 5))
        app.terminate()
        app.launch()
        app.tabBars.buttons["课表"].tap()
        XCTAssertTrue(course.waitForExistence(timeout: 8))
        course.tap()
        app.buttons["编辑"].tap()
        let room = app.textFields["course.room"]
        XCTAssertTrue(room.waitForExistence(timeout: 5))
        room.tap()
        room.typeText("A101")
        app.buttons["course.save"].tap()
        XCTAssertTrue(course.waitForExistence(timeout: 5))
        XCTAssertTrue(course.label.contains("A101"))
    }

    func testSampleWeekNavigationAndWidgetHelp() {
        let app = launch()
        app.tabBars.buttons["课表"].tap()
        let sample = app.buttons["schedule.sample"]
        XCTAssertTrue(sample.waitForExistence(timeout: 6))
        sample.tap()
        let math = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '高等数学'")).firstMatch
        XCTAssertTrue(math.waitForExistence(timeout: 5))
        capture(app, "本周课表")
        app.buttons["schedule.week.2"].tap()
        XCTAssertTrue(app.staticTexts["schedule.date.week.2.day.1"].waitForExistence(timeout: 4))
        app.buttons["schedule.action.回到当前周"].tap()
        app.buttons["schedule.settings"].tap()
        XCTAssertTrue(app.switches["schedule.settings.sunday-first"].waitForExistence(timeout: 5))
        app.buttons["schedule.settings.done"].tap()
        app.tabBars.buttons["主页"].tap()
        XCTAssertTrue(app.staticTexts["screen.home"].waitForExistence(timeout: 5))
        capture(app, "主页")
        app.tabBars.buttons["小工具"].tap()
        app.buttons["添加课表小组件"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "已同步第 1 周")).firstMatch.waitForExistence(timeout: 6))
        app.buttons["完成"].tap()
        app.tabBars.buttons["设置"].tap()
        capture(app, "设置")
        app.buttons["清空本机课表"].tap()
        app.buttons["确认清空"].tap()
        app.tabBars.buttons["课表"].tap()
        XCTAssertTrue(sample.waitForExistence(timeout: 5))
    }

    func testWeatherWaitsForUserAndPhoneBookWorksOffline() {
        let app = launch()
        app.tabBars.buttons["小工具"].tap()
        XCTAssertTrue(app.buttons["天气"].waitForExistence(timeout: 5))
        capture(app, "小工具")
        app.buttons["天气"].tap()
        XCTAssertTrue(app.buttons["weather.hefei"].waitForExistence(timeout: 5))
        capture(app, "天气查询")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["电话本"].tap()
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS '咨询台'")).firstMatch.exists)
    }
}
