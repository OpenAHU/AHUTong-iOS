import XCTest

@MainActor
final class AnnualReportUITests: XCTestCase {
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
