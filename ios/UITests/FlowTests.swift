import XCTest

final class FlowTests: XCTestCase {
    private func shot(_ name: String) {
        let png = XCUIScreen.main.screenshot().pngRepresentation
        try? FileManager.default.createDirectory(atPath: "/tmp/decide-shots", withIntermediateDirectories: true)
        try? png.write(to: URL(fileURLWithPath: "/tmp/decide-shots/\(name).png"))
    }

    private func launch(_ extra: [String] = []) -> XCUIApplication {
        addUIInterruptionMonitor(withDescription: "notifications") { alert in
            let allow = alert.buttons["Allow"]
            if allow.exists { allow.tap(); return true }
            return false
        }
        let app = XCUIApplication()
        app.launchArguments = (extra.contains("-dailyLimit") ? [] : ["-dailyLimit", "0"]) + extra
        app.launch()
        return app
    }

    private func waitForGo(_ app: XCUIApplication) {
        let go = NSPredicate(format: "label == 'GO'")
        expectation(for: go, evaluatedWith: app.staticTexts["count"])
        waitForExpectations(timeout: 20)
    }

    /// Scrolls until the element is on screen.
    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        var tries = 0
        while !element.isHittable && tries < 6 {
            app.swipeUp()
            tries += 1
        }
    }

    func test1AskAnswerHistory() {
        let app = launch()
        let field = app.textFields["question"]
        XCTAssertTrue(field.waitForExistence(timeout: 30))
        shot("1-start")
        field.tap()
        field.typeText("skip breakfast")
        app.buttons["decide"].tap()

        XCTAssertTrue(app.staticTexts["answer"].waitForExistence(timeout: 30))
        waitForGo(app)
        // Gut-check buttons after GO.
        let relieved = app.buttons["relieved"]
        XCTAssertTrue(relieved.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["disappointed"].exists)
        shot("2-answer-gutcheck")
        app.buttons["disappointed"].tap()
        XCTAssertTrue(app.staticTexts["feelnote"].waitForExistence(timeout: 10))
        shot("3-gutcheck-note")

        app.buttons["history"].tap()
        if !app.staticTexts["summary"].waitForExistence(timeout: 10) {
            app.tap()  // lets the notification prompt handler run
            app.buttons["history"].tap()
        }
        XCTAssertTrue(app.staticTexts["summary"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["feelings"].exists)
        sleep(12)  // let the test banner load
        shot("4-history")
    }

    func test2OptionsModeAndTimer() {
        let app = launch(["-timerSeconds", "4"])
        XCTAssertTrue(app.textFields["question"].waitForExistence(timeout: 30))
        app.segmentedControls["mode"].buttons["Pick one"].tap()
        let options = app.textFields["options"]
        XCTAssertTrue(options.waitForExistence(timeout: 10))
        app.textFields["question"].tap()
        app.textFields["question"].typeText("dinner")
        options.tap()
        options.typeText("Pizza, Sushi, Tacos")
        shot("5-options-entered")
        app.buttons["decide"].tap()
        let answer = app.staticTexts["answer"]
        XCTAssertTrue(answer.waitForExistence(timeout: 30))
        XCTAssertTrue(["Pizza", "Sushi", "Tacos"].contains(answer.label))
        waitForGo(app)
        shot("6-options-result")

        let timer = app.buttons["timer"]
        reveal(timer, in: app)
        XCTAssertTrue(timer.waitForExistence(timeout: 10))
        timer.tap()
        XCTAssertTrue(app.staticTexts["timerclock"].waitForExistence(timeout: 10))
        shot("7-timer-running")
        XCTAssertTrue(app.staticTexts["timerdone"].waitForExistence(timeout: 15))
        shot("8-timer-done")
    }

    func test3Themes() {
        let app = launch()
        XCTAssertTrue(app.buttons["themes"].waitForExistence(timeout: 30))
        app.buttons["themes"].tap()
        XCTAssertTrue(app.staticTexts["locked-sunset"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["locked-forest"].exists)
        XCTAssertTrue(app.buttons["use-indigo"].exists)
        shot("9-themes-locked")
    }

    func test4DailyLimit() {
        let app = launch(["-dailyLimit", "1"])
        let field = app.textFields["question"]
        XCTAssertTrue(field.waitForExistence(timeout: 30))
        field.tap()
        field.typeText("limit one")
        app.buttons["decide"].tap()
        let limit = app.staticTexts["limit"]
        if !limit.waitForExistence(timeout: 20) {
            XCTAssertTrue(app.staticTexts["answer"].exists)
            field.tap()
            field.typeText(" again")
            app.buttons["decide"].tap()
        }
        XCTAssertTrue(limit.waitForExistence(timeout: 20))
        XCTAssertEqual(limit.label, "That's enough deciding for today. Go do something.")
        shot("10-daily-limit")
    }

    func test5QuickFlip() {
        let app = launch()
        XCTAssertTrue(app.buttons["quickflip"].waitForExistence(timeout: 30))
        app.buttons["quickflip"].tap()
        XCTAssertTrue(app.staticTexts["answer"].waitForExistence(timeout: 30))
        XCTAssertTrue(app.staticTexts["Quick flip"].exists)
        waitForGo(app)
        shot("11-quick-flip")
    }
}
