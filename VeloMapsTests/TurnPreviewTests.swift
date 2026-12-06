import Testing
import Foundation
import CoreGraphics
@testable import VeloMaps

/// A sideways swipe on the drive card looks ahead at the coming turns (owner, 12/2: "If I
/// swipe right on the sheet it should move the map to the corner of the next turn and have a
/// button on the left of the sheet to go back").
@Suite("Looking ahead at turns")
@MainActor
struct TurnPreviewTests {
    private func trip(_ values: [String: Any] = [:]) -> Trip {
        let d = UserDefaults(suiteName: "velo-preview-\(UUID())")!
        values.forEach { d.set($0.value, forKey: $0.key) }
        let t = Trip(defaults: d)
        t.speak = { _ in }
        return t
    }

    @Test func aSwipeRightLooksAtTheNextTurnThenTheOneAfter() {
        let t = trip(["turnAhead": "400"])
        let coming = t.comingTurns
        #expect(coming.count >= 2)
        #expect(t.previewTurn == nil && t.followsVehicle)
        t.previewNextTurn()
        #expect(t.previewTurn?.id == coming[0].id)
        #expect(!t.followsVehicle, "the camera stops chasing the vehicle")
        #expect(t.previewPosition?.index == 1 && t.previewPosition?.of == coming.count)
        t.previewNextTurn()
        #expect(t.previewTurn?.id == coming[1].id)
        #expect(t.previewPosition?.index == 2)
    }

    @Test func itStopsAtTheLastTurn() {
        let t = trip(["turnAhead": "400"])
        let coming = t.comingTurns
        (0..<coming.count + 3).forEach { _ in t.previewNextTurn() }
        #expect(t.previewTurn?.id == coming.last?.id)
    }

    @Test func aSwipeLeftGoesBackATurnAndThenBackToTheDrive() {
        let t = trip(["turnAhead": "400"])
        let coming = t.comingTurns
        t.previewNextTurn(); t.previewNextTurn()
        t.previewPreviousTurn()
        #expect(t.previewTurn?.id == coming[0].id && !t.followsVehicle)
        t.previewPreviousTurn()
        #expect(t.previewTurn == nil && t.followsVehicle, "from the nearest turn, back to the drive")
        t.previewPreviousTurn()                      // nothing to go back from
        #expect(t.previewTurn == nil && t.followsVehicle)
    }

    @Test func backToDriveEndsTheLookAhead() {
        let t = trip(["turnAhead": "400"])
        t.previewNextTurn()
        t.followsVehicle = true                      // what the button on the left of the sheet does
        #expect(t.previewTurn == nil)
    }

    @Test func drivingPastTheTurnGoesBackToTheDrive() {
        let t = trip(["turnAhead": "60"])
        t.previewNextTurn()
        #expect(t.previewTurn != nil)
        t.advance(by: 10)                            // 90 m at 9 m/s: past the turn
        #expect(t.previewTurn == nil && t.followsVehicle)
    }

    @Test func theLaunchOptionStartsLookingAhead() {
        let t = trip(["turnAhead": "400", "previewTurns": "2"])
        #expect(t.previewPosition?.index == 2 && !t.followsVehicle)
    }

    @Test func aDragIsSidewaysOnlyWhenItClearlyIs() {
        #expect(CardDrag.axis(translation: CGSize(width: 30, height: 4)) == .sideways)
        #expect(CardDrag.axis(translation: CGSize(width: -30, height: 10)) == .sideways)
        #expect(CardDrag.axis(translation: CGSize(width: 12, height: 12)) == .vertical, "a diagonal still opens the card")
        #expect(CardDrag.axis(translation: CGSize(width: 3, height: -40)) == .vertical)
    }

    @Test func aSwipeNeedsToTravelOrBeAFlick() {
        // Finger right → left is the next turn (owner, 12/6), left → right goes back.
        #expect(CardDrag.swipe(translation: -90, predicted: -100) == .next)
        #expect(CardDrag.swipe(translation: -30, predicted: -220) == .next, "a quick flick counts")
        #expect(CardDrag.swipe(translation: 90, predicted: 100) == .previous)
        #expect(CardDrag.swipe(translation: 30, predicted: 220) == .previous)
        #expect(CardDrag.swipe(translation: 25, predicted: 40) == nil, "a nudge is nothing")
        #expect(CardDrag.swipe(translation: 10, predicted: 400) == nil)
    }
}
