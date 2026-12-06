import CoreGraphics

/// The ride card's drag maths, kept free of SwiftUI so it can be tested.
///
/// The card used to move only a token 35% of the finger (capped at 40 pt)
/// and then jump open or shut on release, so it felt stuck under the thumb
/// (owner, 2026-11-22: "it should follow my thumb completely"). Now the
/// settings panel is revealed point for point with the finger, rubber-bands
/// past either end like a system sheet, and settles open or closed by where
/// the finger is heading when it lifts.
enum CardDrag {
    /// How much of the settings panel shows, in points, for a drag of
    /// `translation` (negative = up) starting open or closed.
    static func reveal(expanded: Bool, translation: CGFloat, panel: CGFloat) -> CGFloat {
        guard panel > 0 else { return 0 }
        let raw = (expanded ? panel : 0) - translation
        if raw < 0 { return -rubberBand(-raw) }
        if raw > panel { return panel + rubberBand(raw - panel) }
        return raw
    }

    /// Open or closed after release. Uses the predicted end, so a short quick
    /// flick still counts, and a slow drag settles on whichever side of
    /// halfway it was let go.
    static func settlesExpanded(expanded: Bool, translation: CGFloat, predicted: CGFloat, panel: CGFloat) -> Bool {
        guard panel > 0 else { return !expanded && predicted < -40 }
        let projected = (expanded ? panel : 0) - predicted
        return projected > panel / 2
    }

    /// What a drag on the card is, decided when it first moves: up and down opens the trip
    /// options, sideways looks ahead at the coming turns (owner, 12/2).
    enum Axis { case vertical, sideways }
    static func axis(translation: CGSize) -> Axis {
        abs(translation.width) > abs(translation.height) * 1.3 ? .sideways : .vertical
    }

    /// A sideways drag let go: finger right → left = the next turn, like turning a page
    /// (owner, 12/6; it was left → right); left → right = the one before, or back to the drive.
    /// A short, slow nudge is nothing. Uses the predicted end, so a quick flick counts.
    enum Swipe { case next, previous }
    static func swipe(translation: CGFloat, predicted: CGFloat) -> Swipe? {
        if translation < -60 || (translation < -20 && predicted < -160) { return .next }
        if translation > 60 || (translation > 20 && predicted > 160) { return .previous }
        return nil
    }

    /// Diminishing travel past the end, like UIScrollView's bounce.
    static func rubberBand(_ overshoot: CGFloat, limit: CGFloat = 60) -> CGFloat {
        guard overshoot > 0 else { return 0 }
        return limit * (1 - 1 / (overshoot / limit * 0.55 + 1))
    }
}
