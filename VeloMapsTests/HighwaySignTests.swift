import Testing
import Foundation
@testable import VeloMaps

@Suite("Highway signs")
struct HighwaySignTests {
    @Test func osrmDestinationsSplitShieldsFromNames() {
        let s = HighwaySign(kind: .entrance, osrmDestinations: "NY 9A North: Henry Hudson Parkway")
        #expect(s.shields == ["NY 9A North"])
        #expect(s.destinations == ["Henry Hudson Parkway"])
        #expect(s.instruction == "Take the ramp to NY 9A North")
    }

    @Test func namesOnlyAndMultipleDestinations() {
        let s = HighwaySign(kind: .exit, osrmDestinations: "Boat Basin, Lincoln Center")
        #expect(s.shields.isEmpty)
        #expect(s.destinations == ["Boat Basin", "Lincoln Center"])
        #expect(s.instruction == "Take the exit to Boat Basin")
    }

    @Test func osmTagsKeepWordingAndExitNumber() {
        let s = HighwaySign(kind: .exit, osmTags: [
            "junction:ref": "28A", "destination:ref": "I 278 East;NY 27",
            "destination": "Brooklyn-Queens Expressway;Atlantic Avenue"])
        #expect(s.exitNumber == "28A")
        #expect(s.shields == ["I 278 East", "NY 27"])
        #expect(s.destinations == ["Brooklyn-Queens Expressway", "Atlantic Avenue"])
        #expect(s.instruction == "Take exit 28A to I 278 East")
        #expect(s.spoken == "Exit 28A, I 278 East, NY 27, Brooklyn-Queens Expressway, Atlantic Avenue")
    }

    @Test func noExitNumberIsInvented() {
        let s = HighwaySign(kind: .exit, osmTags: ["destination": "West 96th Street"])
        #expect(s.exitNumber == nil)
        #expect(s.instruction == "Take the exit to West 96th Street")
    }

    @Test func demoDriveHasTheRealEntranceThenExitSigns() {
        let signs = Route.hhDrive.maneuvers.compactMap(\.sign)
        #expect(signs.count == 2)
        #expect(signs[0] == HighwaySign(kind: .entrance, shields: ["NY 9A North"], destinations: ["Henry Hudson Parkway"]))
        #expect(signs[1] == HighwaySign(kind: .exit, shields: [], destinations: ["West 96th Street"]))
        let at = Route.hhDrive.maneuvers.filter { $0.sign != nil }.map(\.at)
        #expect(at == at.sorted() && at[0] > 0 && at[1] < Route.hhDrive.length)
    }
}

@Suite("Current road")
struct CurrentRoadTests {
    @Test(arguments: [(0.10, "Central Park West"), (0.995, "West 96th Street")])
    func busRoute(_ fraction: Double, _ name: String) {
        let r = Route.m10
        #expect(r.road(at: r.length * fraction)?.name == name)
    }

    @Test(arguments: [(0.0, "Broadway"), (0.60, "Henry Hudson Parkway"), (0.999, "Exit to West 96th Street")])
    func drive(_ fraction: Double, _ name: String) {
        let r = Route.hhDrive
        #expect(r.road(at: r.length * fraction)?.name == name)
    }

    @Test func parkwayCarriesItsRouteNumber() {
        let r = Route.hhDrive
        #expect(r.road(at: r.length * 0.6)?.ref == "NY 9A")
    }
}

@Suite("Turn banner timing")
@MainActor
struct TurnBannerTimingTests {
    private func trip(_ args: [String: String]) -> Trip {
        let d = UserDefaults(suiteName: "velo-tests-\(UUID())")!
        args.forEach { d.set($0.value, forKey: $0.key) }
        return Trip(defaults: d)
    }

    @Test func windowIsLeadTimeAtSpeedWithAMinimum() {
        let city = Route.m10.maneuvers[0], ramp = Route.hhDrive.maneuvers.first { $0.sign != nil }!
        #expect(Trip.bannerWindow(for: city, speed: 9) == 243.84) // 800 ft in town (owner, 12/6)
        #expect(Trip.bannerWindow(for: city, speed: 3) == 243.84)
        #expect(Trip.bannerWindow(for: city, speed: 22) > 243.84)  // faster: 12 s out is further
        #expect(Trip.bannerWindow(for: ramp, speed: 9) == 300)    // highway minimum
        let mile = 1609.34
        #expect(abs(Trip.bannerWindow(for: city, speed: 45 / 2.23694) - mile) < 1)       // 45 mph: a mile
        #expect(abs(Trip.bannerWindow(for: ramp, speed: 55 / 2.23694) - 1.5 * mile) < 1) // 55 mph: 1.5 miles
        #expect(abs(Trip.bannerWindow(for: city, speed: 65 / 2.23694) - 2 * mile) < 1)   // 65 mph: 2 miles
        #expect(abs(Trip.bannerWindow(for: city, speed: 80 / 2.23694) - 2 * mile) < 1)   // faster: still 2
    }

    /// Always the coming turn (owner, 12/6); its lanes/sign only once close; gone after the turn.
    @Test func alwaysShownCloseOnlyNearGoneAfterTheTurn() {
        let far = trip(["turnAhead": "400"])
        #expect(far.bannerManeuver?.street == "W 96 St" && !far.bannerClose)
        let near = trip(["turnAhead": "60"])
        #expect(near.bannerManeuver?.street == "W 96 St" && near.bannerClose)
        #expect(trip(["turnPassed": "30"]).bannerManeuver?.street != "W 96 St")
    }

    @Test func highwaySpeedSpeaksTwiceEarlyAndNearTheTurn() {
        let d = UserDefaults(suiteName: "velo-tests-\(UUID())")!
        ["demo": "drive", "signAhead": "2000", "signIndex": "1", "speed": "29"].forEach { d.set($0.value, forKey: $0.key) }
        let trip = Trip(defaults: d)
        var said: [String] = []
        trip.speak = { said.append($0.fallback) }
        for _ in 0..<(75 * 4) { trip.advance(by: 0.25) }   // 75 s at 65 mph
        let exitLines = said.filter { $0.contains("take the exit to West 96th Street") }
        #expect(exitLines.count == 2, "said: \(said)")
        #expect(exitLines.first?.hasPrefix("In 1.") == true || exitLines.first?.hasPrefix("In 2") == true)
    }

    @Test func fasterSpeedBringsTheLanesAndSignEarlier() {
        #expect(!trip(["turnAhead": "400", "speed": "9"]).bannerClose)
        #expect(trip(["turnAhead": "400", "speed": "20"]).bannerClose)
    }
}
