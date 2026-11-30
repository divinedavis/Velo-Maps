import XCTest

/// The Home Screen widget and the Control Center control open the app through velomaps://
/// links (Shared/DeepLink.swift). Each must land on the right screen.
final class WidgetLinkUITests: XCTestCase {
    /// PlacesStore.demoSymphonySpace: the demo "Symphony Space" recent.
    static let symphonySpace = "5E1A0000-0000-4000-8000-000000000001"

    private func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-mockLocation", "40.7836,-73.9800", "-resetSettings", "YES"] + extra
        app.launch()
        return app
    }

    func testWhereToOpensSearch() {
        let app = launch(["-demoPlaces", "YES"])
        XCTAssertTrue(app.textFields["where-to"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["category-gas"].exists, "search isn't open yet")
        app.open(URL(string: "velomaps://search")!)
        XCTAssertTrue(app.buttons["category-gas"].waitForExistence(timeout: 10), "the search screen should open")
        XCTAssertTrue(app.buttons["recent-search"].firstMatch.exists)
    }

    func testRecentPlaceStartsNavigation() {
        let app = launch(["-demoPlaces", "YES"])
        XCTAssertTrue(app.textFields["where-to"].waitForExistence(timeout: 10))
        app.open(URL(string: "velomaps://navigate?id=\(Self.symphonySpace)")!)
        XCTAssertTrue(app.descendants(matching: .any)["trip-card"].waitForExistence(timeout: 40),
                      "a widget tap on a recent should start the trip")
        XCTAssertTrue(app.buttons["end-ride"].firstMatch.exists)
    }

    func testRemovedPlaceSaysSo() {
        let app = launch()
        XCTAssertTrue(app.textFields["where-to"].waitForExistence(timeout: 10))
        app.open(URL(string: "velomaps://navigate?id=\(UUID().uuidString)")!)
        let message = app.staticTexts["home-error"]
        XCTAssertTrue(message.waitForExistence(timeout: 10))
        XCTAssertEqual(message.label, "That place isn't in your Places or Recents any more.")
        XCTAssertFalse(app.descendants(matching: .any)["trip-card"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["pending-navigation"].exists)
    }

    /// Searching while driving means adding a stop: the link opens Add Stop's search.
    func testSearchWhileDrivingOpensAddStop() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "drive", "-paused", "YES", "-resetSettings", "YES"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["trip-card"].waitForExistence(timeout: 15))
        app.open(URL(string: "velomaps://search")!)
        XCTAssertTrue(app.buttons["close-add-stop"].waitForExistence(timeout: 10), "Add Stop should open")
        app.buttons["close-add-stop"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["trip-card"].waitForExistence(timeout: 5))
    }
}
