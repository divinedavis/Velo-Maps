import Testing
import Foundation
import CoreLocation
import AppIntents
@testable import VeloMaps

/// Stands in for AppModel: records what each intent asked the app to do.
@MainActor
final class FakeTripController: TripControlling {
    var tripSummary: TripSummary?
    var lastKnownLocation: CLLocationCoordinate2D? = .init(latitude: 40.7836, longitude: -73.98)
    var places: [SavedPlace] = []
    var started: [PlaceRef] = []
    var shared: [[String]] = []
    var reported: [ReportKind] = []
    var stopped = 0
    var routeError: VeloIntentError?

    static let arrival = Date(timeIntervalSinceReferenceDate: 800_000_000)   // a whole minute

    func knownPlaces() -> [SavedPlace] { places }

    func startTrip(to place: PlaceRef) async throws -> TripSummary {
        if let routeError { throw routeError }
        started.append(place)
        let t = TripSummary(destination: place.name, minutesLeft: 12, arrival: Self.arrival, destinationCoordinate: place.coordinate)
        tripSummary = t
        return t
    }

    func presentShareETA(recipients: [String]) throws -> String {
        guard tripSummary != nil else { throw VeloIntentError.noTrip }
        shared.append(recipients)
        return "ETA text"
    }

    func reportIncident(_ kind: ReportKind) throws {
        guard tripSummary != nil else { throw VeloIntentError.noTrip }
        reported.append(kind)
    }

    func stopTrip() throws -> String {
        guard let t = tripSummary else { throw VeloIntentError.noTrip }
        stopped += 1
        tripSummary = nil
        return t.destination
    }
}

private let zabars = PlaceRef(name: "Zabar's", subtitle: "2245 Broadway", coordinate: .init(latitude: 40.7848, longitude: -73.98))

/// Siri and Shortcuts: each intent → the same trip actions as the buttons on screen.
@Suite("App Intents")
@MainActor
struct IntentActionTests {
    @Test func navigateStartsATripAndSaysWhenItArrives() async throws {
        let c = FakeTripController()
        let said = try await IntentActions.navigate(to: zabars, using: c)
        #expect(c.started == [zabars])
        #expect(said.hasPrefix("Starting navigation to Zabar's. About 12 min, arriving around "))
        #expect(said.hasSuffix("\(IntentActions.clock(FakeTripController.arrival))."))
    }

    @Test func everyIntentNeedsTheApp() async {
        await #expect(throws: VeloIntentError.appNotReady) { try await IntentActions.navigate(to: zabars, using: nil) }
        #expect(throws: VeloIntentError.appNotReady) { try IntentActions.report(.pothole, using: nil) }
        #expect(throws: VeloIntentError.appNotReady) { try IntentActions.shareETA(using: nil) }
        #expect(throws: VeloIntentError.appNotReady) { try IntentActions.stop(using: nil) }
    }

    @Test func reportsShareAndStopNeedATrip() {
        let c = FakeTripController()
        #expect(throws: VeloIntentError.noTrip) { try IntentActions.report(.police, using: c) }
        #expect(throws: VeloIntentError.noTrip) { try IntentActions.shareETA(using: c) }
        #expect(throws: VeloIntentError.noTrip) { try IntentActions.stop(using: c) }
        #expect(c.reported.isEmpty && c.shared.isEmpty && c.stopped == 0)
    }

    @Test func reportShareAndStopDuringATrip() async throws {
        let c = FakeTripController()
        _ = try await IntentActions.navigate(to: zabars, using: c)
        #expect(try IntentActions.report(.pothole, using: c) == "Pothole reported.")
        #expect(try IntentActions.report(.closure, using: c) == "Road closed reported.")
        #expect(c.reported == [.pothole, .closure])
        #expect(try IntentActions.shareETA(using: c) == "Here's your ETA to share.")
        #expect(try IntentActions.shareETA(recipients: ["+12125550100"], using: c) == "Here's a message with your ETA.")
        #expect(c.shared == [[], ["+12125550100"]])
        #expect(try IntentActions.stop(using: c) == "Navigation to Zabar's ended.")
        #expect(c.stopped == 1 && c.tripSummary == nil)
    }

    @Test func routeFailuresReachSiri() async {
        let c = FakeTripController()
        c.routeError = .routeFailed("No route found")
        await #expect(throws: VeloIntentError.routeFailed("No route found")) { try await IntentActions.navigate(to: zabars, using: c) }
        #expect(String(localized: VeloIntentError.routeFailed("No route found").localizedStringResource)
                == "Velo Maps couldn't get a route: No route found")
    }

    @Test func incidentKindsMatchTheReportMenu() {
        #expect(IncidentKind.allCases.map(\.report) == ReportKind.allCases)
        #expect(IncidentKind.allCases.count == 4)
        if #available(iOS 27.0, *) {
            #expect(MapsIncident.allCases.map(\.report) == ReportKind.allCases)
        }
    }

    @Test func savedPlacesKeepTheirHomeAndWorkNames() {
        let home = SavedPlace(kind: .home, name: "2537 Broadway", coordinate: zabars.coordinate)
        #expect(PlaceRef(home).name == "Home" && PlaceRef(home).kind == .home)
        #expect(PlaceRef(SavedPlace(kind: .recent, name: "Zabar's", coordinate: zabars.coordinate)).name == "Zabar's")
        #expect(zabars.asRecent.kind == .recent && zabars.asRecent.name == "Zabar's")
    }
}

/// Apple's maps schema (iOS 27): what Siri hands over → what Velo drives to.
@Suite("Maps schema intents")
@MainActor
struct MapsSchemaTests {
    @Test func startNavigationTakesOneDestinationFromHere() throws {
        guard #available(iOS 27.0, *) else { return }
        let here = MapsLocation.currentLocation(MapsCurrentLocation())
        let dest = MapsLocation.place(MapsPlace(adHoc: zabars))
        let ref = try MapsStartNavigation.destination(origin: here, destinations: [dest], known: [])
        #expect(ref.name == "Zabar's" && abs(ref.latitude - 40.7848) < 1e-6 && abs(ref.longitude + 73.98) < 1e-6)
        #expect(throws: VeloIntentError.notFromHere) { try MapsStartNavigation.destination(origin: dest, destinations: [dest], known: []) }
        #expect(throws: VeloIntentError.oneDestination) { try MapsStartNavigation.destination(origin: here, destinations: [dest, dest], known: []) }
        #expect(throws: VeloIntentError.placeNotFound) { try MapsStartNavigation.destination(origin: here, destinations: [], known: []) }
        #expect(throws: VeloIntentError.placeNotFound) { try MapsStartNavigation.destination(origin: here, destinations: [here], known: []) }
    }

    @Test func aSavedPlaceComesBackAsTheRidersOwn() throws {
        guard #available(iOS 27.0, *) else { return }
        let home = SavedPlace(kind: .home, name: "2537 Broadway", coordinate: zabars.coordinate)
        let ref = try MapsStartNavigation.destination(origin: .currentLocation(MapsCurrentLocation()),
                                                      destinations: [.place(MapsPlace(home))], known: [home])
        #expect(ref.name == "Home" && ref.kind == .home, "Home isn't added to Recents")
    }

    @Test func shareETAMessagesThePersonsPhoneOrEmail() {
        guard #available(iOS 27.0, *) else { return }
        let phone = IntentPerson.Handle(phoneNumber: "+12125550100", label: .mobile)
        let mail = IntentPerson.Handle(emailAddress: "kim@example.com", label: .home)
        let kim = IntentPerson(identifier: .applicationDefined("kim"), name: .displayName("Kim"), handle: phone, aliases: [mail])
        #expect(MapsShareETA.recipients(kim) == ["+12125550100", "kim@example.com"])
        let nobody = IntentPerson(identifier: .unknown, name: .displayName("Someone"), handle: nil)
        #expect(MapsShareETA.recipients(nobody).isEmpty, "no handle → the share sheet")
    }

    @Test func navigationSessionDescribesTheTrip() {
        guard #available(iOS 27.0, *) else { return }
        let s = MapsNavigationSession(TripSummary(destination: "Zabar's", minutesLeft: 9, arrival: FakeTripController.arrival,
                                                  destinationCoordinate: zabars.coordinate))
        #expect(s.estimatedArrivalDate == FakeTripController.arrival)
        #expect(s.transportationType == .driving)
        #expect(s.waypoints.count == 2)
    }
}

/// The real AppModel behind the intents, on the scripted demo trip (no GPS, no network).
@Suite("AppModel intents")
@MainActor
struct AppModelIntentTests {
    private func model(withTrip: Bool) -> AppModel {
        let m = AppModel()
        if withTrip { m.trip = Trip(defaults: UserDefaults(suiteName: "velo-intents-\(UUID())")!) }
        return m
    }

    @Test func reportingFromSiriMarksTheMapAndShowsTheToast() throws {
        let m = model(withTrip: true)
        let trip = try #require(m.trip)
        let before = trip.potholes.count
        try m.reportIncident(.pothole)
        #expect(trip.potholes.count == before + 1)
        #expect(trip.announcement?.text == "Pothole reported for all riders")
        try m.reportIncident(.police)
        #expect(trip.reports.last?.kind == .police)
        #expect(throws: VeloIntentError.noTrip) { try model(withTrip: false).reportIncident(.pothole) }
    }

    @Test func shareAndStop() throws {
        let m = model(withTrip: true)
        let text = try m.presentShareETA(recipients: ["kim@example.com"])
        #expect(m.shareRequest?.text == text && m.shareRequest?.recipients == ["kim@example.com"])
        #expect(m.tripSummary?.destination == m.trip?.route.destination)
        let dest = try m.stopTrip()
        #expect(m.trip == nil && !dest.isEmpty)
        #expect(throws: VeloIntentError.noTrip) { try m.stopTrip() }
    }

    @Test func searchIntentOpensSearchEvenBeforeTheAppIsReady() async throws {
        let saved = SearchRequests.handler
        defer { SearchRequests.handler = saved }
        SearchRequests.handler = nil
        SearchRequests.post()                   // launched by the control: no model yet
        #expect(SearchRequests.pending)
        let m = model(withTrip: false)          // installs its handler, which takes the request
        #expect(m.searchRequested && !SearchRequests.pending)
        m.searchRequested = false
        _ = try await OpenSearchIntent().perform()
        #expect(m.searchRequested)
    }

    @Test func widgetLinksOpenSearchOrSayThePlaceIsGone() {
        let m = model(withTrip: false)
        m.open(URL(string: "velomaps://search")!)
        #expect(m.searchRequested)
        m.open(URL(string: "velomaps://navigate?id=\(UUID().uuidString)")!)
        #expect(m.homeMessage == "That place isn't in your Places or Recents any more.")
        m.homeMessage = nil
        m.open(URL(string: "https://example.com/navigate?id=\(UUID().uuidString)")!)
        #expect(m.homeMessage == nil, "other links are ignored")
    }
}

@Suite("Links")
struct DeepLinkTests {
    @Test func parsesTheTwoLinksTheWidgetMakes() {
        let id = UUID()
        #expect(DeepLink(url: DeepLink.search.url) == .search)
        #expect(DeepLink(url: DeepLink.navigate(placeID: id).url) == .navigate(placeID: id))
        #expect(DeepLink(url: URL(string: "VELOMAPS://Search")!) == .search)
        #expect(DeepLink.navigate(placeID: id).url.absoluteString == "velomaps://navigate?id=\(id.uuidString)")
    }

    @Test func rejectsAnythingElse() {
        for s in ["velomaps://navigate", "velomaps://navigate?id=nope", "velomaps://navigate?id=\(UUID().uuidString)x",
                  "velomaps://route?to=40.7,-73.9", "velomaps://", "https://velomaps/search", "maps://search"] {
            #expect(DeepLink(url: URL(string: s)!) == nil, "\(s)")
        }
    }
}
