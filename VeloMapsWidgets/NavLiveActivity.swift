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
                // The owner's pick of five layouts (2026-11-30, "#2", the progress bar): the
                // arrow and street on the left, the distance on the right, a red bar across
                // the island that fills as the turn nears, then arrival and time left.
                // One row for the arrow, the street and the distance, so they share a baseline:
                // in separate regions the distance sat higher than the street (second capture).
                DynamicIslandExpandedRegion(.leading, priority: 1) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: s.icon)
                            .font(.system(size: 22, weight: .bold)).foregroundStyle(veloRed)
                            .accessibilityHidden(true)
                        Text(s.headline)
                            .font(.system(size: 19, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
                            .accessibilityLabel(s.instruction)
                        Spacer(minLength: 8)
                        // One line at its own width: "300 ft" once broke into "300" over "ft".
                        Text(s.arrived ? "Here" : NavDistance.text(Double(s.metres)))
                            .font(.system(size: 22, weight: .bold, design: .rounded)).monospacedDigit()
                            .lineLimit(1).fixedSize()
                    }
                    // Clear of the island's rounded corners.
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity)
                    // Beside the camera the leading region is a narrow strip and the street
                    // was cut to "West 7…" (first capture, 11/30): the row goes below it.
                    .dynamicIsland(verticalPlacement: .belowIfTooWide)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 8) {
                        TurnProgressBar(progress: NavActivityContent.ringProgress(metres: s.metres, arrived: s.arrived))
                        if !s.arrived {
                            HStack {
                                // Never cut by the island's corner; the time left gives way.
                                Text("Arrive \(s.arrival, style: .time)").lineLimit(1).fixedSize()
                                Spacer(minLength: 8)
                                Text(NavActivityContent.timeLeftText(until: s.arrival, now: .now)).lineLimit(1)
                            }
                            .font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, 4)
                }
            } compactLeading: {
                // The turn arrow alone, then the distance on the other side (owner, 11/30: "the
                // turning icon and the ft to turn"). The street beside it was cut to "Park Av…".
                Image(systemName: s.icon).font(.system(size: 17, weight: .bold)).foregroundStyle(veloRed)
                    .accessibilityLabel(s.instruction)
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
                // The smallest island (another app's activity is showing too, e.g. music): the
                // arrow with the distance under it (owner, 12/6: "I should also get the distance").
                if s.arrived {
                    Image(systemName: "flag.checkered").font(.system(size: 13, weight: .bold)).foregroundStyle(veloRed)
                } else {
                    VStack(spacing: 0) {
                        Image(systemName: s.icon).font(.system(size: 11, weight: .bold)).foregroundStyle(veloRed)
                        Text(NavDistance.short(Double(s.metres)))
                            .font(.system(size: 9, weight: .bold, design: .rounded)).monospacedDigit()
                            .lineLimit(1).minimumScaleFactor(0.6)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(s.instruction), \(NavDistance.text(Double(s.metres)))")
                }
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
            ManeuverRing(icon: state.icon, progress: NavActivityContent.ringProgress(metres: state.metres, arrived: state.arrived), size: 60)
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

/// The expanded island's countdown: a faint track and a red bar that fills as the turn nears
/// (NavActivityContent.ringProgress, the same measure as the Lock Screen card's ring).
struct TurnProgressBar: View {
    /// 0...1 of the bar filled.
    let progress: Double

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.18))
                Capsule().fill(veloRed).frame(width: g.size.width * min(1, max(0, progress)))
            }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }
}

/// The turn arrow inside a countdown ring: a faint track, and a red arc that closes as the
/// turn gets nearer (NavActivityContent.ringProgress). The owner picked it over the solid red
/// tile from five ideas (2026-11-30). The arrow and track take the card's own text colour, so
/// they read on the island's black and on the Lock Screen's material alike.
struct ManeuverRing: View {
    let icon: String
    /// 0...1 of the ring drawn.
    let progress: Double
    let size: CGFloat

    var body: some View {
        let line = size * 0.085
        ZStack {
            Circle().stroke(Color.primary.opacity(0.18), lineWidth: line)
            Circle().trim(from: 0, to: min(1, max(0, progress)))
                .stroke(veloRed, style: StrokeStyle(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(-90))      // starts at twelve o'clock
            Image(systemName: icon)
                .font(.system(size: size * 0.48, weight: .bold))
                .foregroundStyle(Color.primary)
        }
        .padding(line / 2)                          // the stroke stays inside the frame
        .frame(width: size, height: size)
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
