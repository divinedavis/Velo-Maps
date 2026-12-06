import Foundation
import UIKit
import CoreLocation

/// A Police / Accident / Road closed report dropped on the map: yours, or another rider's
/// from the shared reports service (SharedReports).
struct RoadReport: Identifiable {
    var id = UUID()
    let kind: ReportKind
    let coordinate: CLLocationCoordinate2D
    /// The shared service's id once it has it (nil offline, in tests and demos).
    var serverID: String?
    var mine = true
}

/// A reported pothole: where it is and how far along the route.
struct Pothole: Identifiable {
    var id = UUID()
    let coordinate: CLLocationCoordinate2D
    let at: CLLocationDistance
    let mine: Bool
    var serverID: String?
}

/// A report marker the rider tapped: asked "Still there?".
struct ReportQuestion: Identifiable, Equatable {
    let id: UUID
    let kind: ReportKind
    let serverID: String?
    let mine: Bool
}

/// Simulated ride along the route. The map's display link advances `distance` every frame;
/// the card reads the coarse values below, which are published a few times a second.
@MainActor
final class Trip: ObservableObject {
    @Published private(set) var route: Route
    @Published private(set) var nextStop: Int = 1
    @Published private(set) var minutesLeft: Int = 0
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var progress: Double = 0
    /// The maneuver whose turn banner is showing, if any (see updateBanner()).
    @Published private(set) var bannerManeuver: Maneuver?
    @Published var paused: Bool
    /// Ride → walk handoff: holding "end" switches to walking directions for the last leg.
    @Published private(set) var walking: Bool

    /// Preview switches: -cardStyle 0…5 (0 = original card, 1–5 = Liquid Glass designs)
    /// and -night YES for the dark map.
    let cardStyle: Int
    /// -mode walk -walkStyle 1…5 opens straight onto a walking design.
    let walkStyle: Int
    /// Preview states: -expanded YES (card swiped up), -potholeTapped YES (pothole button
    /// pressed once at launch), -turnStyle 1…5 (turn banner design), -turnAhead 120 (start
    /// the bus this many metres before the next turn).
    let startExpanded: Bool
    /// Ride card swiped up to settings (shared so the screen can tidy around it).
    @Published var cardExpanded = false
    /// The camera chases the vehicle. A pinch, pan or twist on the map lets the rider look
    /// around (the vehicle keeps driving) until they tap Recenter, like Apple Maps (owner, 11/30).
    @Published var followsVehicle = true {
        // Back behind the vehicle (Recenter, Back to drive, the turn went by): no longer looking ahead.
        didSet {
            if followsVehicle, previewTurn != nil { previewTurn = nil }
            if followsVehicle, overview { overview = false }
        }
    }
    /// The pin at the end of the line (owner, 12/6: "at the end of the trip line there should
    /// be a symbol"): the place's kind of icon when the trip started from a place card.
    var destinationIcon = "mappin"
    var destinationTint: UIColor = UIColor(red: 0.89, green: 0.11, blue: 0.17, alpha: 1)

    /// The rest of the trip on the map at once (owner, 12/6: tap the street pill). Recenter or
    /// Back to drive returns to the chase camera.
    @Published private(set) var overview = false

    func showOverview() {
        if previewTurn != nil { previewTurn = nil }
        followsVehicle = false
        overview = true
    }
    /// Looking ahead (owner, 12/2): a sideways swipe on the card moves the map to the corner
    /// of a coming turn, and the next swipe to the one after. nil = watching the drive.
    @Published private(set) var previewTurn: Maneuver?
    let startPotholeTap: Bool
    let turnStyle: Int
    /// -signStyle 0…5: highway sign design inside the turn banner (0 = flat green sign, 4 = Junction, default).
    let signStyle: Int
    /// -roadStyle 0…5: current-road label above the card (0 = hidden).
    let roadStyle: Int
    /// -laneStyle 0…3: draw the route in the lane to be in (0 = road centre line).
    let laneStyle: Int
    /// -reportMenu YES opens the "+" report menu ~1.5 s after launch (for screenshots/video).
    let startReportMenu: Bool
    let night: Bool

    /// Demo tuning, overridable from launch arguments for screenshot passes:
    /// -progress 0.35  -paused YES  -cameraDistance 330  -cameraPitch 50  -cameraLead -0.05  -speed 9
    let cameraDistance: Double
    let cameraPitch: Double
    /// How far ahead of the bus the camera aims, as a fraction of camera distance. Negative
    /// aims behind it, which pushes the bus up the screen, clear of the card.
    let cameraLead: Double
    /// Points between the bus marker's centre and the top of the card (-busGap).
    let busGap: Double
    let speed: Double              // metres per second of simulated travel
    private(set) var distance: CLLocationDistance

    private var startedAt = Date()
    private var lastPublish = Date.distantPast

    /// Navigation settings (same keys the settings card writes).
    let settings: UserDefaults
    /// Speech output; tests swap it to record what would be said.
    var speak: (VoiceLine) -> Void = { Speaker.shared.say($0) }
    /// Latest thing to tell the rider on screen (stop alert); the screen shows it as a toast.
    @Published private(set) var announcement: Announcement?
    @Published private(set) var reports: [RoadReport] = []
    private var spokenPotholes: Set<UUID> = []
    private var remindedID: Int?
    private var firstPromptAt: Double = 0
    private var stopAlertFired = false

    /// Live navigation from real GPS (the default app); false = the scripted demo used by tests
    /// and previews (`-demo bus|drive`).
    let live: Bool
    /// Live: GPS speed (m/s) and the snapped distance the display catches up to.
    private(set) var liveSpeed: Double = 0
    private var targetDistance: CLLocationDistance = 0
    private var offRouteFixes = 0
    private var lastGoodFix: Date?
    /// Live: the rider has left the route (3 fixes in a row well off the line) → reroute.
    @Published private(set) var offRoute = false
    /// Live: the trip is over (arrived and ended, or "End ride").
    @Published private(set) var ended = false
    /// New York City street closures near the trip (from the route server): drawn on the map;
    /// one coming up ahead on the route triggers a detour (AppModel).
    @Published private(set) var cityClosures: [CityClosure] = []
    /// Spots the rider reported "Road closed" this trip, just past where they were: every later
    /// route request avoids them (newest Router.maxAvoid).
    private(set) var avoid: [CLLocationCoordinate2D] = []
    /// Live: the rider just reported the road ahead closed → find a way around (AppModel).
    @Published private(set) var wantsDetour = false
    /// Live: the car got to the destination (the Live Activity ends then).
    @Published private(set) var arrived = false
    /// Live: stops on the way, in the order to visit them (Add Stop, owner 11/28, like Apple
    /// Maps; 12/2: adding a stop adds one, it does not replace the last). Every reroute goes
    /// via the ones still ahead (AppModel); the trip then carries on to the destination.
    @Published private(set) var stops: [TripStop] = []
    /// The stop the car reaches next.
    var stop: TripStop? { stops.first }
    /// Metres along the current route where the next stop is.
    private(set) var stopAt: CLLocationDistance = 0

    init(route: Route? = nil, defaults: UserDefaults = .standard, live: Bool = false) {
        self.settings = defaults
        self.live = live
        // -demo drive: the Henry Hudson Parkway drive with highway entrance/exit signs.
        let route = route ?? (defaults.string(forKey: "demo") == "drive" ? Route.hhDrive : Route.m10)
        self.route = route
        let progress = defaults.number("progress") ?? 0.08
        distance = route.length * min(max(progress, 0), 1)
        paused = defaults.bool(forKey: "paused")
        cameraDistance = defaults.number("cameraDistance") ?? 330
        cameraPitch = defaults.number("cameraPitch") ?? 50
        cameraLead = defaults.number("cameraLead") ?? -0.05
        busGap = defaults.number("busGap") ?? 90
        speed = defaults.number("speed") ?? 9
        // Hero (4) chosen by the owner 11/7; other designs stay reachable for comparison.
        cardStyle = defaults.number("cardStyle").map(Int.init) ?? 4
        night = defaults.bool(forKey: "night")
        walking = defaults.string(forKey: "mode") == "walk"
        startExpanded = defaults.bool(forKey: "expanded")
        cardExpanded = startExpanded
        startPotholeTap = defaults.bool(forKey: "potholeTapped")
        // Lanes (2) chosen by the owner 11/7.
        turnStyle = defaults.number("turnStyle").map(Int.init) ?? 2
        // Junction (4) chosen by the owner 11/7.
        signStyle = defaults.number("signStyle").map(Int.init) ?? 4
        roadStyle = defaults.number("roadStyle").map(Int.init) ?? 1
        // All lanes (3) chosen by the owner 11/8.
        laneStyle = defaults.number("laneStyle").map(Int.init) ?? 3
        startReportMenu = defaults.bool(forKey: "reportMenu")
        // Glance (4) chosen by the owner 11/7 for the walking leg.
        walkStyle = defaults.number("walkStyle").map(Int.init) ?? 4
        if let ahead = defaults.number("turnAhead"), let turn = route.maneuvers.first {
            distance = max(0, turn.at - ahead)
        }
        // -turnPassed 30: start this far past the first turn (banner should be gone).
        if let past = defaults.number("turnPassed"), let turn = route.maneuvers.first {
            distance = min(route.length, turn.at + past)
        }
        // -signAhead 150 -signIndex 0|1: start this far before a ramp with a highway sign.
        let signs = route.maneuvers.filter { $0.sign != nil }
        if let ahead = defaults.number("signAhead"), !signs.isEmpty {
            let i = min(Int(defaults.number("signIndex") ?? 0), signs.count - 1)
            distance = max(0, signs[i].at - ahead)
        }
        // Reports other riders already made on this route (demo data; the real app would load
        // these from a shared server). Live trips start clean, at the start of the route.
        if live {
            distance = 0
            paused = false
        } else {
            potholes = [700, 1450].map { Pothole(coordinate: route.position(at: $0).0, at: $0, mine: false) }
        }
        cityClosures = route.closures
        // -demoClosures YES (previews): a city closure across the route a block ahead.
        if defaults.bool(forKey: "demoClosures") {
            let (c, h) = route.position(at: min(route.length, distance + 220))
            func off(_ m: Double, _ bearing: Double) -> CLLocationCoordinate2D {
                let r = (h + bearing) * .pi / 180
                return .init(latitude: c.latitude + m * cos(r) / 110_540,
                             longitude: c.longitude + m * sin(r) / (111_320 * cos(c.latitude * .pi / 180)))
            }
            cityClosures = [CityClosure(name: "Street fair", until: "", lines: [[off(60, 90), off(60, -90)], [off(40, 0), off(40, 180)]])]
        }
        // -previewTurns 2 (previews, tests): start looking at the 2nd turn ahead.
        if let n = defaults.number("previewTurns") { (0..<max(0, Int(n))).forEach { _ in previewNextTurn() } }
        // -demoReports YES (previews): a police and a road-closed marker just ahead.
        if defaults.bool(forKey: "demoReports") {
            // Other riders' reports (not yours: tapping one asks "Still there?").
            reports = [(ReportKind.police, 60.0), (.closure, 140.0)].map {
                RoadReport(kind: $0.0, coordinate: route.position(at: distance + $0.1).0, mine: false)
            }
        }
        publish(force: true)
    }

    /// The turn after the next one, for the banner's "then" row: shown once the next turn is
    /// close, like Apple Maps (owner, 12/6).
    var thenManeuver: Maneuver? {
        guard bannerClose, let next = bannerManeuver else { return nil }
        return route.maneuvers.first { $0.at > next.at + 1 }
    }

    /// The turns still ahead of the vehicle, nearest first (the arrival is the last one).
    var comingTurns: [Maneuver] { route.maneuvers.filter { $0.at > distance + 5 } }

    /// Swipe the card right → left: look at the next turn, then the one after it.
    func previewNextTurn() {
        let coming = comingTurns
        guard !coming.isEmpty else { return }
        if let shown = previewTurn, let i = coming.firstIndex(where: { $0.id == shown.id }) {
            guard i + 1 < coming.count else { return }     // already at the last one
            previewTurn = coming[i + 1]
        } else {
            followsVehicle = false
            previewTurn = coming[0]
        }
    }

    /// Swipe left → right: the turn before, and from the nearest one back to the drive.
    func previewPreviousTurn() {
        guard let shown = previewTurn else { return }
        let coming = comingTurns
        if let i = coming.firstIndex(where: { $0.id == shown.id }), i > 0 {
            previewTurn = coming[i - 1]
        } else {
            followsVehicle = true
        }
    }

    /// "2 of 6" for the turn being looked at.
    var previewPosition: (index: Int, of: Int)? {
        guard let shown = previewTurn else { return nil }
        let coming = comingTurns
        guard let i = coming.firstIndex(where: { $0.id == shown.id }) else { return nil }
        return (i + 1, coming.count)
    }

    /// Posted limit (mph) where the vehicle is, and its speed in mph (speed-limit sign).
    var speedLimitMPH: Int? { route.speedLimit(at: progress * route.length) }
    var speedMPH: Int { Int((currentSpeed * 2.23694).rounded()) }

    /// Live: posted limits for the current route arrived (SpeedLimits).
    func setSpeedLimits(_ changes: [(start: Double, mph: Int)], forRouteLength length: Double) {
        guard route.length == length, !changes.isEmpty else { return }
        var r = route
        r.limitChanges = changes
        route = r
    }

    /// -speedStyle 0…5: speed-limit sign design under the turn banner (0 = hidden).
    var speedStyle: Int { settings.number("speedStyle").map(Int.init) ?? 1 }

    /// Road the vehicle is on now, and its heading (for the current-road label).
    /// The road under the car; nil on an unnamed stretch (no "Road" placeholder, 12/6).
    var currentRoad: RoadSpec? { route.road(at: progress * route.length).flatMap { $0.name.isEmpty ? nil : $0 } }
    var compassHeading: String {
        let h = route.smoothedHeading(at: progress * route.length, window: 40)
        return ["N", "NE", "E", "SE", "S", "SW", "W", "NW"][Int((h + 22.5) / 45) % 8]
    }

    // MARK: Potholes

    @Published private(set) var potholes: [Pothole] = []

    /// One tap: drop a pothole where the bus is right now.
    func reportPothole() {
        let (coord, _) = route.position(at: distance)
        let p = Pothole(coordinate: coord, at: distance, mine: true)
        potholes.append(p)
        share(.pothole, at: coord, localID: p.id)
    }

    // MARK: Shared reports

    /// Live: send a report to every rider; remember the server's id so it can be taken back.
    private func share(_ kind: ReportKind, at c: CLLocationCoordinate2D, localID: UUID) {
        guard live else { return }
        Task { @MainActor [weak self] in
            guard let id = await SharedReports.post(kind, at: c), let self else { return }
            if let i = potholes.firstIndex(where: { $0.id == localID }) { potholes[i].serverID = id }
            if let i = reports.firstIndex(where: { $0.id == localID }) { reports[i].serverID = id }
        }
    }

    /// Fresh reports from other riders near the road ahead. Yours stay as you made them;
    /// theirs are replaced by the latest list (so ones taken down disappear). Potholes count
    /// only on this route (within 25 m of the line), where they can be warned about.
    func mergeShared(_ remote: [SharedReports.Remote]) {
        let myIDs = Set(potholes.compactMap { $0.mine ? $0.serverID : nil } + reports.compactMap { $0.mine ? $0.serverID : nil })
        let theirs = remote.filter { !myIDs.contains($0.id) }
        var newReports = reports.filter(\.mine)
        var newPotholes = potholes.filter(\.mine)
        for r in theirs {
            guard let kind = r.reportKind else { continue }
            if kind == .pothole {
                let at = route.distanceAlong(nearest: r.coordinate)
                guard route.position(at: at).0.distance(to: r.coordinate) <= 25 else { continue }
                newPotholes.append(Pothole(id: r.localID, coordinate: r.coordinate, at: at, mine: false, serverID: r.id))
            } else {
                newReports.append(RoadReport(id: r.localID, kind: kind, coordinate: r.coordinate, serverID: r.id, mine: false))
            }
        }
        if newReports.map(\.id) != reports.map(\.id) { reports = newReports }
        if newPotholes.map(\.id) != potholes.map(\.id) { potholes = newPotholes }
    }

    /// The marker the rider tapped (the ride screen asks "Still there?").
    @Published var question: ReportQuestion?

    func ask(about id: UUID) {
        if let r = reports.first(where: { $0.id == id }) {
            question = ReportQuestion(id: id, kind: r.kind, serverID: r.serverID, mine: r.mine)
        } else if let p = potholes.first(where: { $0.id == id }) {
            question = ReportQuestion(id: id, kind: .pothole, serverID: p.serverID, mine: p.mine)
        }
    }

    /// Still there: counts as a confirmation (restarts its clock for everyone). Not there:
    /// gone from this map now, and one vote toward taking it down for everyone (your own
    /// report comes down at once).
    func answer(_ q: ReportQuestion, stillThere: Bool) {
        question = nil
        if stillThere {
            let c = reports.first { $0.id == q.id }?.coordinate ?? potholes.first { $0.id == q.id }?.coordinate
            if live, let c { Task { _ = await SharedReports.post(q.kind, at: c) } }
            return
        }
        reports.removeAll { $0.id == q.id }
        potholes.removeAll { $0.id == q.id }
        if live, let id = q.serverID { Task { await SharedReports.gone(id) } }
    }

    /// Closest pothole still ahead on the route, if within `range` metres.
    func potholeAhead(within range: Double = 250) -> (Pothole, Double)? {
        let d = progress * route.length
        return potholes
            .map { ($0, $0.at - d) }
            .filter { $0.1 > 5 && $0.1 <= range }
            .min { $0.1 < $1.1 }
    }

    func advance(by dt: TimeInterval, now: Date = Date()) {
        lastAdvanceAt = now
        guard !paused, route.length > 0 else { return }
        if live {
            // Between GPS fixes, carry on at the GPS speed; ease toward each new fix so the
            // vehicle glides instead of jumping once a second.
            // Only coast while the last fix was on the route: off it, the vehicle must not keep
            // gliding down the planned road (seen 11/8 in a simulated drive).
            // With no fix for a while (a tunnel), slow the guess down and stop: in the Lincoln
            // Tunnel the car was drawn out the other end while the rider was still inside
            // (owner, 12/6). Behind is safer than ahead — the next fix moves it on.
            if !arrived, offRouteFixes == 0 {
                let quiet = lastGoodFix.map { now.timeIntervalSince($0) } ?? 0
                targetDistance = min(route.length, targetDistance + liveSpeed * Self.coastFactor(quiet) * dt)
            }
            distance += (targetDistance - distance) * (1 - exp(-dt / 0.5))
            if let stop, targetDistance >= stopAt - 30 { reachStop(stop) }
            endPreviewIfPassed()
            if !arrived, route.length - targetDistance < 20 { arrive() }
        } else {
            distance += speed * dt
            endPreviewIfPassed()
            if distance >= route.length { restart() }
        }
        // Refresh the published state every 0.25 s of *trip* time (not wall-clock), so a big
        // step (tests, a hitch) still updates banners, alerts and voice.
        sincePublish += dt
        if sincePublish >= 0.25 {
            sincePublish = 0
            publish(force: true)
        }
    }
    private var sincePublish: TimeInterval = 0
    private var lastAdvanceAt: Date?

    /// How much of the last GPS speed to keep going at, `quiet` seconds after the last good
    /// fix: all of it for 3 s (fixes come once a second), then down to nothing by 20 s.
    nonisolated static func coastFactor(_ quiet: TimeInterval) -> Double {
        quiet <= 3 ? 1 : max(0, 1 - (quiet - 3) / 17)
    }
    /// Fixes vaguer than this (a tunnel, an underpass) neither move the car nor count as
    /// leaving the route.
    nonisolated static let usableAccuracy: CLLocationAccuracy = 65
    /// Where the last good fix put the car: after a gap, a fix may pull it back to here.
    private var confirmedDistance: CLLocationDistance = 0

    /// The map's display link drives `advance` and stops while the app is in the background
    /// (screen locked, another app open). Live trips then catch up here from each GPS fix, so
    /// the turn, voice prompts and the Live Activity keep moving. A no-op while the display
    /// link is running (it advanced within the last half second).
    func advanceIfIdle(now: Date = Date()) {
        guard live, let last = lastAdvanceAt else { lastAdvanceAt = now; return }
        let idle = now.timeIntervalSince(last)
        guard idle > 0.5 else { return }
        let steps = min(50, Int((min(idle, 5) / 0.1).rounded(.up)))
        for _ in 0..<steps { advance(by: min(idle, 5) / Double(steps), now: now) }
    }

    /// Show something on the ride screen and give the warning haptic (reports made from Siri,
    /// Shortcuts and other places outside the screen).
    func announce(_ text: String) { announcement = Announcement(text: text) }

    func endRide() {
        if live { ended = true; return }
        walking = true
    }

    /// Live: a new GPS fix. Snaps it to the route, takes its speed, and flags leaving the route.
    func update(fix: CLLocation) {
        guard live, !arrived else { return }
        guard fix.horizontalAccuracy >= 0, fix.horizontalAccuracy <= Self.usableAccuracy else { return }
        if fix.speed >= 0 { liveSpeed = fix.speed }
        let tolerance = max(35, fix.horizontalAccuracy * 1.5)
        // Only accept a point on the route we could actually have driven to since the last good
        // fix: a nearby stretch of the same route (Riverside Drive beside the parkway) must not
        // pull the vehicle down the road, in the search window or beyond it.
        let since = lastGoodFix.map { fix.timestamp.timeIntervalSince($0) } ?? .infinity
        let reach = 200 + max(liveSpeed, 15) * since * 1.5
        // Behind the guess is fine back to the last good fix: a guess that ran ahead in a
        // tunnel must not turn the real position into "off the route" (owner, 12/6: it
        // rerouted every 15 s after the Lincoln Tunnel).
        let floor = min(targetDistance, confirmedDistance) - 50
        func plausible(_ c: (distance: CLLocationDistance, offBy: Double)) -> Bool {
            c.offBy <= tolerance && c.distance >= floor && c.distance - confirmedDistance <= reach
        }
        var snap = route.snap(fix.coordinate, near: targetDistance)
        if !plausible(snap) {
            // A gap in fixes (tunnel, first fix after Start) can put us past the search window.
            snap = route.snap(fix.coordinate, near: targetDistance, behind: .infinity, ahead: .infinity)
        }
        if !plausible(snap) {
            offRouteFixes += 1
            if offRouteFixes >= 3, !offRoute { offRoute = true }
        } else {
            offRouteFixes = 0
            targetDistance = snap.distance
            confirmedDistance = snap.distance
            lastGoodFix = fix.timestamp
        }
    }

    /// The turn being looked at has gone by: back to the drive.
    private func endPreviewIfPassed() {
        if let shown = previewTurn, shown.at <= distance + 5 { followsVehicle = true }
    }

    /// Live: swap in a fresh route from where the rider is now (after leaving the route).
    func reroute(_ newRoute: Route) {
        if previewTurn != nil { followsVehicle = true }       // its turns are the old route's
        route = newRoute
        distance = 0
        targetDistance = 0
        confirmedDistance = 0
        offRouteFixes = 0
        lastGoodFix = nil
        offRoute = false
        wantsDetour = false
        bannerManeuver = nil
        promptedID = nil; bannerClose = false   // maneuver ids start over with a new route
        // Distances along the old line no longer apply; the next shared fetch puts other
        // riders' potholes back on the new route.
        potholes = potholes.filter(\.mine).map {
            Pothole(id: $0.id, coordinate: $0.coordinate, at: newRoute.distanceAlong(nearest: $0.coordinate), mine: true, serverID: $0.serverID)
        }.filter { newRoute.position(at: $0.at).0.distance(to: $0.coordinate) <= 25 }
        if !newRoute.closures.isEmpty || !live { cityClosures = newRoute.closures }
        placeNextStop(after: 0)
        publish(force: true)
    }

    /// Where the next stop is along the current route, looking only ahead of `distance`.
    private func placeNextStop(after distance: CLLocationDistance) {
        guard let stop else { stopAt = 0; return }
        stopAt = route.snap(stop.coordinate, near: distance, behind: 0, ahead: .infinity).distance
    }

    /// Live: the rider added a stop, after the ones already on the trip; `newRoute` goes via all of them.
    func addStop(_ stop: TripStop, route newRoute: Route) {
        stops.append(stop)
        reroute(newRoute)
        let text = "Stop added: \(stop.name)"
        announcement = Announcement(text: text)
        if settings.voiceGuidance { say(VoiceCues.line("Stop added")) }
    }

    /// Live: the rider took a stop off the trip; `newRoute` skips it.
    func removeStop(_ stop: TripStop, route newRoute: Route) {
        stops.removeAll { $0 == stop }
        reroute(newRoute)
        announcement = Announcement(text: "Stop removed: \(stop.name)")
    }

    /// Live: the car got to the stop; carry on to the next one, or to the destination.
    private func reachStop(_ stop: TripStop) {
        stops.removeFirst()
        placeNextStop(after: targetDistance)
        let text = "Arrived at \(stop.name). Continuing to \(self.stop?.name ?? route.destination)"
        announcement = Announcement(text: text)
        if settings.voiceGuidance { say(VoiceCues.line("Arrived at your stop. Continuing to your destination")) }
    }

    /// Live: fresh closures from a route check (drawn even when the route stays the same).
    func updateClosures(_ closures: [CityClosure]) {
        if closures != cityClosures { cityClosures = closures }
    }

    /// Live: a closure is coming up on this route (or the rider reported one): switch to a
    /// route around it, show and say it.
    func detour(_ newRoute: Route, around closure: CityClosure?) {
        reroute(newRoute)
        let text = closure.map { "Road closed ahead for \($0.name). Rerouting" } ?? "Rerouting around the closed road"
        announcement = Announcement(text: text)
        if settings.voiceGuidance { say(VoiceCues.line(closure == nil ? text : "Road closed ahead. Rerouting")) }
    }

    /// Live: the detour request found nothing better; stop asking.
    func detourFailed() { wantsDetour = false }

    /// Live: a clearly faster route came up mid-drive (FasterRoute): switch, show and say it.
    func switchToFaster(_ newRoute: Route, saves: TimeInterval) {
        reroute(newRoute)
        let mins = max(1, Int((saves / 60).rounded()))
        let text = "Faster route found. Saves \(mins) minute\(mins == 1 ? "" : "s")"
        announcement = Announcement(text: text)
        if settings.voiceGuidance { say(VoiceCues.line(text)) }
    }

    private func arrive() {
        arrived = true
        targetDistance = route.length
        let text = "You have arrived at \(route.destination)"
        announcement = Announcement(text: text)
        if settings.voiceGuidance { speak(VoiceCues.line(text)) }
    }

    /// The coming turn is always on screen, like Apple Maps (owner, 12/6: "I don't see the turn
    /// directions" — stopped at a light, the speed-based window had hidden it). The voice says
    /// it, and the banner adds its lanes or green sign (`bannerClose`), when the maneuver comes
    /// within its time window at the current speed (owner, 11/7), and stays close until passed.
    private func updateBanner() {
        guard let next = nextManeuver else {
            if bannerManeuver != nil { bannerManeuver = nil }
            if bannerClose { bannerClose = false }
            return
        }
        if bannerManeuver?.id != next.id {
            bannerManeuver = next
            if bannerClose { bannerClose = false }
        }
        let remaining = next.at - distance
        if promptedID == next.id {                              // close: keep until passed
            // Banner came up early (highway speed): say it again close to the turn.
            if remindedID != next.id, firstPromptAt - remaining > 0, firstPromptAt > Self.reminderWindow(speed: currentSpeed) * 2,
               remaining <= Self.reminderWindow(speed: currentSpeed) {
                remindedID = next.id
                if settings.voiceGuidance { say(VoiceCues.turn(remaining: remaining, instruction: next.instruction)) }
            }
            return
        }
        guard remaining <= Self.bannerWindow(for: next, speed: currentSpeed) else { return }
        // Voice guidance: say the turn once, as it comes close; lanes and sign show from here.
        promptedID = next.id
        bannerClose = true
        firstPromptAt = remaining
        if settings.voiceGuidance { say(VoiceCues.turn(remaining: remaining, instruction: next.instruction)) }
    }
    /// The banner's maneuver is within its time window: lanes or the green sign show.
    @Published private(set) var bannerClose = false
    private var promptedID: Int?

    private func say(_ line: VoiceLine) {
        guard !walking, !paused else { return }   // no speech in paused previews/tests
        speak(line)
    }

    /// Spoken "Pothole ahead" once per pothole, when its alert comes up (if potholes are shown).
    private func announcePotholes() {
        guard settings.showPotholes, let (p, _) = potholeAhead(), !spokenPotholes.contains(p.id) else { return }
        spokenPotholes.insert(p.id)
        if settings.voiceGuidance { say(VoiceCues.line("Pothole ahead")) }
    }

    /// Stop alert (settings): "At my stop" fires within 120 m of the last stop; "N stops
    /// before" fires when N stops are left including yours. Once per trip, spoken + on screen.
    private func checkStopAlert() {
        guard !live, !stopAlertFired, !walking, route.stops.count > 1 else { return }
        let setting = settings.stopAlertSetting
        guard setting != "Off" else { return }
        let dest = route.stops.count - 1
        let left = dest - min(nextStop, dest) + 1          // stops still to come, incl. yours
        let toEnd = route.length - distance
        let text: String?
        switch setting {
        case "At my stop": text = toEnd <= 120 ? "Arriving at your stop, \(route.destination)" : nil
        case "2 stops before": text = left <= 2 && toEnd > 0 ? "2 stops to go. Your stop is \(route.destination)" : nil
        default: text = left <= 1 && toEnd > 0 ? "Your stop is next: \(route.destination)" : nil
        }
        guard let text, route.kind == .bus || setting == "At my stop" else { return }
        stopAlertFired = true
        announcement = Announcement(text: text)
        if settings.voiceGuidance { say(VoiceCues.line(text)) }
    }

    /// Police / Accident / Road closed: drop a marker at the vehicle's spot. Road closed, live:
    /// remember the road just ahead (where the barrier is, not where the car stands, so the new
    /// route can still leave from here) and ask for a way around it.
    func report(_ kind: ReportKind) {
        let (coord, _) = route.position(at: distance)
        let r = RoadReport(kind: kind, coordinate: coord)
        reports.append(r)
        share(kind, at: coord, localID: r.id)
        guard kind == .closure, live else { return }
        avoid = Array((avoid + [route.position(at: min(route.length, distance + Self.closedAhead)).0]).suffix(Router.maxAvoid))
        wantsDetour = true
    }
    /// Metres past the car where a reported closure is assumed to start.
    static let closedAhead: CLLocationDistance = 40

    /// End the walking leg (walking screen's End): back to the start of the ride.
    func endWalk() {
        walking = false
        restart()
    }

    /// Text for "Share trip progress".
    var shareText: String {
        let arrive = Date().addingTimeInterval(Double(minutesLeft) * 60).formatted(date: .omitted, time: .shortened)
        let what = route.kind == .bus ? "on the \(route.line)" : "driving"
        return "I'm \(what) to \(route.destination), about \(TripTime.text(minutesLeft)) away (arriving around \(arrive)). Shared from Velo Maps."
    }

    /// Switch demo route (settings): start over at the beginning with fresh demo reports.
    func useRoute(_ newRoute: Route) {
        route = newRoute
        bannerManeuver = nil   // maneuver ids restart per route
        promptedID = nil; bannerClose = false   // maneuver ids start over with a new route
        stopAlertFired = false
        spokenPotholes = []
        reports = []
        distance = 0
        startedAt = Date()
        potholes = [700, 1450].map { Pothole(coordinate: newRoute.position(at: $0).0, at: $0, mine: false) }
        publish(force: true)
    }

    func restart() {
        distance = 0
        bannerManeuver = nil
        promptedID = nil; bannerClose = false   // maneuver ids start over with a new route
        stopAlertFired = false
        spokenPotholes = []
        startedAt = Date()
        publish(force: true)
    }

    private func publish(force: Bool) {
        let now = Date()
        guard force || now.timeIntervalSince(lastPublish) > 0.25 else { return }
        lastPublish = now
        let next = route.nextStopIndex(at: distance)
        if next != nextStop { nextStop = next }
        // Real buses average ~3–4 m/s in Manhattan including stops; use that for the ETA, not the demo speed.
        let remaining = max(0, route.length - distance)
        let seconds = route.duration.map { $0 * remaining / max(route.length, 1) } ?? remaining / route.etaSpeed
        let mins = Int((seconds / 60).rounded(.up))
        if mins != minutesLeft { minutesLeft = mins }
        elapsed = now.timeIntervalSince(startedAt)
        progress = route.length > 0 ? distance / route.length : 0
        updateBanner()
        announcePotholes()
        checkStopAlert()
    }
}

extension UserDefaults {
    /// Launch arguments (-progress 0.25) land in UserDefaults as strings, while values set in
    /// code are numbers; accept both.
    func number(_ key: String) -> Double? {
        switch object(forKey: key) {
        case let n as NSNumber: return n.doubleValue
        case let s as String: return Double(s)
        default: return nil
        }
    }
}

/// A stop on the way to the destination (Add Stop).
struct TripStop: Equatable {
    let name: String
    let coordinate: CLLocationCoordinate2D

    static func == (a: TripStop, b: TripStop) -> Bool {
        a.name == b.name && a.coordinate.latitude == b.coordinate.latitude && a.coordinate.longitude == b.coordinate.longitude
    }
}
