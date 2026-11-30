import Foundation
import CoreLocation
import MapKit
import AppIntents

/// Finding the rider's places for Siri and Shortcuts: Home, Work, saved places and recent
/// searches (PlacesStore), plus any other place by name through Apple's search.
enum PlaceCatalog {
    /// Most places offered as suggestions (Shortcuts' picker, App Shortcut phrases).
    static let maxSuggested = 10
    static let maxNameLength = 200

    /// Places in the order Home's sheet shows them, each spot once.
    static func ordered(_ places: [SavedPlace]) -> [SavedPlace] {
        let rank: [SavedPlace.Kind: Int] = [.home: 0, .work: 1, .pinned: 2, .recent: 3]
        var out: [SavedPlace] = []
        for p in places.enumerated().sorted(by: { (rank[$0.element.kind] ?? 9, $0.offset) < (rank[$1.element.kind] ?? 9, $1.offset) }).map(\.element)
        where !out.contains(where: { $0.sameSpot(as: p) || $0.id == p.id }) {
            out.append(p)
        }
        return out
    }

    static func suggested(_ places: [SavedPlace]) -> [SavedPlace] { Array(ordered(places).prefix(maxSuggested)) }

    /// Places whose name or address contains `text` (case and accents ignored), best first:
    /// exact name, then name starting with it, then anywhere. "home" and "work" find those.
    static func matching(_ text: String, in places: [SavedPlace]) -> [SavedPlace] {
        let q = normalized(text)
        guard !q.isEmpty else { return [] }
        func score(_ p: SavedPlace) -> Int? {
            let name = normalized(PlaceRef(p).name), sub = normalized(p.subtitle)
            if name == q { return 0 }
            if name.hasPrefix(q) { return 1 }
            if name.contains(q) { return 2 }
            if sub.contains(q) { return 3 }
            return nil
        }
        return ordered(places).enumerated()
            .compactMap { i, p in score(p).map { (p, $0, i) } }
            .sorted { ($0.1, $0.2) < ($1.1, $1.2) }
            .map(\.0)
    }

    static func normalized(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Ids
    //
    // Saved places use their UUID. A place from search or Siri has no saved id, so its id
    // carries the place itself: "geo:40.784800,-73.980000|Zabar's". Parsing checks the
    // coordinate ranges and caps the name, since ids come back from outside the app.

    static func adHocID(_ p: PlaceRef) -> String {
        let name = String(p.name.prefix(maxNameLength))
        let enc = name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        return String(format: "geo:%.6f,%.6f|", p.latitude, p.longitude) + enc
    }

    static func parseAdHoc(_ id: String) -> PlaceRef? {
        guard id.hasPrefix("geo:"), let bar = id.firstIndex(of: "|") else { return nil }
        let coords = id[id.index(id.startIndex, offsetBy: 4)..<bar].split(separator: ",")
        guard coords.count == 2, let lat = Double(coords[0]), let lon = Double(coords[1]),
              (-90...90).contains(lat), (-180...180).contains(lon),
              let name = String(id[id.index(after: bar)...]).removingPercentEncoding,
              !name.isEmpty, name.count <= maxNameLength else { return nil }
        return PlaceRef(name: name, coordinate: .init(latitude: lat, longitude: lon))
    }

    /// The place for an intent's entity id, from the rider's places or an ad-hoc id.
    static func resolve(_ id: String, in places: [SavedPlace]) -> PlaceRef? {
        if let uuid = UUID(uuidString: id) { return places.first { $0.id == uuid }.map(PlaceRef.init) }
        return parseAdHoc(id)
    }

    /// Anything else by name, near the rider (Apple's search; the closest few).
    static func search(_ text: String, near here: CLLocationCoordinate2D?) async -> [PlaceRef] {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, q.count <= maxNameLength else { return [] }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = q
        request.resultTypes = [.pointOfInterest, .address]
        if let here { request.region = MKCoordinateRegion(center: here, latitudinalMeters: 40_000, longitudinalMeters: 40_000) }
        guard let items = try? await MKLocalSearch(request: request).start().mapItems else { return [] }
        let origin = here.map { CLLocation(latitude: $0.latitude, longitude: $0.longitude) }
        let sorted = origin.map { o in items.sorted { $0.location.distance(from: o) < $1.location.distance(from: o) } } ?? items
        return sorted.prefix(5).map {
            PlaceRef(name: $0.name ?? q, subtitle: $0.address?.shortAddress ?? "", coordinate: $0.location.coordinate)
        }
    }
}

/// A place in Siri and Shortcuts (iOS 26 and later). On iOS 27 Siri also gets MapsPlaceEntity,
/// Apple's maps schema, from MapsSchemaIntents.swift.
struct VeloPlaceEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Place"
    static let defaultQuery = VeloPlaceQuery()

    let id: String
    let name: String
    let subtitle: String
    let latitude: Double
    let longitude: Double
    let kind: SavedPlace.Kind?

    init(id: String, place: PlaceRef) {
        self.id = id
        name = place.name
        subtitle = place.subtitle
        latitude = place.latitude
        longitude = place.longitude
        kind = place.kind
    }

    init(_ p: SavedPlace) { self.init(id: p.id.uuidString, place: PlaceRef(p)) }
    init(adHoc p: PlaceRef) { self.init(id: PlaceCatalog.adHocID(p), place: p) }

    var place: PlaceRef {
        PlaceRef(name: name, subtitle: subtitle, coordinate: .init(latitude: latitude, longitude: longitude), kind: kind)
    }

    var displayRepresentation: DisplayRepresentation {
        let icon = kind == .home ? "house.fill" : kind == .work ? "briefcase.fill" : kind == .recent ? "clock.arrow.circlepath" : "mappin"
        return DisplayRepresentation(title: "\(name)", subtitle: subtitle.isEmpty ? nil : "\(subtitle)", image: .init(systemName: icon))
    }
}

struct VeloPlaceQuery: EntityStringQuery {
    @MainActor private var places: [SavedPlace] { IntentActions.controller()?.knownPlaces() ?? [] }

    @MainActor func entities(for identifiers: [String]) async throws -> [VeloPlaceEntity] {
        let known = places
        return identifiers.compactMap { id in PlaceCatalog.resolve(id, in: known).map { VeloPlaceEntity(id: id, place: $0) } }
    }

    /// The rider's own places first; if none match, Apple's search near the rider.
    @MainActor func entities(matching string: String) async throws -> [VeloPlaceEntity] {
        let mine = PlaceCatalog.matching(string, in: places)
        if !mine.isEmpty { return mine.map(VeloPlaceEntity.init) }
        return await PlaceCatalog.search(string, near: IntentActions.controller()?.lastKnownLocation)
            .map(VeloPlaceEntity.init(adHoc:))
    }

    @MainActor func suggestedEntities() async throws -> [VeloPlaceEntity] {
        PlaceCatalog.suggested(places).map(VeloPlaceEntity.init)
    }
}
