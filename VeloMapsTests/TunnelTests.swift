import Testing
import Foundation
import CoreLocation
@testable import VeloMaps

/// The Lincoln Tunnel drive (owner, 12/6): with no GPS the car must not run out the far end,
/// and the first fix after the tunnel must be taken even if it's behind the guess.
@MainActor
struct TunnelTests {
    private final class BundleToken {}
    private func route() throws -> Route {
        let url = try #require(Bundle(for: BundleToken.self).url(forResource: "osrm_hh_drive", withExtension: "json"))
        return try Router.parseOSRM(Data(contentsOf: url), destination: "West 96th Street")
    }
    private func fix(_ r: Route, at d: Double, speed: Double, time: Date, accuracy: Double = 5) -> CLLocation {
        let (c, h) = r.position(at: d)
        return CLLocation(coordinate: c, altitude: 0, horizontalAccuracy: accuracy, verticalAccuracy: 5,
                          course: h, speed: speed, timestamp: time)
    }

    @Test func theGuessSlowsDownAndStopsWithoutGPS() {
        #expect(Trip.coastFactor(1) == 1 && Trip.coastFactor(3) == 1)
        #expect(Trip.coastFactor(11.5) == 0.5)
        #expect(Trip.coastFactor(20) == 0 && Trip.coastFactor(300) == 0)
    }

    @Test func noFixesForAMinuteDoesNotRunOutTheFarEnd() throws {
        let r = try route()
        let trip = Trip(route: r, defaults: UserDefaults(suiteName: "tunnel-\(UUID())")!, live: true)
        let t0 = Date()
        trip.update(fix: fix(r, at: 300, speed: 10, time: t0))
        for i in 1...600 { trip.advance(by: 0.1, now: t0.addingTimeInterval(Double(i) * 0.1)) }
        // 3 s at full speed then slowing to a stop by 20 s: at most ~115 m on, not 600.
        let limit: Double = 300 + 10 * 11.5 + 5          // 3 s full speed + 17 s fading to 0
        let ran = trip.distance - 300
        #expect(trip.distance < limit, "the car ran \(ran) m in a minute with no GPS")
    }

    @Test func theFirstFixAfterATunnelIsTakenEvenBehindTheGuess() throws {
        let r = try route()
        let trip = Trip(route: r, defaults: UserDefaults(suiteName: "tunnel2-\(UUID())")!, live: true)
        let t0 = Date()
        trip.update(fix: fix(r, at: 300, speed: 12, time: t0))
        for i in 1...200 { trip.advance(by: 0.1, now: t0.addingTimeInterval(Double(i) * 0.1)) }
        let guess = trip.distance
        #expect(guess > 360)
        // Out of the tunnel: the real spot is only 20 m on (slow traffic inside).
        for k in 0..<3 { trip.update(fix: fix(r, at: 320 + Double(k) * 5, speed: 5, time: t0.addingTimeInterval(21 + Double(k)))) }
        #expect(!trip.offRoute, "a fix behind the guess must not read as leaving the route")
        for i in 1...20 { trip.advance(by: 0.1, now: t0.addingTimeInterval(23 + Double(i) * 0.1)) }
        // Back near the real spot (330 m, +5 m/s for 2 s), well behind where the guess had run.
        let now = trip.distance
        #expect(now < guess - 10, "still at the guess: \(now) vs \(guess)")
        #expect(abs(now - 340) < 20, "the car should be back near the real spot, at \(now)")
    }

    @Test func vagueFixesInATunnelAreIgnored() throws {
        let r = try route()
        let trip = Trip(route: r, defaults: UserDefaults(suiteName: "tunnel3-\(UUID())")!, live: true)
        let t0 = Date()
        trip.update(fix: fix(r, at: 300, speed: 10, time: t0))
        // 400 m vague fixes far off the line: neither a jump nor "off the route".
        for k in 1...5 {
            let far = CLLocation(coordinate: r.position(at: 300).0.offset(by: 300, bearing: 90), altitude: 0,
                                 horizontalAccuracy: 400, verticalAccuracy: 50, course: -1, speed: -1,
                                 timestamp: t0.addingTimeInterval(Double(k)))
            trip.update(fix: far)
        }
        #expect(!trip.offRoute)
    }

    @Test func aBendInTheSameStreetIsNotAKeepLeft() {
        func step(_ name: String) -> OSRMStep {
            OSRMStep(distance: 100, name: name, ref: nil, destinations: nil, exits: nil,
                     maneuver: OSRMManeuver(type: "continue", modifier: "slight left", location: [0, 0], exit: nil), intersections: nil)
        }
        #expect(Router.isBend(type: "continue", modifier: "slight left", street: "Dyer Avenue", previous: step("Dyer Avenue")))
        #expect(!Router.isBend(type: "continue", modifier: "slight left", street: "9th Avenue", previous: step("Dyer Avenue")))
        #expect(!Router.isBend(type: "fork", modifier: "slight left", street: "Dyer Avenue", previous: step("Dyer Avenue")))
        #expect(!Router.isBend(type: "continue", modifier: "left", street: "Dyer Avenue", previous: step("Dyer Avenue")))
    }
}

extension TunnelTests {
    @Test func unnamedStretchesSayWhereTheyGoOrNothing() {
        #expect(Router.roadLabel(street: "Dyer Avenue", ramp: false, offRamp: false, destinations: "I 495 East") == "Dyer Avenue")
        #expect(Router.roadLabel(street: "", ramp: false, offRamp: false, destinations: "I 495 East: 36th Street") == "To I 495 East")
        #expect(Router.roadLabel(street: "", ramp: true, offRamp: true, destinations: "West 96th Street") == "Exit to West 96th Street")
        #expect(Router.roadLabel(street: "", ramp: false, offRamp: false, destinations: nil) == "")
    }
}
