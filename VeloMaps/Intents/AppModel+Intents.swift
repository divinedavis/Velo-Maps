import Foundation
import CoreLocation
import SwiftUI
import MessageUI
import WidgetKit

/// Share ETA asked for from outside the trip card (Siri, Shortcuts): what to show.
struct ShareRequest: Identifiable, Equatable {
    let id = UUID()
    let text: String
    /// Phone numbers / emails to message; empty = the ordinary share sheet.
    let recipients: [String]
}

extension AppModel: TripControlling {
    var tripSummary: TripSummary? {
        guard let trip else { return nil }
        return TripSummary(destination: trip.route.destination, minutesLeft: trip.minutesLeft,
                           arrival: NavActivityContent.roundedArrival(minutesLeft: trip.minutesLeft, now: Date()),
                           destinationCoordinate: trip.route.stops[trip.route.stops.count - 1].coordinate)
    }

    var lastKnownLocation: CLLocationCoordinate2D? { location.fix?.coordinate }

    func knownPlaces() -> [SavedPlace] { places.row + places.recents }

    func startTrip(to place: PlaceRef) async throws -> TripSummary {
        location.start()
        pendingNavigation = place.name
        defer { pendingNavigation = nil }
        guard let fix = await firstFix(within: 15) else { throw VeloIntentError.noLocation }
        let route: Route
        do {
            route = try await Router.drive(from: fix, to: place.coordinate, name: place.name,
                                           departure: startDirection.departure(at: fix))
        } catch {
            throw VeloIntentError.routeFailed(error.localizedDescription)
        }
        if trip != nil { end() }
        // Like a search on Home: a place found by Siri or search goes into Recents.
        if place.kind == nil || place.kind == .recent { places.addRecent(place.asRecent) }
        start(route)
        guard let summary = tripSummary else { throw VeloIntentError.noTrip }
        return summary
    }

    func presentShareETA(recipients: [String]) throws -> String {
        guard let trip else { throw VeloIntentError.noTrip }
        shareRequest = ShareRequest(text: trip.shareText, recipients: recipients)
        return trip.shareText
    }

    func reportIncident(_ kind: ReportKind) throws {
        guard let trip else { throw VeloIntentError.noTrip }
        if kind == .pothole { trip.reportPothole() } else { trip.report(kind) }
        trip.announce("\(kind.rawValue) reported for all riders")
    }

    func stopTrip() throws -> String {
        guard let trip else { throw VeloIntentError.noTrip }
        let destination = trip.route.destination
        end()
        return destination
    }

    /// The phone's position, waiting up to `seconds` for the first fix after launch.
    private func firstFix(within seconds: Double) async -> CLLocation? {
        let deadline = Date().addingTimeInterval(seconds)
        while location.fix == nil, Date() < deadline, !location.denied {
            try? await Task.sleep(for: .milliseconds(200))
        }
        return location.fix
    }

    // MARK: Links (widget, Control Center)

    /// velomaps://search opens search (Add Stop's search while driving); velomaps://navigate
    /// starts a trip to one of the rider's own places.
    func open(_ url: URL) {
        guard let link = DeepLink(url: url) else { return }
        switch link {
        case .search:
            searchRequested = true
        case .navigate(let id):
            guard let place = knownPlaces().first(where: { $0.id == id }) else {
                homeMessage = "That place isn't in your Places or Recents any more."
                return
            }
            Task {
                do { _ = try await startTrip(to: PlaceRef(place)) } catch {
                    homeMessage = String(localized: (error as? VeloIntentError)?.localizedStringResource
                                         ?? "Couldn't start the trip: \(error.localizedDescription)")
                }
            }
        }
    }

    /// The widget's copy of the newest recents (App Group), and Siri's place suggestions.
    func placesChanged() {
        WidgetPlaces.save(places.recents.map { WidgetPlace(id: $0.id, name: $0.name, subtitle: $0.subtitle) },
                          to: WidgetPlaces.shared)
        WidgetCenter.shared.reloadTimelines(ofKind: WidgetPlaces.widgetKind)
        VeloShortcuts.updateAppShortcutParameters()
    }
}

/// Share ETA from Siri: a message to the person Siri named when the phone can send one,
/// else the share sheet. Either way the rider sends it; nothing is sent on its own.
struct ShareETASheet: UIViewControllerRepresentable {
    let request: ShareRequest
    var done: () -> Void = {}

    static func usesMessage(_ r: ShareRequest) -> Bool { !r.recipients.isEmpty && MFMessageComposeViewController.canSendText() }

    func makeUIViewController(context: Context) -> UIViewController {
        if Self.usesMessage(request) {
            let vc = MFMessageComposeViewController()
            vc.recipients = request.recipients
            vc.body = request.text
            vc.messageComposeDelegate = context.coordinator
            return vc
        }
        let vc = UIActivityViewController(activityItems: [request.text], applicationActivities: nil)
        vc.completionWithItemsHandler = { _, _, _, _ in done() }
        return vc
    }

    func updateUIViewController(_ vc: UIViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(done: done) }

    final class Coordinator: NSObject, MFMessageComposeViewControllerDelegate {
        let done: () -> Void
        init(done: @escaping () -> Void) { self.done = done }
        func messageComposeViewController(_ c: MFMessageComposeViewController, didFinishWith result: MessageComposeResult) {
            done()
        }
    }
}
