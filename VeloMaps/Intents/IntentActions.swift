import Foundation
import CoreLocation
import AppIntents

/// A place Siri, Shortcuts, the widget or a link can start a trip to.
struct PlaceRef: Equatable, Sendable {
    let name: String
    let subtitle: String
    let latitude: Double
    let longitude: Double
    /// Home / Work / pinned / recent when it came from the rider's own places; nil for a
    /// place found by search or handed over by Siri.
    let kind: SavedPlace.Kind?

    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }

    init(name: String, subtitle: String = "", coordinate: CLLocationCoordinate2D, kind: SavedPlace.Kind? = nil) {
        self.name = name
        self.subtitle = subtitle
        latitude = coordinate.latitude
        longitude = coordinate.longitude
        self.kind = kind
    }

    init(_ p: SavedPlace) {
        self.init(name: p.kind == .home ? "Home" : p.kind == .work ? "Work" : p.name, subtitle: p.subtitle,
                  coordinate: p.coordinate, kind: p.kind)
    }

    /// As a recent search (what Recents keeps after a trip to a searched place).
    var asRecent: SavedPlace { SavedPlace(kind: .recent, name: name, subtitle: subtitle, coordinate: coordinate) }
}

/// The trip under way, as intents describe it.
struct TripSummary: Equatable, Sendable {
    let destination: String
    let minutesLeft: Int
    let arrival: Date
    let destinationCoordinate: CLLocationCoordinate2D

    static func == (a: TripSummary, b: TripSummary) -> Bool {
        a.destination == b.destination && a.minutesLeft == b.minutesLeft && a.arrival == b.arrival
            && a.destinationCoordinate.latitude == b.destinationCoordinate.latitude
            && a.destinationCoordinate.longitude == b.destinationCoordinate.longitude
    }
}

/// What can go wrong running an intent, in words Siri can say.
enum VeloIntentError: Error, Equatable, CustomLocalizedStringResourceConvertible {
    case appNotReady
    case noTrip
    case noLocation
    case placeNotFound
    case routeFailed(String)
    case notFromHere
    case oneDestination

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .appNotReady: "Velo Maps isn't ready yet. Open the app and try again."
        case .noTrip: "There's no trip under way in Velo Maps."
        case .noLocation: "Velo Maps doesn't know where you are yet. Turn on Location for Velo Maps and try again."
        case .placeNotFound: "That place isn't in your Velo Maps places or recents."
        case .routeFailed(let why): "Velo Maps couldn't get a route: \(why)"
        case .notFromHere: "Velo Maps starts trips from where you are now."
        case .oneDestination: "Velo Maps routes to one place at a time. Add a stop from the trip card once you're on the way."
        }
    }
}

/// The app side of every intent: what AppModel does for them (a fake in the unit tests).
@MainActor
protocol TripControlling: AnyObject {
    var tripSummary: TripSummary? { get }
    /// Where the phone is, if known (search near it).
    var lastKnownLocation: CLLocationCoordinate2D? { get }
    /// Home, Work, saved places, then recents.
    func knownPlaces() -> [SavedPlace]
    /// Route from here to `place` and start driving (replaces a trip already under way).
    func startTrip(to place: PlaceRef) async throws -> TripSummary
    /// Show the share sheet (or a message to `recipients`) with the trip's ETA text.
    func presentShareETA(recipients: [String]) throws -> String
    func reportIncident(_ kind: ReportKind) throws
    /// End the trip; returns where it was going.
    func stopTrip() throws -> String
}

/// Every intent's behaviour, one function each, so the iOS 26 intents, the iOS 27 maps-schema
/// intents and the tests share it. Each returns what Siri says back.
@MainActor
enum IntentActions {
    /// The running app (tests swap in a fake).
    static var controller: () -> TripControlling? = { AppModel.shared }

    static func navigate(to place: PlaceRef, using c: TripControlling?) async throws -> String {
        guard let c else { throw VeloIntentError.appNotReady }
        let trip = try await c.startTrip(to: place)
        return "Starting navigation to \(trip.destination). About \(TripTime.text(trip.minutesLeft)), arriving around \(clock(trip.arrival))."
    }

    static func shareETA(recipients: [String] = [], using c: TripControlling?) throws -> String {
        guard let c else { throw VeloIntentError.appNotReady }
        guard c.tripSummary != nil else { throw VeloIntentError.noTrip }
        _ = try c.presentShareETA(recipients: recipients)
        return recipients.isEmpty ? "Here's your ETA to share." : "Here's a message with your ETA."
    }

    static func report(_ kind: ReportKind, using c: TripControlling?) throws -> String {
        guard let c else { throw VeloIntentError.appNotReady }
        guard c.tripSummary != nil else { throw VeloIntentError.noTrip }
        try c.reportIncident(kind)
        return "\(kind.rawValue) reported."
    }

    static func stop(using c: TripControlling?) throws -> String {
        guard let c else { throw VeloIntentError.appNotReady }
        let destination = try c.stopTrip()
        return "Navigation to \(destination) ended."
    }

    static func clock(_ d: Date) -> String { d.formatted(date: .omitted, time: .shortened) }
}
