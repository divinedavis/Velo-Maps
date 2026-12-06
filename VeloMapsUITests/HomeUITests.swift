import XCTest

/// The real app: the Apple Maps-style sheet → pick a place → route preview → Start → live
/// navigation. Uses a fixed test location (no permission prompt) and the network for search
/// and routing.
final class HomeUITests: XCTestCase {
    private func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-mockLocation", "40.7836,-73.9800", "-resetSettings", "YES"] + extra
        app.launch()
        return app
    }

    func testSearchPreviewAndStartNavigation() {
        let app = launch()
        let field = app.textFields["where-to"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), "home screen should open on Where to?")
        XCTAssertFalse(app.descendants(matching: .any)["trip-card"].exists, "no demo ride on launch")
        XCTAssertFalse(app.staticTexts["Turn on Location for Velo Maps in Settings to navigate."].exists)
        field.tap()
        field.typeText("Symphony Space")
        let result = app.buttons["search-result"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 20), "no search results")
        result.tap()

        let start = app.buttons["start-navigation"]
        XCTAssertTrue(start.waitForExistence(timeout: 25), "no route preview")
        XCTAssertTrue(app.descendants(matching: .any)["route-preview"].exists)
        // The preview is about the place: no search field on it (owner, 12/6).
        XCTAssertFalse(app.textFields["where-to"].exists, "Where to? should hide during a route preview")
        XCTAssertEqual(app.staticTexts["preview-name"].label, "Symphony Space")
        // Start is on screen on the half sheet, not pushed below it by a Look Around image (11/22).
        XCTAssertTrue(start.isHittable, "Start should be visible without dragging the sheet up")
        XCTAssertFalse(app.descendants(matching: .any)["look-around"].exists)
        // The search is remembered under Recents.
        app.buttons["cancel-preview"].tap()
        XCTAssertTrue(app.buttons["recent-row"].firstMatch.waitForExistence(timeout: 5), "search not in Recents")
        app.buttons["recent-row"].firstMatch.tap()
        XCTAssertTrue(start.waitForExistence(timeout: 25), "recent did not route")
        start.tap()
        XCTAssertTrue(app.descendants(matching: .any)["trip-card"].waitForExistence(timeout: 10), "navigation did not start")
    }

    /// The blue dot opens in the middle of the map left above the half sheet, like Apple Maps
    /// (owner, 11/30), not in the middle of the screen where it touched the sheet's top edge.
    func testLocationDotCentredAboveTheSheet() {
        let app = launch()
        XCTAssertTrue(app.textFields["where-to"].waitForExistence(timeout: 10))
        let dot = app.descendants(matching: .any)["you-dot"]
        XCTAssertTrue(dot.waitForExistence(timeout: 10), "no location dot")
        let screen = app.windows.firstMatch.frame
        let sheetTop = screen.height * 0.55                     // half detent = 45% of the screen
        let topInset = app.statusBars.firstMatch.exists ? app.statusBars.firstMatch.frame.maxY : 54
        let expected = (topInset + sheetTop) / 2
        // The camera eases in; wait for it to settle near the middle of the visible map.
        let settled = NSPredicate { _, _ in abs(dot.frame.midY - expected) < 40 }
        let ok = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: settled, object: nil)], timeout: 8)
        XCTAssertEqual(ok, .completed, "dot at y=\(dot.frame.midY), expected ~\(expected) (sheet top \(sheetTop))")
        XCTAssertEqual(dot.frame.midX, screen.midX, accuracy: 20)
    }

    /// Pulled down to its smallest size, the sheet is only the search field: nothing from the
    /// list poking out under it, and the field near the bottom with even margins (owner, 12/2).
    func testSmallestSheetIsJustTheSearchField() {
        let app = launch()
        let field = app.textFields["where-to"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["place-home"].waitForExistence(timeout: 5), "half sheet shows Places")
        let screen = app.windows.firstMatch.frame
        // Drag from the grabber, just above the field, to the bottom of the screen.
        let grab = field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: -0.45))
        grab.press(forDuration: 0.1, thenDragTo: app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.99)))
        let low = NSPredicate { _, _ in field.frame.maxY > screen.height - 70 }
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: low, object: nil)], timeout: 5), .completed,
                       "sheet did not drop to its smallest size (field maxY \(field.frame.maxY))")
        XCTAssertTrue(field.isHittable)
        let gone = NSPredicate(format: "exists == false OR hittable == false")
        expectation(for: gone, evaluatedWith: app.buttons["place-home"])
        waitForExpectations(timeout: 3)
        // The map's "Legal" link moves up with the sheet instead of hiding under it.
        let legal = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", "Legal")).firstMatch
        if legal.exists {
            XCTAssertLessThan(legal.frame.maxY, field.frame.minY - 12, "Legal (\(legal.frame)) under the sheet (field \(field.frame))")
        }
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "smallest-sheet"; shot.lifetime = .keepAlways
        add(shot)
    }

    /// The OpenStreetMap credit and the "directions are a guide" notice are on Home, and the
    /// credit is on the route preview (App Store, 12/3).
    func testDataCreditOnHomeAndRoutePreview() {
        let app = launch(["-demoPlaces", "YES"])
        let credit = app.descendants(matching: .any)["data-credit"]
        XCTAssertTrue(app.textFields["where-to"].waitForExistence(timeout: 10))
        app.swipeUp()
        XCTAssertTrue(credit.waitForExistence(timeout: 5), "no OpenStreetMap credit on Home")
        XCTAssertTrue(app.links["OpenStreetMap contributors"].exists || app.buttons["OpenStreetMap contributors"].exists)
        XCTAssertTrue(app.staticTexts["Directions and speed limits are a guide. Always follow road signs, signals and the law."].exists)
        app.swipeDown()
        app.buttons["place-home"].tap()
        XCTAssertTrue(app.buttons["start-navigation"].waitForExistence(timeout: 25), "Home did not route")
        XCTAssertTrue(app.descendants(matching: .any)["route-preview"].descendants(matching: .any)["data-credit"].exists)
    }

    /// Search rows say what kind of place each is and whether it's open (owner, 12/6), like
    /// Apple Maps: a green "Open" or red "Closed" before the address.
    func testSearchRowsShowOpenOrClosed() {
        let app = launch(["-demoPlaceDetails", "YES"])
        let field = app.textFields["where-to"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("Starbucks")
        XCTAssertTrue(app.buttons["search-result"].firstMatch.waitForExistence(timeout: 20), "no search results")
        let open = app.descendants(matching: .any)["row-open"].firstMatch
        let closed = app.descendants(matching: .any)["row-closed"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 15) || closed.waitForExistence(timeout: 1),
                      "no Open/Closed on any row")
        if open.exists { XCTAssertEqual(open.label, "Open") }
        if closed.exists { XCTAssertEqual(closed.label, "Closed") }
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "search-rows"; shot.lifetime = .keepAlways
        add(shot)
        // Pick the open row: the preview says what kind of place it is and whether it's open.
        app.buttons.matching(identifier: "search-result").containing(.any, identifier: "row-open").firstMatch.tap()
        XCTAssertTrue(app.buttons["start-navigation"].waitForExistence(timeout: 25), "no route preview")
        XCTAssertTrue(app.staticTexts["preview-kind"].waitForExistence(timeout: 5), "no kind of place on the preview")
        XCTAssertEqual(app.staticTexts["preview-kind"].label, "Clothing Store")
        XCTAssertTrue(app.descendants(matching: .any)["preview-open"].label.hasPrefix("Open"))
        XCTAssertTrue(app.buttons["start-navigation"].isHittable, "Start must stay on the half sheet")
        let card = XCTAttachment(screenshot: app.screenshot())
        card.name = "preview-card"; card.lifetime = .keepAlways
        add(card)
    }

    /// The preview offers other ways to go (owner, 12/6): tapping one's time picks it, and the
    /// old route becomes an alternative. Apple decides how many exist, so the test adapts.
    func testPickingAnAlternateRoute() {
        let app = launch()
        let field = app.textFields["where-to"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("Brooklyn Museum")
        let result = app.buttons["search-result"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 20))
        result.tap()
        XCTAssertTrue(app.buttons["start-navigation"].waitForExistence(timeout: 25), "no route preview")
        let alt = app.buttons["alternate-route"].firstMatch
        guard alt.waitForExistence(timeout: 3) else { return }      // Apple found only one way
        let count = app.buttons.matching(identifier: "alternate-route").count
        let before = app.staticTexts["preview-time"].exists ? app.staticTexts["preview-time"].label : ""
        alt.tap()
        XCTAssertTrue(app.buttons["start-navigation"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(identifier: "alternate-route").count, count, "the old route should become an alternative")
        _ = before
    }

    func testPlacesRowRoutesHome() {
        let app = launch(["-demoPlaces", "YES"])
        let home = app.buttons["place-home"]
        XCTAssertTrue(home.waitForExistence(timeout: 10), "no Places row")
        XCTAssertTrue(app.buttons["place-work"].exists)
        XCTAssertTrue(app.buttons["place-pinned"].exists)
        home.tap()
        XCTAssertTrue(app.buttons["start-navigation"].waitForExistence(timeout: 25), "Home did not route")
        XCTAssertTrue(app.buttons["save-place"].exists)
    }

    /// The Places buttons and the location mark can be drawn other ways (`-placeStyle`,
    /// `-dotStyle`: looks the owner is choosing between, 12/2). Whatever the look, every
    /// button is there to tap and the mark is on the map. One style per layout.
    func testPlacesButtonsWorkInEveryLayout() {
        for (place, dot) in [("3", "2"), ("7", "7"), ("9", "5")] {
            let app = launch(["-demoPlaces", "YES", "-placeStyle", place, "-dotStyle", dot])
            let home = app.buttons["place-home"]
            XCTAssertTrue(home.waitForExistence(timeout: 10), "style \(place): no Home button")
            XCTAssertTrue(home.isHittable, "style \(place): Home cannot be tapped")
            XCTAssertTrue(app.buttons["place-work"].isHittable, "style \(place): Work cannot be tapped")
            XCTAssertTrue(app.buttons["place-pinned"].exists, "style \(place): no saved place")
            XCTAssertGreaterThanOrEqual(home.frame.height, 44, "style \(place): too small to tap")
            XCTAssertTrue(app.descendants(matching: .any)["you-dot"].waitForExistence(timeout: 10), "dot style \(dot): no location mark")
            app.terminate()
        }
    }

    func testSettingHomeFromSearch() {
        let app = launch()
        let home = app.buttons["place-home"]
        XCTAssertTrue(home.waitForExistence(timeout: 10))
        XCTAssertEqual(home.label, "Add Home")
        home.tap()
        XCTAssertTrue(app.staticTexts["picking-hint"].waitForExistence(timeout: 5))
        app.textFields["where-to"].typeText("Symphony Space")
        let result = app.buttons["search-result"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 20), "no search results")
        result.tap()
        let set = NSPredicate(format: "label BEGINSWITH 'Home, '")
        expectation(for: set, evaluatedWith: home)
        waitForExpectations(timeout: 15)
        XCTAssertFalse(app.buttons["start-navigation"].exists, "setting Home must not start a route")
    }

    func testMapModesSwitchToSatellite() {
        let app = launch()
        let modes = app.buttons["map-modes"]
        XCTAssertTrue(modes.waitForExistence(timeout: 10))
        modes.tap()
        let satellite = app.buttons["map-mode-satellite"]
        XCTAssertTrue(satellite.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["map-mode-explore"].isSelected, "Explore is the default")
        satellite.tap()
        XCTAssertTrue(satellite.isSelected)
        XCTAssertTrue(app.switches["traffic-toggle"].exists)
        // The driving settings moved here from the driving card (11/28).
        XCTAssertTrue(app.switches["setting-buildings"].exists)
        XCTAssertTrue(app.switches["setting-potholes"].exists)
        XCTAssertTrue(app.segmentedControls["setting-appearance"].exists)
        app.buttons["close-map-modes"].tap()
        let flat = app.buttons["toggle-3d"]
        XCTAssertTrue(flat.waitForExistence(timeout: 5))
        XCTAssertEqual(flat.label, "Show 3D map", "the map opens flat (2D); the button offers 3D")
        flat.tap()
        XCTAssertEqual(flat.label, "Show flat map")
        XCTAssertTrue(app.buttons["locate"].exists)
    }
}

/// The search screen before typing (owner, 11/9, from Apple Maps): categories, Recents with
/// the full list, Suggested Places.
final class SearchScreenUITests: XCTestCase {
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-mockLocation", "40.7836,-73.9800", "-resetSettings", "YES", "-demoPlaces", "YES"]
        app.launch()
        return app
    }

    func testRecentsListGroupsAndClears() {
        let app = launch()
        let field = app.textFields["where-to"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        XCTAssertTrue(app.buttons["category-gas"].waitForExistence(timeout: 5), "no category buttons")
        XCTAssertTrue(app.buttons["recent-search"].firstMatch.exists)
        app.buttons["recents-all"].tap()
        XCTAssertTrue(app.staticTexts["This Week"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["This Month"].exists)
        XCTAssertEqual(app.buttons.matching(identifier: "recents-list-row").count, 3)
        app.buttons["Clear This Month"].tap()
        XCTAssertEqual(app.buttons.matching(identifier: "recents-list-row").count, 2)
        app.buttons["close-recents"].tap()
    }

    func testCategoryFindsNearbyPlacesAndRoutes() {
        let app = launch()
        let field = app.textFields["where-to"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        let coffee = app.buttons["category-coffee"]
        XCTAssertTrue(coffee.waitForExistence(timeout: 5))
        coffee.tap()
        let result = app.buttons["category-result"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 20), "no coffee nearby")
        result.tap()
        XCTAssertTrue(app.buttons["start-navigation"].waitForExistence(timeout: 25), "category result did not route")
    }
}
