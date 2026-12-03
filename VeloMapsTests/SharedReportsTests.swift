import Testing
import Foundation
import CoreLocation
@testable import VeloMaps

/// Road reports shared by every rider (owner, 12/3): what comes back from the server becomes
/// markers and pothole alerts, yours are kept, and "Still there?" answers act on the right one.
@MainActor
struct SharedReportsTests {
    private final class BundleToken {}
    private func route() throws -> Route {
        let url = try #require(Bundle(for: BundleToken.self).url(forResource: "osrm_hh_drive", withExtension: "json"))
        return try Router.parseOSRM(Data(contentsOf: url), destination: "West 96th Street")
    }
    private func trip(_ r: Route) -> Trip {
        Trip(route: r, defaults: UserDefaults(suiteName: "shared-\(UUID())")!, live: true)
    }
    private func remote(_ id: String, _ kind: String, _ c: CLLocationCoordinate2D) -> SharedReports.Remote {
        SharedReports.Remote(id: id, kind: kind, lat: c.latitude, lon: c.longitude, age_s: 60, confirmations: 1)
    }
    private let idA = String(repeating: "a", count: 32), idB = String(repeating: "b", count: 32)

    @Test func theServerListParsesAndSkipsKindsTheAppDoesntKnow() throws {
        let json = #"{"reports":[{"id":"\#(idA)","kind":"police","lat":40.78,"lon":-73.98,"age_s":30,"confirmations":2},"#
            + #"{"id":"\#(idB)","kind":"party","lat":40.78,"lon":-73.98,"age_s":30,"confirmations":1}]}"#
        let list = try SharedReports.parse(Data(json.utf8))
        #expect(list.count == 1 && list[0].reportKind == .police && list[0].confirmations == 2)
        #expect(SharedReports.localID(for: idA) == SharedReports.localID(for: idA))   // one marker per report
        #expect(SharedReports.kind(named: SharedReports.name(of: .closure)) == .closure)
    }

    @Test func theBoxCoversTheRoadAheadAndStaysUnderTheServersLimit() throws {
        let r = try route()
        let box = try #require(SharedReports.box(around: r.points))
        #expect(box.2 - box.0 <= SharedReports.maxBox + 1e-9 && box.3 - box.1 <= SharedReports.maxBox + 1e-9)
        #expect(r.points.allSatisfy { $0.latitude >= box.0 && $0.latitude <= box.2 && $0.longitude >= box.1 && $0.longitude <= box.3 })
        // A line much longer than the limit: the box stops growing at the limit.
        let long = (0..<200).map { CLLocationCoordinate2D(latitude: 40 + Double($0) * 0.01, longitude: -74) }
        let capped = try #require(SharedReports.box(around: long))
        #expect(capped.2 - capped.0 <= SharedReports.maxBox + 1e-9)
    }

    @Test func otherRidersReportsShowAndPotholesOnTheRouteWarn() throws {
        let r = try route()
        let t = trip(r)
        let onRoute = r.position(at: 300).0
        let offRoute = CLLocationCoordinate2D(latitude: onRoute.latitude + 0.01, longitude: onRoute.longitude)
        t.mergeShared([remote(idA, "pothole", onRoute), remote(idB, "police", offRoute),
                       remote(String(repeating: "c", count: 32), "pothole", offRoute)])
        #expect(t.reports.map(\.kind) == [.police] && t.reports[0].mine == false)
        #expect(t.potholes.count == 1, "only the pothole on this route counts")
        #expect(abs(t.potholes[0].at - 300) < 30)
        // Taken down on the server: gone from the map at the next fetch.
        t.mergeShared([remote(idA, "pothole", onRoute)])
        #expect(t.reports.isEmpty && t.potholes.count == 1)
    }

    @Test func yourOwnReportsStayWhateverTheServerSays() throws {
        let t = trip(try route())
        t.report(.police)
        t.reportPothole()
        t.mergeShared([])
        #expect(t.reports.count == 1 && t.reports[0].mine && t.potholes.count == 1)
    }

    @Test func notThereRemovesTheMarkerAndStillThereKeepsIt() throws {
        let r = try route()
        let t = trip(r)
        t.mergeShared([remote(idB, "accident", r.position(at: 200).0)])
        let id = try #require(t.reports.first?.id)
        t.ask(about: id)
        let q = try #require(t.question)
        #expect(q.kind == .accident && !q.mine && q.serverID == idB)
        t.answer(q, stillThere: true)
        #expect(t.question == nil && t.reports.count == 1)
        t.ask(about: id)
        t.answer(try #require(t.question), stillThere: false)
        #expect(t.reports.isEmpty)
    }
}
