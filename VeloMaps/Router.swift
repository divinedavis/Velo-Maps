import Foundation
import CoreLocation
import MapKit

/// Real driving routes for live navigation (owner, 11/8: "i have to test it in real time").
///
/// Two sources, asked together (owner, 12/3: Apple's directions plus our own server, after
/// Mapbox's terms ruled it out):
///  * Apple's MKDirections: today's traffic and up to 3 routes, free — but no sign wording,
///    exits or lanes, no stops on the way, and no say in which way the route starts.
///  * Our server (/route → our Valhalla on OpenStreetMap data, NY/NJ/CT): sign wording,
///    exits and lanes, starts the way the car is going or facing, goes around NYC street
///    closures and the rider's Road closed reports, and takes stops — but no traffic.
/// The trip drives Apple's fastest route when it fits (no closure or reported spot on it,
/// starts the way the car points), matched onto our map (/route/match) for the sign wording
/// and lanes; otherwise our server's route. Requests are bounded: two per Start, reroutes
/// ≥ 15 s apart, faster-route checks 1–3 min apart (FasterRoute.Policy).
enum Router {
    struct Failure: Error, LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static let serverBase = URL(string: "https://velomaps.104.236.120.144.sslip.io/route")!
    static let matchURL = URL(string: "https://velomaps.104.236.120.144.sslip.io/route/match")!

    /// The fastest route (what Start and reroutes use). `via`: stops on the way, in order (Add Stop).
    /// `facing`: which way a parked car faces (StartDirection), for a trip that starts parked.
    static func drive(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D, name: String,
                      moving: Moving? = nil, facing: Int? = nil, avoid: [CLLocationCoordinate2D] = [],
                      via: [CLLocationCoordinate2D] = []) async throws -> Route {
        guard let best = try await routes(from: from, to: to, name: name, moving: moving, facing: facing,
                                          avoid: avoid, via: via).first else { throw Failure(message: "No route found") }
        return best
    }

    /// A trip's first route: from where the car is, leaving the way StartDirection says
    /// (moving: its GPS course; parked: its best guess).
    static func drive(from fix: CLLocation, to: CLLocationCoordinate2D, name: String,
                      departure: StartDirection.Departure) async throws -> Route {
        try await drive(from: fix.coordinate, to: to, name: name, moving: departure.moving, facing: departure.facing)
    }

    /// The route to drive first, then the others (Apple's alternates, then ours), each carrying
    /// the city street closures near the trip. `enrich`: match the first onto our map for sign
    /// wording and lanes (faster-route checks skip it and match only the one they switch to).
    static func routes(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D, name: String,
                       moving: Moving? = nil, facing: Int? = nil, avoid: [CLLocationCoordinate2D] = [],
                       via: [CLLocationCoordinate2D] = [], timeout: TimeInterval = 8,
                       enrich: Bool = true) async throws -> [Route] {
        async let oursAsk: [Route]? = serverEnabled
            ? (try? await ours(from: from, to: to, name: name, moving: moving, facing: facing, avoid: avoid, via: via, timeout: timeout))
            : nil
        async let applesAsk: [Route]? = via.isEmpty ? (try? await apple(from: from, to: to, name: name)) : nil
        let ours = await oursAsk ?? [], apples = await applesAsk ?? []
        let closures = ours.first?.closures ?? []
        let apple = apples.map { r -> Route in var r = r; r.closures = closures; return r }
        let heading = moving.map { (Double($0.bearing), 60.0) } ?? facing.map { (Double($0), 100.0) }
        if let i = apple.firstIndex(where: { fits($0, avoid: avoid, closures: closures, heading: heading) }) {
            var first = apple[i]
            if enrich, serverEnabled {
                if let m = await matched(first, name: name, timeout: timeout) {
                    first = m
                } else if var same = ours.first(where: { FasterRoute.follows($0, first, from: 0) && FasterRoute.follows(first, $0, from: 0) }) {
                    // The match didn't come back whole, but one of our routes is the same
                    // drive: its signs and lanes, with Apple's traffic time.
                    same.duration = first.duration
                    same.trafficAware = true
                    same.enriched = true
                    first = same
                }
            }
            return [first] + apple.enumerated().filter { $0.offset != i }.map(\.element) + ours
        }
        if !ours.isEmpty { return ours + apple }
        if !apple.isEmpty { return apple }       // nothing fits, nothing better: still a way there
        throw Failure(message: via.isEmpty ? "No route found" : "Couldn't add the stop")
    }

    /// Up to `max` other ways to go, for the route preview (owner, 12/6: "give users two alternate
    /// routes"): each one clearly different from the chosen route and from each other (not
    /// following the same streets both ways), fastest first.
    static func alternatives(_ rest: [Route], besides chosen: Route, max: Int = 2) -> [Route] {
        var picked: [Route] = []
        for r in rest.sorted(by: { ($0.duration ?? .infinity) < ($1.duration ?? .infinity) }) {
            let same = ([chosen] + picked).contains { FasterRoute.follows(r, $0, from: 0) && FasterRoute.follows($0, r, from: 0) }
            if !same { picked.append(r) }
            if picked.count == max { break }
        }
        return picked
    }

    /// Apple's route can be driven as is: no city closure or reported spot on it, and it starts
    /// within `heading.1`° of where the car points (the first 40 m).
    static func fits(_ r: Route, avoid: [CLLocationCoordinate2D], closures: [CityClosure],
                     heading: (Double, Double)?) -> Bool {
        guard r.length > 0 else { return false }
        if ClosureCheck.ahead(on: r, from: 0, in: closures) != nil { return false }
        if avoid.contains(where: { ClosureCheck.passes(r, $0) }) { return false }
        if let (want, tolerance) = heading {
            let start = r.points[0].bearing(to: r.position(at: min(40, r.length)).0)
            var d = abs(start - want).truncatingRemainder(dividingBy: 360)
            if d > 180 { d = 360 - d }
            if d > tolerance { return false }
        }
        return true
    }

    /// Our server (no token, tests, the scripted demo and fixed-location UI tests: off — tests
    /// must never load the router real riders use).
    static var serverEnabled: Bool {
        let d = UserDefaults.standard
        return !AppSecrets.voiceToken.isEmpty && ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
            && d.string(forKey: "demo") == nil && d.string(forKey: "mockLocation") == nil
    }

    /// A car already moving (Start, reroutes, faster-route checks): which way it is heading
    /// and how fast. The route then starts in the direction of travel, with no U-turn or sharp
    /// turn in the first 50 m (100 m above ~30 mph; 20 m when barely rolling, since the corner
    /// right ahead may be the turn) — the nearest road piece alone can point the wrong way
    /// after a wrong turn. From walking speed up (owner, 12/2: "once moving at walking speed
    /// the gps takes over"); nil when slower, with no GPS course, or a course the GPS itself
    /// says is more than 45° unsure.
    struct Moving: Equatable {
        let bearing: Int        // 0–359, clockwise from north
        let clear: Int          // metres with no significant maneuver
        /// Walking pace, about 3 mph.
        static let minSpeed: CLLocationSpeed = 1.4
        init?(_ fix: CLLocation) { self.init(course: fix.course, speed: fix.speed, courseAccuracy: fix.courseAccuracy) }
        init?(course: CLLocationDirection, speed: CLLocationSpeed, courseAccuracy: CLLocationDirectionAccuracy = -1) {
            guard course >= 0, speed >= Self.minSpeed, courseAccuracy <= 45 else { return nil }
            bearing = Int(course.rounded()) % 360
            clear = speed >= 13 ? 100 : speed >= 3 ? 50 : 20
        }
    }

    /// The server takes at most this many reported spots (and checks each one).
    static let maxAvoid = 5
    /// Stops on the way in one trip (the server's MAX_STOPS).
    static let maxStops = 5

    static func serverURL(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D, moving: Moving?, facing: Int? = nil,
                          avoid: [CLLocationCoordinate2D] = [], via: [CLLocationCoordinate2D] = []) -> URL {
        var c = URLComponents(url: serverBase, resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "from", value: String(format: "%.6f,%.6f", from.latitude, from.longitude)),
                        URLQueryItem(name: "to", value: String(format: "%.6f,%.6f", to.latitude, to.longitude))]
        if !via.isEmpty {
            // In the order to visit them; the server takes at most `maxStops`.
            let stops = via.prefix(maxStops).map { String(format: "%.6f,%.6f", $0.latitude, $0.longitude) }
            c.queryItems!.append(URLQueryItem(name: "via", value: stops.joined(separator: ";")))
        }
        if let moving {
            c.queryItems! += [URLQueryItem(name: "bearing", value: "\(moving.bearing)"),
                              URLQueryItem(name: "clear", value: "\(moving.clear)")]
        } else if let facing {
            // A parked car's best guess: the server lets it pick only which way along the street
            // (±90°, a road within 30 m) and drops it when a one-way street says otherwise.
            c.queryItems!.append(URLQueryItem(name: "facing", value: "\(((facing % 360) + 360) % 360)"))
        }
        if !avoid.isEmpty {
            let spots = avoid.suffix(maxAvoid).map { String(format: "%.6f,%.6f", $0.latitude, $0.longitude) }
            c.queryItems!.append(URLQueryItem(name: "avoid", value: spots.joined(separator: ";")))
        }
        return c.url!
    }

    /// Every New York City street closure on now, for the map before a trip (no router call).
    static let closuresURL = URL(string: "https://velomaps.104.236.120.144.sslip.io/route/closures")!

    static func cityClosures(timeout: TimeInterval = 8) async throws -> [CityClosure] {
        var req = URLRequest(url: closuresURL)
        req.timeoutInterval = timeout
        req.setValue(AppSecrets.voiceToken, forHTTPHeaderField: "X-Velo-App")
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw Failure(message: "Street closures unavailable") }
        return try parseClosures(data)
    }

    static func parseClosures(_ data: Data) throws -> [CityClosure] {
        try JSONDecoder().decode(VeloClosureList.self, from: data).velo_closures.map(\.closure).filter { !$0.lines.isEmpty }
    }

    static func ours(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D, name: String,
                     moving: Moving? = nil, facing: Int? = nil, avoid: [CLLocationCoordinate2D] = [],
                     via: [CLLocationCoordinate2D] = [], timeout: TimeInterval = 8) async throws -> [Route] {
        var req = URLRequest(url: serverURL(from: from, to: to, moving: moving, facing: facing, avoid: avoid, via: via))
        req.timeoutInterval = timeout
        req.setValue(AppSecrets.voiceToken, forHTTPHeaderField: "X-Velo-App")
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw Failure(message: "Routing unavailable") }
        return try parseRoutes(data, destination: name)
    }

    /// Apple's route onto our map: the same line with sign wording, exits and lanes, keeping
    /// Apple's traffic-aware time and the closures. nil when the match doesn't follow Apple's
    /// line (then Apple's own steps are used).
    static func matched(_ apple: Route, name: String, timeout: TimeInterval = 8) async -> Route? {
        var req = URLRequest(url: matchURL)
        req.httpMethod = "POST"
        req.timeoutInterval = timeout
        req.setValue(AppSecrets.voiceToken, forHTTPHeaderField: "X-Velo-App")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let shape = matchShape(apple.points).map { [($0.latitude * 1e6).rounded() / 1e6, ($0.longitude * 1e6).rounded() / 1e6] }
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["shape": shape])
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              var m = try? parseRoutes(data, destination: name).first,
              FasterRoute.follows(m, apple, from: 0), FasterRoute.follows(apple, m, from: 0) else { return nil }
        m.duration = apple.duration
        m.enriched = true
        m.closures = apple.closures
        m.arrivalSide = apple.arrivalSide ?? m.arrivalSide
        m.trafficAware = apple.trafficAware
        return m
    }

    /// The line sent for matching: at most ~1,500 points, and never more than 150 m between two
    /// of them. Apple's line has almost no points inside a tunnel (2.4 km straight through the
    /// Lincoln Tunnel), and the matcher splits a trace at a long gap — the app then got only
    /// part of the drive back and fell back to Apple's own steps (owner, 12/6).
    static func matchShape(_ pts: [CLLocationCoordinate2D], max: Int = 1_500, gap: CLLocationDistance = 150) -> [CLLocationCoordinate2D] {
        let base = thinned(pts, max: max)
        guard var out = base.first.map({ [$0] }) else { return [] }
        for p in base.dropFirst() {
            let a = out[out.count - 1], d = a.distance(to: p)
            if d > gap {
                let n = Int((d / gap).rounded(.up))
                for k in 1..<n {
                    let t = Double(k) / Double(n)
                    out.append(.init(latitude: a.latitude + (p.latitude - a.latitude) * t,
                                     longitude: a.longitude + (p.longitude - a.longitude) * t))
                }
            }
            out.append(p)
        }
        return out
    }

    /// At most `max` points, always keeping the first and last (a long Apple line is sent as
    /// every n-th point; the matcher fills the road between them).
    static func thinned(_ pts: [CLLocationCoordinate2D], max: Int) -> [CLLocationCoordinate2D] {
        guard pts.count > max, max >= 2 else { return pts }
        let step = Double(pts.count - 1) / Double(max - 1)
        return (0..<max).map { pts[Int((Double($0) * step).rounded())] }
    }

    // MARK: OSRM-style JSON (our server's Valhalla answers in this shape)

    /// OSRM-style JSON → every route in it, fastest first, each carrying the city street
    /// closures our server avoided near the trip ("velo_closures").
    static func parseRoutes(_ data: Data, destination: String) throws -> [Route] {
        let json = try JSONDecoder().decode(OSRMResponse.self, from: data)
        guard json.code == "Ok" else { throw Failure(message: "No route found") }
        let closures = (json.velo_closures ?? []).map(\.closure).filter { !$0.lines.isEmpty }
        let routes = json.routes.compactMap { r -> Route? in
            guard var route = try? route(from: r, destination: destination) else { return nil }
            route.closures = closures
            return route
        }
        guard !routes.isEmpty else { throw Failure(message: "No route found") }
        return routes.sorted { ($0.duration ?? .infinity) < ($1.duration ?? .infinity) }
    }

    /// OSRM JSON → its first route. Separate so it can be tested with a saved response.
    static func parseOSRM(_ data: Data, destination: String) throws -> Route {
        let json = try JSONDecoder().decode(OSRMResponse.self, from: data)
        guard json.code == "Ok", let r = json.routes.first else { throw Failure(message: "No route found") }
        return try route(from: r, destination: destination)
    }

    static func route(from r: OSRMRoute, destination: String) throws -> Route {
        guard r.geometry.coordinates.count >= 2 else { throw Failure(message: "No route found") }
        let points = r.geometry.coordinates.map { CLLocationCoordinate2D(latitude: $0[1], longitude: $0[0]) }
        let steps = r.legs.flatMap(\.steps)
        var turns: [TurnSpec] = []
        var roads: [RoadSpec] = []
        var longest: (String, Double) = ("", 0)
        let highways = steps.map(isHighway)
        for (i, s) in steps.enumerated() {
            let loc = CLLocationCoordinate2D(latitude: s.maneuver.location[1], longitude: s.maneuver.location[0])
            let type = rampType(s, onHighway: highways[i], cameFromHighway: i > 0 && highways[i - 1])
            let mod = s.maneuver.modifier ?? "straight"
            let street = !(s.name ?? "").isEmpty ? s.name! : (s.ref ?? "")
            let motorway = highways[i]
            let ramp = type == "on ramp" || type == "off ramp"
            // Road segment for the current-road label and lanes.
            if type != "arrive" {
                // No name (ramps, the tunnel helix): say where it goes, or show no label at all —
                // a pill saying "Road" (owner, 12/6) helps nobody.
                let label = roadLabel(street: street, ramp: ramp, offRamp: type == "off ramp", destinations: s.destinations)
                let laneCounts = (s.intersections ?? []).dropFirst().compactMap { $0.lanes?.count }
                    + ((i + 1 < steps.count) ? [steps[i + 1].intersections?.first?.lanes?.count].compactMap { $0 } : [])
                let lanes = laneCounts.max() ?? (motorway ? 2 : 1)
                // One-way or two-way from the router's own junction data (can the road be driven
                // back the way we came?), so a one-way avenue's lanes sit across the street, not
                // on the sidewalk (owner, 12/6: 9th Avenue); the old guess is the fallback.
                let seen = (s.intersections ?? []).dropFirst().compactMap(\.cameFromTwoWay)
                    + ((i + 1 < steps.count) ? [steps[i + 1].intersections?.first?.cameFromTwoWay].compactMap { $0 } : [])
                let twoWay = seen.isEmpty ? !(motorway || ramp) : seen.filter { $0 }.count * 2 >= seen.count
                roads.append(RoadSpec(coordinate: loc, name: label, ref: s.ref?.components(separatedBy: ";").first,
                                      lanes: lanes, twoWay: twoWay))
                if s.distance > longest.1, !street.isEmpty { longest = (street, s.distance) }
            }
            // Maneuver for the turn banner and voice. A bend in the street you're already on is
            // not a choice: our router calls Dyer Avenue's curve "continue, slight left", and it
            // was announced as "Keep left" with the left lane lit (owner, 12/6).
            if isBend(type: type, modifier: mod, street: street, previous: i > 0 ? steps[i - 1] : nil) { continue }
            guard var spec = turnSpec(type: type, modifier: mod, street: street, step: s, at: loc) else { continue }
            // The real lanes at the turn (left to right) and whether the road into it is two-way.
            let junction = s.intersections?.first
            if let lanes = junction?.lanes, lanes.count >= 2 {
                spec.lanes = lanes.map { LaneHint(valid: $0.valid, indications: $0.indications ?? []) }
            }
            spec.twoWayBefore = junction?.cameFromTwoWay
            turns.append(spec)
        }
        var route = Route(line: "Drive", destination: destination, kind: .drive, via: longest.0.isEmpty ? nil : longest.0,
                          stops: [Stop(id: 0, name: "Start", coordinate: points[0]),
                                  Stop(id: 1, name: destination, coordinate: points[points.count - 1])],
                          turns: turns, roads: roads, points: points)
        route.duration = r.duration
        // Our router says which side the destination is on ("arrive", modifier left/right).
        if let arrive = steps.last, arrive.maneuver.type == "arrive",
           let m = arrive.maneuver.modifier, m.contains("left") || m.contains("right") {
            route.arrivalSide = m.contains("left") ? "left" : "right"
        }
        return route
    }

    /// The road label: its name; else, for a ramp "Exit to NY 9A North"; else where the sign
    /// says it goes ("To I 495 East"); else nothing.
    static func roadLabel(street: String, ramp: Bool, offRamp: Bool, destinations: String?) -> String {
        if !street.isEmpty { return street }
        var goesTo: String?
        if let d = destinations, !d.isEmpty {
            let sign = HighwaySign(kind: .exit, osrmDestinations: d)
            goesTo = sign.shields.first ?? sign.destinations.first
        }
        if ramp {
            let base = offRamp ? "Exit" : "Ramp"
            if let goesTo { return base + " to " + goesTo }
            return base
        }
        if let goesTo { return "To " + goesTo }
        return ""
    }

    /// "continue" or "new name" with a slight bend, on the same street (or no name on either):
    /// the road curves, nobody has to pick a lane. Real splits come as "fork".
    static func isBend(type: String, modifier: String, street: String, previous: OSRMStep?) -> Bool {
        guard ["continue", "new name"].contains(type), modifier.hasPrefix("slight") || modifier == "straight" else { return false }
        guard let previous else { return false }
        let before = !(previous.name ?? "").isEmpty ? previous.name! : (previous.ref ?? "")
        return before == street
    }

    /// Highways: OSRM's motorway class when present; otherwise a route number (NY 9A, I 87) or
    /// a highway-style name. These are one-way carriageways in OSM.
    static func isHighway(_ s: OSRMStep) -> Bool {
        let street = !(s.name ?? "").isEmpty ? s.name! : (s.ref ?? "")
        let highwayName = street.range(of: #"\b(Parkway|Expressway|Freeway|Turnpike|Thruway|Highway|Interstate)\b"#,
                                       options: .regularExpression) != nil
        return (s.intersections?.contains { ($0.classes ?? []).contains("motorway") } ?? false)
            || highwayName || !(s.ref ?? "").isEmpty
    }

    /// Mapbox said "on ramp" / "off ramp"; our Valhalla calls the same move a turn, fork or
    /// merge but gives the sign's wording (`destinations`). A signed move onto a highway is an
    /// entrance; a signed move off one is an exit — so the green sign shows as before.
    static func rampType(_ s: OSRMStep, onHighway: Bool, cameFromHighway: Bool) -> String {
        let type = s.maneuver.type
        guard !["on ramp", "off ramp", "depart", "arrive"].contains(type), !(s.destinations ?? "").isEmpty else { return type }
        if cameFromHighway && !onHighway { return "off ramp" }
        if onHighway && !cameFromHighway { return "on ramp" }
        return type
    }

    private static func turnSpec(type: String, modifier mod: String, street: String,
                                 step s: OSRMStep, at loc: CLLocationCoordinate2D) -> TurnSpec? {
        let side = mod.contains("left") ? "left" : mod.contains("right") ? "right" : ""
        let icon: String = {
            switch mod {
            case "left", "sharp left": return "arrow.turn.up.left"
            case "right", "sharp right": return "arrow.turn.up.right"
            case "slight left": return "arrow.up.left"
            case "slight right": return "arrow.up.right"
            case "uturn": return "arrow.uturn.down"
            default: return "arrow.up"
            }
        }()
        let onto = street.isEmpty ? "" : street
        switch type {
        case "depart", "arrive":
            return nil
        case "on ramp", "off ramp":
            let dest = s.destinations ?? ""
            if !dest.isEmpty {
                let sign = HighwaySign(kind: type == "off ramp" ? .exit : .entrance, exitNumber: s.exits, osrmDestinations: dest)
                return TurnSpec(coordinate: loc, icon: side == "left" ? "arrow.up.left" : "arrow.up.right", verb: "", street: "", sign: sign)
            }
            let base = type == "off ramp" ? "Take the exit" : "Take the ramp"
            return TurnSpec(coordinate: loc, icon: side == "left" ? "arrow.up.left" : "arrow.up.right",
                            verb: onto.isEmpty ? base : "\(base) onto", street: onto)
        case "turn", "end of road":
            guard side != "" || mod == "uturn" else { return nil }
            if mod == "uturn" { return TurnSpec(coordinate: loc, icon: icon, verb: onto.isEmpty ? "Make a U-turn" : "Make a U-turn onto", street: onto) }
            return TurnSpec(coordinate: loc, icon: icon, verb: onto.isEmpty ? "Turn \(side)" : "Turn \(side) onto", street: onto)
        case "fork":
            return TurnSpec(coordinate: loc, icon: icon, verb: onto.isEmpty ? "Keep \(side)" : "Keep \(side) onto", street: onto)
        case "merge":
            return TurnSpec(coordinate: loc, icon: icon, verb: onto.isEmpty ? "Merge" : "Merge onto", street: onto)
        case "roundabout", "rotary":
            let n = s.maneuver.exit.map { "take exit \($0)" } ?? "take the exit"
            return TurnSpec(coordinate: loc, icon: "arrow.triangle.turn.up.right.circle",
                            verb: "At the roundabout, \(n)\(onto.isEmpty ? "" : " onto")", street: onto)
        case "continue", "new name":
            guard side != "" else { return nil }
            return TurnSpec(coordinate: loc, icon: icon, verb: onto.isEmpty ? "Keep \(side)" : "Keep \(side) onto", street: onto)
        default:
            guard side != "" else { return nil }
            return TurnSpec(coordinate: loc, icon: icon, verb: onto.isEmpty ? "Turn \(side)" : "Turn \(side) onto", street: onto)
        }
    }

    // MARK: Apple's directions

    static func apple(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D, name: String) async throws -> [Route] {
        let req = MKDirections.Request()
        req.source = MKMapItem(location: CLLocation(latitude: from.latitude, longitude: from.longitude), address: nil)
        req.destination = MKMapItem(location: CLLocation(latitude: to.latitude, longitude: to.longitude), address: nil)
        req.transportType = .automobile
        req.requestsAlternateRoutes = true
        let routes = try await MKDirections(request: req).calculate().routes
            .prefix(3).compactMap { apple($0, name: name) }
            .map { r -> Route in var r = r; r.arrivalSide = Route.side(of: to, end: r.points); return r }
            .sorted { ($0.duration ?? .infinity) < ($1.duration ?? .infinity) }
        guard !routes.isEmpty else { throw Failure(message: "No route found") }
        return routes
    }

    private static func apple(_ r: MKRoute, name: String) -> Route? {
        let pl = r.polyline
        guard pl.pointCount >= 2 else { return nil }
        var coords = [CLLocationCoordinate2D](repeating: .init(), count: pl.pointCount)
        pl.getCoordinates(&coords, range: NSRange(location: 0, length: pl.pointCount))
        var turns: [TurnSpec] = []
        var roads: [RoadSpec] = []
        for st in r.steps where !st.instructions.isEmpty {
            let t = st.instructions, lower = t.lowercased()
            guard !lower.contains("destination"), st.polyline.pointCount > 0 else { continue }
            let at = st.polyline.points()[0].coordinate
            let icon = lower.contains("left") ? "arrow.turn.up.left" : lower.contains("right") ? "arrow.turn.up.right" : "arrow.up"
            let (verb, street) = appleInstruction(t)
            turns.append(TurnSpec(coordinate: at, icon: icon, verb: verb, street: street))
            // "toward Lincoln Tunnel, New York City" is where the road leads, not the road the
            // car is on (owner, 12/6: the label said the tunnel before entering it).
            if !street.isEmpty, !verb.hasSuffix("toward") { roads.append(RoadSpec(coordinate: at, name: street)) }
        }
        if roads.isEmpty || roads[0].coordinate.distance(to: coords[0]) > 1 {
            roads.insert(RoadSpec(coordinate: coords[0], name: r.name.isEmpty ? name : r.name), at: 0)
        }
        var route = Route(line: "Drive", destination: name, kind: .drive, via: r.name.isEmpty ? nil : r.name,
                          stops: [Stop(id: 0, name: "Start", coordinate: coords[0]),
                                  Stop(id: 1, name: name, coordinate: coords[coords.count - 1])],
                          turns: turns, roads: roads, points: coords)
        route.duration = r.expectedTravelTime
        route.trafficAware = true
        return route
    }

    /// "Turn right onto W 72nd St" → ("Turn right onto", "W 72nd St"), so the banner and the
    /// voice treat the street name like they do on our own routes. Anything else is kept whole.
    static func appleInstruction(_ text: String) -> (verb: String, street: String) {
        for joiner in [" onto ", " on ", " toward "] {
            if let r = text.range(of: joiner) {
                let street = text[r.upperBound...].trimmingCharacters(in: .whitespaces)
                if !street.isEmpty { return (String(text[..<r.lowerBound]) + " " + joiner.trimmingCharacters(in: .whitespaces), street) }
            }
        }
        return (text, "")
    }
}

// MARK: OSRM JSON

struct OSRMResponse: Decodable {
    let code: String
    let routes: [OSRMRoute]
    /// Added by our server: NYC street closures near the trip (absent from plain OSRM-style answers).
    let velo_closures: [VeloClosure]?
}
struct OSRMRoute: Decodable {
    let distance: Double
    let duration: Double
    let geometry: OSRMGeometry
    let legs: [OSRMLeg]
}
struct OSRMGeometry: Decodable { let coordinates: [[Double]] }
struct OSRMLeg: Decodable { let steps: [OSRMStep] }
struct OSRMStep: Decodable {
    let distance: Double
    let name: String?
    let ref: String?
    let destinations: String?
    let exits: String?
    let maneuver: OSRMManeuver
    let intersections: [OSRMIntersection]?
}
struct OSRMManeuver: Decodable {
    let type: String
    let modifier: String?
    let location: [Double]
    let exit: Int?
}
struct OSRMIntersection: Decodable {
    let classes: [String]?
    let lanes: [OSRMLane]?
    let bearings: [Int]?
    let entry: [Bool]?
    let `in`: Int?
    init(classes: [String]? = nil, lanes: [OSRMLane]? = nil, bearings: [Int]? = nil, entry: [Bool]? = nil, in: Int? = nil) {
        self.classes = classes; self.lanes = lanes; self.bearings = bearings; self.entry = entry; self.in = `in`
    }
    /// The road arriving here can be driven back the other way: it's two-way. nil = can't tell.
    var cameFromTwoWay: Bool? {
        guard let i = self.in, let entry, i < entry.count else { return nil }
        return entry[i]
    }
}
struct OSRMLane: Decodable {
    let valid: Bool
    let indications: [String]?
}
