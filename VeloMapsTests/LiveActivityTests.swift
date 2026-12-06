import Testing
import Foundation
import CoreLocation
@testable import VeloMaps

private final class BundleToken {}

/// The trip's Live Activity: what it shows, and how rarely it is updated.
@Suite("Live Activity")
@MainActor
struct LiveActivityTests {
    typealias State = NavActivityAttributes.ContentState

    private func state(_ id: Int = 1, metres: Int = 400, arrival: Date = Date(timeIntervalSinceReferenceDate: 0),
                       arrived: Bool = false) -> State {
        State(maneuverID: id, icon: "arrow.turn.up.left", instruction: "Turn left onto W 96 St", title: "W 96 St",
              metres: metres, arrival: arrival, arrived: arrived)
    }

    /// Beside the arrow the card prints the street alone; the arrow says which way.
    @Test func theCardNamesTheStreetNotTheTurn() {
        #expect(state().headline == "W 96 St")
        #expect(state(arrived: true).headline == "Turn left onto W 96 St", "arrived: the whole line, as sent")
        var unnamed = state()
        unnamed.title = ""
        #expect(unnamed.headline == "Turn left onto W 96 St", "no name to show: the instruction")
    }

    /// The countdown ring: empty beyond half a mile, closing as the turn nears, full at it.
    @Test func theRingClosesAsTheTurnNears() {
        let p = { (m: Int) in NavActivityContent.ringProgress(metres: m, arrived: false) }
        #expect(p(5_000) == 0 && p(800) == 0, "nothing drawn until the turn is within half a mile")
        #expect(p(400) == 0.5)
        #expect(p(0) == 1)
        #expect(p(600) < p(400) && p(400) < p(90) && p(90) < p(10), "closer is fuller")
        #expect(p(-20) == 1, "a negative distance is at the turn")
        #expect(NavActivityContent.ringProgress(metres: 300, arrived: true) == 1, "arrived: closed")
    }

    /// The expanded island's "5 min left", worked out from the arrival time.
    @Test func timeLeftReadsInMinutesThenHours() {
        let now = Date(timeIntervalSinceReferenceDate: 0)
        let t = { (s: TimeInterval) in NavActivityContent.timeLeftText(until: now.addingTimeInterval(s), now: now) }
        #expect(t(5 * 60) == "5 min left")
        #expect(t(4 * 60 + 10) == "5 min left", "part of a minute counts as the next one")
        #expect(t(20) == "1 min left" && t(-30) == "1 min left", "never 0 while the trip is going")
        #expect(t(60 * 60) == "1 hr left")
        #expect(t(95 * 60) == "1 hr 35 min left")
    }

    @Test func distancesMoveInCoarseSteps() {
        #expect(NavActivityContent.roundedMetres(-3) == 0)
        #expect(NavActivityContent.roundedMetres(44) == 40)
        #expect(NavActivityContent.roundedMetres(96) == 100)
        #expect(NavActivityContent.roundedMetres(312) == 300)
        #expect(NavActivityContent.roundedMetres(338) == 350)
        #expect(NavActivityContent.roundedMetres(1_234) == 1_200)
        #expect(NavActivityContent.roundedMetres(7_740) == 7_500)
        // A car at 12 m/s: one value for several seconds, not a new one every fix.
        let values = Set(stride(from: 1_000.0, to: 960, by: -1).map(NavActivityContent.roundedMetres))
        #expect(values.count == 1)
    }

    @Test func arrivalIsAWholeMinute() {
        let now = Date(timeIntervalSinceReferenceDate: 1_000_000 + 17)
        let a = NavActivityContent.roundedArrival(minutesLeft: 12, now: now)
        #expect(a.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 60) == 0)
        #expect(abs(a.timeIntervalSince(now) - 720) <= 30)
        #expect(NavActivityContent.roundedArrival(minutesLeft: 12, now: now.addingTimeInterval(5)) == a, "seconds of drift: same time")
    }

    @Test func throttleSendsRealChangesOnly() {
        var t = NavActivityThrottle(minInterval: 5)
        let t0 = Date()
        func send(_ s: State, after seconds: Double) -> Bool { t.shouldSend(s, now: t0.addingTimeInterval(seconds)) }
        #expect(send(state(), after: 0), "the first state goes out")
        #expect(!send(state(), after: 60), "nothing changed")
        #expect(!send(state(metres: 350), after: 2), "distance step too soon")
        #expect(send(state(metres: 350), after: 5))
        #expect(send(state(2, metres: 900), after: 5.5), "a new turn goes out at once")
        #expect(send(state(2, metres: 0, arrived: true), after: 6), "arriving goes out at once")
        #expect(t.lastSent?.arrived == true)
    }

    @Test func showsTheNextTurnOfTheTrip() {
        let trip = Trip(route: .hhDrive, defaults: UserDefaults(suiteName: "velo-la-\(UUID())")!)
        let now = Date()
        let s = NavActivityController.state(for: trip, now: now)
        let m = trip.nextManeuver!
        #expect(s.maneuverID == m.id && s.icon == m.icon && s.instruction == m.instruction && s.title == m.title)
        #expect(s.metres == NavActivityContent.roundedMetres(trip.metresToManeuver))
        #expect(s.arrival == NavActivityContent.roundedArrival(minutesLeft: trip.minutesLeft, now: now))
        #expect(!s.arrived)
    }

    @Test func distanceTextMatchesTheTurnBanner() {
        for m in [0.0, 12, 99, 150, 160.9, 161, 804, 1609.34, 12_345] {
            #expect(NavDistance.text(m) == walkDistance(m), "\(m) m")
        }
        #expect(NavDistance.short(804) == "0.5mi")
        #expect(NavDistance.parts(804) == ("0.5", "mi"))
        #expect(NavDistance.parts(100) == ("330", "ft"))
    }

    private func fixture() throws -> Route {
        let url = try #require(Bundle(for: BundleToken.self).url(forResource: "osrm_hh_drive", withExtension: "json"))
        return try Router.parseOSRM(Data(contentsOf: url), destination: "West 96th Street")
    }

    private func fix(_ c: CLLocationCoordinate2D, at t: Date) -> CLLocation {
        CLLocation(coordinate: c, altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5, course: 0, speed: 12, timestamp: t)
    }

    /// Screen locked: no display link, so each GPS fix moves the trip (and the Live Activity).
    @Test func tripCatchesUpFromFixesInTheBackground() throws {
        let r = try fixture()
        let trip = Trip(route: r, defaults: UserDefaults(suiteName: "velo-la-\(UUID())")!, live: true)
        trip.speak = { _ in }
        let t0 = Date()
        trip.advance(by: 1.0 / 60, now: t0)            // last frame before the screen locked
        trip.update(fix: fix(r.position(at: 900).0, at: t0))
        trip.advanceIfIdle(now: t0.addingTimeInterval(0.2))
        #expect(trip.distance < 50, "the display link ran just now: nothing to catch up")
        trip.advanceIfIdle(now: t0.addingTimeInterval(4))
        #expect(trip.distance > 700, "distance \(trip.distance)")
        #expect(abs(trip.distanceAlong - trip.distance) < 15, "published for the banner and the Live Activity")
    }

    @Test func arrivingInTheBackgroundEndsOnArrived() throws {
        let r = try fixture()
        let trip = Trip(route: r, defaults: UserDefaults(suiteName: "velo-la-\(UUID())")!, live: true)
        trip.speak = { _ in }
        let t0 = Date()
        trip.advance(by: 1.0 / 60, now: t0)
        trip.update(fix: fix(r.position(at: r.length - 5).0, at: t0))
        trip.advanceIfIdle(now: t0.addingTimeInterval(2))
        #expect(trip.arrived)
        let s = NavActivityController.state(for: trip, now: t0)
        #expect(s.arrived && s.metres == 0 && s.instruction == "Arrived at West 96th Street")
    }

    @Test func demoTripsNeverCatchUp() {
        let trip = Trip(route: .hhDrive, defaults: UserDefaults(suiteName: "velo-la-\(UUID())")!)
        let before = trip.distance
        trip.advanceIfIdle(now: Date().addingTimeInterval(10))
        #expect(trip.distance == before)
    }
}

/// The widget's copy of the newest recents (App Group).
@Suite("Widget places")
@MainActor
struct WidgetPlacesTests {
    @Test func savesTheNewestThreeAndReadsThemBack() {
        let d = UserDefaults(suiteName: "velo-widget-\(UUID())")!
        #expect(WidgetPlaces.load(from: d).isEmpty)
        let list = (0..<5).map { WidgetPlace(id: UUID(), name: "Spot \($0)", subtitle: "NY") }
        WidgetPlaces.save(list, to: d)
        #expect(WidgetPlaces.load(from: d) == Array(list.prefix(3)))
        #expect(WidgetPlaces.load(from: nil).isEmpty)
        d.set(Data("not json".utf8), forKey: WidgetPlaces.key)
        #expect(WidgetPlaces.load(from: d).isEmpty)
    }

    @Test func everySavedChangeTellsTheApp() {
        let s = PlacesStore(defaults: UserDefaults(suiteName: "velo-widget-\(UUID())")!)
        var changes = 0
        s.onChange = { changes += 1 }
        s.addRecent(SavedPlace(kind: .recent, name: "Zabar's", coordinate: .init(latitude: 40.7848, longitude: -73.98)))
        s.remove(s.recents[0])
        #expect(changes == 2)
    }

    @Test func demoSymphonySpaceHasAFixedID() {
        let d = UserDefaults(suiteName: "velo-widget-\(UUID())")!
        d.set(true, forKey: "demoPlaces")
        #expect(PlacesStore(defaults: d).recents.first?.id == PlacesStore.demoSymphonySpace)
    }
}

/// The Dynamic Island pops out 500 ft before each turn, once per turn (owner, 12/6).
struct IslandAlertTests {
    @Test func popsOutOnceAt500Feet() {
        #expect(!NavActivityController.shouldAlert(metres: 400, maneuverID: 3, arrived: false, alerted: nil))
        #expect(NavActivityController.shouldAlert(metres: 150, maneuverID: 3, arrived: false, alerted: nil))
        #expect(!NavActivityController.shouldAlert(metres: 60, maneuverID: 3, arrived: false, alerted: 3), "once per turn")
        #expect(NavActivityController.shouldAlert(metres: 140, maneuverID: 4, arrived: false, alerted: 3), "the next turn gets its own")
        #expect(!NavActivityController.shouldAlert(metres: 10, maneuverID: 4, arrived: true, alerted: 3))
        let feet: Double = NavActivityController.alertMetres * 3.28084
        #expect(abs(feet - 500) < 1)
    }
}
