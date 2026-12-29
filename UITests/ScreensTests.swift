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
        XCTAssertTrue(app.staticTexts["New from your artists"].exists)
        snap("1-home")
        app.buttons["stats"].tap()
        XCTAssertTrue(app.staticTexts["Top artists"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["minutes"].exists || app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'minutes'")).firstMatch.exists)
        snap("1-stats")
        app.buttons["More"].firstMatch.tap()
        app.buttons["Listening history"].tap()
        XCTAssertTrue(app.textFields["statsName"].waitForExistence(timeout: 10))
        snap("1-history")
        app.buttons["Done"].tap()
        app.navigationBars.buttons.firstMatch.tap()
        labeled("Overpass", in: app).tap()
        XCTAssertTrue(labeled("Second Wind", in: app).waitForExistence(timeout: 10))
        snap("1-release")
        app.navigationBars.buttons.firstMatch.tap()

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
        // Some iOS versions fold the bar down to the last tab while searching.
        if !app.tabBars.buttons["Home"].waitForExistence(timeout: 3) { app.tabBars.buttons["Library"].tap() }
        app.tabBars.buttons["Home"].tap()
        app.buttons["playMix"].tap()
        XCTAssertTrue(app.alerts.buttons["OK"].waitForExistence(timeout: 15))
        app.alerts.buttons["OK"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["miniProgress"].firstMatch.exists)
        snap("9-mini-player")
        app.buttons["miniPlayer"].tap()
        XCTAssertTrue(app.buttons["like"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["outputDevice"].label, "AirPods Pro")
        snap("9-player")
        app.buttons["Shuffle off"].tap()
        XCTAssertTrue(app.buttons["Shuffle on"].waitForExistence(timeout: 5))
        app.buttons["Shuffle on"].tap()
        XCTAssertTrue(app.buttons["Smart shuffle on"].waitForExistence(timeout: 5))
        app.buttons["Lyrics"].tap()
        XCTAssertTrue(app.buttons["And I am almost home"].waitForExistence(timeout: 5))
        sleep(1)
        snap("10-lyrics")
        app.buttons["Queue"].tap()
        XCTAssertTrue(app.staticTexts["Up next"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Add '")).firstMatch.waitForExistence(timeout: 5))
        snap("10-queue")
        // Covers and names follow the finger to the next song and back.
        app.buttons["Queue"].tap()
        let before = app.descendants(matching: .any).matching(identifier: "songTitle").firstMatch.label
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.35))
            .press(forDuration: 0.05, thenDragTo: app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.35)))
        if app.alerts.buttons["OK"].waitForExistence(timeout: 15) { app.alerts.buttons["OK"].tap() }
        XCTAssertNotEqual(app.descendants(matching: .any).matching(identifier: "songTitle").firstMatch.label, before)
        snap("10-swiped")
        app.buttons["Smart shuffle on"].tap()
        XCTAssertTrue(app.buttons["Shuffle off"].waitForExistence(timeout: 5))

        // The name opens a popup with the album and everyone on the song.
        let name = app.descendants(matching: .any).matching(identifier: "songTitle").firstMatch
        sleep(1)
        name.tap()
        // Menu buttons only answer to their first line. The guest is the last artist.
        let artists = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Go to artist'"))
        XCTAssertTrue(artists.firstMatch.waitForExistence(timeout: 5))
        let guest = artists.element(boundBy: artists.count - 1)
        XCTAssertTrue(labeled("Go to album", in: app).exists)
        snap("15-popup")
        guest.tap()
        XCTAssertTrue(app.staticTexts["Your songs"].waitForExistence(timeout: 10))
        XCTAssertTrue(labeled("In Late Drives", in: app).exists)
        XCTAssertTrue(app.staticTexts["Top songs"].waitForExistence(timeout: 10))
        snap("15-artist")
        app.swipeUp()
        XCTAssertTrue(app.staticTexts["Albums"].waitForExistence(timeout: 5))
        snap("15-artist-albums")
        labeled("High Water", in: app).tap()
        XCTAssertTrue(labeled("Second Wind", in: app).waitForExistence(timeout: 10))
        snap("15-album")
        app.buttons["miniPlayer"].tap()
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        name.tap()
        labeled("Go to album", in: app).tap()
        XCTAssertTrue(labeled("Harbor Lights", in: app).waitForExistence(timeout: 10))
        snap("15-song-album")
    }

    func testFirstOpen() {
        let app = XCUIApplication()
        app.launchArguments = ["-uitest", "-empty"]
        app.launch()
        XCTAssertTrue(app.buttons["spotifyLogin"].waitForExistence(timeout: 30))
        snap("0-first-open")
    }

    /// Apple Music is off in screen tests, so looking songs up fails. The playlists must stay, with a way to carry on.
    func testFailedLookupKeepsPlaylists() {
        let app = XCUIApplication()
        app.launchArguments = ["-uitest", "-empty", "-imported"]
        app.launch()
        XCTAssertTrue(app.buttons["retryImport"].waitForExistence(timeout: 30))
        XCTAssertTrue(app.staticTexts["Liked Songs"].exists)
        XCTAssertFalse(app.buttons["spotifyLogin"].exists)
        XCTAssertTrue(app.buttons["Share report"].waitForExistence(timeout: 30))
        snap("13-failed-lookup")
    }

    /// Sends a real report, which proves the mailbox and the encryption work.
    func testReportIsSent() {
        let app = XCUIApplication()
        app.launchArguments = ["-uitest", "-sends"]
        app.launch()
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.sliders["crossfade"].waitForExistence(timeout: 10))
        snap("14-audio")
        app.swipeUp()
        let send = app.buttons["Send a report now"]
        XCTAssertTrue(send.waitForExistence(timeout: 10))
        send.tap()
        XCTAssertTrue(app.buttons["Sent"].waitForExistence(timeout: 40))
        snap("14-settings")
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

        // The page is ready for taps once the note under it shows and its scripts have settled.
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "This is Spotify")).firstMatch.waitForExistence(timeout: 30))
        sleep(4)

        // iOS tries its own sheet first, and without an Apple account it falls back to Apple's page.
        let apple = app.webViews.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Continue with Apple")).firstMatch
        XCTAssertTrue(apple.waitForExistence(timeout: 30))
        apple.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Asking your iPhone")).firstMatch.waitForExistence(timeout: 5))
        snap("12-apple-asking")
        // Apple's page puts the cursor in its email field, which opens the keyboard.
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 40))
        sleep(2)
        snap("12-apple-login")
    }

    private func labeled(_ text: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    private func snap(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
