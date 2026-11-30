import AppIntents
import CoreLocation
import Foundation
import GeoToolbox

// Apple's maps App Intents schemas (iOS 27). Adopting them lets Siri and Apple Intelligence
// start, share and stop navigation and report incidents in Velo Maps from natural requests,
// with no set phrases. The metadata processor checks each type against the schema at build
// time; the members below are what it required (it rejects an optional `origin`, for one).
// Every intent does its work through IntentActions, like the iOS 26 intents in
// VeloIntents.swift. Not adopted: maps.stopShareETA — Velo's Share ETA is a one-time message,
// so there is no live sharing to stop.

// MARK: Enums

@available(iOS 27.0, *)
@AppEnum(schema: .maps.incident)
enum MapsIncident: String {
    case pothole, police, accident, roadClosed

    static let caseDisplayRepresentations: [MapsIncident: DisplayRepresentation] = [
        .pothole: "Pothole", .police: "Police", .accident: "Accident", .roadClosed: "Road closed",
    ]

    var report: ReportKind { IncidentKind(rawValue: rawValue)?.report ?? .pothole }
}

/// Velo Maps gives driving directions only.
@available(iOS 27.0, *)
@AppEnum(schema: .maps.transportType)
enum MapsTransport: String {
    case driving
    static let caseDisplayRepresentations: [MapsTransport: DisplayRepresentation] = [.driving: "Driving"]
}

/// The one route preference Velo has: every route already leaves out ferries and unpaved
/// roads (Router). Asking for it changes nothing; it's listed so the schema is honest.
@available(iOS 27.0, *)
@AppEnum(schema: .maps.navigationPreferences)
enum MapsRoutePreference: String {
    case avoidFerries
    static let caseDisplayRepresentations: [MapsRoutePreference: DisplayRepresentation] = [.avoidFerries: "Avoid ferries"]
}

// Business details the place schema requires. Velo keeps none of these for a place, so they
// are always empty (nil / []); each type has the one case or field the schema asks for.

@available(iOS 27.0, *)
@AppEnum(schema: .maps.operatingStatus)
enum MapsOperatingStatus: String {
    case unknown
    static let caseDisplayRepresentations: [MapsOperatingStatus: DisplayRepresentation] = [.unknown: "Unknown"]
}

@available(iOS 27.0, *)
@AppEnum(schema: .maps.priceRange)
enum MapsPriceRange: String {
    case unknown
    static let caseDisplayRepresentations: [MapsPriceRange: DisplayRepresentation] = [.unknown: "Unknown"]
}

@available(iOS 27.0, *)
@AppEnum(schema: .maps.ratingDescriptor)
enum MapsRatingKind: String {
    case percentage
    static let caseDisplayRepresentations: [MapsRatingKind: DisplayRepresentation] = [.percentage: "Percentage"]
}

@available(iOS 27.0, *)
@AppEntity(schema: .maps.rating)
struct MapsRating {
    static let defaultQuery = MapsRatingQuery()
    var id: String
    var value: Double
    var descriptor: MapsRatingKind
    var count: Int?
    var provider: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(value)") }
}

@available(iOS 27.0, *)
@AppEntity(schema: .maps.operatingTimeRange)
struct MapsTimeRange {
    static let defaultQuery = MapsTimeRangeQuery()
    var id: String
    var startTime: DateComponents
    var endTime: DateComponents
    var displayRepresentation: DisplayRepresentation { "Hours" }
}

@available(iOS 27.0, *)
@AppEntity(schema: .maps.operatingHours)
struct MapsOpeningHours {
    static let defaultQuery = MapsOpeningHoursQuery()
    var id: String
    var monday: [MapsTimeRange]
    var tuesday: [MapsTimeRange]
    var wednesday: [MapsTimeRange]
    var thursday: [MapsTimeRange]
    var friday: [MapsTimeRange]
    var saturday: [MapsTimeRange]
    var sunday: [MapsTimeRange]
    var displayRepresentation: DisplayRepresentation { "Opening hours" }
}

// Velo never hands out ratings or hours, so there is nothing to look up.
@available(iOS 27.0, *)
struct MapsRatingQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [MapsRating] { [] }
}
@available(iOS 27.0, *)
struct MapsTimeRangeQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [MapsTimeRange] { [] }
}
@available(iOS 27.0, *)
struct MapsOpeningHoursQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [MapsOpeningHours] { [] }
}

// MARK: Places

@available(iOS 27.0, *)
@AppEntity(schema: .maps.place)
struct MapsPlace {
    static let defaultQuery = MapsPlaceQuery()

    /// The same ids as VeloPlaceEntity: a saved place's UUID, or "geo:lat,lon|name".
    var id: String
    var place: PlaceDescriptor
    var name: String?
    var categories: [String]
    var operatingStatus: MapsOperatingStatus?
    var operatingHours: MapsOpeningHours?
    var phoneNumber: String?
    var priceRange: MapsPriceRange?
    var ratings: [MapsRating]
    var amenities: [String]

    init(id: String, ref: PlaceRef) {
        self.id = id
        place = PlaceDescriptor(representations: [.coordinate(ref.coordinate)], commonName: ref.name)
        name = ref.name
        categories = []
        operatingStatus = nil
        operatingHours = nil
        phoneNumber = nil
        priceRange = nil
        ratings = []
        amenities = []
    }

    init(_ p: SavedPlace) { self.init(id: p.id.uuidString, ref: PlaceRef(p)) }
    init(adHoc ref: PlaceRef) { self.init(id: PlaceCatalog.adHocID(ref), ref: ref) }

    /// Where to drive: the rider's own place for its id (Home keeps its name and kind), else
    /// the coordinate this entity carries.
    func ref(in known: [SavedPlace]) -> PlaceRef? {
        if let mine = PlaceCatalog.resolve(id, in: known) { return mine }
        guard let c = place.coordinate else { return nil }
        return PlaceRef(name: name ?? place.commonName ?? "Dropped pin", subtitle: place.address ?? "", coordinate: c)
    }

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name ?? "Place")") }
}

@available(iOS 27.0, *)
struct MapsPlaceQuery: EntityStringQuery {
    @MainActor private var places: [SavedPlace] { IntentActions.controller()?.knownPlaces() ?? [] }

    @MainActor func entities(for identifiers: [String]) async throws -> [MapsPlace] {
        let known = places
        return identifiers.compactMap { id in PlaceCatalog.resolve(id, in: known).map { MapsPlace(id: id, ref: $0) } }
    }

    @MainActor func entities(matching string: String) async throws -> [MapsPlace] {
        let mine = PlaceCatalog.matching(string, in: places)
        if !mine.isEmpty { return mine.map(MapsPlace.init) }
        return await PlaceCatalog.search(string, near: IntentActions.controller()?.lastKnownLocation).map(MapsPlace.init(adHoc:))
    }

    @MainActor func suggestedEntities() async throws -> [MapsPlace] {
        PlaceCatalog.suggested(places).map(MapsPlace.init)
    }
}

/// A place Siri already knows (from Apple Maps, a contact's address, …) as a Velo place.
@available(iOS 27.0, *)
struct MapsPlaceFromDescriptor: IntentValueQuery {
    @MainActor func values(for input: PlaceDescriptor) async throws -> [MapsPlace] {
        if let c = input.coordinate {
            let name = input.commonName ?? input.address ?? "Dropped pin"
            return [MapsPlace(adHoc: PlaceRef(name: name, subtitle: input.address ?? "", coordinate: c))]
        }
        guard let address = input.address else { return [] }
        return await PlaceCatalog.search(address, near: IntentActions.controller()?.lastKnownLocation)
            .prefix(1).map(MapsPlace.init(adHoc:))
    }
}

/// "From here": Velo always starts from where the phone is.
@available(iOS 27.0, *)
@AppEntity(schema: .maps.currentLocation)
struct MapsCurrentLocation: UniqueAppEntity {
    static let defaultQuery = MapsCurrentLocationQuery()
    var id: String { "current-location" }
    var displayRepresentation: DisplayRepresentation { "Current Location" }
}

@available(iOS 27.0, *)
struct MapsCurrentLocationQuery: UniqueAppEntityQuery {
    func uniqueEntity() async throws -> MapsCurrentLocation { MapsCurrentLocation() }
}

@available(iOS 27.0, *)
@UnionValue
enum MapsLocation {
    case place(MapsPlace)
    case currentLocation(MapsCurrentLocation)
}

// MARK: The trip

@available(iOS 27.0, *)
@AppEntity(schema: .maps.navigationSession)
struct MapsNavigationSession {
    static let defaultQuery = MapsNavigationSessionQuery()
    var id: String
    var estimatedArrivalDate: Date
    var waypoints: [MapsLocation]
    var transportationType: MapsTransport
    var preferences: [MapsRoutePreference]

    init(_ trip: TripSummary) {
        id = "current-trip"
        estimatedArrivalDate = trip.arrival
        waypoints = [.currentLocation(MapsCurrentLocation()),
                     .place(MapsPlace(adHoc: PlaceRef(name: trip.destination, coordinate: trip.destinationCoordinate)))]
        transportationType = .driving
        preferences = [.avoidFerries]
    }
}

@available(iOS 27.0, *)
struct MapsNavigationSessionQuery: UniqueAppEntityQuery {
    @MainActor func uniqueEntity() async throws -> MapsNavigationSession {
        guard let trip = IntentActions.controller()?.tripSummary else { throw VeloIntentError.noTrip }
        return MapsNavigationSession(trip)
    }
}

// MARK: Intents

@available(iOS 27.0, *)
@AppIntent(schema: .maps.startNavigation)
struct MapsStartNavigation {
    static let supportedModes: IntentModes = .foreground(.immediate)
    var transportationType: MapsTransport
    var origin: MapsLocation
    var destinations: [MapsLocation]
    var preferences: Set<MapsRoutePreference>

    /// The one destination as a place to drive to (Velo routes from here to one place).
    static func destination(origin: MapsLocation, destinations: [MapsLocation], known: [SavedPlace]) throws -> PlaceRef {
        if case .place = origin { throw VeloIntentError.notFromHere }
        guard destinations.count <= 1 else { throw VeloIntentError.oneDestination }
        guard case .place(let p)? = destinations.first, let ref = p.ref(in: known) else { throw VeloIntentError.placeNotFound }
        return ref
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<MapsNavigationSession> & ProvidesDialog {
        let c = IntentActions.controller()
        let place = try Self.destination(origin: origin, destinations: destinations, known: c?.knownPlaces() ?? [])
        let said = try await IntentActions.navigate(to: place, using: c)
        guard let trip = c?.tripSummary else { throw VeloIntentError.noTrip }
        return .result(value: MapsNavigationSession(trip), dialog: "\(said)")
    }
}

@available(iOS 27.0, *)
@AppIntent(schema: .maps.shareETA)
struct MapsShareETA {
    static let supportedModes: IntentModes = .foreground(.immediate)
    var person: IntentPerson

    /// Where a message can go: the person's phone number or email address.
    static func recipients(_ p: IntentPerson) -> [String] {
        ([p.handle].compactMap { $0 } + p.aliases).compactMap { h in
            switch h.value {
            case .phoneNumber(let n): n
            case .emailAddress(let e): e
            default: nil
            }
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let said = try IntentActions.shareETA(recipients: Self.recipients(person), using: IntentActions.controller())
        return .result(dialog: "\(said)")
    }
}

@available(iOS 27.0, *)
@AppIntent(schema: .maps.reportIncident)
struct MapsReportIncident {
    static let supportedModes: IntentModes = .background
    var incident: MapsIncident

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let said = try IntentActions.report(incident.report, using: IntentActions.controller())
        return .result(dialog: "\(said)")
    }
}

@available(iOS 27.0, *)
@AppIntent(schema: .maps.stopNavigation)
struct MapsStopNavigation {
    static let supportedModes: IntentModes = .background
    var navigation: MapsNavigationSession

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let said = try IntentActions.stop(using: IntentActions.controller())
        return .result(dialog: "\(said)")
    }
}
