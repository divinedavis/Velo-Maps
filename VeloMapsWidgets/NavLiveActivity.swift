import ActivityKit
import SwiftUI
import WidgetKit

/// Velo red, as on the app's turn banner (TripCard.busRed).
let veloRed = Color(red: 0.84, green: 0.07, blue: 0.13)

/// The trip's Live Activity: the next turn the way the app's turn banner draws it — a red tile
/// with the white turn arrow, the distance big, then the street.
struct NavLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: NavActivityAttributes.self) { context in
            NavLockScreenView(state: context.state, destination: context.attributes.destination)
                .activitySystemActionForegroundColor(.primary)
        } dynamicIsland: { context in
            let s = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    ManeuverTile(icon: s.icon, size: 52)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 0) {
                        // One line at its own width: seen on screen for the first time on
                        // 11/30, "300 ft" broke into "300" over "ft" in the narrow region.
                        Text(s.arrived ? "Here" : NavDistance.text(Double(s.metres)))
                            .font(.system(size: 24, weight: .bold, design: .rounded)).monospacedDigit()
                            .lineLimit(1).fixedSize()
                        Text(s.arrived ? "" : "to turn").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    // Clear of the island's rounded corner.
                    .padding(.trailing, 6)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(s.headline).font(.headline).lineLimit(2).multilineTextAlignment(.leading)
                        .accessibilityLabel(s.instruction)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Label(context.attributes.destination, systemImage: "mappin.circle.fill")
                            .font(.subheadline.weight(.semibold)).lineLimit(1)
                        Spacer(minLength: 8)
                        if !s.arrived {
                            // Never cut: the destination beside it gives way instead
                            // ("Arrive 7:28 PM" lost its "M" to the corner, 11/30).
                            Text("Arrive \(s.arrival, style: .time)").lineLimit(1).fixedSize()
                        }
                    }
                    .font(.subheadline)
                    // Clear of the island's rounded corners on both sides.
                    .padding(.horizontal, 10)
                }
            } compactLeading: {
                IslandWidth { limited in
                    HStack(spacing: 4) {
                        Image(systemName: s.icon).font(.system(size: 15, weight: .bold)).foregroundStyle(veloRed)
                        if !limited {
                            Text(s.title).font(.caption.weight(.semibold)).lineLimit(1).frame(maxWidth: 64, alignment: .leading)
                        }
                    }
                }
            } compactTrailing: {
                IslandWidth { limited in
                    if s.arrived {
                        Image(systemName: "flag.checkered").font(.system(size: 14, weight: .bold))
                    } else if limited {
                        // Narrow island: the number over its unit, so neither gets cut.
                        let d = NavDistance.parts(Double(s.metres))
                        VStack(spacing: -1) {
                            Text(d.value).font(.system(size: 14, weight: .bold, design: .rounded)).monospacedDigit()
                            Text(d.unit).font(.system(size: 9, weight: .semibold))
                        }
                        .lineLimit(1).minimumScaleFactor(0.6)
                        .accessibilityElement(children: .combine)
                    } else {
                        Text(NavDistance.text(Double(s.metres)))
                            .font(.system(size: 14, weight: .bold, design: .rounded)).monospacedDigit()
                            .lineLimit(1).minimumScaleFactor(0.8)
                    }
                }
            } minimal: {
                Image(systemName: s.icon).font(.system(size: 14, weight: .bold)).foregroundStyle(veloRed)
            }
            .keylineTint(veloRed)
        }
    }
}

/// Lock Screen and the expanded banner on phones without a Dynamic Island.
struct NavLockScreenView: View {
    let state: NavActivityAttributes.ContentState
    let destination: String

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            ManeuverTile(icon: state.icon, size: 58)
            VStack(alignment: .leading, spacing: 2) {
                if !state.arrived {
                    Text(NavDistance.text(Double(state.metres)))
                        .font(.system(size: 28, weight: .bold, design: .rounded)).monospacedDigit()
                }
                Text(state.headline).font(.system(size: 16, weight: .semibold)).lineLimit(2)
                    .accessibilityLabel(state.instruction)
            }
            Spacer(minLength: 8)
            if !state.arrived {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(state.arrival, style: .time).font(.system(size: 17, weight: .bold)).monospacedDigit()
                    Text("arrival").font(.caption).foregroundStyle(.secondary)
                    Text(destination).font(.caption.weight(.semibold)).lineLimit(1).foregroundStyle(.secondary)
                }
            }
        }
        .padding(16)
        .accessibilityElement(children: .combine)
    }
}

/// The red turn tile with a white arrow (TurnBannerLanes in the app).
struct ManeuverTile: View {
    let icon: String
    let size: CGFloat

    var body: some View {
        Image(systemName: icon)
            .font(.system(size: size * 0.55, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(veloRed, in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// Hands its content whether the Dynamic Island is drawing at a limited width (iOS 27, e.g.
/// landscape on a car mount) so the compact views can shorten what they show.
struct IslandWidth<Content: View>: View {
    @ViewBuilder let content: (Bool) -> Content

    var body: some View {
        if #available(iOS 27.0, *) {
            LimitedAware(content: content)
        } else {
            content(false)
        }
    }

    @available(iOS 27.0, *)
    private struct LimitedAware: View {
        @Environment(\.isDynamicIslandLimitedInWidth) private var limited
        let content: (Bool) -> Content
        var body: some View { content(limited) }
    }
}
