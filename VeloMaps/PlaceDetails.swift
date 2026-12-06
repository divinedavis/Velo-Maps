import SwiftUI
import MapKit

/// Search rows like Apple Maps (owner, 12/6): an icon for the kind of place (a clothing store
/// gets a shirt, not a pin) and a green "Open" or red "Closed".
///
/// Apple gives each search result a category but no opening hours, and only a broad "store"
/// for shops. Our server (/places/lookup, server/places) matches each row to OpenStreetMap by
/// name within ~120 m and answers the finer kind ("clothes", "shoes", "pharmacy") and whether
/// it's open now from the hours mappers recorded. Rows OpenStreetMap doesn't know keep
/// Apple's icon and show no open/closed.
struct PlaceDetail: Equatable {
    var icon: String
    var tint: Color
    var open: Bool?
    /// "until 8 PM" / "opens 11 AM tomorrow" / "24 hours".
    var when: String?
    /// The place's coordinate (choosing the row routes straight there).
    var coordinate: CLLocationCoordinate2D?
    /// OpenStreetMap's kind ("clothes"), for the route preview's "Clothing Store".
    var kind: String?

    static func == (a: PlaceDetail, b: PlaceDetail) -> Bool {
        a.icon == b.icon && a.tint == b.tint && a.open == b.open && a.when == b.when
    }

    static let address = PlaceDetail(icon: "mappin", tint: Color.tripRed(.light))
}

enum PlaceKinds {
    private static let food = Color(red: 0.96, green: 0.55, blue: 0.12)
    private static let shop = Color(red: 0.95, green: 0.70, blue: 0.10)
    private static let health = Color(red: 0.90, green: 0.25, blue: 0.30)
    private static let drive = Color(red: 0.20, green: 0.48, blue: 0.95)
    private static let nature = Color(red: 0.25, green: 0.65, blue: 0.30)
    private static let night = Color(red: 0.55, green: 0.35, blue: 0.85)
    private static let service = Color(red: 0.45, green: 0.50, blue: 0.58)

    /// OpenStreetMap kind (shop/amenity/… value) → symbol and colour; nil = not one we draw.
    static func style(osm kind: String) -> (String, Color)? {
        switch kind {
        case "clothes", "fashion", "boutique", "fashion_accessories", "tailor": ("tshirt.fill", shop)
        case "shoes": ("shoe.fill", shop)
        case "jewelry", "watches": ("sparkles", shop)
        case "bag", "leather": ("handbag.fill", shop)
        case "cosmetics", "perfumery", "beauty": ("sparkles", Color(red: 0.90, green: 0.40, blue: 0.65))
        case "hairdresser", "barber": ("scissors", Color(red: 0.90, green: 0.40, blue: 0.65))
        case "books", "stationery": ("book.fill", shop)
        case "electronics", "mobile_phone", "computer": ("iphone", shop)
        case "furniture", "interior_decoration", "houseware": ("sofa.fill", shop)
        case "hardware", "doityourself", "trade": ("hammer.fill", shop)
        case "florist", "garden_centre": ("camera.macro", nature)
        case "sports", "outdoor", "bicycle": ("figure.run", shop)
        case "toys", "games": ("teddybear.fill", shop)
        case "pet", "veterinary": ("pawprint.fill", service)
        case "supermarket", "convenience", "greengrocer", "grocery", "deli", "butcher", "seafood": ("cart.fill", food)
        case "alcohol", "wine", "beverages": ("wineglass.fill", night)
        case "bakery", "pastry", "confectionery", "chocolate": ("birthday.cake.fill", food)
        case "restaurant", "fast_food", "food_court": ("fork.knife", food)
        case "cafe", "coffee", "tea": ("cup.and.saucer.fill", food)
        case "ice_cream": ("snowflake", food)
        case "bar", "pub", "biergarten", "nightclub": ("wineglass.fill", night)
        case "pharmacy", "chemist": ("cross.case.fill", health)
        case "hospital", "clinic", "doctors", "dentist", "doctor": ("cross.fill", health)
        case "bank", "atm", "money_lender", "bureau_de_change": ("banknote.fill", service)
        case "fuel": ("fuelpump.fill", drive)
        case "charging_station": ("bolt.car.fill", drive)
        case "parking": ("parkingsign", drive)
        case "car_repair", "car", "car_parts", "tyres": ("wrench.and.screwdriver.fill", drive)
        case "car_wash": ("car.fill", drive)
        case "hotel", "motel", "hostel", "guest_house": ("bed.double.fill", night)
        case "fitness_centre", "sports_centre", "gym": ("dumbbell.fill", Color(red: 0.20, green: 0.70, blue: 0.75))
        case "park", "garden", "playground", "nature_reserve": ("tree.fill", nature)
        case "museum", "gallery", "arts_centre": ("building.columns.fill", Color(red: 0.85, green: 0.35, blue: 0.55))
        case "cinema", "theatre": ("theatermasks.fill", night)
        case "laundry", "dry_cleaning": ("washer.fill", service)
        case "post_office": ("envelope.fill", service)
        case "library": ("books.vertical.fill", service)
        case "school", "college", "university", "kindergarten": ("graduationcap.fill", service)
        case "place_of_worship": ("building.fill", service)
        case "department_store", "mall", "variety_store", "gift", "second_hand", "general": ("bag.fill", shop)
        default: nil
        }
    }

    /// Apple's category → symbol and colour (the fallback, and for places OSM doesn't know).
    static func style(apple c: MKPointOfInterestCategory?) -> (String, Color) {
        switch c {
        case .restaurant?: ("fork.knife", food)
        case .cafe?: ("cup.and.saucer.fill", food)
        case .bakery?: ("birthday.cake.fill", food)
        case .foodMarket?: ("cart.fill", food)
        case .brewery?, .winery?, .nightlife?, .distillery?: ("wineglass.fill", night)
        case .store?: ("bag.fill", shop)
        case .pharmacy?: ("cross.case.fill", health)
        case .hospital?: ("cross.fill", health)
        case .bank?, .atm?: ("banknote.fill", service)
        case .gasStation?: ("fuelpump.fill", drive)
        case .evCharger?: ("bolt.car.fill", drive)
        case .parking?: ("parkingsign", drive)
        case .carRental?, .automotiveRepair?: ("car.fill", drive)
        case .hotel?: ("bed.double.fill", night)
        case .fitnessCenter?: ("dumbbell.fill", Color(red: 0.20, green: 0.70, blue: 0.75))
        case .park?, .nationalPark?, .beach?: ("tree.fill", nature)
        case .museum?: ("building.columns.fill", Color(red: 0.85, green: 0.35, blue: 0.55))
        case .theater?, .movieTheater?, .musicVenue?: ("theatermasks.fill", night)
        case .laundry?: ("washer.fill", service)
        case .postOffice?: ("envelope.fill", service)
        case .library?: ("books.vertical.fill", service)
        case .school?, .university?: ("graduationcap.fill", service)
        case .beauty?, .spa?: ("sparkles", Color(red: 0.90, green: 0.40, blue: 0.65))
        case .animalService?: ("pawprint.fill", service)
        case .publicTransport?: ("tram.fill", drive)
        case .airport?: ("airplane", drive)
        case .none: ("mappin", Color.tripRed(.light))
        default: ("mappin.and.ellipse", service)
        }
    }
}

/// One Apple search for what's typed (categories and places for every row), then one lookup
/// on our server for the finer kind and the hours. Bounded: one of each per pause in typing.
enum PlaceDetailsLookup {
    static let url = URL(string: "https://velomaps.104.236.120.144.sslip.io/places/lookup")!

    struct Server: Decodable {
        let kind: String?
        let open: Bool?
        let until: String?
        let opens: String?
        let day: String?
        let allDay: Bool?
    }

    /// Row key: a completion is identified by its title and subtitle.
    static func key(_ title: String, _ subtitle: String) -> String { title + "\u{1F}" + subtitle }

    /// The Apple place a completion row stands for: same name, and the row's street line
    /// ("170 5th Ave") in its address — or the only place with that name.
    static func match(title: String, subtitle: String, in items: [MKMapItem]) -> MKMapItem? {
        let named = items.filter { ($0.name ?? "").caseInsensitiveCompare(title) == .orderedSame }
        guard named.count > 1 else { return named.first }
        let street = squash(subtitle.components(separatedBy: ",").first ?? "")
        guard !street.isEmpty else { return nil }
        return named.first { squash($0.address?.fullAddress ?? "").contains(street) }
    }

    static func squash(_ s: String) -> String {
        s.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    static func text(_ s: Server) -> (Bool?, String?) {
        guard let open = s.open else { return (nil, nil) }
        if open { return (true, s.allDay == true ? "24 hours" : s.until.map { "until \($0)" }) }
        let day = s.day.map { " \($0)" } ?? ""
        return (false, s.opens.map { "opens \($0)\(day)" })
    }

    static func parse(_ data: Data) -> [Server]? {
        struct List: Decodable { let places: [Server] }
        return try? JSONDecoder().decode(List.self, from: data).places
    }

    static func details(for rows: [MKLocalSearchCompletion], query: String,
                        region: MKCoordinateRegion?) async -> [String: PlaceDetail] {
        guard !rows.isEmpty, !query.isEmpty else { return [:] }
        let req = MKLocalSearch.Request()
        req.naturalLanguageQuery = query
        req.resultTypes = [.pointOfInterest]
        if let region { req.region = region }
        let items = (try? await MKLocalSearch(request: req).start().mapItems) ?? []
        var out: [String: PlaceDetail] = [:]
        var asks: [(String, String, CLLocationCoordinate2D)] = []
        for r in rows {
            let k = key(r.title, r.subtitle)
            guard let item = match(title: r.title, subtitle: r.subtitle, in: items) else { continue }
            let (icon, tint) = PlaceKinds.style(apple: item.pointOfInterestCategory)
            out[k] = PlaceDetail(icon: icon, tint: tint, coordinate: item.location.coordinate)
            asks.append((k, r.title, item.location.coordinate))
        }
        // -demoPlaceDetails YES (UI tests, previews): the first row a clothing store open until
        // 8 PM, the rest closed until 11 AM — tests never call the live service.
        if UserDefaults.standard.bool(forKey: "demoPlaceDetails") {
            for (i, ask) in asks.enumerated() {
                guard var d = out[ask.0] else { continue }
                let s = i == 0 ? Server(kind: "clothes", open: true, until: "8 PM", opens: nil, day: nil, allDay: nil)
                               : Server(kind: nil, open: false, until: nil, opens: "11 AM", day: nil, allDay: nil)
                if let kind = s.kind, let (icon, tint) = PlaceKinds.style(osm: kind) { d.icon = icon; d.tint = tint }
                d.kind = s.kind
                (d.open, d.when) = text(s)
                out[ask.0] = d
            }
            return out
        }
        guard Router.serverEnabled, !asks.isEmpty else { return out }
        var http = URLRequest(url: url)
        http.httpMethod = "POST"
        http.timeoutInterval = 4
        http.setValue(AppSecrets.voiceToken, forHTTPHeaderField: "X-Velo-App")
        http.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body = asks.prefix(12).map { ["name": $0.1, "lat": $0.2.latitude, "lon": $0.2.longitude] as [String: Any] }
        http.httpBody = try? JSONSerialization.data(withJSONObject: ["places": body])
        guard let (data, resp) = try? await URLSession.shared.data(for: http),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let answers = parse(data), answers.count == min(asks.count, 12) else { return out }
        for (ask, s) in zip(asks, answers) {
            guard var d = out[ask.0] else { continue }
            if let kind = s.kind, let (icon, tint) = PlaceKinds.style(osm: kind) { d.icon = icon; d.tint = tint }
            d.kind = s.kind
            (d.open, d.when) = text(s)
            out[ask.0] = d
        }
        return out
    }
}

/// "Open · until 8 PM" in green / "Closed · opens 11 AM" in red, before the address.
struct OpenLine: View {
    let detail: PlaceDetail?
    let address: String

    var body: some View {
        HStack(spacing: 0) {
            if let open = detail?.open {
                Text(open ? "Open" : "Closed")
                    .foregroundStyle(open ? Color(red: 0.13, green: 0.62, blue: 0.30) : Color(red: 0.86, green: 0.20, blue: 0.20))
                    .fontWeight(.semibold)
                    .accessibilityIdentifier(open ? "row-open" : "row-closed")
                if let when = detail?.when { Text(" · \(when)").foregroundStyle(Color.primary.opacity(0.75)) }
                if !address.isEmpty { Text(" · ").foregroundStyle(Color.primary.opacity(0.75)) }
            }
            Text(address).foregroundStyle(Color.primary.opacity(0.75))
        }
        .scaledFont(13)
        .lineLimit(1)
    }
}

/// What the route preview shows about the destination (owner, 12/6: "add more details to it
/// like this" — Apple Maps' and Google Maps' place cards): the kind of place, open now, and
/// Call / Website. Apple gives the phone and website; the kind and hours come from
/// OpenStreetMap through our server. No ratings: Apple doesn't give apps any.
struct PlaceInfo: Equatable {
    var kind: String?
    var icon = "mappin"
    var tint = Color.tripRed(.light)
    var open: Bool?
    var when: String?
    var phone: String?
    var website: URL?

    /// A row the rider picked: what search already found, plus Apple's phone and website.
    init(item: MKMapItem?, detail: PlaceDetail?, osmKind: String? = nil) {
        if let item {
            kind = PlaceKinds.title(apple: item.pointOfInterestCategory)
            phone = item.phoneNumber.flatMap { $0.isEmpty ? nil : $0 }
            website = item.url
        }
        if let osmKind, let t = PlaceKinds.title(osm: osmKind) { kind = t }
        if let detail { icon = detail.icon; tint = detail.tint; open = detail.open; when = detail.when }
        else if let item { (icon, tint) = PlaceKinds.style(apple: item.pointOfInterestCategory) }
    }

    /// The card says it like Google Maps: "Closes 6 PM", "Opens 11 AM tomorrow", "Open 24 hours".
    var statusWhen: String? {
        guard let when else { return nil }
        if when.hasPrefix("until ") { return "Closes " + when.dropFirst(6) }
        if when == "24 hours" { return "Open 24 hours" }
        return when.prefix(1).uppercased() + when.dropFirst()
    }
}

extension PlaceKinds {
    static func title(osm kind: String) -> String? {
        switch kind {
        case "clothes", "fashion", "boutique": "Clothing Store"
        case "shoes": "Shoe Store"
        case "jewelry", "watches": "Jewelry Store"
        case "cosmetics", "perfumery", "beauty": "Beauty"
        case "hairdresser": "Hair Salon"
        case "barber": "Barber"
        case "books": "Bookstore"
        case "electronics", "mobile_phone", "computer": "Electronics Store"
        case "furniture": "Furniture Store"
        case "hardware", "doityourself": "Hardware Store"
        case "florist": "Florist"
        case "sports", "outdoor": "Sporting Goods"
        case "bicycle": "Bike Shop"
        case "toys": "Toy Store"
        case "pet": "Pet Store"
        case "veterinary": "Veterinarian"
        case "supermarket": "Supermarket"
        case "convenience", "deli": "Convenience Store"
        case "greengrocer", "grocery": "Grocery"
        case "alcohol", "wine": "Liquor Store"
        case "bakery", "pastry": "Bakery"
        case "restaurant": "Restaurant"
        case "fast_food": "Fast Food"
        case "cafe", "coffee": "Cafe"
        case "ice_cream": "Ice Cream"
        case "bar", "pub": "Bar"
        case "nightclub": "Nightclub"
        case "pharmacy", "chemist": "Pharmacy"
        case "hospital": "Hospital"
        case "clinic", "doctors", "doctor": "Doctor"
        case "dentist": "Dentist"
        case "bank": "Bank"
        case "fuel": "Gas Station"
        case "charging_station": "EV Charger"
        case "parking": "Parking"
        case "car_repair": "Auto Repair"
        case "car_wash": "Car Wash"
        case "hotel", "motel": "Hotel"
        case "fitness_centre", "gym": "Gym"
        case "park": "Park"
        case "museum": "Museum"
        case "gallery", "arts_centre": "Art Gallery"
        case "cinema": "Movie Theater"
        case "theatre": "Theater"
        case "laundry", "dry_cleaning": "Laundry"
        case "post_office": "Post Office"
        case "library": "Library"
        case "department_store": "Department Store"
        case "mall": "Shopping Mall"
        default: nil
        }
    }

    static func title(apple c: MKPointOfInterestCategory?) -> String? {
        switch c {
        case .restaurant?: "Restaurant"; case .cafe?: "Cafe"; case .bakery?: "Bakery"; case .foodMarket?: "Grocery"
        case .brewery?: "Brewery"; case .winery?: "Winery"; case .nightlife?: "Nightlife"
        case .store?: "Store"; case .pharmacy?: "Pharmacy"; case .hospital?: "Hospital"; case .bank?: "Bank"
        case .gasStation?: "Gas Station"; case .evCharger?: "EV Charger"; case .parking?: "Parking"
        case .hotel?: "Hotel"; case .fitnessCenter?: "Gym"; case .park?: "Park"; case .museum?: "Museum"
        case .theater?: "Theater"; case .movieTheater?: "Movie Theater"; case .laundry?: "Laundry"
        case .postOffice?: "Post Office"; case .library?: "Library"; case .school?: "School"; case .university?: "University"
        case .beauty?: "Beauty"; case .spa?: "Spa"; case .publicTransport?: "Transit"; case .airport?: "Airport"
        default: nil
        }
    }
}

extension PlaceDetailsLookup {
    /// A saved or recent place (no search row to go on): Apple's nearest place with that name
    /// within 150 m, then our server for the kind and hours.
    static func info(name: String, at c: CLLocationCoordinate2D) async -> PlaceInfo? {
        let req = MKLocalSearch.Request()
        req.naturalLanguageQuery = name
        req.resultTypes = [.pointOfInterest]
        req.region = MKCoordinateRegion(center: c, latitudinalMeters: 600, longitudinalMeters: 600)
        let here = CLLocation(latitude: c.latitude, longitude: c.longitude)
        guard let item = (try? await MKLocalSearch(request: req).start().mapItems)?
            .filter({ $0.location.distance(from: here) <= 150 })
            .min(by: { $0.location.distance(from: here) < $1.location.distance(from: here) }) else { return nil }
        let (icon, tint) = PlaceKinds.style(apple: item.pointOfInterestCategory)
        let base = PlaceDetail(icon: icon, tint: tint, coordinate: item.location.coordinate)
        let (detail, osmKind) = await serverDetail(base, name: name, at: item.location.coordinate)
        return PlaceInfo(item: item, detail: detail, osmKind: osmKind)
    }

    /// One place through /places/lookup (or the demo answer under -demoPlaceDetails).
    static func serverDetail(_ base: PlaceDetail, name: String, at c: CLLocationCoordinate2D) async -> (PlaceDetail, String?) {
        var d = base
        let s: Server?
        if UserDefaults.standard.bool(forKey: "demoPlaceDetails") {
            s = Server(kind: "clothes", open: true, until: "6 PM", opens: nil, day: nil, allDay: nil)
        } else if Router.serverEnabled {
            var http = URLRequest(url: url)
            http.httpMethod = "POST"
            http.timeoutInterval = 4
            http.setValue(AppSecrets.voiceToken, forHTTPHeaderField: "X-Velo-App")
            http.setValue("application/json", forHTTPHeaderField: "Content-Type")
            http.httpBody = try? JSONSerialization.data(withJSONObject: ["places": [["name": name, "lat": c.latitude, "lon": c.longitude]]])
            if let (data, resp) = try? await URLSession.shared.data(for: http), (resp as? HTTPURLResponse)?.statusCode == 200 {
                s = parse(data)?.first
            } else { s = nil }
        } else { s = nil }
        guard let s else { return (d, nil) }
        if let kind = s.kind, let (icon, tint) = PlaceKinds.style(osm: kind) { d.icon = icon; d.tint = tint }
        (d.open, d.when) = text(s)
        return (d, s.kind)
    }
}
