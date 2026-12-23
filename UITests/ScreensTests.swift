import XCTest

/// Walks the main screens with sample songs and saves a picture of each.
final class ScreensTests: XCTestCase {
    func testMainScreens() {
        continueAfterFailure = true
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
        for (index, shelf) in ["Artists", "Albums", "Songs"].enumerated() {
            app.buttons[shelf].tap()
            snap("\(3 + index)-\(shelf.lowercased())")
        }
        app.buttons["Playlists"].tap()

        app.buttons["Add"].tap()
        app.buttons["Import music"].tap()
        XCTAssertTrue(app.buttons["spotifyLogin"].waitForExistence(timeout: 10))
        snap("6-import")
        app.buttons["Done"].tap()

        app.staticTexts["Late Drives"].tap()
        XCTAssertTrue(app.buttons["Shuffle"].waitForExistence(timeout: 10))
        snap("7-playlist")

        app.tabBars.buttons["Search"].tap()
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Indie"].waitForExistence(timeout: 10))
        snap("8-search")

        // Sample songs have no audio, so playing one explains that and leaves it in the player.
        app.tabBars.buttons["Home"].tap()
        app.buttons["playMix"].tap()
        XCTAssertTrue(app.alerts.buttons["OK"].waitForExistence(timeout: 15))
        app.alerts.buttons["OK"].tap()
        app.buttons["miniPlayer"].tap()
        XCTAssertTrue(app.buttons["like"].waitForExistence(timeout: 10))
        snap("9-player")
        app.buttons["Queue"].tap()
        XCTAssertTrue(app.staticTexts["Up next"].waitForExistence(timeout: 5))
        snap("10-queue")
    }

    func testFirstOpen() {
        let app = XCUIApplication()
        app.launchArguments = ["-uitest", "-empty"]
        app.launch()
        XCTAssertTrue(app.buttons["spotifyLogin"].waitForExistence(timeout: 30))
        snap("0-first-open")
    }

    /// Opens the real login. Reaching Spotify's page proves the import page still loads and its button still works.
    func testSpotifyLoginOpens() {
        let app = XCUIApplication()
        app.launchArguments = ["-uitest", "-empty"]
        app.launch()
        XCTAssertTrue(app.buttons["spotifyLogin"].waitForExistence(timeout: 30))
        app.buttons["spotifyLogin"].tap()
        let reached = app.webViews.textFields.firstMatch.waitForExistence(timeout: 60)
        snap("11-spotify-login")
        XCTAssertTrue(reached)

        // Each button must lead somewhere. The picture shows where.
        for name in ["Apple", "Facebook"] {
            let button = app.webViews.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Continue with \(name)")).firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 30), name)
            button.tap()
            let left = expectation(for: NSPredicate(format: "exists == false OR isHittable == false"), evaluatedWith: button)
            XCTAssertEqual(XCTWaiter.wait(for: [left], timeout: 25), .completed, name)
            sleep(6)
            snap("12-\(name.lowercased())-login")
            if name == "Apple" {
                app.terminate()
                app.launch()
                app.buttons["spotifyLogin"].tap()
            }
        }
    }

    private func snap(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
