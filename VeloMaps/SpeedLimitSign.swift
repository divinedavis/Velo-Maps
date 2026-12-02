import SwiftUI

/// Posted speed limit, top-left under the turn banner (owner, 11/8). Five designs behind
/// -speedStyle 1…5. Hidden when the limit isn't known. Designs that show your speed turn red
/// more than 5 mph over.
///
/// Tapping the sign shows how fast you are going under it; tapping again takes that away
/// (owner, 12/2). The choice is kept between trips.
struct SpeedLimitView: View {
    @ObservedObject var trip: Trip
    let style: Int
    @Environment(\.colorScheme) private var scheme
    @AppStorage(SettingKey.showSpeed) private var showSpeed = false

    var body: some View {
        if let limit = trip.speedLimitMPH {
            let speed = trip.speedMPH
            let over = speed > limit + 5
            switch style {
            case 2, 3, 4, 5:
                Group {
                    switch style {
                    case 2: withSpeed(limit, speed, over)
                    case 3: roundSign(limit)
                    case 4: speedometer(limit, speed, over)
                    default: chip(limit)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Speed limit \(limit) miles per hour" + ([2, 4].contains(style) ? ", you're going \(speed)" : ""))
                .accessibilityIdentifier("speed-limit")
                .animation(.snappy, value: limit)
            default:
                Button { withAnimation(.snappy) { showSpeed.toggle() } } label: {
                    VStack(spacing: 6) {
                        sign(limit, scale: 1)
                        if showSpeed { yourSpeed(speed, over) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Speed limit \(limit) miles per hour")
                .accessibilityValue(showSpeed ? "You're going \(speed)" : "")
                .accessibilityHint(showSpeed ? "Hides your speed" : "Shows your speed")
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("speed-limit")
                .animation(.snappy, value: limit)
            }
        }
    }

    /// How fast you are going, in the sign's own shape so the two read as one. Red when more
    /// than 5 mph over the limit.
    private func yourSpeed(_ speed: Int, _ over: Bool) -> some View {
        VStack(spacing: -2) {
            Text("\(speed)").scaledFont(26, .heavy, .rounded).monospacedDigit()
                .foregroundStyle(over ? Color(red: 0.80, green: 0.08, blue: 0.12) : .black)
                .contentTransition(.numericText())
            Text("MPH").scaledFont(8.5, .heavy).tracking(1)
                .foregroundStyle(Color(red: 0.36, green: 0.38, blue: 0.42))
        }
        .frame(width: 52, height: 50)
        .background(.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.28), radius: 6, y: 3)
        .transition(.scale(scale: 0.8, anchor: .top).combined(with: .opacity))
    }

    /// 1 — Clean white sign (owner's pick of five, 12/1): still reads as a road sign, without the
    /// black border. SPEED over LIMIT like the sign on the street (owner, 12/1: "speed limit
    /// instead of just limit"). White in light and dark.
    private func sign(_ limit: Int, scale: CGFloat) -> some View {
        VStack(spacing: -1 * scale) {
            VStack(spacing: 0) {
                Text("SPEED")
                Text("LIMIT")
            }
            .scaledFont(8.5 * scale, .heavy).tracking(1 * scale)
            .foregroundStyle(Color(red: 0.36, green: 0.38, blue: 0.42))
            Text("\(limit)").scaledFont(31 * scale, .heavy, .rounded).monospacedDigit()
                .foregroundStyle(.black)
        }
        .padding(.top, 3 * scale)
        .frame(width: 52 * scale, height: 72 * scale)
        .background(.white, in: RoundedRectangle(cornerRadius: 14 * scale, style: .continuous))
        .shadow(color: .black.opacity(0.28), radius: 6, y: 3)
    }

    /// 2 — Glass pill: the sign with your current speed beside it.
    private func withSpeed(_ limit: Int, _ speed: Int, _ over: Bool) -> some View {
        HStack(spacing: 10) {
            sign(limit, scale: 0.78)
            VStack(alignment: .leading, spacing: 0) {
                Text("\(speed)").scaledFont(28, .bold, .rounded).monospacedDigit()
                    .foregroundStyle(over ? Color.tripRed(scheme) : .primary)
                Text("mph").scaledFont(12, .semibold).foregroundStyle(Color.primary.opacity(0.75))
            }
            .padding(.trailing, 8)
        }
        .padding(5)
        .readableGlass(in: .rect(cornerRadius: 18))
    }

    /// 3 — Round sign: number in a red-ringed glass disc.
    private func roundSign(_ limit: Int) -> some View {
        VStack(spacing: -3) {
            Text("\(limit)").scaledFont(24, .heavy, .rounded).monospacedDigit()
            Text("MPH").scaledFont(9, .heavy).foregroundStyle(Color.primary.opacity(0.75))
        }
        .frame(width: 58, height: 58)
        .readableGlass(in: .circle)
        .overlay(Circle().inset(by: 2).stroke(Color.tripRed(scheme), lineWidth: 5))
    }

    /// 4 — Speedometer: your speed large in a glass dial, the limit sign tucked at its corner.
    private func speedometer(_ limit: Int, _ speed: Int, _ over: Bool) -> some View {
        VStack(spacing: -3) {
            Text("\(speed)").scaledFont(26, .bold, .rounded).monospacedDigit()
            Text("mph").scaledFont(10, .semibold).foregroundStyle(Color.primary.opacity(0.75))
        }
        .foregroundStyle(over ? Color.white : Color.primary)
        .frame(width: 66, height: 66)
        .background { if over { Circle().fill(Color.tripRed(scheme)) } }
        .readableGlass(in: .circle)
        .overlay(alignment: .bottomTrailing) { sign(limit, scale: 0.55).offset(x: 16, y: 10) }
        .padding(.trailing, 16).padding(.bottom, 10)
    }

    /// 5 — Chip: a compact glass capsule.
    private func chip(_ limit: Int) -> some View {
        HStack(spacing: 6) {
            Text("SPEED LIMIT").scaledFont(10, .heavy).tracking(0.8).foregroundStyle(Color.primary.opacity(0.75))
            Text("\(limit)").scaledFont(20, .bold, .rounded).monospacedDigit()
            Text("mph").scaledFont(11, .semibold).foregroundStyle(Color.primary.opacity(0.75))
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 40)
        .readableGlass(in: .capsule)
    }
}
