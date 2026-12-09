import XCTest

final class FlowTests: XCTestCase {
    private func shot(_ name: String) {
        let png = XCUIScreen.main.screenshot().pngRepresentation
        try? FileManager.default.createDirectory(atPath: "/tmp/decide-shots", withIntermediateDirectories: true)
        try? png.write(to: URL(fileURLWithPath: "/tmp/decide-shots/\(name).png"))
    }

    func testAskAnswerHistory() {
        addUIInterruptionMonitor(withDescription: "notifications") { alert in
            let allow = alert.buttons["Allow"]
            if allow.exists { allow.tap(); return true }
            return false
        }
        let app = XCUIApplication()
        app.launch()

        let field = app.textFields["question"]
        XCTAssertTrue(field.waitForExistence(timeout: 30))
        shot("1-start")
        field.tap()
        field.typeText("skip breakfast")
        app.buttons["decide"].tap()

        XCTAssertTrue(app.staticTexts["answer"].waitForExistence(timeout: 30))
        let go = NSPredicate(format: "label == 'GO'")
        expectation(for: go, evaluatedWith: app.staticTexts["count"])
        waitForExpectations(timeout: 20)
        shot("2-answer")
        print("SOURCE:", app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'iPhone'")).firstMatch.label)

        app.buttons["history"].tap()
        if !app.staticTexts["summary"].waitForExistence(timeout: 10) {
            app.tap()  // lets the notification prompt handler run
            app.buttons["history"].tap()
        }
        XCTAssertTrue(app.staticTexts["summary"].waitForExistence(timeout: 10))
        sleep(12)  // let the test banner load
        shot("3-history")
    }
}
