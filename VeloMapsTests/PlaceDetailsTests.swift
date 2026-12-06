import Testing
import Foundation
import MapKit
@testable import VeloMaps

/// Search-row icons and open/closed (owner, 12/6).
struct PlaceDetailsTests {
    @Test func openStoreKindsGetTheirOwnIcons() {
        #expect(PlaceKinds.style(osm: "clothes")?.0 == "tshirt.fill")
        #expect(PlaceKinds.style(osm: "shoes")?.0 == "shoe.fill")
        #expect(PlaceKinds.style(osm: "restaurant")?.0 == "fork.knife")
        #expect(PlaceKinds.style(osm: "pharmacy")?.0 == "cross.case.fill")
        #expect(PlaceKinds.style(osm: "something_odd") == nil)
        #expect(PlaceKinds.style(apple: .store).0 == "bag.fill")
        #expect(PlaceKinds.style(apple: nil).0 == "mappin")
    }

    @Test func serverAnswersBecomeShortText() throws {
        let json = #"{"places":[{"kind":"clothes","open":true,"until":"8 PM"},{"open":false,"opens":"11 AM","day":"tomorrow"},{"open":true,"allDay":true},{}]}"#
        let list = try #require(PlaceDetailsLookup.parse(Data(json.utf8)))
        #expect(list.count == 4)
        #expect(PlaceDetailsLookup.text(list[0]) == (true, "until 8 PM"))
        #expect(PlaceDetailsLookup.text(list[1]) == (false, "opens 11 AM tomorrow"))
        #expect(PlaceDetailsLookup.text(list[2]) == (true, "24 hours"))
        #expect(PlaceDetailsLookup.text(list[3]) == (nil, nil))
    }

    @Test func rowsMatchTheAppleStoreAtTheirStreetAddress() {
        func item(_ name: String, _ address: String) -> MKMapItem {
            let i = MKMapItem(location: CLLocation(latitude: 40.74, longitude: -73.99),
                              address: MKAddress(fullAddress: address, shortAddress: nil))
            i.name = name
            return i
        }
        let items = [item("Buck Mason", "170 5th Ave, New York, NY 10010"), item("Buck Mason", "378 Bleecker St, New York, NY 10014"),
                     item("Zara", "500 5th Ave, New York, NY")]
        #expect(PlaceDetailsLookup.match(title: "Buck Mason", subtitle: "378 Bleecker St, New York, NY  10014, United States", in: items)?.address?.fullAddress.hasPrefix("378") == true)
        #expect(PlaceDetailsLookup.match(title: "Zara", subtitle: "anything", in: items)?.name == "Zara")
        #expect(PlaceDetailsLookup.match(title: "Buck Mason", subtitle: "1 Main St, Albany", in: items) == nil)
        #expect(PlaceDetailsLookup.match(title: "Uniqlo", subtitle: "", in: items) == nil)
    }
}
