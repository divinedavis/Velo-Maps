import Testing
import Foundation
import CoreLocation
import MapKit
@testable import VeloMaps

private final class BundleToken {}

/// Add Stop and route framing (owner, 11/28, from Apple Maps).
@Suite("Add Stop and framing")
@MainActor
struct AddStopTests {
    private func fixture() throws -> Route {
        let url = try #require(Bundle(for: BundleToken.self).url(forResource: "osrm_hh_drive", withExtension: "json"))
        return try Router.parseOSRM(Data(contentsOf: url), destination: "West 96th Street")
    }

    @Test func theStopGoesToTheServerOnlyWhenThereIsOne() throws {
        let a = CLLocationCoordinate2D(latitude: 40.78, longitude: -73.98)
        let b = CLLocationCoordinate2D(latitude: 40.69, longitude: -73.99)
        let plain = try #require(URLComponents(url: Router.trafficURL(from: a, to: b, moving: nil), resolvingAgainstBaseURL: false))
        #expect(plain.queryItems?.contains { $0.name == "via" } == false)
        let via = CLLocationCoordinate2D(latitude: 40.7484, longitude: -73.9857)
        let url = try #require(URLComponents(url: Router.trafficURL(from: a, to: b, moving: nil, via: via), resolvingAgainstBaseURL: false))
        #expect(url.queryItems?.first { $0.name == "via" }?.value == "40.748400,-73.985700")
    }

    @Test func aTripGoesViaItsStopThenOnToTheDestination() throws {
        let r = try fixture()
        let trip = Trip(route: r, defaults: UserDefaults(suiteName: "stop-\(UUID())")!, live: true)
        var said: [String] = []
        trip.speak = { said.append($0.fallback) }
        let spot = r.position(at: 1_000).0
        let stop = TripStop(name: "Gas station", coordinate: spot)
        trip.addStop(stop, route: r)
        #expect(trip.stop == stop)
        #expect(abs(trip.stopAt - 1_000) < 5)
        #expect(trip.announcement?.text == "Stop added: Gas station")
        #expect(said.last == "Stop added")

        // A reroute keeps the stop and finds it again on the new line.
        trip.reroute(r)
        #expect(trip.stop == stop && abs(trip.stopAt - 1_000) < 5)

        trip.update(fix: CLLocation(coordinate: spot, altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5,
                                    course: -1, speed: 10, timestamp: Date()))
        trip.advance(by: 0.1)
        #expect(trip.stop == nil, "the stop is reached")
        #expect(trip.announcement?.text == "Arrived at Gas station. Continuing to West 96th Street")
        #expect(!trip.ended)
    }

    @Test func theRouteIsFramedAboveTheSheet() throws {
        let r = try fixture()
        let size = CGSize(width: 402, height: 874)
        let visible = UIEdgeInsets(top: 86, left: 28, bottom: 874 * 0.45 + 28, right: 72)
        let rect = try #require(MapFraming.rect(fitting: r.points, in: size, visible: visible))
        #expect(abs(rect.width / rect.height - size.width / size.height) < 1e-9, "the view's own shape, so nothing is re-fitted")
        // Every point of the route lands in the clear part of the screen.
        let scale = rect.width / size.width
        for p in r.points {
            let m = MKMapPoint(p)
            let x = (m.x - rect.minX) / scale, y = (m.y - rect.minY) / scale
            #expect(x >= visible.left - 0.5 && x <= size.width - visible.right + 0.5)
            #expect(y >= visible.top - 0.5 && y <= size.height - visible.bottom + 0.5, "under the sheet or the status bar")
        }
        // One point still gets a sensible street-level view, and nothing fits in no space.
        let one = try #require(MapFraming.rect(fitting: [r.points[0]], in: size, visible: visible))
        #expect(one.width / MKMapPointsPerMeterAtLatitude(r.points[0].latitude) > 300)
        #expect(MapFraming.rect(fitting: r.points, in: size, visible: UIEdgeInsets(top: 500, left: 0, bottom: 500, right: 0)) == nil)
    }
}
