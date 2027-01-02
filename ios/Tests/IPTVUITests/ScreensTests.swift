import XCTest

/// Walks through the app on the generated provider (Tests/demo/server.py) and keeps a picture of every screen.
final class ScreensTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() { continueAfterFailure = true }

    private func shot(_ name: String) {
        // Straight to the Mac's disk: the picture is kept even if the run is stopped.
        guard let to = ProcessInfo.processInfo.environment["SHOTS"] else { return }
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(to)-\(name).png"))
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

    private func element(_ name: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@ OR label == %@", name, name)).firstMatch
    }

    /// Taps a control and gives the panel time to settle; a control that is missing is a failure, not a crash.
    private func tap(_ name: String, wait: UInt32 = 2, line: UInt = #line) {
        let e = element(name)
        guard e.waitForExistence(timeout: 8) else { return XCTFail("no \(name)", line: line) }
        e.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        sleep(wait)
    }

    private func touchPicture(_ x: Double = 0.3, _ y: Double = 0.4) {
        app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)).tap()
        sleep(1)
    }

    /// Opens one of the sections: on a phone they are under the picture, on a wide screen beside it.
    private func section(_ name: String) { tap("bar." + name, wait: 3) }

    func testScreens() {
        logIn()
        sleep(8)
        shot("01-live")
        tap("row3", wait: 2)
        shot("02-zapped")
        sleep(8)
        shot("03-quiet")
        tap("scope")
        shot("04-scopes")
        touchPicture(0.5, 0.95)
        section("guide")
        shot("05-guide")
        section("movies")
        shot("06-films")
        section("series")
        shot("07-series")
        tap("Undertow", wait: 3)
        shot("08-episodes")
        section("search")
        let field = element("searchField")
        if field.waitForExistence(timeout: 5) { field.tap(); field.typeText("aur") }
        sleep(2)
        shot("09-search")
        section("settings")
        shot("10-settings")
        section("remote")
        shot("11-remote")
        tap("key1", wait: 0)
        shot("12-digits")
        tap("key2", wait: 4)
        shot("13-number-12")
        section("movies")
        tap("Orbit", wait: 7)
        shot("14-film")
    }

    func testSideways() {
        logIn()
        sleep(4)
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(3)
        shot("20-sideways")
        touchPicture()
        shot("21-controls")
        if !element("Channels").exists { touchPicture() }
        tap("Channels")
        shot("22-list")
        touchPicture()
        sleep(1)
        if !element("Guide TV").exists { touchPicture() }
        tap("Guide TV", wait: 3)
        shot("23-guide")
        XCUIDevice.shared.orientation = .portrait
    }

    func testTabletop() {
        logIn()
        sleep(4)
        touchPicture(0.3, 0.2)
        if !element("More").exists { touchPicture(0.3, 0.2) }
        tap("More")
        shot("30-more")
        tap("Tabletop mode", wait: 4)
        shot("31-tabletop")
    }
}
