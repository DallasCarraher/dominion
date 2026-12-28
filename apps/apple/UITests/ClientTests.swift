import XCTest

nonisolated final class ClientTests: XCTestCase {
    // The main path on a phone: answer a question, read the changes, go back, start and stop a thread
    @MainActor func testAnswerThenStartAThread() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        keep(app, "1-login")
        app.buttons["Look around the demo"].tap()

        let orders = app.descendants(matching: .any)["thread-orders"].firstMatch
        XCTAssert(orders.waitForExistence(timeout: 5))
        keep(app, "2-threads")
        orders.tap()
        let yes = app.buttons["Run on staging"]
        XCTAssert(yes.waitForExistence(timeout: 5))
        sleep(1)
        keep(app, "3-question")
        yes.tap()
        XCTAssert(app.staticTexts["Staging now reads and writes purchases."].waitForExistence(timeout: 10))
        sleep(1)
        keep(app, "4-done")

        app.buttons["Changes"].firstMatch.tap()
        XCTAssert(app.staticTexts["src/db/orders.ts"].firstMatch.waitForExistence(timeout: 5))
        sleep(1)
        keep(app, "5-changes")
        app.buttons["Close"].firstMatch.tap()

        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["New thread"].firstMatch.tap()
        let message = app.descendants(matching: .any)["message"].firstMatch
        XCTAssert(message.waitForExistence(timeout: 5))
        sleep(1)
        keep(app, "6-new")
        message.tap()
        message.typeText("Fix the flaky login test")
        keep(app, "7-typing")
        app.buttons["Start"].tap()
        XCTAssert(app.buttons["Stop"].waitForExistence(timeout: 5))
        app.buttons["Stop"].tap()
        XCTAssert(app.staticTexts["This orb is asleep."].waitForExistence(timeout: 5))
        keep(app, "8-asleep")
    }

    @MainActor private func keep(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name; shot.lifetime = .keepAlways
        add(shot)
    }
}
