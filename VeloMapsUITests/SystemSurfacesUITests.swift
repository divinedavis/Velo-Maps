import XCTest

/// The trip outside the app: its Live Activity in the Dynamic Island and on the Lock Screen,
/// read off SpringBoard. Until 11/30 the activity had only unit tests (LiveActivityTests) and
/// had never been seen on screen.
///
/// Here, not in the iOS 27 target: the iOS 27.1 runtime's only iPhone (the iPhone Duo) has no
/// Dynamic Island, and the ship's iPhone 17 Pro does. The demo ride's activity is started with
/// -demoLiveActivity YES. Assertions are on the trip's own words (its destination), never on
/// "Velo Maps": the app's icon behind the island would match that with no activity at all.
final class SystemSurfacesUITests: XCTestCase {
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    /// Route.hhDrive's destination.
    private let destination = "West 96th"

    override func setUp() {
        continueAfterFailure = true
        // "Allow Live Activities from Velo Maps?" sits under the Lock Screen card.
        addUIInterruptionMonitor(withDescription: "system dialog") { alert in
            for label in ["Allow", "OK"] where alert.buttons[label].exists {
                alert.buttons[label].tap()
                return true
            }
            return false
        }
    }

    private func shot(_ name: String) {
        let s = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        s.name = name
        s.lifetime = .keepAlways
        add(s)
    }

    private func onSpringboard(_ predicate: String) -> XCUIElement {
        springboard.descendants(matching: .any).matching(NSPredicate(format: predicate)).firstMatch
    }

    func testTheTripShowsInTheDynamicIslandAndOnTheLockScreen() {
        let app = XCUIApplication()
        app.launchArguments += ["-demo", "drive", "-paused", "YES", "-progress", "0.25", "-demoLiveActivity", "YES"]
        app.launch()
        XCTAssertTrue(app.buttons["End ride"].waitForExistence(timeout: 30)
                      || app.staticTexts["End ride"].waitForExistence(timeout: 5), "the demo ride should be up")
        sleep(4)   // the activity starts 1.5 s after launch
        shot("in-app")

        // One press does not always leave the app (it stayed in front once in three runs,
        // 11/30, and the "island" screenshots were of the app's own turn banner).
        XCUIDevice.shared.press(.home)
        if !app.wait(for: .runningBackground, timeout: 4) {
            // The Home button was ignored (seen twice): bring SpringBoard forward itself.
            springboard.activate()
            _ = app.wait(for: .runningBackground, timeout: 6)
        }
        XCTAssertNotEqual(app.state, .runningForeground, "the app should be behind the Home Screen")
        sleep(3)
        shot("dynamic-island-compact")

        // Expanded: a long press on the island (~32 pt down).
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.037)).press(forDuration: 1.2)
        // The street to turn onto (its spoken label is the whole instruction); the
        // destination is no longer on the island.
        let expanded = onSpringboard("label CONTAINS 'West 72nd'")
        XCTAssertTrue(expanded.waitForExistence(timeout: 5), "the expanded island names the street to turn onto")
        XCTAssertFalse(onSpringboard("label CONTAINS '\(destination)'").exists, "the island leaves the destination out")
        shot("dynamic-island-expanded")
        XCUIDevice.shared.press(.home)
        sleep(1)

        // Lock Screen (a simulator-only private selector; skipped if gone).
        let lock = NSSelectorFromString("pressLockButton")
        guard XCUIDevice.shared.responds(to: lock) else { return }
        XCUIDevice.shared.perform(lock)
        sleep(2)
        XCUIDevice.shared.perform(lock)   // wake to the Lock Screen
        let card = onSpringboard("label CONTAINS '\(destination)'")
        XCTAssertTrue(card.waitForExistence(timeout: 10), "the trip should be on the Lock Screen")
        shot("lock-screen")
        XCUIDevice.shared.press(.home)
    }

    /// Closing the app from the app switcher takes the trip out of the island with it (owner,
    /// 11/30, with a recording: the island stayed after the app was swiped away).
    func testClosingTheAppFromTheSwitcherRemovesTheTrip() {
        let app = XCUIApplication()
        app.launchArguments += ["-demo", "drive", "-paused", "YES", "-progress", "0.25", "-demoLiveActivity", "YES"]
        app.launch()
        XCTAssertTrue(app.buttons["End ride"].waitForExistence(timeout: 30)
                      || app.staticTexts["End ride"].waitForExistence(timeout: 5), "the demo ride should be up")
        sleep(4)   // the activity starts 1.5 s after launch

        // The app switcher: up from the bottom edge, and hold.
        let bottom = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.997))
        bottom.press(forDuration: 0.1, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55)),
                     withVelocity: .slow, thenHoldForDuration: 1.2)
        sleep(1)
        shot("app-switcher")
        // Flick the app's card off the top.
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.02)),
                   withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 10), "the app should have been closed from the switcher")
        XCUIDevice.shared.press(.home)
        sleep(3)
        shot("after-closing-the-app")
        XCTAssertFalse(onSpringboard("label CONTAINS '300 ft' OR label CONTAINS 'West 72nd'").exists,
                       "the trip should be gone from the Dynamic Island once the app is closed")
    }
}
