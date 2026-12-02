import SwiftUI

/// Alternative looks for two things on the home screen, for the owner to pick from
/// (12/2: "10 alternative button design for this sheet", "10 alternative icons to the blue
/// bubble on the map"). Launch options, like `-cardStyle`: `-placeStyle 0…10` for the Places
/// buttons and `-dotStyle 0…10` for the mark that shows where you are. 0 is the first look.
/// The owner's picks (12/2: "I like the beam and pills") are the defaults: Pills and Beam.
enum HomeStyle {
    static let pickedPlace = 3, pickedDot = 9
    static var place: Int { clamp(UserDefaults.standard.number("placeStyle"), default: pickedPlace) }
    static var dot: Int { clamp(UserDefaults.standard.number("dotStyle"), default: pickedDot) }
    private static func clamp(_ n: Double?, default d: Int) -> Int { min(10, max(0, n.map { Int($0) } ?? d)) }

    /// How the Places buttons sit in the sheet for a style.
    enum Layout { case row, pills, cards, list }
    static func layout(_ style: Int) -> Layout {
        switch style {
        case 3, 8: .pills
        case 4, 9: .cards
        case 7: .list
        default: .row
        }
    }

    static let placeNames = ["Circles (first look)", "Glass circles", "Rounded squares", "Pills", "Cards", "Rings",
                             "Velo red", "List rows", "Glass pills", "Big glass tiles", "Glow"]
    static let dotNames = ["Blue dot (first look)", "Velo arrow", "Pulse", "Car", "Compass", "Glass orb",
                           "Target", "Pin", "Person", "Beam", "Diamond"]
}

/// What one Places button shows (Home, Work or a saved place), drawn in a style.
struct PlaceTileLabel: View {
    let style: Int
    let icon: String
    let name: String
    let detail: String
    let tint: Color
    /// Not set yet: the button says "Add".
    let empty: Bool
    @Environment(\.colorScheme) private var scheme

    private var red: Color { Color.tripRed(scheme) }
    private var quiet: Color { Color.primary.opacity(0.7) }
    private var fill: Color { empty ? .gray : tint }

    var body: some View {
        switch style {
        case 1: column { symbol(24, empty ? Color.primary.opacity(0.85) : tint).frame(width: 62, height: 62)
                    .glassEffect(.regular.interactive(), in: Circle()) }
        case 2: column { symbol(26, .white).frame(width: 62, height: 62)
                    .background(LinearGradient(colors: [fill.opacity(0.78), fill], startPoint: .top, endPoint: .bottom),
                                in: RoundedRectangle(cornerRadius: 18, style: .continuous)) }
        case 3: pill.background(Color.primary.opacity(0.09), in: Capsule())
        case 4: card.background(Color.primary.opacity(0.09), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        case 5: column { symbol(24, empty ? quiet : tint).frame(width: 62, height: 62)
                    .background(Circle().strokeBorder(empty ? quiet : tint,
                                                      style: StrokeStyle(lineWidth: 2.5, dash: empty ? [5, 5] : []))) }
        case 6: column { symbol(24, empty ? red : .white).frame(width: 62, height: 62)
                    .background(empty ? AnyShapeStyle(red.opacity(0.16)) : AnyShapeStyle(red), in: Circle())
                    .overlay(Circle().strokeBorder(red, lineWidth: empty ? 2 : 0)) }
        case 7: row
        case 8: pill.glassEffect(.regular.interactive(), in: Capsule())
        case 9: bigTile.glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        case 10: column { symbol(24, .white).frame(width: 62, height: 62)
                    .background(RadialGradient(colors: [fill.opacity(0.7), fill], center: .topLeading, startRadius: 4, endRadius: 62),
                                in: Circle())
                    .overlay(Circle().strokeBorder(.white.opacity(0.35), lineWidth: 1))
                    .shadow(color: fill.opacity(0.7), radius: 10, y: 3) }
        default: column { symbol(24, .white).frame(width: 62, height: 62).background(fill, in: Circle()) }
        }
    }

    private func symbol(_ size: CGFloat, _ color: Color) -> some View {
        Image(systemName: icon).scaledFont(size, .semibold).foregroundStyle(color)
    }

    /// An icon with the name and the time under it (the shape the sheet has now).
    private func column<Icon: View>(@ViewBuilder _ icon: () -> Icon) -> some View {
        VStack(spacing: 6) {
            icon()
            // No line limits: the accessibility audit reports one-line text as clipped.
            Text(name).scaledFont(13, .semibold).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Text(detail).scaledFont(12).foregroundStyle(quiet).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: 84)
    }

    private var pill: some View {
        HStack(spacing: 8) {
            symbol(14, .white).frame(width: 30, height: 30).background(fill, in: Circle())
            VStack(alignment: .leading, spacing: 0) {
                Text(name).scaledFont(15, .semibold)
                Text(detail).scaledFont(12).foregroundStyle(quiet)
            }
        }
        .padding(.leading, 8).padding(.trailing, 16)
        .frame(minHeight: 48)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 8) {
            symbol(16, .white).frame(width: 36, height: 36).background(fill, in: Circle())
            VStack(alignment: .leading, spacing: 1) {
                Text(name).scaledFont(16, .semibold).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                Text(detail).scaledFont(13).foregroundStyle(quiet).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(width: 150, alignment: .leading)
    }

    private var bigTile: some View {
        VStack(alignment: .leading, spacing: 10) {
            // One height for every symbol, so the names line up across tiles.
            symbol(28, empty ? Color.primary.opacity(0.85) : tint).frame(height: 34)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).scaledFont(18, .bold).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                Text(detail).scaledFont(14, .medium).foregroundStyle(quiet).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(width: 164, alignment: .leading)
    }

    private var row: some View {
        HStack(spacing: 12) {
            symbol(17, .white).frame(width: 36, height: 36).background(fill, in: Circle())
            Text(name).scaledFont(16, .semibold).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Text(detail).scaledFont(15, .medium).foregroundStyle(quiet)
            Image(systemName: "chevron.right").scaledFont(13, .bold).foregroundStyle(Color.primary.opacity(0.45))
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
    }
}

/// The mark on the home map that shows where you are, drawn in a style.
struct YouDot: View {
    let style: Int
    /// Which way the phone points, in degrees clockwise from the top of the screen (Beam).
    /// nil when the compass has no reading: the beam is left off rather than pointed anywhere.
    var facing: Double?
    @Environment(\.colorScheme) private var scheme
    @State private var pulsing = false

    private var red: Color { Color(red: 0.86, green: 0.12, blue: 0.17) }

    var body: some View {
        mark
            .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Your location")
            .accessibilityIdentifier("you-dot")
    }

    @ViewBuilder private var mark: some View {
        switch style {
        case 1:   // Velo arrow: the app icon's raised arrow.
            NavArrow().fill(red).overlay(NavArrow().stroke(.white, style: StrokeStyle(lineWidth: 3, lineJoin: .round)))
                .frame(width: 30, height: 34)
        case 2:   // Pulse: a red dot with a ring that breathes.
            ZStack {
                Circle().fill(red.opacity(0.14)).frame(width: 64, height: 64)
                Circle().fill(red.opacity(0.26)).frame(width: 40, height: 40)
                    .scaleEffect(pulsing ? 1.25 : 0.9).opacity(pulsing ? 0.5 : 1)
                Circle().fill(red).frame(width: 18, height: 18).overlay(Circle().stroke(.white, lineWidth: 3))
            }
            .onAppear {
                guard !UIAccessibility.isReduceMotionEnabled else { return }
                withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) { pulsing = true }
            }
        case 3:   // Car: the same little car the drive screen moves along the route.
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.white).frame(width: 22, height: 40)
                RoundedRectangle(cornerRadius: 3, style: .continuous).fill(Color(white: 0.16)).frame(width: 16, height: 7).offset(y: -9)
                RoundedRectangle(cornerRadius: 3, style: .continuous).fill(red).frame(width: 16, height: 10)
                RoundedRectangle(cornerRadius: 3, style: .continuous).fill(Color(white: 0.16)).frame(width: 16, height: 6).offset(y: 10)
            }
        case 4:   // Compass: a pointer in a white disc.
            Image(systemName: "location.north.fill").font(.system(size: 18, weight: .bold)).foregroundStyle(red)
                .frame(width: 36, height: 36).background(.white, in: Circle())
        case 5:   // Glass orb: a Liquid Glass bubble with a red centre.
            Circle().fill(red).frame(width: 14, height: 14).overlay(Circle().stroke(.white, lineWidth: 2))
                .frame(width: 40, height: 40).glassEffect(.regular, in: Circle())
        case 6:   // Target: a ring with a centre dot.
            ZStack {
                Circle().fill(.white.opacity(0.9)).frame(width: 34, height: 34)
                Circle().strokeBorder(red, lineWidth: 3.5).frame(width: 34, height: 34)
                Circle().fill(red).frame(width: 10, height: 10)
            }
        case 7:   // Pin: a red drop that stands on the spot.
            ZStack(alignment: .top) {
                PinDrop().fill(red).overlay(PinDrop().stroke(.white, lineWidth: 2.5)).frame(width: 30, height: 40)
                Circle().fill(.white).frame(width: 11, height: 11).offset(y: 9)
            }
            .offset(y: -20)
        case 8:   // Person.
            Image(systemName: "figure.stand").font(.system(size: 19, weight: .bold)).foregroundStyle(.white)
                .frame(width: 36, height: 36).background(red, in: Circle()).overlay(Circle().stroke(.white, lineWidth: 3))
        case 9:   // Beam: a dot with a cone showing the way you face.
            ZStack {
                if let facing {
                    Beam().fill(LinearGradient(colors: [red.opacity(0.0), red.opacity(0.5)], startPoint: .top, endPoint: .bottom))
                        .frame(width: 64, height: 52)
                        // Turns about its point, which sits on the dot.
                        .rotationEffect(.degrees(facing), anchor: .bottom)
                        .offset(y: -26)
                        .animation(.easeOut(duration: 0.25), value: facing)
                }
                Circle().fill(red).frame(width: 18, height: 18).overlay(Circle().stroke(.white, lineWidth: 3))
            }
        case 10:  // Diamond.
            RoundedRectangle(cornerRadius: 5, style: .continuous).fill(red).frame(width: 22, height: 22)
                .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).stroke(.white, lineWidth: 3))
                .rotationEffect(.degrees(45)).frame(width: 34, height: 34)
        default:  // The blue dot the app had first.
            Circle().fill(.blue).frame(width: 18, height: 18).overlay(Circle().stroke(.white, lineWidth: 3))
        }
    }
}

/// A navigation arrowhead pointing up, notched at the back.
private struct NavArrow: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.midX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.midX, y: r.maxY - r.height * 0.26))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}

/// A map pin: round on top, a point at the bottom.
private struct PinDrop: Shape {
    func path(in r: CGRect) -> Path {
        let radius = r.width / 2
        var p = Path()
        p.move(to: CGPoint(x: r.midX, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.minX, y: r.minY + radius), control: CGPoint(x: r.minX, y: r.minY + radius * 1.9))
        p.addArc(center: CGPoint(x: r.midX, y: r.minY + radius), radius: radius, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
        p.addQuadCurve(to: CGPoint(x: r.midX, y: r.maxY), control: CGPoint(x: r.maxX, y: r.minY + radius * 1.9))
        p.closeSubpath()
        return p
    }
}

/// A cone opening upward from the bottom centre.
private struct Beam: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.midX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + r.height * 0.18))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY + r.height * 0.18), control: CGPoint(x: r.midX, y: r.minY - r.height * 0.12))
        p.closeSubpath()
        return p
    }
}
