import Testing
@testable import VeloMaps

/// Trip times read in hours past the hour (owner, 11/28), like Apple Maps.
@Suite("Trip time")
struct TripTimeTests {
    @Test func underAnHourIsMinutes() {
        #expect(TripTime.text(0) == "0 min")
        #expect(TripTime.text(59) == "59 min")
        #expect(TripTime.parts(45).map(\.unit) == ["min"])
    }

    @Test func pastAnHourIsHoursAndMinutes() {
        #expect(TripTime.text(63) == "1 hr 3 min")
        #expect(TripTime.text(60) == "1 hr", "no \"0 min\"")
        #expect(TripTime.text(125) == "2 hr 5 min")
        #expect(TripTime.parts(63).map(\.value) == ["1", "3"])
        #expect(PlaceETA.text(120) == "2 hr")
    }
}
