import XCTest

final class RideScreenUITests: XCTestCase {
    /// The ride screen (Hero card) shows the map, destination, next stop, and the End ride button.
    func testRideScreenShowsMapCardAndEndButton() {
        let app = XCUIApplication()
        app.launchArguments += ["-demo", "bus", "-paused", "YES"]
        app.launch()

        XCTAssertTrue(app.otherElements["transit-map"].waitForExistence(timeout: 10) || app.maps.firstMatch.exists)
        XCTAssertTrue(app.staticTexts["trip-destination"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["next-stop"].label, "Next: CPW / W 77 St", "next stop missing from the card")
        XCTAssertTrue(app.buttons["end-ride"].exists, "End ride button missing from the card")
        // The arrival time sits in its own pill to the left of End ride (owner, 12/6).
        let eta = app.descendants(matching: .any)["eta-pill"]
        XCTAssertTrue(eta.exists, "no arrival pill")
        XCTAssertLessThan(eta.frame.maxX, app.buttons["end-ride"].frame.minX + 1)
    }

    /// Move the ride map to look around, like Apple Maps (owner, 11/30): the chase camera lets
    /// go and a Recenter button appears; tapping it follows the vehicle again. Gestures are aimed
    /// at the open map between the banner and the card: XCUITest's pinch() starts its fingers
    /// at the element's edges, which on this full-screen map land on the card (it ended the ride).
    /// A double-tap zoom and a drag go through the same "rider took over" code as a pinch.
    func testMovingTheMapLetsGoUntilRecenter() {
        let app = XCUIApplication()
        app.launchArguments += ["-demo", "drive", "-paused", "YES"]
        app.launch()

        XCTAssertTrue(app.buttons["end-ride"].waitForExistence(timeout: 10))
        let recenter = app.buttons["recenter"]
        XCTAssertFalse(recenter.exists, "Recenter shows only after the rider moves the map")
        let tagged = app.otherElements["transit-map"]
        let map = tagged.exists ? tagged : app.maps.firstMatch
        XCTAssertTrue(map.exists, "no ride map")
        let middle = map.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.42))
        middle.doubleTap()                               // zoom in
        XCTAssertTrue(recenter.waitForExistence(timeout: 3), "zooming the map should show Recenter")
        sleep(2)                                         // the trip must not grab the camera back
        XCTAssertTrue(recenter.exists, "the camera snapped back on its own")
        XCTAssertTrue(app.buttons["end-ride"].exists, "the gesture should not touch the ride card")
        recenter.tap()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: recenter)
        waitForExpectations(timeout: 3)
        // Dragging the map lets go of the vehicle too.
        middle.press(forDuration: 0.05, thenDragTo: map.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.55)))
        XCTAssertTrue(recenter.waitForExistence(timeout: 3), "panning the map should show Recenter")
    }

    /// Tap another rider's report on the map: "Still there?" (owner, 12/3: reports are shared
    /// with every rider). "Not there anymore" takes it off the map.
    func testTappingAReportAsksIfItsStillThere() {
        let app = XCUIApplication()
        app.launchArguments += ["-demo", "drive", "-paused", "YES", "-demoReports", "YES"]
        app.launch()
        XCTAssertTrue(app.buttons["end-ride"].waitForExistence(timeout: 10))
        let police = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Police'")).firstMatch
        XCTAssertTrue(police.waitForExistence(timeout: 5), "no police marker")
        police.tap()
        let gone = app.buttons["Not there anymore"]
        XCTAssertTrue(gone.waitForExistence(timeout: 3), "no Still there? question")
        XCTAssertTrue(app.buttons["Still there"].exists)
        gone.tap()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: police)
        waitForExpectations(timeout: 3)
    }

    /// A pin marks the end of the route line (owner, 12/6: "at the end of the trip line there
    /// should be a symbol").
    func testTheRouteEndsAtADestinationPin() {
        let app = XCUIApplication()
        app.launchArguments += ["-demo", "drive", "-paused", "YES", "-progress", "0.9"]
        app.launch()
        XCTAssertTrue(app.buttons["end-ride"].waitForExistence(timeout: 10))
        let pin = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Destination, '")).firstMatch
        XCTAssertTrue(pin.waitForExistence(timeout: 5), "no destination pin at the end of the line")
    }

    /// Tapping the street pill shows the rest of the trip on the map (owner, 12/6); Recenter
    /// goes back behind the vehicle.
    func testTappingTheStreetPillShowsTheRestOfTheTrip() {
        let app = XCUIApplication()
        app.launchArguments += ["-demo", "drive", "-paused", "YES"]
        app.launch()
        let pill = app.descendants(matching: .any)["current-road"]
        XCTAssertTrue(pill.waitForExistence(timeout: 10), "no street pill")
        let recenter = app.buttons["recenter"]
        XCTAssertFalse(recenter.exists)
        pill.tap()
        XCTAssertTrue(recenter.waitForExistence(timeout: 3), "the overview should offer a way back")
        recenter.tap()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: recenter)
        waitForExpectations(timeout: 3)
    }

    /// End ride takes two taps (owner, 12/6): the first asks "Tap again to end", the second
    /// ends the ride. Left alone, the question goes away and the ride carries on.
    func testEndRideTakesTwoTaps() {
        let app = XCUIApplication()
        app.launchArguments += ["-demo", "bus", "-paused", "YES"]
        app.launch()

        let end = app.buttons["end-ride"]
        XCTAssertTrue(end.waitForExistence(timeout: 10))
        let asking = NSPredicate(format: "label == 'Tap again to end the ride'")
        let normal = NSPredicate(format: "label == 'End ride'")
        end.tap()
        expectation(for: asking, evaluatedWith: end)
        waitForExpectations(timeout: 2)
        XCTAssertTrue(app.staticTexts["next-stop"].exists, "one tap must not end the ride")
        // Left alone, it goes back to End ride and the ride carries on.
        expectation(for: normal, evaluatedWith: end)
        waitForExpectations(timeout: 6)
        XCTAssertTrue(app.staticTexts["next-stop"].exists)
        // Two taps end it.
        end.tap()
        expectation(for: asking, evaluatedWith: end)
        waitForExpectations(timeout: 2)
        end.tap()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.staticTexts["next-stop"])
        waitForExpectations(timeout: 3)
    }

    /// Opening straight onto the walking handoff shows the drop-off and the walk offer.
    func testWalkHandoffOffersWalkingDirections() {
        let app = XCUIApplication()
        app.launchArguments += ["-demo", "bus", "-paused", "YES", "-mode", "walk", "-walkStyle", "2"]
        app.launch()

        XCTAssertTrue(app.staticTexts["You're off the M10"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Start walking"].exists)
    }

    /// Swiping the ride card up shows the large trip buttons (owner, 11/28, from Apple Maps;
    /// Report an Incident left on 12/2, the "+" on the map does that).
    func testSwipeUpCardShowsTheTripButtons() {
        let app = XCUIApplication()
        app.launchArguments += ["-demo", "bus", "-paused", "YES"]
        app.launch()

        let next = app.staticTexts["next-stop"]
        XCTAssertTrue(next.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["add-stop"].exists)
        // A finger-speed drag up from the card (XCUITest's swipeUp is a very fast flick).
        let start = next.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -220)))
        XCTAssertTrue(app.buttons["add-stop"].waitForExistence(timeout: 3))
        for id in ["share-trip", "voice-controls"] {
            XCTAssertTrue(app.descendants(matching: .any)[id].exists, "\(id) missing")
        }
        XCTAssertFalse(app.buttons["report-incident"].exists, "Report an Incident left the card")
        XCTAssertFalse(app.switches["setting-potholes"].exists, "the map settings moved to Map Modes")
    }

    /// The card follows the thumb and settles by where it is let go: a short, slow drag
    /// that stops before halfway falls back shut, and dragging down from open closes it.
    func testCardSettlesByWhereTheThumbLetsGo() {
        let app = XCUIApplication()
        app.launchArguments += ["-demo", "bus", "-paused", "YES"]
        app.launch()

        let next = app.staticTexts["next-stop"]
        XCTAssertTrue(next.waitForExistence(timeout: 10))
        let start = next.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        // Slow, and held at the end so there is no momentum to carry it open.
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -50)),
                    withVelocity: .slow, thenHoldForDuration: 0.4)
        XCTAssertFalse(app.buttons["add-stop"].waitForExistence(timeout: 1.5),
                       "a short drag let go before halfway should fall back shut")

        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -240)),
                    withVelocity: .slow, thenHoldForDuration: 0.4)
        XCTAssertTrue(app.buttons["add-stop"].waitForExistence(timeout: 3))

        let top = app.staticTexts["next-stop"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        top.press(forDuration: 0.05, thenDragTo: top.withOffset(CGVector(dx: 0, dy: 260)),
                  withVelocity: .slow, thenHoldForDuration: 0.4)
        let gone = NSPredicate(format: "exists == false")
        expectation(for: gone, evaluatedWith: app.buttons["add-stop"])
        waitForExpectations(timeout: 3)
    }

    /// Pothole lives in the "+" menu (first item) and reports straight away, no form.
    func testPotholeIsReportedFromThePlusMenu() {
        let app = XCUIApplication()
        app.launchArguments += ["-demo", "bus", "-paused", "YES", "-progress", "0.25", "-resetSettings", "YES"]
        app.launch()

        // At 25% a demo report from another rider is ~140 m ahead: the alert is up.
        let ahead = app.descendants(matching: .any)["pothole-ahead"]
        XCTAssertTrue(ahead.waitForExistence(timeout: 10))
        XCTAssertTrue(ahead.label.hasPrefix("Pothole ahead"), "alert label was: \(ahead.label)")
        XCTAssertFalse(app.buttons["report-pothole"].exists, "Pothole should no longer be a separate button")
        let plus = app.buttons["report-menu"]
        XCTAssertTrue(plus.waitForExistence(timeout: 10))
        plus.tap()
        let pothole = app.buttons["report-Pothole"]
        XCTAssertTrue(pothole.waitForExistence(timeout: 3))
        pothole.tap()
        XCTAssertTrue(app.staticTexts["Pothole reported for all riders"].waitForExistence(timeout: 3))
    }

    /// Approaching the turn shows the turn banner with the street name.
    func testTurnBannerShowsUpcomingTurn() {
        let app = XCUIApplication()
        app.launchArguments += ["-demo", "bus", "-paused", "YES", "-turnAhead", "60", "-turnStyle", "1"]
        app.launch()

        let banner = app.descendants(matching: .any)["turn-banner"]
        XCTAssertTrue(banner.waitForExistence(timeout: 10))
        XCTAssertTrue(banner.label.contains("W 96 St"), "banner label was: \(banner.label)")
    }

    /// The "+" button opens the report menu (police, accident, …) and confirms a report.
    func testPlusMenuReportsPolice() {
        let app = XCUIApplication()
        app.launchArguments += ["-demo", "bus", "-paused", "YES"]
        app.launch()

        let plus = app.buttons["report-menu"]
        XCTAssertTrue(plus.waitForExistence(timeout: 10))
        plus.tap()
        let police = app.buttons["report-Police"]
        XCTAssertTrue(police.waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["report-Accident"].exists)
        // The open menu must sit entirely above the trip card, never over it.
        let card = app.descendants(matching: .any)["trip-card"]
        let lowestItem = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'report-' AND identifier != 'report-menu' AND identifier != 'report-toast'"))
            .allElementsBoundByIndex.max { $0.frame.maxY < $1.frame.maxY }!
        XCTAssertLessThan(lowestItem.frame.maxY, card.frame.minY, "report menu overlaps the trip card")
        XCTAssertLessThan(lowestItem.frame.maxY, plus.frame.minY, "report menu covers the + / × button")
        // ...it must stay on the right edge, clear of the road and the vehicle (owner, 11/7)...
        let width = app.windows.firstMatch.frame.width
        for id in ["report-Pothole", "report-Police", "report-Accident", "report-Road closed"] {
            // The vehicle and its lane sit at the centre of the screen.
            XCTAssertGreaterThan(app.buttons[id].frame.minX, width * 0.6, "\(id) reaches into the road")
            XCTAssertLessThanOrEqual(app.buttons[id].frame.maxX, width, "\(id) runs off the screen")
        }
        XCTAssertFalse(app.buttons["report-Heavy traffic"].exists || app.buttons["report-Hazard"].exists
                       || app.buttons["report-Crowded bus"].exists, "removed report types are back")
        // ...and its top item must be below the turn banner, not hidden under it.
        let banner = app.descendants(matching: .any)["turn-banner"]
        if banner.exists {
            XCTAssertGreaterThanOrEqual(app.buttons["report-Pothole"].frame.minY, banner.frame.maxY, "report menu runs under the turn banner")
        }
        police.tap()
        XCTAssertTrue(app.staticTexts["Police reported for all riders"].waitForExistence(timeout: 3))
    }

    /// Highway ramps show the sign's own wording (from OpenStreetMap), entrance and exit.
    func testHighwaySignsUseTheExactSignWording() {
        for (index, expected) in [(0, "Highway sign: NY 9A North, Henry Hudson Parkway"), (1, "Highway sign: West 96th Street")] {
            let app = XCUIApplication()
            app.launchArguments += ["-paused", "YES", "-demo", "drive", "-signAhead", "60", "-signIndex", "\(index)"]
            app.launch()
            let sign = app.descendants(matching: .any)["highway-sign"]
            XCTAssertTrue(sign.waitForExistence(timeout: 10), "no highway sign before ramp \(index)")
            XCTAssertEqual(sign.label, expected)
            app.terminate()
        }
    }

    /// The road the vehicle is on shows above the card and follows the route.
    func testCurrentRoadLabelFollowsTheRoute() {
        for (args, expected) in [(["-progress", "0.25"], "Now on Central Park West"),
                                 (["-demo", "drive", "-progress", "0.6"], "Now on Henry Hudson Parkway")] {
            let app = XCUIApplication()
            app.launchArguments += ["-demo", "bus", "-paused", "YES"] + args
            app.launch()
            let road = app.descendants(matching: .any)["current-road"]
            XCTAssertTrue(road.waitForExistence(timeout: 10))
            XCTAssertEqual(road.label, expected)
            let card = app.descendants(matching: .any)["trip-card"]
            XCTAssertLessThanOrEqual(road.frame.maxY, card.frame.minY, "road label must sit above the card")
            app.terminate()
        }
    }

    /// The coming turn is always on screen (owner, 12/6: "I don't see the turn directions"
    /// while stopped at a light); its lanes join it within ~12 s of the turn at the current
    /// speed (owner, 11/7), and after the turn the banner moves on to the next one.
    func testTurnBannerAlwaysShowsLanesWhenClose() {
        let cases: [([String], Bool, String)] = [
            (["-turnAhead", "400"], false, "400 m out at 9 m/s: the turn, no lanes yet"),
            (["-turnAhead", "60"], true, "60 m out is inside the window"),
            (["-turnAhead", "200", "-speed", "20"], true, "faster driving brings the lanes earlier"),
        ]
        for (args, close, why) in cases {
            let app = XCUIApplication()
            app.launchArguments += ["-demo", "bus", "-paused", "YES"] + args
            app.launch()
            XCTAssertTrue(app.staticTexts["next-stop"].waitForExistence(timeout: 10))
            let banner = app.descendants(matching: .any)["turn-banner"]
            XCTAssertTrue(banner.waitForExistence(timeout: 3), "the coming turn should always show (\(why))")
            XCTAssertEqual((banner.value as? String) == "With lane guidance", close, why)
            // Close to the turn: a "then" row with the turn after it, like Apple Maps (12/6).
            XCTAssertEqual(banner.label.contains("Then "), close, "then row: \(why)")
            app.terminate()
        }
    }

    /// "Show reported potholes" off (now set in Map Modes) removes the Pothole-ahead alert.
    func testShowReportedPotholesSettingWorks() {
        let app = XCUIApplication()
        app.launchArguments += ["-demo", "bus", "-paused", "YES", "-progress", "0.25", "-showPotholes", "NO"]
        app.launch()
        XCTAssertTrue(app.staticTexts["next-stop"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.descendants(matching: .any)["pothole-ahead"].waitForExistence(timeout: 2),
                       "alert should be gone with the setting off")
    }

    /// Add Stop opens a search for a stop; in the scripted demo it says stops need a real drive.
    func testAddStopFromTheCard() {
        let app = XCUIApplication()
        app.launchArguments += ["-demo", "drive", "-paused", "YES", "-expanded", "YES"]
        app.launch()
        let add = app.buttons["add-stop"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        add.tap()
        let field = app.textFields["where-to"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.placeholderValue, "Search for a stop")
        app.buttons["close-add-stop"].tap()
        XCTAssertTrue(add.waitForExistence(timeout: 5), "closing the search leaves the card open")
    }

    /// The Add Stop sheet looks like Apple Maps' (owner, 12/2): the rider's places and recents
    /// are offered in a list before anything is typed, and tapping one adds it as a stop.
    func testAddStopOffersPlacesAndRecents() {
        let app = XCUIApplication()
        app.launchArguments += ["-demo", "drive", "-paused", "YES", "-expanded", "YES", "-demoPlaces", "YES"]
        app.launch()
        let add = app.buttons["add-stop"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        XCTAssertEqual(add.label, "Add Stop")
        add.tap()
        XCTAssertTrue(app.staticTexts["Recents"].waitForExistence(timeout: 5))
        let rows = app.buttons.matching(identifier: "stop-recent")
        XCTAssertGreaterThanOrEqual(rows.count, 4, "Home, Work, the saved place and the recents")
        XCTAssertTrue(rows.firstMatch.label.hasPrefix("Home"), rows.firstMatch.label)
        rows.firstMatch.tap()
        // The scripted demo cannot reroute; a real drive adds the stop and closes the sheet.
        XCTAssertTrue(app.staticTexts["add-stop-error"].waitForExistence(timeout: 5))
    }

    /// Swiping the card right → left moves the map to the next turn and says which one (owner,
    /// 12/6; it was left → right); the button on the left of the sheet goes back to the drive.
    func testSwipingTheCardSidewaysLooksAtTheNextTurn() {
        let app = XCUIApplication()
        app.launchArguments += ["-demo", "drive", "-paused", "YES", "-turnAhead", "400"]
        app.launch()
        let next = app.staticTexts["next-stop"]
        XCTAssertTrue(next.waitForExistence(timeout: 10))
        let preview = app.descendants(matching: .any)["turn-preview"]
        XCTAssertFalse(preview.exists)
        XCTAssertFalse(app.buttons["back-to-drive"].exists)

        let start = next.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: -200, dy: 0)))
        XCTAssertTrue(preview.waitForExistence(timeout: 3), "a swipe right → left should look at the next turn")
        XCTAssertTrue(preview.label.contains("1 of"), preview.label)
        XCTAssertFalse(app.buttons["add-stop"].exists, "a sideways swipe must not open the trip options")
        let back = app.buttons["back-to-drive"]
        XCTAssertTrue(back.waitForExistence(timeout: 3), "no way back to the drive")
        XCTAssertLessThan(back.frame.midX, app.frame.midX, "the way back sits on the left of the sheet")
        XCTAssertFalse(app.buttons["recenter"].exists, "one way back, not two")

        // Again: the turn after that.
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: -200, dy: 0)))
        let second = NSPredicate(format: "label CONTAINS '2 of'")
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: second, object: preview)], timeout: 3), .completed,
                       preview.label)

        back.tap()
        XCTAssertFalse(preview.waitForExistence(timeout: 1.5), "Back to drive ends the look ahead")
        XCTAssertFalse(app.buttons["recenter"].exists, "back behind the vehicle")
    }

    /// Tapping the speed limit sign shows how fast you are going; tapping it again takes that
    /// away (owner, 12/2).
    func testTappingTheSpeedLimitShowsAndHidesYourSpeed() {
        let app = XCUIApplication()
        app.launchArguments += ["-demo", "bus", "-paused", "YES", "-resetSettings", "YES"]
        app.launch()
        let sign = app.buttons["speed-limit"]
        XCTAssertTrue(sign.waitForExistence(timeout: 10))
        XCTAssertEqual(sign.value as? String ?? "", "", "your speed starts hidden")
        let short = sign.frame.height
        sign.tap()
        XCTAssertTrue((sign.value as? String ?? "").hasPrefix("You're going"), "one tap shows your speed")
        XCTAssertGreaterThan(sign.frame.height, short + 30, "the speed sits under the sign")
        sign.tap()
        XCTAssertEqual(sign.value as? String ?? "", "", "the next tap takes it away")
    }

    /// One tap on Voice Controls turns the voice off, the next turns it back on: no menu,
    /// no second button (owner, 12/2).
    func testVoiceControlsTogglesWithOneTap() {
        let app = XCUIApplication()
        app.launchArguments += ["-demo", "drive", "-paused", "YES", "-expanded", "YES", "-resetSettings", "YES"]
        app.launch()
        let voice = app.buttons["voice-controls"]
        XCTAssertTrue(voice.waitForExistence(timeout: 10))
        XCTAssertEqual(voice.value as? String, "On")
        voice.tap()
        XCTAssertEqual(voice.value as? String, "Off", "one tap turns the voice off")
        XCTAssertFalse(app.buttons["Voice On"].exists, "no menu opens")
        XCTAssertFalse(app.buttons["No Voice"].exists, "no menu opens")
        XCTAssertTrue(app.buttons["add-stop"].exists, "the card stays open")
        voice.tap()
        XCTAssertEqual(voice.value as? String, "On", "the next tap turns it back on")
    }

    /// Sliding the open card shut with the thumb on one of its buttons shuts the card and
    /// presses nothing (owner, 11/30, with a recording: letting go opened Add Stop).
    func testSlidingTheCardShutFromAButtonPressesNothing() {
        let app = XCUIApplication()
        app.launchArguments += ["-demo", "drive", "-paused", "YES", "-expanded", "YES", "-resetSettings", "YES"]
        app.launch()
        XCTAssertTrue(app.buttons["add-stop"].waitForExistence(timeout: 10))

        for id in ["add-stop", "share-trip", "voice-controls"] {
            let button = app.buttons[id]
            XCTAssertTrue(button.waitForExistence(timeout: 5), "\(id) should be on the open card")
            let start = button.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            // The lower rows sit close to the bottom of the screen: a 260 pt slide would end
            // off it and never arrive. With less room the thumb flicks instead, as a hand does.
            let room = app.frame.maxY - button.frame.midY - 24
            if room >= 200 {
                start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 260)),
                            withVelocity: .slow, thenHoldForDuration: 0.4)
            } else {
                start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: max(40, room))),
                            withVelocity: .fast, thenHoldForDuration: 0)
            }

            XCTAssertFalse(app.textFields["where-to"].waitForExistence(timeout: 1.5), "\(id): Add Stop must not open")
            XCTAssertFalse(app.buttons["report-Police"].exists, "\(id): the report menu must not open")
            XCTAssertFalse(app.otherElements["ActivityListView"].exists, "\(id): the share sheet must not open")
            XCTAssertFalse(app.buttons["add-stop"].waitForExistence(timeout: 1), "\(id): the card should have shut")

            // Open it again for the next button.
            let next = app.staticTexts["next-stop"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            next.press(forDuration: 0.05, thenDragTo: next.withOffset(CGVector(dx: 0, dy: -260)),
                       withVelocity: .slow, thenHoldForDuration: 0.4)
        }
        // A plain tap still works after all that.
        XCTAssertTrue(app.buttons["add-stop"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["voice-controls"].value as? String, "On", "sliding from Voice Controls must not switch it")
        app.buttons["add-stop"].tap()
        XCTAssertTrue(app.textFields["where-to"].waitForExistence(timeout: 5), "a tap that does not move still opens Add Stop")
    }

    /// The walking screen's End returns to the ride.
    func testEndWalkReturnsToTheRide() {
        let app = XCUIApplication()
        app.launchArguments += ["-demo", "bus", "-paused", "YES", "-mode", "walk"]
        app.launch()
        let end = app.buttons["end-walk"]
        XCTAssertTrue(end.waitForExistence(timeout: 10))
        end.tap()
        XCTAssertTrue(app.staticTexts["next-stop"].waitForExistence(timeout: 5))
    }

    /// Share trip progress opens the iPhone share sheet.
    func testShareTripProgressOpensTheShareSheet() {
        let app = XCUIApplication()
        app.launchArguments += ["-demo", "bus", "-paused", "YES", "-expanded", "YES"]
        app.launch()
        let share = app.buttons["share-trip"]
        XCTAssertTrue(share.waitForExistence(timeout: 10))
        share.tap()
        XCTAssertTrue(app.otherElements["ActivityListView"].waitForExistence(timeout: 5)
                      || app.buttons["Copy"].waitForExistence(timeout: 2), "share sheet did not open")
    }

    /// The posted speed limit shows top-left under the turn banner (25 on CPW, 50 on the parkway).
    func testSpeedLimitShowsThePostedLimit() {
        for (args, expected) in [(["-demo", "bus", "-progress", "0.25"], "Speed limit 25 miles per hour"),
                                 (["-demo", "drive", "-progress", "0.6"], "Speed limit 50 miles per hour")] {
            let app = XCUIApplication()
            app.launchArguments += args + ["-paused", "YES", "-speedStyle", "1"]
            app.launch()
            let sign = app.descendants(matching: .any)["speed-limit"]
            XCTAssertTrue(sign.waitForExistence(timeout: 10))
            XCTAssertEqual(sign.label, expected)
            XCTAssertLessThan(sign.frame.midX, app.windows.firstMatch.frame.width / 2, "should be on the left")
            // Kept with the results so the sign's look can be read by eye after a design change.
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "speed-limit-\(args[1])"; shot.lifetime = .keepAlways
            add(shot)
            app.terminate()
        }
    }

    /// The speed-limit sign sits directly under the turn banner (owner, 11/28), or near the
    /// top of the screen when no banner is up.
    func testSpeedLimitSignSitsDirectlyUnderTheBanner() {
        for args in [["-turnAhead", "60"], ["-demo", "drive", "-signAhead", "60", "-signIndex", "1"], ["-turnAhead", "600"]] {
            let app = XCUIApplication()
            app.launchArguments += ["-demo", "bus", "-paused", "YES"] + args
            app.launch()
            let sign = app.descendants(matching: .any)["speed-limit"]
            XCTAssertTrue(sign.waitForExistence(timeout: 10))
            let banner = app.descendants(matching: .any)["turn-banner"]
            if banner.exists {
                let gap = sign.frame.minY - banner.frame.maxY
                XCTAssertTrue(gap >= 0 && gap <= 16, "sign should be just under the banner, gap \(gap) (\(args))")
            } else {
                XCTAssertLessThan(sign.frame.minY, 120, "no banner: the sign moves up under the status bar")
            }
            app.terminate()
        }
    }
}
