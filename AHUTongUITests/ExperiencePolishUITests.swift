import XCTest

@MainActor
final class ExperiencePolishUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    private func launch(additionalArguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["AHUTONG_CI_DISABLE_LIVE_PAYMENT"] = "1"
        let keepsSession = ProcessInfo.processInfo.environment["AHUTONG_UI_RETAIN_SESSION"] == "1"
        app.launchArguments = keepsSession ? additionalArguments
            : ["--demo-consent", "--demo-session", "-schedule.preview-next", "NO"] + additionalArguments
        app.launch()
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 8))
        return app
    }

    func testWidgetInstallationGuideCanBeReadAndDismissed() {
        // This in-memory demo session never logs in, logs out, or writes Keychain.
        let app = launch(additionalArguments: ["--demo-session", "--demo-background", "-appearance.mode", "dark"])
        app.tabBars.buttons["小工具"].tap()
        let add = app.buttons["tools.widget-add"]
        for _ in 0..<5 {
            if add.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(add.isHittable)
        add.tap()
        let done = app.buttons["tools.widget-guide.done"]
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["添加课表小组件"].exists)
        capture(app, "widget-guide-sheet")
        app.swipeUp()
        let copy = app.buttons["tools.widget-guide.copy"]
        for _ in 0..<3 where !copy.isHittable { app.swipeUp() }
        XCTAssertTrue(copy.isHittable)
        copy.tap()
        let message = app.staticTexts["tools.widget-guide.copy-result"]
        XCTAssertTrue(message.waitForExistence(timeout: 3))
        XCTAssertTrue(message.label.contains("已复制"))
        let share = app.buttons["tools.widget-guide.share-check"]
        for _ in 0..<3 {
            if share.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(share.isHittable)
        share.tap()
        XCTAssertTrue(app.otherElements["ActivityListView"].waitForExistence(timeout: 5))
        app.swipeDown()
        capture(app, "widget-installation-guide")
        // The share dismissal can also resize the parent sheet. Resolve its
        // current navigation bar instead of reusing the earlier button frame.
        let guideBar = app.navigationBars["课表小组件"]
        guideBar.buttons["tools.widget-guide.done"].tap()
        XCTAssertTrue(guideBar.waitForNonExistence(timeout: 3))
        app.revealTool("tools.widget-add").tap()
        let sync = app.buttons["tools.widget-guide.sync"]
        for _ in 0..<3 where !sync.isHittable { app.swipeUp() }
        XCTAssertTrue(sync.isHittable)
        sync.tap()
        XCTAssertTrue(app.buttons["schedule.settings"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.tabBars.buttons["课表"].isSelected)
        capture(app, "widget-guide-opened-schedule-sync")
    }

    func testSharedScheduleCanBeImportedAndHidden() {
        let app = launch(additionalArguments: ["--demo-session", "-schedule.show-all", "NO", "-schedule.sunday-first", "NO"])
        app.tabBars.buttons["课表"].tap()
        let settings = app.buttons["schedule.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        let sharing = app.buttons["schedule.settings.share"]
        XCTAssertTrue(sharing.waitForExistence(timeout: 4))
        sharing.tap()
        let input = app.textFields["schedule.share.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        input.typeText("DEMO2026")
        app.buttons["schedule.share.receive"].tap()
        let partner = app.buttons["schedule.course.shared:0"]
        let own = app.buttons["schedule.course.demo-1"]
        XCTAssertTrue(partner.waitForExistence(timeout: 5))
        XCTAssertTrue(own.exists)
        capture(app, "shared-timetable")
        XCTAssertFalse(app.segmentedControls.buttons["对方"].exists)
        func select(_ name: String) {
            settings.tap()
            sharing.tap()
            let picker = app.buttons["schedule.share.mode"]
            XCTAssertTrue(picker.waitForExistence(timeout: 4))
            picker.tap()
            app.buttons[name].firstMatch.tap()
            app.buttons["schedule.share.done"].tap()
        }
        select("对方")
        XCTAssertTrue(own.waitForNonExistence(timeout: 3))
        XCTAssertTrue(partner.exists)
        select("我的")
        XCTAssertTrue(own.waitForExistence(timeout: 3))
        XCTAssertTrue(partner.waitForNonExistence(timeout: 3))
    }

    func testHomeRefreshPreservesCourseStatusAndNavigation() {
        let app = launch()
        let title = app.staticTexts["screen.home"]
        let label = title.label
        app.scrollViews.firstMatch.swipeDown()
        XCTAssertTrue(title.waitForExistence(timeout: 3))
        XCTAssertEqual(title.label, label)
        title.tap()
        XCTAssertTrue(app.buttons["schedule.settings"].waitForExistence(timeout: 4))
        app.tabBars.buttons["设置"].tap()
        XCTAssertTrue(app.buttons["settings.preferences"].waitForExistence(timeout: 4))
        app.tabBars.buttons["小工具"].tap()
        XCTAssertTrue(app.searchFields["搜索小工具"].waitForExistence(timeout: 4))
        app.tabBars.buttons["主页"].tap()
        XCTAssertTrue(title.waitForExistence(timeout: 4))
    }

    func testHomeRefreshWithoutCoursesRemainsInteractive() {
        let app = launch(additionalArguments: ["--demo-state=empty"])
        let title = app.staticTexts["screen.home"]
        let label = title.label
        app.scrollViews.firstMatch.swipeDown()
        XCTAssertTrue(title.waitForExistence(timeout: 3))
        XCTAssertEqual(title.label, label)
        app.tabBars.buttons["小工具"].tap()
        XCTAssertTrue(app.searchFields["搜索小工具"].waitForExistence(timeout: 4))
        app.tabBars.buttons["主页"].tap()
        title.tap()
        XCTAssertTrue(app.buttons["schedule.settings"].waitForExistence(timeout: 4))
    }

    func testSettingsTabReturnsToRootAfterLeavingDetailViaShortcut() {
        let app = launch()
        app.tabBars.buttons["设置"].tap()
        app.buttons["settings.preferences"].tap()
        XCTAssertTrue(app.switches["preferences.privacy-consent"].waitForExistence(timeout: 4))
        // A shortcut leaves the detail through a different tab. Returning to
        // settings must still show its root, with the original container alive.
        app.open(URL(string: "ahutong://schedule")!)
        XCTAssertTrue(app.buttons["回到当前周"].waitForExistence(timeout: 4))
        app.tabBars.buttons["设置"].tap()
        XCTAssertTrue(app.buttons["settings.account-login"].waitForExistence(timeout: 4))
        app.tabBars.buttons["设置"].tap()
        XCTAssertTrue(app.buttons["settings.account-login"].waitForExistence(timeout: 4))
        capture(app, "settings-tab-root")
    }

    func testWeekIndicatorsAreCirclesForSingleAndDoubleDigits() {
        let app = launch()
        app.tabBars.buttons["课表"].tap()
        let first = app.buttons["schedule.week.1"]
        XCTAssertTrue(first.waitForExistence(timeout: 4))
        XCTAssertEqual(first.frame.width, first.frame.height, accuracy: 1)
        capture(app, "schedule-circle-week-1")
        let tenth = app.buttons["schedule.week.10"]
        // Advance through visible weeks instead of assuming week 5 fits initially.
        for week in 2...10 {
            let indicator = app.buttons["schedule.week.\(week)"]
            XCTAssertTrue(indicator.isHittable)
            indicator.tap()
        }
        XCTAssertTrue(tenth.isSelected)
        XCTAssertEqual(tenth.frame.width, tenth.frame.height, accuracy: 1)
        capture(app, "schedule-circle-week-10")
    }

    func testGlassWeeksSnapAfterPartialScroll() {
        let app = launch(additionalArguments: ["--demo-background", "-appearance.componentOptimization", "YES", "-appearance.mode", "dark"])
        defer { app.terminate() }
        app.tabBars.buttons["课表"].tap()
        let first = app.buttons["schedule.week.1"]
        let fourth = app.buttons["schedule.week.4"]
        XCTAssertTrue(fourth.waitForExistence(timeout: 5))
        let left = first.frame.minX
        let width = first.frame.width
        let right = fourth.frame.maxX
        // Move the selected two-digit week to the trailing edge, as in a partial drag.
        for week in 4...15 {
            let next = app.buttons["schedule.week.\(week)"]
            XCTAssertTrue(next.wait(for: \.isHittable, toEqual: true, timeout: 3))
            next.tap()
        }
        let selected = app.buttons["schedule.week.15"]
        XCTAssertTrue(selected.isSelected)
        let start = selected.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.08, thenDragTo: start.withOffset(CGVector(dx: 40, dy: 0)),
                    withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertTrue(selected.isSelected)
        XCTAssertGreaterThanOrEqual(selected.frame.minX, left - 1)
        XCTAssertEqual(selected.frame.maxX, right, accuracy: 1)
        XCTAssertEqual(selected.frame.width, width, accuracy: 1)
        capture(app, "week-glass-settled")
    }

    func testCampusCodeExpandsWithLargerSquareAndCollapses() {
        let app = launch()
        let balance = app.buttons["campus-card.balance"]
        XCTAssertTrue(balance.waitForExistence(timeout: 5))
        XCTAssertTrue(balance.label.contains("校园卡"))
        XCTAssertFalse(balance.label.contains("校园卡余额"))
        let collapsedHeight = balance.frame.height
        capture(app, "campus-card-payment-entry")
        balance.coordinate(withNormalizedOffset: CGVector(dx: 0.86, dy: 0.5)).tap()
        let code = app.buttons["campus-card.qr-refresh"]
        XCTAssertTrue(code.waitForExistence(timeout: 5))
        // Existence precedes the expansion animation and asynchronous QR layout.
        expectation(for: NSPredicate { _, _ in
            let frame = code.frame
            return frame.width > 138 && abs(frame.width - frame.height) <= 1
        }, evaluatedWith: code)
        waitForExpectations(timeout: 5)
        let codeFrame = code.frame
        XCTAssertGreaterThan(codeFrame.width, 138)
        XCTAssertEqual(codeFrame.width, codeFrame.height, accuracy: 1)
        XCTAssertGreaterThan(app.otherElements["campus-card.qr-panel"].frame.height, collapsedHeight)
        capture(app, "home-campus-code-expanded")
        app.buttons["campus-card.qr-collapse"].tap()
        XCTAssertTrue(balance.waitForExistence(timeout: 4))
        XCTAssertEqual(balance.frame.height, collapsedHeight, accuracy: 1)
    }

    func testHeaderActionsRemainUsableWithNativeMaterials() {
        let app = launch()
        app.tabBars.buttons["课表"].tap()
        let currentWeek = app.buttons["回到当前周"]
        let settings = app.buttons["schedule.settings"]
        let refresh = app.buttons["schedule.refresh"]
        for button in [currentWeek, settings, refresh] {
            XCTAssertTrue(button.waitForExistence(timeout: 4))
            XCTAssertTrue(button.isHittable)
            XCTAssertTrue(app.navigationBars.buttons[button.identifier].exists)
        }
        // UIKit owns bar-item hit areas and shared glass spacing. The week
        // selector must still show the same four complete week circles.
        XCTAssertTrue(app.buttons["schedule.week.4"].isHittable)
        XCTAssertFalse(app.buttons["更多"].exists)
        capture(app, "schedule-native-header-buttons")
        app.buttons["schedule.week.2"].tap()
        currentWeek.tap()
        XCTAssertTrue(app.buttons["schedule.week.1"].isSelected)
        refresh.tap()
        capture(app, "schedule-refresh-outline")
        XCTAssertTrue(app.buttons["schedule.course.demo-3"].waitForExistence(timeout: 4))
        settings.tap()
        XCTAssertTrue(app.switches["schedule.settings.overview"].waitForExistence(timeout: 4))
        app.buttons["schedule.settings.done"].tap()

        app.tabBars.buttons["小工具"].tap()
        let edit = app.buttons["tools.edit-home"]
        XCTAssertTrue(edit.waitForExistence(timeout: 4))
        XCTAssertTrue(edit.isHittable)
        // The system toolbar owns its visual and hit geometry; validate the
        // native bar item and its action instead of the retired custom frame.
        XCTAssertTrue(app.navigationBars.buttons["tools.edit-home"].exists)
        capture(app, "tools-native-header-button")
        edit.tap()
        XCTAssertTrue(app.staticTexts["添加小工具"].waitForExistence(timeout: 4))
        app.buttons["完成"].tap()
    }

    func testCourseDetailFitsShortContentWithoutTallMetadata() {
        let app = launch()
        app.tabBars.buttons["课表"].tap()
        app.buttons["schedule.course.demo-3"].tap()
        let weeks = app.staticTexts["schedule.course-detail.weeks"]
        XCTAssertTrue(weeks.waitForExistence(timeout: 4))
        XCTAssertEqual(weeks.label, "第1–12周")
        let sheet = app.scrollViews["schedule.course-detail"].firstMatch
        XCTAssertLessThan(sheet.frame.height, 300)
        for field in ["location", "teacher"] {
            let element = app.descendants(matching: .any)
                .matching(identifier: "schedule.course-detail.\(field)").firstMatch
            XCTAssertTrue(element.isHittable)
            XCTAssertLessThan(element.frame.height, 50)
        }
        capture(app, "course-detail-compact")
        app.buttons["完成"].tap()
        XCTAssertTrue(weeks.waitForNonExistence(timeout: 4))
    }

    func testCourseDetailShowsIrregularTeachingWeeks() {
        let app = launch(additionalArguments: ["-schedule.sunday-first", "NO", "-schedule.show-all", "NO"])
        app.tabBars.buttons["课表"].tap()
        let week = app.buttons["schedule.week.4"]
        XCTAssertTrue(week.waitForExistence(timeout: 4))
        week.tap()
        let course = app.buttons["schedule.course.demo-7"]
        XCTAssertTrue(course.waitForExistence(timeout: 4))
        let grid = app.scrollViews["schedule.scroll"]
        for _ in 0..<3 where !course.isHittable { grid.swipeUp() }
        course.tap()
        let weeks = app.staticTexts["schedule.course-detail.weeks"]
        XCTAssertTrue(weeks.waitForExistence(timeout: 4))
        XCTAssertEqual(weeks.label, "第4、8、12、16周")
        for (field, expected) in [("location", "地点：线上"), ("teacher", "授课老师：辅导员")] {
            let row = app.descendants(matching: .any)["schedule.course-detail.\(field)"].firstMatch
            XCTAssertEqual(row.label, expected)
        }
        app.buttons["完成"].tap()
        XCTAssertTrue(weeks.waitForNonExistence(timeout: 3))
    }

    func testDeveloperPopoverDismissalResumesItsRowAndDoubleTapOpensQQ() throws {
        let app = launch()
        app.tabBars.buttons["设置"].tap()
        let entry = app.buttons["settings.contributors"]
        if !entry.isHittable { app.swipeUp() }
        entry.tap()
        XCTAssertTrue(app.otherElements["contributors.row.0"].waitForExistence(timeout: 4))
        let addedMaintainer = app.buttons["contributors.avatar.1793838025"].firstMatch
        XCTAssertTrue(addedMaintainer.exists)
        XCTAssertEqual(addedMaintainer.label, "zirui.xu（24级）")
        XCTAssertEqual(app.buttons["contributors.avatar.1705945565"].firstMatch.label, "Himekawa（24级）")
        let row = app.otherElements["contributors.row.0"]
        try visibleAvatarCoordinate(in: row, app: app).tap()
        XCTAssertTrue(app.otherElements["contributors.detail"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["contributors.detail.close"].exists)
        XCTAssertEqual(row.value as? String, "已暂停")
        XCTAssertEqual(app.otherElements["contributors.row.1"].value as? String, "向右滚动")
        XCTAssertFalse(app.buttons["contributors.resume.0"].exists)
        XCTAssertFalse(app.buttons["contributors.resume.1"].exists)
        capture(app, "contributors-native-popover")
        app.buttons["contributors.detail.close"].tap()
        XCTAssertTrue(app.otherElements["contributors.detail"].waitForNonExistence(timeout: 4))
        expectation(for: NSPredicate(format: "value == %@", "向左滚动"), evaluatedWith: row)
        waitForExpectations(timeout: 4)
        XCTAssertEqual(app.otherElements["contributors.row.1"].value as? String, "向右滚动")
        try visibleAvatarCoordinate(in: row, app: app).doubleTap()
        XCTAssertTrue(app.alerts["打开 QQ"].waitForExistence(timeout: 4))
        app.alerts.buttons["知道了"].tap()
        capture(app, "contributors-two-rows")
    }

    private func visibleAvatarCoordinate(in row: XCUIElement, app: XCUIApplication) throws -> XCUICoordinate {
        let appFrame = app.frame
        let visibleBounds = row.frame.intersection(appFrame).insetBy(dx: 32, dy: 0)
        // Loop copies outside the clipped row are still present in the AX tree.
        // Tap a visible avatar's position instead of re-resolving a moving AX hit point.
        for avatar in row.buttons.allElementsBoundByIndex {
            let frame = avatar.frame
            guard !frame.isEmpty, visibleBounds.contains(frame) else { continue }
            return app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(
                dx: frame.midX - appFrame.minX,
                dy: frame.minY + min(frame.width, frame.height) / 2 - appFrame.minY
            ))
        }
        return try XCTUnwrap(nil as XCUICoordinate?, "No fully visible contributor avatar")
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
