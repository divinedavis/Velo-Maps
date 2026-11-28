import SwiftUI

/// Trip times in hours past the hour (owner, 11/28: "This should show in hours if it's past
/// an hour"): 45 → "45 min", 63 → "1 hr 3 min", 120 → "2 hr", like Apple Maps.
enum TripTime {
    /// Number-and-unit pairs: [("1", "hr"), ("3", "min")].
    static func parts(_ minutes: Int) -> [(value: String, unit: String)] {
        let m = max(0, minutes)
        guard m >= 60 else { return [("\(m)", "min")] }
        let h = m / 60, rest = m % 60
        return rest == 0 ? [("\(h)", "hr")] : [("\(h)", "hr"), ("\(rest)", "min")]
    }

    /// "1 hr 3 min".
    static func text(_ minutes: Int) -> String {
        parts(minutes).map { "\($0.value) \($0.unit)" }.joined(separator: " ")
    }
}

/// A big trip time: each number large, each unit smaller beside it ("1 hr 3 min").
struct BigTripTime: View {
    let minutes: Int
    var number: CGFloat = 52
    var unit: CGFloat = 20
    var unitWeight: Font.Weight = .semibold

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            ForEach(Array(TripTime.parts(minutes).enumerated()), id: \.offset) { i, p in
                Text(p.value).scaledFont(number, .bold, .rounded).monospacedDigit()
                Text(p.unit).scaledFont(unit, unitWeight).padding(.trailing, i == 0 ? 4 : 0)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(TripTime.text(minutes).replacingOccurrences(of: "hr", with: "hours")
            .replacingOccurrences(of: "min", with: "minutes"))
    }
}
