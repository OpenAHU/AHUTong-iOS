import XCTest

final class PaymentLocalParityUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    @MainActor
    func testElectricityPasswordErrorAndChargeHistoryInteraction() {
        let app = XCUIApplication()
        app.launchEnvironment["AHUTONG_CI_DISABLE_LIVE_PAYMENT"] = "1"
        app.launchArguments = ["--demo-consent", "--demo-session"]
        app.launch()
        XCTAssertTrue(app.staticTexts["screen.home"].waitForExistence(timeout: 5))

        let paymentEntry = app.buttons["home.payment.electricity"]
        if !paymentEntry.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(paymentEntry.waitForExistence(timeout: 4))
        paymentEntry.tap()
        XCTAssertTrue(
            app.descendants(matching: .any)["payment.electricity.screen"]
                .waitForExistence(timeout: 4)
        )

        let change = app.buttons["payment.electricity.change"]
        if change.exists { change.tap() }
        choose("磬苑校区", from: "payment.electricity.campus", app: app)
        choose("竹园", from: "payment.electricity.building", app: app)
        choose("3 层", from: "payment.electricity.floor", app: app)
        choose("305", from: "payment.electricity.room", app: app)
        enter("20", into: app.textFields["payment.electricity.amount"], app: app)
        app.buttons["payment.electricity.state"].tap()

        let password = app.secureTextFields["payment.electricity.password"]
        enter("12345", into: password, app: app)
        app.buttons["payment.electricity.confirm"].tap()
        XCTAssertTrue(
            app.staticTexts["payment.electricity.password-error"]
                .waitForExistence(timeout: 3)
        )
        XCTAssertTrue(
            app.staticTexts["payment.electricity.password-dialog"].exists
        )

        password.tap()
        // Re-focusing a secure field may clear its old contents. Explicitly
        // replace the invalid entry instead of assuming five digits remain.
        password.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 6))
        password.typeText("123456")
        XCTAssertFalse(app.staticTexts["payment.electricity.password-error"].exists)
        dismissKeyboard(app: app)
        app.buttons["payment.electricity.confirm"].tap()
        waitForPaymentSuccess("payment.electricity.state", app: app)

        let info = app.buttons["payment.electricity.info"]
        var scrollAttempts = 0
        while !info.isHittable && scrollAttempts < 4 {
            app.swipeDown()
            scrollAttempts += 1
        }
        XCTAssertTrue(info.isHittable)
        for _ in 0..<5 {
            info.tap()
        }

        let historyMessage = app.staticTexts[
            "payment.electricity.charge-history-message"
        ]
        XCTAssertTrue(historyMessage.waitForExistence(timeout: 3))
        XCTAssertTrue(historyMessage.label.contains("累计电费充值金额为"))

        info.press(forDuration: 1)
        let resetAlert = app.alerts["确认操作"]
        XCTAssertTrue(resetAlert.waitForExistence(timeout: 3))
        XCTAssertTrue(
            resetAlert.staticTexts[
                "您确定要将累计充值金额清零吗？此操作不可撤销。"
            ].exists
        )
        resetAlert.buttons["取消"].tap()
    }

    @MainActor
    func testLaundryUsesElectricityPresetWithoutSendingPayment() {
        let app = XCUIApplication()
        app.launchEnvironment["AHUTONG_CI_DISABLE_LIVE_PAYMENT"] = "1"
        app.launchArguments = ["--demo-consent", "--demo-session"]
        app.launch()
        defer { app.terminate() }
        let entry = app.buttons["home.payment.electricity"]
        XCTAssertTrue(entry.waitForExistence(timeout: 6))
        if !entry.isHittable { app.swipeUp() }
        entry.tap()
        XCTAssertTrue(app.descendants(matching: .any)["payment.electricity.screen"].waitForExistence(timeout: 5))
        let change = app.buttons["payment.electricity.change"]
        if change.exists { change.tap() }
        choose("磬苑校区", from: "payment.electricity.campus", app: app)
        choose("竹园", from: "payment.electricity.building", app: app)
        choose("3 层", from: "payment.electricity.floor", app: app)
        choose("306照明", from: "payment.electricity.room", app: app)
        XCTAssertTrue(app.buttons["payment.electricity.presets"].waitForExistence(timeout: 4))
        app.navigationBars.buttons.firstMatch.tap()
        app.tabBars.buttons["小工具"].tap()
        app.revealTool("tools.laundry").tap()
        XCTAssertTrue(app.buttons["laundry.presets"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["laundry.building"].label.contains("竹园"))
        XCTAssertTrue(app.staticTexts["3 楼 · 暂无洗衣机楼层数据"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.staticTexts["306照明"].exists)
    }

    @MainActor
    func testElectricityRestoresRoomAndSwitchesMeterWithoutPayment() {
        let app = XCUIApplication()
        app.launchEnvironment["AHUTONG_CI_DISABLE_LIVE_PAYMENT"] = "1"
        app.launchArguments = ["--demo-consent", "--demo-session", "-appearance.mode", "dark"]
        defer { app.terminate() }
        func open() {
            app.launch()
            let entry = app.buttons["home.payment.electricity"]
            XCTAssertTrue(entry.waitForExistence(timeout: 6))
            if !entry.isHittable { app.swipeUp() }
            entry.tap()
            XCTAssertTrue(app.descendants(matching: .any)["payment.electricity.screen"].waitForExistence(timeout: 5))
        }
        func capture(_ name: String) {
            let image = XCTAttachment(screenshot: app.screenshot())
            image.name = name
            image.lifetime = .keepAlways
            add(image)
        }
        open()
        let change = app.buttons["payment.electricity.change"]
        if change.exists { change.tap() }
        choose("磬苑校区", from: "payment.electricity.campus", app: app)
        choose("竹园", from: "payment.electricity.building", app: app)
        choose("3 层", from: "payment.electricity.floor", app: app)
        choose("306照明", from: "payment.electricity.room", app: app)
        XCTAssertTrue(app.buttons["payment.electricity.presets"].waitForExistence(timeout: 4))
        app.terminate()
        open()
        let current = app.staticTexts["payment.electricity.current-room"]
        XCTAssertTrue(current.waitForExistence(timeout: 4))
        XCTAssertEqual(current.label, "306照明")
        XCTAssertFalse(app.buttons["payment.electricity.campus"].exists)
        let amount = app.textFields["payment.electricity.amount"]
        enter("20", into: amount, app: app)
        let meters = app.segmentedControls["payment.electricity.meters"]
        XCTAssertTrue(meters.buttons["照明"].isSelected)
        meters.buttons["空调"].tap()
        XCTAssertEqual(current.label, "306空调")
        XCTAssertTrue(meters.buttons["空调"].isSelected)
        XCTAssertNotEqual(amount.value as? String, "20")
        XCTAssertFalse(app.secureTextFields["payment.electricity.password"].exists)
        capture("electricity-restored")
        app.buttons["payment.electricity.presets"].tap()
        let preset = app.buttons.matching(NSPredicate(format: "label CONTAINS '306空调'")).firstMatch
        XCTAssertTrue(preset.waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS '306照明'")).firstMatch.exists)
        capture("electricity-presets")
        preset.swipeLeft()
        let delete = app.buttons["删除"]
        if delete.exists { delete.tap() }
        XCTAssertTrue(preset.waitForNonExistence(timeout: 3))
        app.terminate()
        open()
        if current.waitForExistence(timeout: 2) {
            XCTAssertFalse(current.label.contains("306"))
        } else {
            XCTAssertTrue(app.buttons["payment.electricity.campus"].exists)
        }
    }

    @MainActor
    private func enter(
        _ value: String,
        into field: XCUIElement,
        app: XCUIApplication
    ) {
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap()
        field.typeText(value)
        dismissKeyboard(app: app)
    }

    @MainActor
    private func dismissKeyboard(app: XCUIApplication) {
        let done = app.buttons["payment.keyboard.done"]
        XCTAssertTrue(done.waitForExistence(timeout: 3))
        done.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3))
    }

    @MainActor
    private func choose(
        _ option: String,
        from identifier: String,
        app: XCUIApplication
    ) {
        let menu = app.buttons[identifier]
        XCTAssertTrue(menu.waitForExistence(timeout: 3))
        expectation(for: NSPredicate(format: "enabled == true AND hittable == true"), evaluatedWith: menu)
        waitForExpectations(timeout: 8)
        if menu.label == option { return }
        menu.tap()
        let choice = app.buttons[option]
        XCTAssertTrue(choice.waitForExistence(timeout: 3))
        choice.tap()
        expectation(for: NSPredicate(format: "label CONTAINS %@", option), evaluatedWith: menu)
        waitForExpectations(timeout: 5)
    }

    @MainActor
    private func waitForPaymentSuccess(
        _ identifier: String,
        app: XCUIApplication
    ) {
        let state = app.buttons[identifier]
        expectation(
            for: NSPredicate(format: "label CONTAINS %@", "支付成功"),
            evaluatedWith: state
        )
        waitForExpectations(timeout: 4)
    }
}
