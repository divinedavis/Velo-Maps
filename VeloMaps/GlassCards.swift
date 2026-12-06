import SwiftUI
import UIKit

// Five Liquid Glass (iOS 26) takes on the bottom trip card. Each works in light and dark;
// in dark the red is dimmed a step so it doesn't glare in a dark vehicle.

extension Color {
    static func tripRed(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.72, green: 0.08, blue: 0.13) : busRed
    }
}

private func clock(_ t: TimeInterval) -> String {
    let s = Int(t)
    return String(format: "%d:%02d", s / 60, s % 60)
}

/// Shared end-ride control: one tap ends the ride (owner, 11/22: it used to be a 0.9 s
/// hold, "make it a tap"). A Button, so VoiceOver and the tests can press it.
private struct TapToEnd: ViewModifier {
    let trip: Trip
    /// Two taps (owner, 12/6: "The end ride button should be two taps"; it was one since
    /// 11/22, and a 0.9 s hold before that): the first asks, the second ends. The question
    /// goes away by itself after a few seconds, so a stray tap never ends a drive.
    @State private var armed = false
    @State private var disarm: Task<Void, Never>?

    func body(content: Content) -> some View {
        Button {
            if armed {
                disarm?.cancel()
                trip.endRide()
            } else {
                withAnimation(.snappy) { armed = true }
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                disarm = Task { @MainActor in
                    try? await Task.sleep(for: .seconds(EndRideConfirm.window))
                    guard !Task.isCancelled else { return }
                    withAnimation(.snappy) { armed = false }
                }
            }
        } label: {
            content
                .opacity(armed ? 0 : 1)
                .overlay {
                    if armed {
                        Text("Tap again to end")
                            .scaledFont(18, .bold).foregroundStyle(.white)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Color(red: 0.70, green: 0.08, blue: 0.12), in: Capsule())
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(armed ? "Tap again to end the ride" : "End ride")
        .accessibilityIdentifier("end-ride")
        .onDisappear { disarm?.cancel() }
    }
}

enum EndRideConfirm {
    /// Seconds the "Tap again to end" question stays before the button goes back.
    static let window: Double = 4
}

private struct LineBadge: View {
    let line: String
    var size: CGFloat = 15
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Text(line)
            .scaledFont(size, .heavy, .rounded)
            .foregroundStyle(.white)
            .padding(.horizontal, size * 0.5).padding(.vertical, size * 0.15)
            .background(Color.tripRed(scheme), in: RoundedRectangle(cornerRadius: size * 0.4, style: .continuous))
    }
}

private extension Trip {
    var nextStopName: String { route.stops[min(nextStop, route.stops.count - 1)].name }
}

// MARK: 1 — Glass sheet: the original layout on one big glass panel, red glass button.

struct GlassSheetCard: View {
    @ObservedObject var trip: Trip
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    LineBadge(line: trip.route.line)
                    Text("→ \(trip.route.destination)").scaledFont(16, .bold)
                    HStack(spacing: 16) {
                        stat("clock", TripTime.parts(trip.minutesLeft))
                        stat("person.2.fill", [("10", "passengers")])
                    }
                }
                Spacer()
                Button {} label: { Image(systemName: "chevron.down").scaledFont(14, .bold) }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
            }
            stops
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                HStack {
                    Image(systemName: "stopwatch")
                    Text(clock(trip.elapsed)).monospacedDigit()
                    Spacer()
                    Text("End ride").opacity(0.9)
                }
                .scaledFont(15, .semibold)
                .foregroundStyle(.white)
                .padding(.horizontal, 18)
                .frame(minHeight: 50)
                .glassEffect(.regular.tint(Color.tripRed(scheme)).interactive(), in: .capsule)
            }
            .modifier(TapToEnd(trip: trip))
        }
        .padding(16)
        .readableGlass(in: .rect(cornerRadius: 34))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("trip-card")
    }

    private func stat(_ icon: String, _ parts: [(value: String, unit: String)]) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: icon).scaledFont(12, .semibold).foregroundStyle(.secondary)
            ForEach(Array(parts.enumerated()), id: \.offset) { _, p in
                Text(p.value).scaledFont(22, .bold, .rounded).monospacedDigit()
                Text(p.unit).scaledFont(12, .medium).foregroundStyle(.secondary)
            }
        }
    }

    private var stops: some View {
        let next = trip.nextStop
        let shown = trip.route.stops.indices.filter { $0 >= next - 1 && $0 <= next + 2 }
        return VStack(alignment: .leading, spacing: 6) {
            ForEach(shown, id: \.self) { i in
                HStack(spacing: 10) {
                    Circle()
                        .fill(i == next ? Color.tripRed(scheme) : .clear)
                        .overlay(Circle().strokeBorder(Color.tripRed(scheme).opacity(i < next ? 0.35 : 1), lineWidth: 2))
                        .frame(width: 10, height: 10)
                    Text(trip.route.stops[i].name)
                        .scaledFont(14, i == next ? .bold : .medium)
                        .foregroundStyle(i < next ? .tertiary : .primary)
                }
            }
        }
    }
}

// MARK: 2 — Pill: one slim glass capsule + a separate red glass end button that merges with it.

struct GlassPillCard: View {
    @ObservedObject var trip: Trip
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Group {   // no GlassEffectContainer: it draws merged glass over readableGlass text
            HStack(spacing: 10) {
                HStack(spacing: 12) {
                    LineBadge(line: trip.route.line, size: 17)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Next · \(trip.nextStopName)")
                            .scaledFont(15, .bold)
                            .lineLimit(1)
                        Text("\(TripTime.text(trip.minutesLeft)) to \(shortDest) · 10 aboard")
                            .scaledFont(12, .medium)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 66)
                .readableGlass(in: .capsule)

                Image(systemName: "stop.fill")
                    .scaledFont(20, .bold)
                    .foregroundStyle(.white)
                    .frame(width: 66, height: 66)
                    .glassEffect(.regular.tint(Color.tripRed(scheme)).interactive(), in: .circle)
                    .modifier(TapToEnd(trip: trip))
                    .clipShape(Circle())
                    .accessibilityLabel("End ride")
            }
        }
        .padding(.bottom, 6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("trip-card")
    }

    private var shortDest: String { trip.route.destination.replacingOccurrences(of: "CPW / ", with: "") }
}

// MARK: 3 — Cluster: separate glass pieces (header chip, three tiles, end bar) in one container.

struct GlassClusterCard: View {
    @ObservedObject var trip: Trip
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Group {   // no GlassEffectContainer: it draws merged glass over readableGlass text
            VStack(spacing: 8) {
                HStack {
                    HStack(spacing: 8) {
                        LineBadge(line: trip.route.line)
                        Text("→ \(trip.route.destination)").scaledFont(15, .bold)
                    }
                    .padding(.horizontal, 12).frame(minHeight: 44)
                    .readableGlass(in: .capsule)
                    Spacer()
                    Image(systemName: "chevron.down")
                        .scaledFont(14, .bold)
                        .frame(width: 44, height: 44)
                        .readableGlass(in: .circle, interactive: true)
                }
                HStack(spacing: 8) {
                    tile(title: "Next stop", value: trip.nextStopName.replacingOccurrences(of: "CPW / ", with: ""), big: false)
                    tile(title: "Arrive in", value: TripTime.text(trip.minutesLeft), big: true)
                    tile(title: "On board", value: "10", big: true)
                }
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    HStack {
                        Image(systemName: "stopwatch")
                        Text(clock(trip.elapsed)).monospacedDigit()
                        Spacer()
                        Text("End ride")
                    }
                    .scaledFont(15, .semibold)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .frame(minHeight: 52)
                    .glassEffect(.regular.tint(Color.tripRed(scheme)).interactive(), in: .rect(cornerRadius: 22))
                }
                .modifier(TapToEnd(trip: trip))
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("trip-card")
    }

    private func tile(title: String, value: String, big: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).scaledFont(11, .semibold).foregroundStyle(.secondary).textCase(.uppercase)
            Text(value)
                .scaledFont(big ? 24 : 16, .bold, .rounded)
                .monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
        .padding(.horizontal, 12)
        .readableGlass(in: .rect(cornerRadius: 20))
    }
}

// MARK: 4 — Hero: giant ETA, next stop, red glass end button. Swipe up for Add Stop, Share ETA
// and Voice Controls (TripActions).

struct GlassHeroCard: View {
    @ObservedObject var trip: Trip
    var onAddStop: () -> Void = {}
    @Environment(\.colorScheme) private var scheme
    /// Finger travel since the drag began (negative = up), and whether one is under way.
    @State private var dragY: CGFloat = 0
    @State private var dragging = false
    /// Which way this drag goes, decided when it first moves (nil between drags).
    @State private var axis: CardDrag.Axis?
    /// The settings panel's natural height, measured; the card reveals it point for point.
    @State private var panel: CGFloat = 0
    /// True while the card springs open or shut after a drag or a grabber tap.
    @State private var settling = false
    private var expanded: Bool { trip.cardExpanded }
    /// The panel is only in the view tree while it can be seen. Clipped to zero
    /// height it was still found by XCUITest (and so by anything reading the
    /// accessibility tree) with the card shut, despite accessibilityHidden.
    private var panelInTree: Bool { expanded || dragging || settling }

    /// Points of the settings panel on screen: tracks the finger while dragging
    /// (rubber-banding past either end), else fully open or shut.
    private var shown: CGFloat {
        dragging ? CardDrag.reveal(expanded: expanded, translation: dragY, panel: panel)
                 : (expanded ? panel : 0)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                Capsule()
                    .fill(Color.secondary.opacity(0.45))
                    .frame(width: 38, height: 5)
                    .frame(width: 120, height: 44)          // 44 pt touch target (audit)
                    .contentShape(Rectangle())
                    .frame(maxWidth: .infinity)
                    .padding(.top, -24).padding(.bottom, -14)
                    .accessibilityLabel(expanded ? "Hide trip options" : "Show trip options")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityIdentifier("card-grabber")
                    // The sideways swipe, for anyone who cannot swipe (VoiceOver, Switch Control).
                    .accessibilityAction(named: "Look at the next turn") { trip.previewNextTurn() }
                    .accessibilityAction(named: "Back to drive") { trip.followsVehicle = true }
                    .onTapGesture { toggle() }
                if trip.turnStyle == 4 { TurnRowInCard(trip: trip) }
                // Looking ahead at a turn (a sideways swipe): which one, and how far off.
                if let turn = trip.previewTurn { TurnPreviewRow(trip: trip, turn: turn) }
                // .lastTextBaseline puts "9 min" on the same line as the "10 aboard" row.
                HStack(alignment: .lastTextBaseline) {
                    BigTripTime(minutes: trip.minutesLeft, number: 64, unit: 22, unitWeight: .medium)
                    Spacer()
                    VStack(alignment: .trailing, spacing: 6) {
                        LineBadge(line: trip.route.line)
                        Text("to \(trip.route.destination)").scaledFont(14, .semibold)
                            .accessibilityIdentifier("trip-destination")
                        if trip.route.kind == .bus {
                            Label("10 aboard", systemImage: "person.2.fill")
                                .scaledFont(12, .semibold).foregroundStyle(.primary)
                        }
                    }
                }
                Text(trip.route.kind == .drive ? "Via \(trip.route.via ?? trip.route.destination)" : "Next: \(trip.nextStopName)")
                    .scaledFont(14, .bold)
                    .accessibilityIdentifier("next-stop")
                // Two pills (owner, 12/6): when you'll get there, then End ride.
                HStack(spacing: 10) {
                    TimelineView(.periodic(from: .now, by: 30)) { ctx in
                        VStack(spacing: 0) {
                            Text(ctx.date.addingTimeInterval(Double(trip.minutesLeft) * 60)
                                .formatted(date: .omitted, time: .shortened))
                                .scaledFont(17, .bold).monospacedDigit()
                            Text("arrival").scaledFont(11, .semibold).foregroundStyle(Color.primary.opacity(0.75))
                        }
                        .lineLimit(1).minimumScaleFactor(0.8)
                        .padding(.horizontal, 16)
                        .frame(minHeight: 50)
                        .glassEffect(.regular, in: .capsule)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("eta-pill")
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        HStack {
                            Text("End ride")
                            Spacer()
                            Text(clock(trip.elapsed)).monospacedDigit()
                        }
                        .scaledFont(15, .semibold)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .frame(minHeight: 50)
                        .glassEffect(.regular.tint(Color.tripRed(scheme)).interactive(), in: .capsule)
                    }
                    .modifier(TapToEnd(trip: trip))
                    .clipShape(Capsule())
                }
            }
            // Laid out from the first moment of a drag so it can be measured
            // (the height is kept after that) and revealed under the finger,
            // clipped to `shown`; only interactive once open.
            if panelInTree {
                TripActions(trip: trip, onAddStop: onAddStop)
                    .padding(.top, 14)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { panel = $0 }
                    .frame(height: min(max(shown, 0), panel), alignment: .top)
                    .clipped()
                    .opacity(panel > 0 ? min(1, max(shown, 0) / (panel * 0.5)) : 0)
                    // First open from the grabber, before it was ever measured.
                    .animation(.spring(response: 0.38, dampingFraction: 0.86), value: panel)
                    .allowsHitTesting(expanded && !dragging)
                    // No accessibilityHidden(!expanded) here: once open it read as
                    // accessibilityHidden(false) and un-hid the rows' decorative icons
                    // (audit, 11/22). Out of the tree while shut is enough.
            }
        }
        .padding(18)
        .readableGlass(in: .rect(cornerRadius: 36))
        // Past either end the whole card gives a little, like a system sheet.
        .offset(y: shown < 0 ? -shown : (shown > panel ? panel - shown : 0))
        // High priority: once the finger has moved 12 pt this is a swipe of the card, and the
        // button under the thumb must not fire when it lets go (owner, 11/30, with a
        // recording: sliding the card shut from "Add Stop" opened Add Stop). It was
        // simultaneous, so the swipe moved the card AND the button took the tap. A touch
        // that does not move is still the button's (or End ride's hold).
        .highPriorityGesture(
            // Global, not the card's own space: the card moves with the finger, so
            // measured locally the finger hardly moves and the card stalls under it.
            DragGesture(minimumDistance: 12, coordinateSpace: .global)
                .onChanged { v in
                    if axis == nil { axis = CardDrag.axis(translation: v.translation) }
                    guard axis == .vertical else { return }       // sideways: the card stays put
                    dragging = true
                    dragY = v.translation.height
                }
                .onEnded { v in
                    defer { axis = nil }
                    if axis == .sideways {
                        // Right → left = the next turn, then the one after; left → right = back.
                        let swipe = CardDrag.swipe(translation: v.translation.width, predicted: v.predictedEndTranslation.width)
                        withAnimation(.snappy) {
                            switch swipe {
                            case .next: trip.previewNextTurn()
                            case .previous: trip.previewPreviousTurn()
                            case nil: break
                            }
                        }
                        return
                    }
                    let open = CardDrag.settlesExpanded(
                        expanded: expanded, translation: v.translation.height,
                        predicted: v.predictedEndTranslation.height, panel: panel)
                    settling = true
                    withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
                        trip.cardExpanded = open
                        dragging = false
                        dragY = 0
                    } completion: {
                        settling = false
                    }
                }
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("trip-card")
    }

    private func toggle() {
        settling = true
        withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
            trip.cardExpanded.toggle()
        } completion: {
            settling = false
        }
    }
}


/// The turn being looked at after a sideways swipe on the card: its arrow, how far off it is
/// and which of the coming turns it is. The map shows its corner; "Back to drive" (left of
/// the sheet) or a swipe back returns to the drive.
struct TurnPreviewRow: View {
    @ObservedObject var trip: Trip
    let turn: Maneuver
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let metres = max(0, turn.at - trip.distance)
        HStack(spacing: 12) {
            Image(systemName: turn.icon).scaledFont(18, .bold).foregroundStyle(.white)
                .frame(width: 40, height: 40).background(Color.tripRed(scheme), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                // The same wording as the turn banner ("80 ft", "0.3 mi").
                Text("\(walkDistance(metres)) ahead").scaledFont(13, .semibold).foregroundStyle(Color.primary.opacity(0.75))
                Text(turn.instruction).scaledFont(16, .bold).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if let p = trip.previewPosition {
                Text("\(p.index) of \(p.of)").scaledFont(13, .semibold).monospacedDigit()
                    .foregroundStyle(Color.primary.opacity(0.75))
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Looking ahead, turn \(trip.previewPosition.map { "\($0.index) of \($0.of)" } ?? ""): \(turn.instruction), \(walkDistance(metres)) ahead")
        .accessibilityIdentifier("turn-preview")
        .transition(.opacity.combined(with: .move(edge: .trailing)))
    }
}

// MARK: 5 — Live Activity: from → to with a moving bus on a progress track, slide-style end.

struct GlassActivityCard: View {
    @ObservedObject var trip: Trip
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let red = Color.tripRed(scheme)
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                LineBadge(line: trip.route.line)
                Text(trip.route.stops.first!.name.replacingOccurrences(of: "CPW / ", with: ""))
                    .scaledFont(13, .medium).foregroundStyle(.secondary)
                Image(systemName: "arrow.right").scaledFont(11, .bold).foregroundStyle(.secondary)
                Text(trip.route.destination.replacingOccurrences(of: "CPW / ", with: ""))
                    .scaledFont(13, .bold)
                Spacer()
                Text(TripTime.text(trip.minutesLeft))
                    .scaledFont(20, .bold, .rounded).monospacedDigit()
            }
            GeometryReader { g in
                let x = max(14, min(g.size.width - 14, g.size.width * trip.progress))
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.25)).frame(height: 6)
                    Capsule().fill(red).frame(width: x, height: 6)
                    Image(systemName: "bus.fill")
                        .scaledFont(13, .bold)
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                        .background(red, in: Circle())
                        .overlay(Circle().strokeBorder(.white, lineWidth: 2))
                        .position(x: x, y: g.size.height / 2)
                }
                .frame(maxHeight: .infinity)
            }
            .frame(height: 28)
            HStack {
                Text("Next stop").foregroundStyle(.secondary)
                Text(trip.nextStopName).fontWeight(.bold)
                Spacer()
                Label("10", systemImage: "person.2.fill").foregroundStyle(.secondary)
            }
            .scaledFont(13)
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                HStack(spacing: 12) {
                    Image(systemName: "stop.fill")
                        .scaledFont(14, .bold)
                        .foregroundStyle(.white)
                        .frame(width: 42, height: 42)
                        .background(red, in: Circle())
                    Text("End ride").scaledFont(15, .semibold)
                    Spacer()
                    Text(clock(trip.elapsed)).scaledFont(15, .semibold).monospacedDigit()
                        .foregroundStyle(.secondary)
                        .padding(.trailing, 14)
                }
                .padding(4)
                .readableGlass(in: .capsule, interactive: true)
            }
            .modifier(TapToEnd(trip: trip))
            .clipShape(Capsule())
        }
        .padding(16)
        .readableGlass(in: .rect(cornerRadius: 32))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("trip-card")
    }
}
