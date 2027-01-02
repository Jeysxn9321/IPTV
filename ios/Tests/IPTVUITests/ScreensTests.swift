import XCTest

/// Walks through the app on the generated provider (Tests/demo/server.py) and keeps a picture of every screen.
final class ScreensTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() { continueAfterFailure = true }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = "shot-" + name
        a.lifetime = .keepAlways
        add(a)
    }

    private func logIn() {
        app.launch()
        let url = app.textFields["URL"]
        guard url.waitForExistence(timeout: 20) else { return }
        url.tap(); url.typeText("http://127.0.0.1:8899")
        let account = app.textFields["Account"]
        account.tap(); account.typeText("demo")
        let password = app.secureTextFields["Password"]
        password.tap(); password.typeText("demo\n")
        XCTAssertTrue(app.staticTexts["Aurora One"].firstMatch.waitForExistence(timeout: 20))
    }

    func testScreens() {
        logIn()
        sleep(6)
        shot("01-home")
        app.staticTexts["Meridian"].firstMatch.tap()
        sleep(8)
        shot("02-player")
    }
}
