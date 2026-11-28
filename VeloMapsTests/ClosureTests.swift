import Testing
import Foundation
import CoreLocation
@testable import VeloMaps

private final class BundleToken {}

/// New York City street closures (owner, 11/28: "the parade should reroute people").
@Suite("Street closures")
@MainActor
struct ClosureTests {
    private func fixtureData() throws -> Data {
        let url = try #require(Bundle(for: BundleToken.self).url(forResource: "osrm_hh_drive", withExtension: "json"))
        return try Data(contentsOf: url)
    }
    private func fixture() throws -> Route { try Router.parseOSRM(fixtureData(), destination: "West 96th Street") }

    /// A closed block straight across `route` at `d` metres along it (60 m each side).
    private func across(_ route: Route, at d: Double, name: String = "Test Parade") -> CityClosure {
        let (c, h) = route.position(at: d)
        return CityClosure(name: name, until: "2025-11-27T12:00",
                           lines: [[c.offset(by: 60, bearing: h - 90), c.offset(by: 60, bearing: h + 90)]])
    }

    /// A closed block along `route` from `d` to `d + 80` metres.
    private func along(_ route: Route, from d: Double, name: String = "Test Parade") -> CityClosure {
        CityClosure(name: name, until: "2025-11-27T12:00",
                    lines: [[route.position(at: d).0, route.position(at: d + 40).0, route.position(at: d + 80).0]])
    }

    @Test func serverClosuresComeWithEveryRoute() throws {
        var json = try #require(JSONSerialization.jsonObject(with: fixtureData()) as? [String: Any])
        json["velo_closures"] = [["name": "99th Annual Macys Thanksgiving Day Parade", "until": "2025-11-27T12:00",
                                  "lines": [[[40.7651, -73.9765], [40.7644, -73.9770]], [[40.1, -73.1]]]]]
        let routes = try Router.parseRoutes(JSONSerialization.data(withJSONObject: json), destination: "West 96th Street")
        let c = try #require(routes.first?.closures.first)
        #expect(routes.allSatisfy { $0.closures.count == 1 })
        #expect(c.lines.count == 1, "a one-point line is dropped")
        #expect(c.lines[0][0].latitude == 40.7651 && c.lines[0][1].longitude == -73.9770)
        #expect(c.untilText == "until 12 PM")
        // Plain OSRM / Mapbox answers have none.
        #expect(try Router.parseRoutes(fixtureData(), destination: "x").allSatisfy { $0.closures.isEmpty })
    }

    @Test func reportedSpotsGoToTheServerNewestFive() {
        let a = CLLocationCoordinate2D(latitude: 40.78, longitude: -73.98)
        let b = CLLocationCoordinate2D(latitude: 40.75, longitude: -73.97)
        #expect(!Router.trafficURL(from: a, to: b, moving: nil).absoluteString.contains("avoid"))
        let spots = (0..<7).map { CLLocationCoordinate2D(latitude: 40.7 + Double($0) / 1000, longitude: -73.9) }
        let url = try! #require(URLComponents(url: Router.trafficURL(from: a, to: b, moving: nil, avoid: spots), resolvingAgainstBaseURL: false))
        let avoid = try! #require(url.queryItems?.first { $0.name == "avoid" }?.value)
        #expect(avoid.split(separator: ";").count == Router.maxAvoid)
        #expect(avoid.hasPrefix("40.702000,-73.900000") && avoid.hasSuffix("40.706000,-73.900000"))
    }

    @Test func aClosureAheadOnTheRouteIsFoundButNotOneBehindOrBeside() throws {
        let r = try fixture()
        let ahead = along(r, from: 1_200)
        #expect(ClosureCheck.ahead(on: r, from: 500, in: [ahead])?.name == "Test Parade")
        #expect(ClosureCheck.ahead(on: r, from: 1_400, in: [ahead]) == nil, "already passed")
        let beside = CityClosure(name: "Block party", until: "",
                                 lines: [[r.position(at: 1_200).0.offset(by: 120, bearing: r.position(at: 1_200).1 + 90),
                                          r.position(at: 1_280).0.offset(by: 120, bearing: r.position(at: 1_280).1 + 90)]])
        #expect(ClosureCheck.ahead(on: r, from: 500, in: [beside]) == nil, "a closure on another street")
        // Crossing the route counts only where the closed block's middle is on it.
        #expect(ClosureCheck.ahead(on: r, from: 500, in: [across(r, at: 1_500)])?.name == "Test Parade")
        #expect(ClosureCheck.passes(r, r.position(at: 900).0))
        #expect(!ClosureCheck.passes(r, CLLocationCoordinate2D(latitude: 40.65, longitude: -73.95)), "Brooklyn, nowhere near the drive")
    }

    @Test func previewNoteNamesTheClosure() {
        let line = [CLLocationCoordinate2D(latitude: 40.76, longitude: -73.97), CLLocationCoordinate2D(latitude: 40.761, longitude: -73.97)]
        #expect(ClosureCheck.note([]) == nil)
        let parade = CityClosure(name: "Macys Parade", until: "2025-11-27T12:00", lines: [line])
        #expect(ClosureCheck.note([parade, parade]) == "Avoids road closures: Macys Parade, until 12 PM")
        let fair = CityClosure(name: "Street fair", until: "bad", lines: [line])
        #expect(ClosureCheck.note([fair, parade]) == "Avoids road closures: Street fair +1 more")
        #expect(CityClosure(name: "x", until: "2025-11-27T12:30", lines: []).untilText == "until 12:30 PM")
    }

    @Test func reportingRoadClosedAsksForAWayAround() throws {
        let r = try fixture()
        let trip = Trip(route: r, defaults: UserDefaults(suiteName: "closure-\(UUID())")!, live: true)
        var said: [String] = []
        trip.speak = { said.append($0.fallback) }
        trip.report(.police)
        #expect(!trip.wantsDetour && trip.avoid.isEmpty)
        trip.report(.closure)
        #expect(trip.wantsDetour)
        let spot = try #require(trip.avoid.last)
        // The spot is just past the car, on the route.
        let s = r.snap(spot, near: 0, behind: 0, ahead: .infinity)
        #expect(abs(s.distance - Trip.closedAhead) < 5 && s.offBy < 1)
        for _ in 0..<8 { trip.report(.closure) }
        #expect(trip.avoid.count == Router.maxAvoid)

        var other = r
        other.closures = [across(r, at: 2_000)]
        trip.detour(other, around: nil)
        #expect(!trip.wantsDetour)
        #expect(trip.announcement?.text == "Rerouting around the closed road")
        #expect(trip.cityClosures == other.closures)
        trip.detour(other, around: other.closures[0])
        #expect(trip.announcement?.text == "Road closed ahead for Test Parade. Rerouting")
        #expect(said.last == "Road closed ahead. Rerouting", "the long event name is shown, not spoken")
    }

    @Test func theMapsClosureListParsesAndDropsEmptyBlocks() throws {
        let json = #"{"velo_closures":[{"name":"Little North Pole","until":"2026-11-28T20:00","lines":[[[40.75,-73.99],[40.751,-73.99]]]},"# +
                   #"{"name":"Broken","until":"","lines":[[[40.7,-73.9]]]}]}"#
        let list = try Router.parseClosures(Data(json.utf8))
        #expect(list.map(\.name) == ["Little North Pole"], "a closure with no drawable block is left off")
        #expect(list[0].untilText == "until 8 PM")
        #expect(throws: (any Error).self) { try Router.parseClosures(Data("{}".utf8)) }
    }

    @Test func closuresAreFetchedOnlyNearNewYorkAndNeverDrawnTwice() {
        #expect(ClosureCheck.nearNYC(CLLocationCoordinate2D(latitude: 40.758, longitude: -73.9855)), "Times Square")
        #expect(ClosureCheck.nearNYC(CLLocationCoordinate2D(latitude: 40.7787, longitude: -74.0201)), "Port Imperial, NJ")
        #expect(!ClosureCheck.nearNYC(CLLocationCoordinate2D(latitude: 39.9526, longitude: -75.1652)), "Philadelphia")
        let here = CLLocationCoordinate2D(latitude: 40.76, longitude: -73.98)
        let city = ClosureCheck.demo(near: here)
        #expect(city.count == 1 && city[0].lines.count == 2)
        let mid = ClosureCheck.middle(of: city[0].lines[0])
        #expect(abs(CLLocation(latitude: mid.latitude, longitude: mid.longitude)
            .distance(from: CLLocation(latitude: here.latitude, longitude: here.longitude)) - 250) < 2)
        let other = CityClosure(name: "Parade", until: "", lines: [[here, here.offset(by: 50, bearing: 0)]])
        #expect(ClosureCheck.merged(city, city + [other]) == city + [other])
        #expect(ClosureCheck.merged([], city) == city)
    }

    @Test func demoTripReportsDontDetour() {
        let trip = Trip(defaults: UserDefaults(suiteName: "closure-demo-\(UUID())")!)
        trip.report(.closure)
        #expect(!trip.wantsDetour && trip.avoid.isEmpty)
    }

    @Test func freshClosuresReplaceTheDrawnOnesWithoutARouteChange() throws {
        let r = try fixture()
        let trip = Trip(route: r, defaults: UserDefaults(suiteName: "closure-upd-\(UUID())")!, live: true)
        #expect(trip.cityClosures.isEmpty)
        trip.updateClosures([along(r, from: 900)])
        #expect(trip.cityClosures.count == 1)
        #expect(trip.route.length == r.length)
        trip.updateClosures([])
        #expect(trip.cityClosures.isEmpty)
    }
}
