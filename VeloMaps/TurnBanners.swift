import SwiftUI

/// A turn (or arrival) on the ride route, at a distance along the line.
struct Maneuver: Identifiable {
    let id: Int
    let at: Double          // metres along the route
    let icon: String        // SF Symbol
    let verb: String        // "Turn left onto"
    let street: String      // "W 96 St"
    var sign: HighwaySign? = nil
    var lanes: [LaneHint]? = nil
    var twoWayBefore: Bool? = nil
    var instruction: String {
        sign?.instruction ?? [verb, street].filter { !$0.isEmpty }.joined(separator: " ")
    }
    /// Short name for compact banners: the sign's first shield/destination, else the street.
    var title: String { sign.map { $0.shields.first ?? $0.destinations.first ?? "" } ?? (street.isEmpty ? verb : street) }
}

/// Lane arrows for the lane-guidance design. `active` lanes are the ones to be in.
struct Lane: Identifiable {
    let id: Int
    let icon: String
    let active: Bool
}

extension Trip {
    var nextManeuver: Maneuver? { route.maneuvers.first { $0.at > distanceAlong + 1 } }

    /// Speed used to time the turn banner. Demo: the playback speed; the real app would use
    /// the GPS speed (CLLocation.speed).
    var currentSpeed: Double { live ? liveSpeed : speed }

    /// How far ahead of a maneuver its banner appears, by speed (owner, 11/8): about a mile
    /// out at 45 mph and two miles at 65 mph and up, blending linearly between; in town a lead
    /// time (12 s for turns, min 80 m; 30 s for ramps, min 300 m), blending up to the 45 mph
    /// mile from 25 mph.
    /// 800 ft.
    static let cityTurnWindow = 243.84

    static func bannerWindow(for m: Maneuver, speed: Double) -> Double {
        let mile = 1609.34
        let mph = max(0, speed) * 2.23694
        // City turns: 800 ft out like Apple Maps (owner, 12/6: "pop up at 800"), or 12 s
        // out if that's further; ramps 30 s, at least 300 m.
        func town(_ v: Double) -> Double { m.sign != nil ? max(300, v * 30) : max(Self.cityTurnWindow, v * 12) }
        if mph >= 65 { return 2 * mile }
        if mph >= 45 { return (1 + (mph - 45) / 20) * mile }
        if mph > 25 {
            let at25 = town(25 / 2.23694)
            return at25 + (mile - at25) * (mph - 25) / 20
        }
        return town(speed)
    }

    /// Second spoken prompt close to the turn when the first came early (highway speeds):
    /// about 10 s out, never under 80 m.
    static func reminderWindow(speed: Double) -> Double { max(80, max(0, speed) * 10) }

    var followingManeuver: Maneuver? {
        guard let n = nextManeuver else { return nil }
        return route.maneuvers.first { $0.id == n.id + 1 }
    }
    var metresToManeuver: Double { max(0, (nextManeuver?.at ?? route.length) - distanceAlong) }
    /// Distance along the line, refreshed with the card's ~4 Hz updates.
    var distanceAlong: Double { progress * route.length }
}

// MARK: 1 — Classic glass banner at the top.

struct TurnBannerClassic: View {
    @ObservedObject var trip: Trip
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if let m = trip.bannerManeuver {
            HStack(spacing: 16) {
                Image(systemName: m.icon)
                    .scaledFont(40, .bold)
                    .foregroundStyle(Color.tripRed(scheme))
                    .frame(width: 56)
                VStack(alignment: .leading, spacing: 0) {
                    Text(walkDistance(trip.metresToManeuver))
                        .scaledFont(34, .bold, .rounded).monospacedDigit()
                    Text(m.title).scaledFont(22, .semibold)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 18).padding(.vertical, 14)
            .readableGlass(in: .rect(cornerRadius: 30))
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("turn-banner")
        }
    }
}

// MARK: 2 — Banner with lane guidance.

struct TurnBannerLanes: View {
    @ObservedObject var trip: Trip
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if let m = trip.bannerManeuver {
            VStack(spacing: 12) {
                HStack(spacing: 14) {
                    Image(systemName: m.icon)
                        .scaledFont(34, .bold)
                        .foregroundStyle(.white)
                        .frame(width: 58, height: 58)
                        .background(Color.tripRed(scheme), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    VStack(alignment: .leading, spacing: 0) {
                        Text(walkDistance(trip.metresToManeuver))
                            .scaledFont(30, .bold, .rounded).monospacedDigit()
                        // The street, big, like Apple Maps (the arrow says which way); the full
                        // sentence when there's no street to name (owner, 12/6).
                        if m.sign == nil, !m.street.isEmpty {
                            Text(m.street).scaledFont(22, .semibold).lineLimit(2).minimumScaleFactor(0.8)
                        } else {
                            Text(m.instruction).scaledFont(16, .semibold)
                        }
                    }
                    Spacer(minLength: 0)
                }
                // The green sign and lanes once the turn is close (its timing window); before
                // that the banner is just the turn and how far it is (owner, 12/6).
                if !trip.bannerClose || trip.route.lanes(for: m).isEmpty && m.sign == nil {
                } else if let sign = m.sign {
                    HighwaySignView(sign: sign, style: trip.signStyle, left: m.icon.contains("left"))
                } else {
                HStack(spacing: 6) {
                    ForEach(trip.route.lanes(for: m)) { lane in
                        Image(systemName: lane.icon)
                            .scaledFont(20, .bold)
                            .foregroundStyle(lane.active ? Color.white : Color.secondary.opacity(0.5))
                            .frame(maxWidth: .infinity, minHeight: 40)
                            .background(lane.active ? Color.tripRed(scheme) : Color.secondary.opacity(0.12),
                                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }
                }
            }
            .padding(14)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                // "Then" the turn after, like Apple Maps' second row (owner, 12/6).
                if let then = trip.thenManeuver {
                    HStack(spacing: 14) {
                        Image(systemName: then.icon).scaledFont(20, .semibold)
                            .frame(width: 58)
                        Text(then.street.isEmpty ? then.instruction : then.street)
                            .scaledFont(17, .semibold).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(Color.primary.opacity(0.75))
                    .padding(.horizontal, 14).padding(.bottom, 12)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Then \(then.instruction)")
                    .accessibilityIdentifier("then-turn")
                }
            }
            .readableGlass(in: .rect(cornerRadius: 30))
            .accessibilityElement(children: .combine)
            .accessibilityValue(trip.bannerClose ? "With lane guidance" : "")
            .accessibilityIdentifier("turn-banner")
        }
    }
}

// MARK: 3 — Island pill: a compact dark capsule tucked under the Dynamic Island.

struct TurnBannerIsland: View {
    @ObservedObject var trip: Trip
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if let m = trip.bannerManeuver {
            HStack(spacing: 12) {
                Image(systemName: m.icon)
                    .scaledFont(18, .bold)
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(Color.tripRed(scheme), in: Circle())
                VStack(alignment: .leading, spacing: 0) {
                    Text(walkDistance(trip.metresToManeuver))
                        .scaledFont(18, .bold, .rounded).monospacedDigit()
                    Text(m.title).scaledFont(13, .medium).opacity(0.75)
                }
                .foregroundStyle(.white)
                Spacer(minLength: 0)
                Text(TripTime.text(trip.minutesLeft))
                    .scaledFont(15, .semibold).monospacedDigit()
                    .foregroundStyle(.white.opacity(0.8))
                    .padding(.trailing, 8)
            }
            .padding(6)
            .frame(width: 290)
            .glassEffect(.regular.tint(.black.opacity(0.75)), in: .capsule)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("turn-banner")
        }
    }
}

// MARK: 4 — In-card: the turn is a row inside the Hero card; nothing covers the map top.

struct TurnRowInCard: View {
    @ObservedObject var trip: Trip
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if let m = trip.bannerManeuver {
            HStack(spacing: 12) {
                Image(systemName: m.icon)
                    .scaledFont(18, .bold)
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(Color.tripRed(scheme), in: Circle())
                VStack(alignment: .leading, spacing: 1) {
                    Text(m.instruction).scaledFont(16, .bold)
                    Text("then \(trip.followingManeuver?.instruction ?? "arrive")")
                        .scaledFont(12, .medium).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                Text(walkDistance(trip.metresToManeuver))
                    .scaledFont(22, .bold, .rounded).monospacedDigit()
            }
            .padding(10)
            .background(Color.tripRed(scheme).opacity(0.10), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("turn-banner")
        }
    }
}

// MARK: 5 — Red primary banner + attached "then" chip, with a countdown bar to the turn.

struct TurnBannerThen: View {
    @ObservedObject var trip: Trip
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if let m = trip.bannerManeuver {
            Group {   // no GlassEffectContainer: it draws merged glass over readableGlass text
                VStack(alignment: .leading, spacing: 6) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 14) {
                            Image(systemName: m.icon)
                                .scaledFont(38, .heavy)
                                .frame(width: 52)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(walkDistance(trip.metresToManeuver))
                                    .scaledFont(32, .bold, .rounded).monospacedDigit()
                                Text(m.title).scaledFont(20, .semibold)
                            }
                            Spacer(minLength: 0)
                        }
                        // Empties over the last 300 m before the turn.
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Capsule().fill(.white.opacity(0.3))
                                Capsule().fill(.white)
                                    .frame(width: g.size.width * min(1, trip.metresToManeuver / 300))
                            }
                        }
                        .frame(height: 5)
                    }
                    .foregroundStyle(.white)
                    .padding(16)
                    .glassEffect(.regular.tint(Color.tripRed(scheme)), in: .rect(cornerRadius: 28))

                    if let then = trip.followingManeuver {
                        HStack(spacing: 8) {
                            Text("Then").scaledFont(14, .semibold).foregroundStyle(.secondary)
                            Image(systemName: then.icon).scaledFont(14, .bold)
                            Text(then.instruction).scaledFont(14, .semibold).lineLimit(1)
                        }
                        .padding(.horizontal, 14).frame(minHeight: 38)
                        .readableGlass(in: .capsule)
                    }
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("turn-banner")
        }
    }
}
