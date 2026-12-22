import XCTest

/// Walks the main screens with sample songs and saves a picture of each.
final class ScreensTests: XCTestCase {
    func testMainScreens() {
        let app = XCUIApplication()
        app.launchArguments = ["-uitest"]
        app.launch()
        XCTAssertTrue(app.buttons["playMix"].waitForExistence(timeout: 30))
        XCTAssertTrue(app.staticTexts["Made for right now"].exists)
        snap("1-home")

        app.tabBars.buttons["Library"].tap()
        XCTAssertTrue(app.staticTexts["Late Drives"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["6 songs, 1 not found"].exists)
        snap("2-library")

        app.staticTexts["Late Drives"].tap()
        XCTAssertTrue(app.buttons["Shuffle"].waitForExistence(timeout: 10))
        snap("3-playlist")

        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["Add"].tap()
        app.buttons["Import music"].tap()
        XCTAssertTrue(app.buttons["Choose Spotify data files"].waitForExistence(timeout: 10))
        snap("4-import")
    }

    private func snap(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
