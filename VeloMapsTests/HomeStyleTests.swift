import Testing
@testable import VeloMaps

/// The alternative looks for the Places buttons and the location mark (`-placeStyle`,
/// `-dotStyle`): eleven of each, 0 being the one in use.
@Suite("Home styles")
struct HomeStyleTests {
    @Test func everyStyleHasAName() {
        #expect(HomeStyle.placeNames.count == 11)
        #expect(HomeStyle.dotNames.count == 11)
        #expect(Set(HomeStyle.placeNames).count == 11)
        #expect(Set(HomeStyle.dotNames).count == 11)
    }

    @Test func theLookInUseIsARowOfCircles() {
        #expect(HomeStyle.layout(0) == .row)
    }

    @Test func eachLayoutIsUsed() {
        let layouts = (0...10).map(HomeStyle.layout)
        #expect(layouts.filter { $0 == .pills }.count == 2)
        #expect(layouts.filter { $0 == .cards }.count == 2)
        #expect(layouts.filter { $0 == .list }.count == 1)
        #expect(layouts.filter { $0 == .row }.count == 6)
    }
}
