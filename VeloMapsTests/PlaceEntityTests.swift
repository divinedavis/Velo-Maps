import Testing
import Foundation
import CoreLocation
@testable import VeloMaps

/// The place entity's query over the rider's places (Siri: "Navigate to Zabar's").
@Suite("Place entity query")
@MainActor
struct PlaceEntityTests {
    private func p(_ kind: SavedPlace.Kind, _ name: String, _ sub: String = "", lat: Double = 40.78) -> SavedPlace {
        Self.make(kind, name, sub, lat: lat)
    }
    private static func make(_ kind: SavedPlace.Kind, _ name: String, _ sub: String = "", lat: Double = 40.78) -> SavedPlace {
        SavedPlace(kind: kind, name: name, subtitle: sub, coordinate: .init(latitude: lat, longitude: -73.97))
    }

    /// The same places (same ids) for the whole test.
    private let places: [SavedPlace] = [
        PlaceEntityTests.make(.recent, "Zabar's", "2245 Broadway", lat: 40.7848), PlaceEntityTests.make(.recent, "Café Lalo", "201 W 83rd St", lat: 40.7856),
        PlaceEntityTests.make(.home, "2537 Broadway", lat: 40.79), PlaceEntityTests.make(.pinned, "Lincoln Center", "Broadway", lat: 40.7725),
        PlaceEntityTests.make(.recent, "Zabar Café", lat: 40.70), PlaceEntityTests.make(.work, "Columbus Circle", lat: 40.768),
    ]

    @Test func homeWorkPinnedThenRecentsEachOnce() {
        let list = places + [p(.recent, "Lincoln Center", "Broadway", lat: 40.7725)]    // same spot as the pinned one
        #expect(PlaceCatalog.ordered(list).map(\.name) ==
                ["2537 Broadway", "Columbus Circle", "Lincoln Center", "Zabar's", "Café Lalo", "Zabar Café"])
        let many = (0..<20).map { p(.recent, "Spot \($0)", lat: 40 + Double($0) * 0.01) }
        #expect(PlaceCatalog.suggested(many).count == PlaceCatalog.maxSuggested)
    }

    @Test func matchesByNameBestFirstIgnoringCaseAndAccents() {
        #expect(PlaceCatalog.matching("zabar's", in: places).map(\.name) == ["Zabar's"])
        #expect(PlaceCatalog.matching("ZABAR", in: places).map(\.name) == ["Zabar's", "Zabar Café"])
        #expect(PlaceCatalog.matching("cafe", in: places).map(\.name) == ["Café Lalo", "Zabar Café"])
        #expect(PlaceCatalog.matching("home", in: places).map(\.kind) == [.home], "Home is found by its name, not its address")
        #expect(PlaceCatalog.matching("83rd", in: places).map(\.name) == ["Café Lalo"], "address matches come last")
        #expect(PlaceCatalog.matching("  ", in: places).isEmpty)
        #expect(PlaceCatalog.matching("Brooklyn Bridge", in: places).isEmpty)
    }

    @Test func adHocIdsCarryThePlaceAndAreChecked() throws {
        let ref = PlaceRef(name: "Joe's Pizza | Carmine St", coordinate: .init(latitude: 40.730_6, longitude: -74.002_1))
        let id = PlaceCatalog.adHocID(ref)
        #expect(id.hasPrefix("geo:40.730600,-74.002100|"))
        let back = try #require(PlaceCatalog.parseAdHoc(id))
        #expect(back.name == ref.name && abs(back.latitude - ref.latitude) < 1e-6 && abs(back.longitude - ref.longitude) < 1e-6)
        for bad in ["geo:91.0,0|X", "geo:40,-181|X", "geo:40,-73|", "geo:40|X", "40.7,-73.9|X", "geo:a,b|X",
                    "geo:40,-73|" + String(repeating: "x", count: PlaceCatalog.maxNameLength + 1)] {
            #expect(PlaceCatalog.parseAdHoc(bad) == nil, "\(bad)")
        }
    }

    @Test func idsResolveToSavedOrAdHocPlaces() {
        let list = places
        let zabars = list[0]
        #expect(PlaceCatalog.resolve(zabars.id.uuidString, in: list)?.name == "Zabar's")
        #expect(PlaceCatalog.resolve(UUID().uuidString, in: list) == nil, "a removed place is gone")
        #expect(PlaceCatalog.resolve("geo:40.7,-73.9|Somewhere", in: list)?.name == "Somewhere")
    }

    @Test func queryAnswersFromTheRidersPlaces() async throws {
        let fake = FakeTripController()
        fake.places = places
        let saved = IntentActions.controller
        IntentActions.controller = { fake }
        defer { IntentActions.controller = saved }
        let q = VeloPlaceQuery()

        let found = try await q.entities(matching: "zabar")
        #expect(found.map(\.name) == ["Zabar's", "Zabar Café"])
        let zabars = try #require(found.first)
        #expect(zabars.id == places[0].id.uuidString)

        let byID = try await q.entities(for: [zabars.id, UUID().uuidString, "geo:40.7,-73.9|Pier 17"])
        #expect(byID.map(\.name) == ["Zabar's", "Pier 17"])

        let suggested = try await q.suggestedEntities()
        #expect(suggested.first?.name == "Home" && suggested.first?.kind == .home)
        #expect(suggested.count == places.count)
    }

    @Test func entityDrivesToItsPlace() {
        let home = places[2]
        let e = VeloPlaceEntity(home)
        #expect(e.id == home.id.uuidString && e.name == "Home")
        #expect(e.place.coordinate.latitude == home.latitude && e.place.kind == .home)
    }
}
