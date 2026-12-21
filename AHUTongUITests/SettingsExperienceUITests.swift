import XCTest

final class SettingsExperienceUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    @MainActor
    func testFeedbackRequiresPreviewAndNetworkDetailsAreOptIn() {
        let app = XCUIApplication()
        app.launchEnvironment["AHUTONG_CI_DISABLE_LIVE_PAYMENT"] = "1"
        app.launchArguments = ["--demo-consent", "--demo-session"]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.tabBars.buttons["设置"].waitForExistence(timeout: 8))
        app.tabBars.buttons["设置"].tap()
        let feedback = app.buttons["settings.feedback"]
        for _ in 0..<3 where !feedback.isHittable { app.swipeUp() }
        feedback.tap()
        app.buttons["feedback.compose"].tap()
        XCTAssertEqual(app.switches["feedback.category.network"].value as? String, "0")
        XCTAssertFalse(app.buttons["feedback.preview"].isEnabled)
        let message = app.textViews["feedback.message"].exists ? app.textViews["feedback.message"] : app.textFields["feedback.message"]
        message.tap(); message.typeText("Testing feedback preview")
        app.buttons["feedback.preview"].tap()
        XCTAssertTrue(app.navigationBars["确认反馈"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["feedback.send"].isEnabled)
        XCTAssertTrue(app.staticTexts["演示模式不发送反馈。"].exists)
    }

    @MainActor
    func testBackgroundPhotoPickerCancellationPreservesSelection() {
        let app = XCUIApplication()
        app.launchEnvironment["AHUTONG_CI_DISABLE_LIVE_PAYMENT"] = "1"
        app.launchArguments = ["--demo-consent", "--demo-session"]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.tabBars.buttons["设置"].waitForExistence(timeout: 8))
        app.tabBars.buttons["设置"].tap()
        app.buttons["settings.preferences"].tap()
        let background = app.buttons["preferences.background"]
        for _ in 0..<4 where !background.isHittable { app.swipeUp() }
        XCTAssertTrue(background.isHittable)
        background.tap()
        let select = app.buttons["background.select"]
        XCTAssertTrue(select.waitForExistence(timeout: 4))
        let label = select.label
        select.tap()
        let cancel = app.buttons["取消"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 10))
        cancel.tap()
        XCTAssertTrue(select.waitForExistence(timeout: 4))
        XCTAssertEqual(select.label, label)
        XCTAssertTrue(app.tabBars.buttons["小工具"].isHittable)
    }

    @MainActor
    func testBackgroundEditorAndComponentOptimization() throws {
        guard #available(iOS 26, *) else { throw XCTSkip("Liquid Glass requires iOS 26") }
        let app = XCUIApplication()
        app.launchEnvironment["AHUTONG_CI_DISABLE_LIVE_PAYMENT"] = "1"
        app.launchArguments = ["--demo-consent", "--demo-session", "--demo-background"]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.tabBars.buttons["设置"].waitForExistence(timeout: 8))
        app.tabBars.buttons["设置"].tap()
        let preferences = app.buttons["settings.preferences"]
        XCTAssertTrue(preferences.waitForExistence(timeout: 5))
        capture("glass-wallpaper-settings", app)
        preferences.tap()
        let toggle = app.switches["preferences.component-optimization"]
        for _ in 0..<4 where !toggle.isHittable { app.swipeUp() }
        XCTAssertTrue(toggle.isHittable)
        let original = toggle.value as? String
        toggle.tapNativeSwitch()
        XCTAssertEqual(toggle.value as? String, original == "1" ? "0" : "1")
        capture("glass-toggle-off", app)
        toggle.tapNativeSwitch()
        XCTAssertEqual(toggle.value as? String, original)
        capture("glass-toggle-on", app)
        app.buttons["preferences.background"].tap()
        let edit = app.buttons["background.edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        edit.tap()
        let rotate = app.buttons["background.editor.rotate"]
        XCTAssertTrue(rotate.waitForExistence(timeout: 4))
        rotate.tap()
        capture("background-editor-crop", app)
        let tabs = app.segmentedControls["background.editor.tabs"]
        tabs.buttons["画面"].tap()
        XCTAssertTrue(app.sliders["饱和度"].waitForExistence(timeout: 3))
        let blur = app.sliders["模糊"]
        blur.adjust(toNormalizedSliderPosition: 1)
        XCTAssertEqual(blur.value as? String, "16 px")
        // XCUI drags approximate the target. Check the displayed step, not the thumb coordinates.
        blur.adjust(toNormalizedSliderPosition: 0.53125)
        let value = try XCTUnwrap(blur.value as? String)
        let pixels = try XCTUnwrap(Double(value.replacingOccurrences(of: " px", with: "")))
        XCTAssertEqual(pixels, 8.5, accuracy: 1.5)
        XCTAssertEqual(pixels.truncatingRemainder(dividingBy: 0.5), 0)
        capture("background-editor-tone", app)
        tabs.buttons["视差"].tap()
        XCTAssertTrue(app.switches["background.editor.motion"].waitForExistence(timeout: 3))
        app.buttons["background.editor.cancel"].tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 4))
    }

    @MainActor
    func testAppearanceChangesAndPersistsAcrossRelaunch() {
        let app = openSettings()
        defer { app.terminate() }
        let picker = app.buttons["preferences.appearance"]
        func openPreferences() {
            app.buttons["settings.preferences"].tap()
            for _ in 0..<4 where !picker.exists || !picker.isHittable { app.swipeUp() }
            XCTAssertTrue(picker.isHittable)
        }
        func select(_ mode: String) {
            picker.tap()
            let option = app.buttons[mode]
            XCTAssertTrue(option.waitForExistence(timeout: 3))
            option.tap()
            XCTAssertEqual(picker.value as? String, mode)
        }
        openPreferences()
        let original = picker.value as? String ?? "跟随系统"
        select("浅色")
        capture("appearance-light", app)
        select("深色")
        capture("appearance-dark", app)
        app.terminate()
        app.launch()
        app.tabBars.buttons["设置"].tap()
        openPreferences()
        XCTAssertEqual(picker.value as? String, "深色")
        select("跟随系统")
        capture("appearance-system", app)
        if original != "跟随系统" { select(original) }
    }

    @MainActor
    func testSettingsShowsActualBuild() {
        let app = openSettings()
        defer { app.terminate() }
        let version = app.staticTexts["settings.app-version"]
        XCTAssertTrue(version.waitForExistence(timeout: 4))
        XCTAssertTrue(version.label.range(of: #"^\d+\.\d+\.\d+ build \d+$"#, options: .regularExpression) != nil)
        capture("app-build", app)
    }

    @MainActor
    func testHolidayDetailsAreReachable() {
        let app = openSettings()
        defer { app.terminate() }
        app.tabBars.buttons["课表"].tap()
        for week in 2...12 { app.buttons["schedule.week.\(week)"].tap() }
        let badge = app.buttons["schedule.holiday.12.5"]
        XCTAssertTrue(badge.waitForExistence(timeout: 4))
        XCTAssertTrue(badge.label.contains("国庆节放假"))
        capture("holiday-week", app)
        badge.tap()
        XCTAssertTrue(app.alerts["国庆节放假"].waitForExistence(timeout: 4))
        app.buttons["知道了"].tap()
    }

    @MainActor
    func testWeekIndicatorFollowsThemeWithoutReselectingWeek() {
        let app = XCUIApplication()
        app.launchEnvironment["AHUTONG_CI_DISABLE_LIVE_PAYMENT"] = "1"
        app.launchArguments = ["--demo-consent", "--demo-session"]
        app.launch()
        defer { app.terminate() }
        let schedule = app.tabBars.buttons["课表"]
        XCTAssertTrue(schedule.waitForExistence(timeout: 6))
        schedule.tap()
        let week = app.buttons["schedule.week.2"]
        XCTAssertTrue(week.waitForExistence(timeout: 4))
        week.tap()
        XCTAssertTrue(week.isSelected)
        capture("week-theme-before", app)
        let settings = app.tabBars.buttons["设置"]
        settings.tap()
        app.buttons["settings.preferences"].tap()
        let blue = app.buttons["preferences.theme.default"]
        for _ in 0..<4 where !blue.isHittable { app.swipeUp() }
        let purple = app.buttons["preferences.theme.#FF6750A4"]
        let wasBlue = blue.value as? String == "已选中"
        let target = wasBlue ? purple : blue
        let original = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'preferences.theme.' AND value == '已选中'")).firstMatch
        let originalID = original.exists ? original.identifier : nil
        target.tap()
        XCTAssertEqual(target.value as? String, "已选中")
        schedule.tap()
        XCTAssertTrue(week.isSelected)
        capture("week-theme-after", app)
        if let originalID {
            settings.tap()
            let restore = app.buttons[originalID]
            if restore.isHittable { restore.tap() }
        }
    }

    @MainActor
    func testNativeTabOrderAndSelection() {
        let app = XCUIApplication()
        app.launchEnvironment["AHUTONG_CI_DISABLE_LIVE_PAYMENT"] = "1"
        app.launchArguments = ["--demo-consent", "--demo-session", "-theme.color", "blue"]
        app.launch()
        XCTAssertTrue(app.staticTexts["screen.home"].waitForExistence(timeout: 5))
        let bar = app.tabBars.firstMatch
        XCTAssertTrue(bar.exists)
        XCTAssertEqual(bar.buttons.count, 4)
        let titles = ["主页", "课表", "小工具", "设置"]
        for (index, title) in titles.enumerated() {
            let button = bar.buttons.element(boundBy: index)
            XCTAssertEqual(button.label, title)
            button.tap()
            XCTAssertTrue(button.isSelected)
            capture("native-tab-\(index + 1)", app)
        }
    }

    @MainActor
    func testAccountStaysOnSettingsRootAndPrivacyInPreferences() {
        let app = openSettings()
        XCTAssertTrue(app.buttons["settings.account-login"].exists)
        capture("settings-resting", app)
        app.buttons["settings.preferences"].tap()
        XCTAssertTrue(app.switches["preferences.privacy-consent"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["settings.account-login"].exists)
        XCTAssertTrue(app.buttons["preferences.privacy-policy"].waitForExistence(timeout: 3))
        capture("preferences-top", app)
        app.swipeUp()
        capture("preferences-bottom", app)
    }

    @MainActor
    func testClearDataConfirmationCanBeCancelled() {
        let app = openSettings()
        let clear = app.buttons["settings.clear-data"]
        if !clear.isHittable { app.swipeUp() }
        XCTAssertTrue(clear.waitForExistence(timeout: 3))
        clear.tap()
        let description = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "相册原图不受影响")).firstMatch
        XCTAssertTrue(description.waitForExistence(timeout: 3))
        capture("clear-data-confirmation", app)
        // iOS may present this as a popover without a separate Cancel row.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.2)).tap()
        XCTAssertTrue(description.waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.buttons["settings.account-login"].exists)
    }

    @MainActor
    func testConfirmedLocalResetReturnsToConsentWithoutRelaunch() {
        // --demo-session routes credentials, defaults, background and widget storage to isolated fixtures.
        let app = openSettings()
        defer { app.terminate() }
        let clear = app.buttons["settings.clear-data"]
        if !clear.isHittable { app.swipeUp() }
        clear.tap()
        let confirmation = app.buttons["清除"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 3))
        confirmation.tap()
        XCTAssertTrue(app.staticTexts["onboarding.title"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["隐私政策"].exists)
        capture("privacy-after-reset", app)
    }

    @MainActor
    func testUpdateNotesCanBeDismissed() {
        let app = openSettings()
        let notes = app.buttons["settings.update-notes"]
        for _ in 0..<3 where !notes.isHittable { app.swipeUp() }
        notes.tap()
        XCTAssertTrue(app.alerts["更新说明"].waitForExistence(timeout: 3))
        let message = app.alerts["更新说明"].staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH 'build ' AND label CONTAINS '1. ' AND label CONTAINS '新增'")
        )
        XCTAssertEqual(message.count, 1)
        capture("update-notes", app)
        app.alerts.buttons["确定"].tap()
        XCTAssertTrue(app.alerts["更新说明"].waitForNonExistence(timeout: 3))
    }

    @MainActor
    func testUndergraduateCanChooseGraduateNoticesWithPushOff() {
        let app = XCUIApplication()
        app.launchArguments = ["--demo-consent", "--demo-session", "-appearance.mode", "dark"]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.tabBars.buttons["设置"].waitForExistence(timeout: 8))
        app.tabBars.buttons["设置"].tap()
        app.buttons["settings.preferences"].tap()
        app.buttons["preferences.push"].tap()
        let graduate = app.switches["preferences.push.graduate"]
        XCTAssertTrue(graduate.waitForExistence(timeout: 4))
        XCTAssertTrue(graduate.label.contains("研究生院"))
        XCTAssertTrue(app.staticTexts["启用 APNs 推送通知"].exists)
        XCTAssertFalse(app.buttons["重新同步"].exists)
        XCTAssertEqual(app.switches["preferences.push.campus"].value as? String, "1")
        XCTAssertEqual(app.switches["preferences.push.academic"].value as? String, "1")
        if graduate.value as? String == "1" { graduate.tapNativeSwitch() }
        XCTAssertEqual(graduate.value as? String, "0")
        capture("push-channels-undergraduate", app)
        graduate.tapNativeSwitch()
        XCTAssertEqual(graduate.value as? String, "1")
        graduate.tapNativeSwitch()
        XCTAssertEqual(graduate.value as? String, "0")
    }

    @MainActor
    func testNativeNotificationToggleRespondsBeforeAsyncUpdateFinishes() {
        let app = XCUIApplication()
        app.launchEnvironment["AHUTONG_CI_DISABLE_LIVE_PAYMENT"] = "1"
        app.launchArguments = ["--demo-consent", "--demo-session", "--demo-slow-notification-update"]
        app.launch()
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 8))
        app.tabBars.buttons["设置"].tap()
        app.buttons["settings.preferences"].tap()
        let toggle = app.switches["preferences.course-reminders"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 4))
        if toggle.value as? String == "1" {
            toggle.tapNativeSwitch()
            expectation(for: NSPredicate(format: "enabled == true AND value == %@", "0"), evaluatedWith: toggle)
            waitForExpectations(timeout: 6)
        }
        toggle.tapNativeSwitch()
        XCTAssertEqual(toggle.value as? String, "1", "系统开关应立即反馈，不能等异步准备完成才变色")
        XCTAssertFalse(toggle.isEnabled, "准备过程中阻止重复提交")
        capture("native-notification-update-pending", app)
        expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: toggle)
        waitForExpectations(timeout: 6)
        XCTAssertEqual(toggle.value as? String, "1")
    }

    @MainActor
    func testPressFeedbackWithSystemReduceMotion() {
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        let app = XCUIApplication()
        app.launchEnvironment["AHUTONG_CI_DISABLE_LIVE_PAYMENT"] = "1"
        app.launchArguments = ["--demo-consent", "--demo-session", "-theme.color", "blue"]
        defer { setReduceMotion(false, control: openMotionSettings(settings)) }
        for enabled in [false, true] {
            setReduceMotion(enabled, control: openMotionSettings(settings))
            capture("system-motion-\(enabled ? "on" : "off")", settings)
            app.terminate()
            app.launch()
            XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 5))
            app.tabBars.buttons["设置"].tap()
            capture("\(enabled ? "reduced" : "normal")-resting", app)
            app.buttons["settings.preferences"].press(forDuration: 0.6)
            XCTAssertTrue(app.switches["preferences.privacy-consent"].waitForExistence(timeout: 3))
        }
    }

    @MainActor
    private func openSettings() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["AHUTONG_CI_DISABLE_LIVE_PAYMENT"] = "1"
        app.launchArguments = ["--demo-consent", "--demo-session"]
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["设置"].waitForExistence(timeout: 8))
        app.tabBars.buttons["设置"].tap()
        return app
    }

    @MainActor
    private func openMotionSettings(_ settings: XCUIApplication) -> XCUIElement {
        // Relaunching avoids a stale foreground application during cross-app
        // automation. Settings may reopen either its root or its previous page.
        settings.launch()
        let control = settings.switches["REDUCE_MOTION"]
        if !control.exists {
            for _ in 0..<3 {
                if settings.buttons["com.apple.settings.accessibility"].exists { break }
                let back = settings.navigationBars.buttons["BackButton"]
                guard back.exists else { break }
                back.tap()
            }
            settings.buttons["com.apple.settings.accessibility"].tap()
            let motion = settings.buttons.matching(NSPredicate(format: "label IN %@", ["动态效果", "Motion"])).firstMatch
            if !motion.isHittable { settings.swipeUp() }
            XCTAssertTrue(motion.waitForExistence(timeout: 3))
            motion.tap()
        }
        XCTAssertTrue(control.waitForExistence(timeout: 3))
        return control
    }

    @MainActor
    private func setReduceMotion(_ enabled: Bool, control: XCUIElement) {
        let target = enabled ? "1" : "0"
        if control.value as? String != target {
            let toggle = control.switches.firstMatch
            if toggle.exists { toggle.tapNativeSwitch() } else { control.tap() }
        }
        expectation(for: NSPredicate(format: "value == %@", target), evaluatedWith: control)
        waitForExpectations(timeout: 3)
    }

    @MainActor
    private func capture(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "settings-ux-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
