import ActivityKit
import Foundation

/// The trip's Live Activity: the next turn on the Lock Screen and in the Dynamic Island.
/// Started with a trip, updated when the next turn changes or the distance to it drops a
/// coarse step (NavActivityThrottle), ended on arrival or when the trip ends.
@MainActor
final class NavActivityController {
    typealias State = NavActivityAttributes.ContentState

    private var activity: Activity<NavActivityAttributes>?
    private var throttle = NavActivityThrottle()
    private var loop: Task<Void, Never>?
    private weak var trip: Trip?
    /// The turn the Dynamic Island last popped out for (once per turn).
    private var alertedManeuver: Int?

    /// 500 ft before each turn the Dynamic Island opens up by itself (owner, 12/6), the way
    /// Apple Maps does: an ActivityKit alert update. Only while Velo is in the background
    /// (that's when the island shows); silent, since the voice already says the turn.
    nonisolated static let alertMetres: Double = 152.4
    nonisolated static func shouldAlert(metres: Double, maneuverID: Int, arrived: Bool, alerted: Int?) -> Bool {
        !arrived && maneuverID >= 0 && metres <= alertMetres && alerted != maneuverID
    }

    /// The rider can turn Live Activities off per app in Settings.
    static var enabled: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }

    var isRunning: Bool { activity != nil }

    /// What the Live Activity shows for `trip` right now.
    static func state(for trip: Trip, now: Date) -> State {
        let m = trip.nextManeuver ?? trip.route.maneuvers.last
        return State(maneuverID: m?.id ?? -1,
                     icon: trip.arrived ? "mappin.circle.fill" : m?.icon ?? "arrow.up",
                     instruction: trip.arrived ? "Arrived at \(trip.route.destination)" : m?.instruction ?? trip.route.destination,
                     title: m?.title ?? trip.route.destination,
                     metres: trip.arrived ? 0 : NavActivityContent.roundedMetres(trip.metresToManeuver),
                     arrival: NavActivityContent.roundedArrival(minutesLeft: trip.minutesLeft, now: now),
                     arrived: trip.arrived)
    }

    func start(for trip: Trip) {
        end()
        guard Self.enabled else { return }
        let now = Date()
        let state = Self.state(for: trip, now: now)
        throttle = NavActivityThrottle()
        alertedManeuver = nil
        _ = throttle.shouldSend(state, now: now)
        do {
            activity = try Activity.request(attributes: NavActivityAttributes(destination: trip.route.destination),
                                            content: .init(state: state, staleDate: now.addingTimeInterval(15 * 60)))
        } catch {
            return      // turned off, or too many activities: the trip carries on without one
        }
        self.trip = trip
        // Once a second is plenty: the throttle sends only real changes. While the app is in the
        // background the trip itself advances from each GPS fix (Trip.advanceIfIdle).
        loop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                self?.tick()
            }
        }
    }

    func tick(now: Date = Date()) {
        guard let trip, let activity else { return }
        let state = Self.state(for: trip, now: now)
        if Self.shouldAlert(metres: trip.metresToManeuver, maneuverID: state.maneuverID, arrived: state.arrived, alerted: alertedManeuver) {
            alertedManeuver = state.maneuverID
            _ = throttle.shouldSend(state, now: now)
            let content = ActivityContent(state: state, staleDate: now.addingTimeInterval(15 * 60))
            let alert = AlertConfiguration(title: "\(NavDistance.text(trip.metresToManeuver))",
                                           body: "\(state.instruction)", sound: .named("silence.caf"))
            Task { await activity.update(content, alertConfiguration: alert) }
            return
        }
        guard throttle.shouldSend(state, now: now) else { return }
        let content = ActivityContent(state: state, staleDate: now.addingTimeInterval(15 * 60))
        if state.arrived {
            // Leave "Arrived" up for a couple of minutes, then the system removes it.
            loop?.cancel()
            loop = nil
            self.activity = nil
            Task { await activity.end(content, dismissalPolicy: .after(now.addingTimeInterval(120))) }
        } else {
            Task { await activity.update(content) }
        }
    }

    func end() {
        loop?.cancel()
        loop = nil
        trip = nil
        guard let activity else { return }
        self.activity = nil
        Task { await activity.end(nil, dismissalPolicy: .immediate) }
    }

    /// The app is being closed (swiped away in the app switcher): take the trip off the
    /// Lock Screen and out of the Dynamic Island before the process goes. iOS leaves a Live
    /// Activity up when its app is closed (owner, 11/30, with a recording: "the Dynamic
    /// Island doesn't get removed"). Called from willTerminate, which gives a few seconds
    /// and no run loop afterwards, so this waits for the system to take the request.
    nonisolated static func endAllBeforeTermination(timeout: TimeInterval = 2) {
        let done = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            for a in Activity<NavActivityAttributes>.activities { await a.end(nil, dismissalPolicy: .immediate) }
            done.signal()
        }
        _ = done.wait(timeout: .now() + timeout)
    }

    /// Activities left over from a previous run of the app (it was closed mid-trip).
    static func endStale() {
        let stale = Activity<NavActivityAttributes>.activities     // taken now: a trip started later keeps its own
        Task {
            for a in stale { await a.end(nil, dismissalPolicy: .immediate) }
        }
    }
}
