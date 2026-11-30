import XCTest
import AppIntentsTesting

/// Siri and Shortcuts intents, run through Apple's AppIntentsTesting (Xcode 27, iOS 27
/// simulators and devices) against the app launched here.
///
/// These live in their own test target (VeloMapsIntentUITests, scheme VeloMapsIntents) and run
/// only on an iOS 27 simulator: AppIntentsTesting needs AppIntentsTypeSupport, which iOS 26
/// does not have, so a test bundle that links it cannot even load there. In the main UI-test
/// target it stopped every UI test from running on the iOS 26.4 simulator (ship of 2026-11-30).
///
/// Intents and entities are looked up by type name; scripts/check_test_coverage.py checks each
/// name is still declared in the app.
final class AppIntentsUITests: XCTestCase {
    static let bundleID = "com.divinedavis.velomaps"
    /// The demo recent place (-demoPlaces YES); the same id WidgetLinkUITests uses.
    static let symphonySpace = "5E1A0000-0000-4000-8000-000000000001"

    private func launchDemoDrive() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "drive", "-paused", "YES", "-resetSettings", "YES", "-demoPlaces", "YES"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["trip-card"].waitForExistence(timeout: 15))
        return app
    }

    @MainActor
    func testReportPotholeIntentMarksTheTrip() async throws {
        let app = launchDemoDrive()
        let defs = IntentDefinitions(bundleIdentifier: Self.bundleID)
        let result = try await defs.intents["ReportPotholeIntent"].makeIntent().run()
        XCTAssertEqual(try result.value.as(String.self), "Pothole reported.")
        let toast = app.descendants(matching: .any)["report-toast"]
        XCTAssertTrue(toast.waitForExistence(timeout: 10), "the ride screen should confirm the report")
        XCTAssertTrue(toast.staticTexts["Pothole reported for all riders"].exists)
    }

    @MainActor
    func testReportIncidentIntentTakesAKind() async throws {
        let app = launchDemoDrive()
        let defs = IntentDefinitions(bundleIdentifier: Self.bundleID)
        let police = defs.enums["IncidentKind"].makeCase("police")
        let result = try await defs.intents["ReportIncidentIntent"].makeIntent(kind: police).run()
        XCTAssertEqual(try result.value.as(String.self), "Police reported.")
        XCTAssertTrue(app.descendants(matching: .any)["report-toast"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testStopNavigationIntentEndsTheTrip() async throws {
        let app = launchDemoDrive()
        let defs = IntentDefinitions(bundleIdentifier: Self.bundleID)
        let result = try await defs.intents["StopNavigationIntent"].makeIntent().run()
        XCTAssertTrue(try result.value.as(String.self).hasPrefix("Navigation to "))
        XCTAssertTrue(app.textFields["where-to"].waitForExistence(timeout: 10), "back on Home")
    }

    /// Apple's maps schema version (what Siri uses on iOS 27 without set phrases).
    @MainActor
    func testSchemaReportIncidentIntent() async throws {
        let app = launchDemoDrive()
        let defs = IntentDefinitions(bundleIdentifier: Self.bundleID)
        let closed = defs.enums["MapsIncident"].makeCase("roadClosed")
        try await defs.intents["MapsReportIncident"].makeIntent(incident: closed).run()
        let toast = app.descendants(matching: .any)["report-toast"]
        XCTAssertTrue(toast.waitForExistence(timeout: 10))
        XCTAssertTrue(toast.staticTexts["Road closed reported for all riders"].exists)
    }

    /// "Navigate to Symphony Space with Velo Maps": a recent place → a live trip (network route).
    @MainActor
    func testNavigateIntentStartsATripToARecent() async throws {
        let app = XCUIApplication()
        app.launchArguments = ["-mockLocation", "40.7836,-73.9800", "-resetSettings", "YES", "-demoPlaces", "YES"]
        app.launch()
        XCTAssertTrue(app.textFields["where-to"].waitForExistence(timeout: 10))
        let defs = IntentDefinitions(bundleIdentifier: Self.bundleID)
        let place = defs.entities["VeloPlaceEntity"].makeReference(identifier: Self.symphonySpace)
        let result = try await defs.intents["NavigateIntent"].makeIntent(place: place).run()
        XCTAssertTrue(try result.value.as(String.self).hasPrefix("Starting navigation to Symphony Space."))
        XCTAssertTrue(app.descendants(matching: .any)["trip-card"].waitForExistence(timeout: 15), "navigation should start")
    }

    /// The Control Center control's intent hands the system velomaps://search.
    @MainActor
    func testOpenSearchIntentOpensSearch() async throws {
        let app = XCUIApplication()
        app.launchArguments = ["-mockLocation", "40.7836,-73.9800", "-resetSettings", "YES", "-demoPlaces", "YES"]
        app.launch()
        XCTAssertTrue(app.textFields["where-to"].waitForExistence(timeout: 10))
        try await IntentDefinitions(bundleIdentifier: Self.bundleID).intents["OpenSearchIntent"].makeIntent().run()
        XCTAssertTrue(app.buttons["category-gas"].waitForExistence(timeout: 10), "search should open")
    }

    @MainActor
    func testPlaceQueryFindsTheRidersRecents() async throws {
        _ = launchDemoDrive()
        let places = IntentDefinitions(bundleIdentifier: Self.bundleID).entities["VeloPlaceEntity"]
        let found = try await places.entities(matching: "Symphony")
        XCTAssertEqual(found.first?.identifier.instanceIdentifier, Self.symphonySpace)
        let suggested = try await places.suggestedEntities()
        XCTAssertGreaterThanOrEqual(suggested.count, 4, "Home, Work, a saved place and the recents")
    }
}
