import XCTest

@MainActor
final class AnnualReportUITests: XCTestCase {
    func testGraduateCanEnterPartialReportWithoutExamOrBindingPrompt() {
        let app = XCUIApplication()
        app.launchArguments = ["--demo-session", "--demo-consent", "--demo-annual", "--demo-graduate"]
        app.launch()
        let entry = app.buttons["home.annual"]
        XCTAssertTrue(entry.waitForExistence(timeout: 8))
        entry.tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "能确认教学周")).firstMatch.waitForExistence(timeout: 4))
        alert.buttons["进入"].tap()
        XCTAssertTrue(app.staticTexts["全年支出"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.staticTexts["考试"].exists)
        XCTAssertFalse(app.buttons["教务"].exists)
        app.buttons["annual.close"].tap()
        XCTAssertTrue(entry.waitForExistence(timeout: 4))
    }

    func testSlowAcademicServiceLetsStudentOpenCompletedBills() {
        let app = XCUIApplication()
        app.launchArguments = ["--demo-session", "--demo-consent", "--demo-annual", "--demo-annual-slow"]
        app.launch()
        let entry = app.buttons["home.annual"]
        XCTAssertTrue(entry.waitForExistence(timeout: 8))
        entry.tap()
        app.alerts.firstMatch.buttons["进入"].tap()
        let early = app.buttons["annual.show-partial"]
        XCTAssertTrue(early.waitForExistence(timeout: 10))
        early.tap()
        XCTAssertTrue(app.staticTexts["全年支出"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["暂未获取"].exists)
        XCTAssertFalse(early.exists)
        app.buttons["annual.close"].tap()
        XCTAssertTrue(entry.waitForExistence(timeout: 4))
    }

    func testHomeEntryRequiresConsentAndSupportsClosingSummary() {
        let app = XCUIApplication()
        app.launchArguments = ["--demo-session", "--demo-consent", "--demo-annual"]
        app.launch()
        let entry = app.buttons["home.annual"]
        XCTAssertTrue(entry.waitForExistence(timeout: 8))
        entry.tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 3))
        alert.buttons["取消"].tap()
        XCTAssertFalse(app.buttons["annual.close"].exists)
        entry.tap()
        alert.buttons["进入"].tap()
        XCTAssertTrue(app.staticTexts["全年支出"].waitForExistence(timeout: 6))
        app.buttons["annual.close"].tap()
        XCTAssertTrue(entry.waitForExistence(timeout: 3))
    }
}
