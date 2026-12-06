import Testing
import Foundation
import CoreLocation
@testable import VeloMaps

/// Our own router (Valhalla, format=osrm) in place of Mapbox (12/3): the saved answer for the
/// W 72 St → Henry Hudson Parkway → W 96 St drive gives the same signs and lanes as before.
struct ValhallaRouteTests {
    private final class BundleToken {}
    private func data() throws -> Data {
        let url = try #require(Bundle(for: BundleToken.self).url(forResource: "valhalla_hh_drive", withExtension: "json"))
        return try Data(contentsOf: url)
    }

    @Test func signedTurnsOntoAndOffTheParkwayBecomeTheEntranceAndExitSigns() throws {
        let routes = try Router.parseRoutes(data(), destination: "Broadway")
        #expect(routes.count == 3, "the route and two alternatives")
        let r = try #require(routes.first)
        let signs = r.turns.compactMap(\.sign)
        #expect(signs.count == 2)
        #expect(signs.first?.kind == .entrance)
        #expect(signs.first?.destinations.contains { $0.contains("Henry Hudson") } == true)
        #expect(signs.last?.kind == .exit)
        #expect(signs.last?.destinations.contains("West 96th Street") == true)
        #expect(r.turns.contains { $0.street == "Broadway" && $0.verb.hasPrefix("Turn left") })
        #expect(r.roads.contains { $0.name == "Henry Hudson Parkway" && $0.lanes >= 2 })
        #expect((r.duration ?? 0) > 200 && !r.trafficAware, "our router's times have no traffic")
    }

    @Test func appleInstructionsSplitIntoVerbAndStreet() {
        #expect(Router.appleInstruction("Turn right onto W 72nd St") == ("Turn right onto", "W 72nd St"))
        #expect(Router.appleInstruction("Keep left toward I-95 N") == ("Keep left toward", "I-95 N"))
        #expect(Router.appleInstruction("Make a U-turn") == ("Make a U-turn", ""))
        #expect(Router.appleInstruction("Keep right toward Lincoln Tunnel, New York City").verb == "Keep right toward")
    }

    @Test func appleRouteFitsOnlyWithoutClosuresReportsOrAWrongWayStart() throws {
        let r = try #require(Router.parseRoutes(data(), destination: "Broadway").first)
        #expect(Router.fits(r, avoid: [], closures: [], heading: nil))
        let start = r.points[0].bearing(to: r.position(at: 40).0)
        #expect(Router.fits(r, avoid: [], closures: [], heading: (start, 60)))
        #expect(!Router.fits(r, avoid: [], closures: [], heading: ((start + 180).truncatingRemainder(dividingBy: 360), 60)))
        #expect(!Router.fits(r, avoid: [r.position(at: 1_000).0], closures: [], heading: nil))
        let (c, h) = r.position(at: 1_500)
        let across = [c.offset(by: 40, bearing: h + 90), c.offset(by: 40, bearing: h - 90)]
        #expect(!Router.fits(r, avoid: [], closures: [CityClosure(name: "Parade", until: "", lines: [across])], heading: nil))
    }

    @Test func longAppleLinesAreThinnedKeepingBothEnds() {
        let pts = (0..<5_000).map { CLLocationCoordinate2D(latitude: 40 + Double($0) * 1e-5, longitude: -74) }
        let t = Router.thinned(pts, max: 1_500)
        #expect(t.count == 1_500 && t.first?.latitude == pts.first?.latitude && t.last?.latitude == pts.last?.latitude)
        #expect(Router.thinned(Array(pts.prefix(10)), max: 1_500).count == 10)
    }

    /// A tunnel: Apple's line jumps 2.4 km with no points; the shape sent for matching has a
    /// point at least every 150 m, so the matcher keeps the drive in one piece (12/6).
    @Test func longGapsAreFilledBeforeMatching() {
        let a = CLLocationCoordinate2D(latitude: 40.7628, longitude: -74.0243)     // NJ end of the tunnel
        let b = CLLocationCoordinate2D(latitude: 40.7590, longitude: -73.9990)     // Manhattan end
        let shape = Router.matchShape([a, b])
        #expect(shape.first?.latitude == a.latitude && shape.last?.latitude == b.latitude)
        #expect(zip(shape, shape.dropFirst()).allSatisfy { $0.distance(to: $1) <= 151 })
        #expect(shape.count > 10)
    }
}
