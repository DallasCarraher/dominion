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

    // Connect a second account, choose it for a new thread, then change and archive a thread from its title
    @MainActor func testConnectChooseAndArchive() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        app.buttons["Look around the demo"].tap()

        app.buttons["More"].firstMatch.tap()
        app.buttons["Connections…"].tap()
        XCTAssert(app.buttons["Set up OpenRouter"].waitForExistence(timeout: 5))
        keep(app, "10-connections")
        app.buttons["Set up OpenRouter"].tap()
        let approve = app.buttons["Continue to OpenRouter"]
        XCTAssert(approve.waitForExistence(timeout: 5))
        sleep(1)
        keep(app, "11-openrouter")
        approve.tap()
        XCTAssert(app.buttons["Change OpenRouter"].waitForExistence(timeout: 5))
        sleep(1)
        keep(app, "12-connected")
        app.buttons["Close"].firstMatch.tap()

        app.buttons["New thread"].firstMatch.tap()
        let model = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Model, '")).firstMatch
        XCTAssert(model.waitForExistence(timeout: 5))
        model.tap()
        sleep(1)
        keep(app, "13-model")
        app.buttons["GPT-6.3 Astra"].tap()
        XCTAssert(app.buttons["Model, GPT-6.3 Astra, OpenRouter, Medium effort"].waitForExistence(timeout: 5))
        app.buttons["Attach"].tap()
        sleep(1)
        keep(app, "14-attach")
        // This row lies over the message box, which must not take the tap. Off, then on again.
        let always = app.buttons["Always Show Composer"]
        always.tap()
        XCTAssert(always.waitForNonExistence(timeout: 3))
        app.buttons["Attach"].tap()
        XCTAssert(always.waitForExistence(timeout: 3))
        sleep(1)
        always.tap()
        XCTAssert(always.waitForNonExistence(timeout: 3))
        let message = app.descendants(matching: .any)["message"].firstMatch
        message.tap()
        message.typeText("Speed up the tests")
        app.buttons["Start"].tap()

        let ship = app.buttons["Ship"].firstMatch
        XCTAssert(ship.waitForExistence(timeout: 15))
        XCTAssert(app.staticTexts["Finished, and the tests pass."].waitForExistence(timeout: 15))
        sleep(1)
        keep(app, "15-finished")
        app.buttons["More for Ship"].tap()
        sleep(1)
        keep(app, "16-ship-menu")
        app.buttons["Review"].tap()
        XCTAssert(app.buttons["Stop"].waitForExistence(timeout: 5))
        XCTAssert(app.staticTexts["Updated, and the tests pass."].waitForExistence(timeout: 15))

        let title = app.buttons["Speed up the tests, thread menu"].firstMatch
        title.tap()
        sleep(1)
        keep(app, "17-title-menu")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Usage and Cost'")).firstMatch.tap()
        XCTAssert(app.buttons["Usage"].waitForExistence(timeout: 5))
        sleep(1)
        keep(app, "18-usage")
        app.buttons["Close"].firstMatch.tap()
        ship.tap()
        XCTAssert(app.buttons["Shipped"].firstMatch.waitForExistence(timeout: 15))
        sleep(1)
        keep(app, "19-shipped")
        title.tap()
        app.buttons["Archive"].tap()
        XCTAssert(app.buttons["New thread"].firstMatch.waitForExistence(timeout: 5))
        for _ in 0..<4 where !app.staticTexts["Archived"].exists { app.swipeUp() }
        XCTAssert(app.staticTexts["Archived"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["thread-new-1"].exists)
        sleep(1)
        keep(app, "20-archived")
    }

    @MainActor private func keep(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name; shot.lifetime = .keepAlways
        add(shot)
    }
}
