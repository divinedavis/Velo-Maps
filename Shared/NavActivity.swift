import Foundation
import ActivityKit

/// The Live Activity for a trip: the next turn on the Lock Screen and in the Dynamic Island.
struct NavActivityAttributes: ActivityAttributes {
    /// Everything here changes in coarse steps only (NavActivityContent), so the activity is
    /// updated a few times a minute at most, not with every GPS fix.
    struct ContentState: Codable, Hashable {
        /// Which maneuver this is (an update with a new id is sent at once).
        var maneuverID: Int
        /// SF Symbol for the turn arrow, as in the app's turn banner.
        var icon: String
        /// "Turn left onto W 96 St".
        var instruction: String
        /// Short name for narrow places: "W 96 St".
        var title: String
        /// Metres to the turn, rounded to coarse steps (NavActivityContent.roundedMetres).
        var metres: Int
        /// When the trip gets there, to the whole minute.
        var arrival: Date
        var arrived: Bool

        /// What the card and the expanded island print beside the turn arrow: the street
        /// alone, "West 72nd Street" (owner, 2026-11-30: "just have the street name because
        /// the icon indicates they have to turn right"). The whole instruction once arrived
        /// ("Arrived at ..."), or when the turn has no name to show. VoiceOver, which cannot
        /// see the arrow, still reads `instruction`.
        var headline: String { arrived || title.isEmpty ? instruction : title }
    }

    /// Where the trip is going ("Symphony Space").
    var destination: String
}

/// Turns live trip numbers into Live Activity content that only changes in coarse steps.
enum NavActivityContent {
    /// Distance to the turn in steps that suit a glance: 10 m under 100 m, 50 m under 500 m,
    /// 100 m under 2 km, then 500 m. A per-second distance would update the activity
    /// constantly; these steps change every few seconds at city speeds.
    static func roundedMetres(_ m: Double) -> Int {
        let m = max(0, m)
        let step: Double = m < 100 ? 10 : m < 500 ? 50 : m < 2_000 ? 100 : 500
        return Int((m / step).rounded() * step)
    }

    /// The ring around the turn arrow starts closing this far from the turn: half a mile.
    static let ringWindowMetres = 800.0

    /// How much of the countdown ring is drawn, 0...1: empty until the turn is within
    /// `ringWindowMetres`, then closing as it nears, full at the turn and once arrived
    /// (owner picked the countdown ring from five turn-signal ideas, 2026-11-30). It reads
    /// the same rounded distance the card prints, so the ring and the number move together.
    static func ringProgress(metres: Int, arrived: Bool) -> Double {
        if arrived { return 1 }
        return 1 - min(1, max(0, Double(metres)) / ringWindowMetres)
    }

    /// "5 min left" for the expanded island, from the arrival time: whole minutes, rounded
    /// up so it never says 0 while the trip is still going; hours past the hour.
    static func timeLeftText(until arrival: Date, now: Date) -> String {
        let minutes = max(1, Int((arrival.timeIntervalSince(now) / 60).rounded(.up)))
        if minutes < 60 { return "\(minutes) min left" }
        let (h, m) = (minutes / 60, minutes % 60)
        return m == 0 ? "\(h) hr left" : "\(h) hr \(m) min left"
    }

    /// Arrival time to the whole minute, so seconds of drift don't count as a change.
    static func roundedArrival(minutesLeft: Int, now: Date) -> Date {
        let t = now.addingTimeInterval(Double(max(0, minutesLeft)) * 60).timeIntervalSinceReferenceDate
        return Date(timeIntervalSinceReferenceDate: (t / 60).rounded() * 60)
    }
}

/// Decides which content updates to send. A new turn or arriving goes out at once; anything
/// else (the distance ticking down a step, the arrival time moving a minute) at most every
/// `minInterval` seconds, and an unchanged state never.
struct NavActivityThrottle {
    var minInterval: TimeInterval = 5
    private(set) var lastSent: NavActivityAttributes.ContentState?
    private(set) var lastSentAt: Date = .distantPast

    init(minInterval: TimeInterval = 5) { self.minInterval = minInterval }

    mutating func shouldSend(_ state: NavActivityAttributes.ContentState, now: Date) -> Bool {
        guard state != lastSent else { return false }
        let urgent = lastSent == nil || state.maneuverID != lastSent?.maneuverID || state.arrived != lastSent?.arrived
        guard urgent || now.timeIntervalSince(lastSentAt) >= minInterval else { return false }
        lastSent = state
        lastSentAt = now
        return true
    }
}

/// US-style distances, the same as the app's turn banner: feet under ~0.1 mi, then miles.
enum NavDistance {
    static func text(_ m: Double) -> String {
        let feet = m * 3.28084
        if feet < 528 { return "\(max(10, Int((feet / 10).rounded()) * 10)) ft" }
        return String(format: "%.1f mi", m / 1609.34)
    }

    /// For the narrowest spots: "500ft", "1.2mi".
    static func short(_ m: Double) -> String { text(m).replacingOccurrences(of: " ", with: "") }

    /// Number and unit apart, to stack them in a width-limited Dynamic Island (iOS 27: the
    /// side-mounted island measured about four characters wide and cut "0.2mi" to "0.…").
    static func parts(_ m: Double) -> (value: String, unit: String) {
        let t = text(m).split(separator: " ")
        return (String(t.first ?? ""), String(t.dropFirst().first ?? ""))
    }
}
