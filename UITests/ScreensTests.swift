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

        app.swipeUp()
        snap("2-home-lower")

        app.tabBars.buttons["Library"].tap()
        XCTAssertTrue(app.staticTexts["Late Drives"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["6 songs, 1 not found"].exists)
        snap("3-library")
        for (index, shelf) in ["Artists", "Albums", "Songs"].enumerated() {
            app.buttons[shelf].tap()
            snap("\(4 + index)-\(shelf.lowercased())")
        }
        app.buttons["Playlists"].tap()

        app.staticTexts["Late Drives"].tap()
        XCTAssertTrue(app.buttons["Shuffle"].waitForExistence(timeout: 10))
        snap("7-playlist")

        // Sample songs have no audio, so this only opens the player.
        app.buttons["Play"].firstMatch.tap()
        if app.alerts.buttons["OK"].waitForExistence(timeout: 8) { app.alerts.buttons["OK"].tap() }
        app.buttons["miniPlayer"].tap()
        XCTAssertTrue(app.buttons["like"].waitForExistence(timeout: 10))
        snap("8-player")
        app.buttons["Queue"].tap()
        snap("9-queue")
    }

    private func snap(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
