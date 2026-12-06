import SwiftUI
import MapKit

/// App state: the live trip (or the scripted demo for tests/previews) and the phone's location.
@MainActor
final class AppModel: ObservableObject {
    /// The one model: the app's scene and the App Intents (Siri, Shortcuts) share it.
    static let shared = AppModel()
    let location = LocationService()
    let walk = Walk()
    let places = PlacesStore()
    /// Which way the car faces when a trip starts parked (owner, 12/2).
    let startDirection = StartDirectionService()
    @Published var trip: Trip?
    /// `-demo bus|drive`: the scripted demo ride (UI tests, previews). Riders never see it.
    let isDemo: Bool
    private var lastReroute = Date.distantPast
    private var lastFasterCheck = Date()
    private var checkingFaster = false
    private var fasterSwitches = 0
    /// New York City street closures on now, drawn as yellow lines on the map before a trip
    /// (owner, 11/28). From our server every 15 minutes while the phone is near the city.
    @Published var cityClosures: [CityClosure] = []
    private var closuresFetched = Date.distantPast
    private var fetchingClosures = false
    static let closuresEvery: TimeInterval = 15 * 60
    /// The trip's Live Activity (Lock Screen, Dynamic Island).
    let liveActivity = NavActivityController()
    /// A widget or Control Center link asked for search: Home opens it, or Add Stop's search
    /// while driving.
    @Published var searchRequested = false
    /// Something for Home to show (a widget link to a place that was removed, a failed route).
    @Published var homeMessage: String?
    /// Siri, Shortcuts or the widget is finding a route to this place.
    @Published var pendingNavigation: String?
    /// Share ETA from Siri or Shortcuts (the share sheet, or a message to someone).
    @Published var shareRequest: ShareRequest?

    func refreshClosures(near c: CLLocationCoordinate2D?) async {
        guard let c, !fetchingClosures, Date().timeIntervalSince(closuresFetched) >= Self.closuresEvery else { return }
        if UserDefaults.standard.bool(forKey: "demoClosures") {
            cityClosures = ClosureCheck.demo(near: c)
            closuresFetched = Date()
            return
        }
        guard Router.serverEnabled, ClosureCheck.nearNYC(c) else { return }
        fetchingClosures = true
        defer { fetchingClosures = false }
        if let list = try? await Router.cityClosures() {      // on failure, again next minute
            cityClosures = list
            closuresFetched = Date()
        }
    }

    init() {
        isDemo = UserDefaults.standard.string(forKey: "demo") != nil
        if isDemo { trip = Trip(defaults: .standard) }
        places.onChange = { [weak self] in self?.placesChanged() }
        SearchRequests.handler = { [weak self] in self?.searchRequested = true }
        // The phone's attitude while the app is in use, and through a trip in the background
        // (the mount is learned while driving); stopped otherwise.
        if !isDemo {
            let center = NotificationCenter.default
            center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.startDirection.start() }
            }
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if self?.trip == nil { self?.startDirection.stop() } }
            }
        }
        // Housekeeping that talks to other processes (ActivityKit, WidgetKit, Siri) waits until
        // the first frame is up: done in init it slowed launch by ~0.2 s on the iOS 27 sim.
        let demoActivity = trip != nil && UserDefaults.standard.bool(forKey: "demoLiveActivity")
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard let self else { return }
            if !liveActivity.isRunning { NavActivityController.endStale() }   // left by a closed app
            placesChanged()
            // -demoLiveActivity YES (previews, manual checks): the demo ride's Live Activity too.
            if demoActivity, let trip { liveActivity.start(for: trip) }
        }
        // -autoStart "lat,lon,Name" (dev/QA only): route there from the first fix and start,
        // so a simulated GPS drive (simctl location) can be recorded without typing.
        if let s = UserDefaults.standard.string(forKey: "autoStart") {
            let p = s.split(separator: ",", maxSplits: 2).map(String.init)
            if p.count == 3, let lat = Double(p[0]), let lon = Double(p[1]) {
                autoStart = (CLLocationCoordinate2D(latitude: lat, longitude: lon), p[2])
            }
        }
    }
    private var autoStart: (CLLocationCoordinate2D, String)?

    private func startIfAsked(from fix: CLLocation) {
        guard let (to, name) = autoStart else { return }
        autoStart = nil
        Task {
            if let r = try? await Router.drive(from: fix, to: to, name: name, departure: startDirection.departure(at: fix)) { start(r) }
        }
    }

    func start(_ route: Route, icon: String? = nil, tint: UIColor? = nil) {
        location.setNavigating(true)
        let trip = Trip(route: route, live: true)
        if let icon { trip.destinationIcon = icon }
        if let tint { trip.destinationTint = tint }
        self.trip = trip
        lastFasterCheck = Date()
        fasterSwitches = 0
        if let fix = location.fix { trip.update(fix: fix) }
        loadLimits(for: trip)
        liveActivity.start(for: trip)
        refreshSharedReports(trip, force: true)
    }

    /// On the route, every 1–3 minutes (FasterRoute.Policy, by distance left): ask for
    /// live-traffic routes from here and switch if one is clearly faster. Only with live traffic
    /// (the no-traffic fallbacks never change their answer mid-drive), never within 150 m of a
    /// turn, never in the last few hundred metres, at most 1–2 faster switches a trip. The first
    /// check is a full interval after Start, so a route is never swapped in its first minute.
    /// The same answer brings New York City's street closures near the trip (owner, 11/28: the
    /// parade should reroute people): one that has come up ahead on this route — a parade that
    /// started since Start — switches to the fastest route around it, whatever the time saved.
    private func checkForFasterRoute(_ trip: Trip, from fix: CLLocation) {
        let policy = FasterRoute.Policy.forRemaining(trip.route.length - trip.distance)
        guard Router.serverEnabled, !trip.offRoute, !trip.wantsDetour, !checkingFaster, clearOfManeuver(trip),
              Date().timeIntervalSince(lastFasterCheck) >= policy.checkEvery,
              trip.route.length - trip.distance > policy.minRemaining else { return }
        lastFasterCheck = Date()
        checkingFaster = true
        let dest = trip.route.stops[trip.route.stops.count - 1].coordinate
        let name = trip.route.destination
        Task {
            defer { checkingFaster = false }
            guard let all = try? await Router.routes(from: fix.coordinate, to: dest, name: name,
                                                     moving: Router.Moving(fix), avoid: trip.avoid,
                                                     via: trip.stops.map(\.coordinate), timeout: FasterRoute.timeout,
                                                     enrich: false),
                  self.trip === trip, !trip.offRoute, clearOfManeuver(trip), let best = all.first
            else { return }
            trip.updateClosures(best.closures)
            if let closed = ClosureCheck.ahead(on: trip.route, from: trip.distance, in: best.closures),
               ClosureCheck.ahead(on: best, from: 0, in: best.closures) == nil {
                let around = await Router.matched(best, name: name, timeout: FasterRoute.timeout) ?? best
                guard self.trip === trip else { return }
                trip.detour(around, around: closed)
                loadLimits(for: trip)
                return
            }
            // Only traffic-aware times are compared (Apple's): our router's have no traffic.
            let candidates = all.filter(\.trafficAware)
            guard fasterSwitches < policy.maxSwitches,
                  let (route, saves) = FasterRoute.pick(current: trip.route, at: trip.distance, candidates: candidates)
            else { return }
            let switchTo = await Router.matched(route, name: name, timeout: FasterRoute.timeout) ?? route
            guard self.trip === trip, !trip.offRoute, clearOfManeuver(trip) else { return }
            fasterSwitches += 1
            trip.switchToFaster(switchTo, saves: saves)
            loadLimits(for: trip)
        }
    }

    /// Add Stop (owner, 11/28, like Apple Maps): a route from here via the trip's stops and
    /// then `stop` to the destination. Adding a stop adds one (owner, 12/2); it used to replace
    /// the last. nil when done, else what went wrong (shown in the Add Stop sheet).
    func addStop(_ stop: TripStop) async -> String? {
        guard let trip else { return "No trip under way" }
        guard trip.live else { return "Stops can be added on a real drive" }
        guard !trip.stops.contains(stop) else { return "That stop is already on this trip" }
        guard trip.stops.count < Router.maxStops else { return "A trip can have \(Router.maxStops) stops" }
        return await restop(trip, to: trip.stops + [stop], failing: "Couldn't add the stop") { trip.addStop(stop, route: $0) }
    }

    /// Takes a stop off the trip and routes without it. nil when done, else what went wrong.
    func removeStop(_ stop: TripStop) async -> String? {
        guard let trip else { return "No trip under way" }
        return await restop(trip, to: trip.stops.filter { $0 != stop }, failing: "Couldn't remove the stop") {
            trip.removeStop(stop, route: $0)
        }
    }

    /// A fresh route from here via `stops`, handed to `apply`.
    private func restop(_ trip: Trip, to stops: [TripStop], failing: String, apply: (Route) -> Void) async -> String? {
        guard let fix = location.fix else { return "Waiting for your location…" }
        let dest = trip.route.stops[trip.route.stops.count - 1].coordinate
        do {
            let r = try await Router.drive(from: fix.coordinate, to: dest, name: trip.route.destination,
                                           moving: Router.Moving(fix), avoid: trip.avoid, via: stops.map(\.coordinate))
            guard self.trip === trip else { return nil }
            lastReroute = Date()
            lastFasterCheck = Date()
            apply(r)
            loadLimits(for: trip)
            return nil
        } catch {
            return "\(failing): \(error.localizedDescription)"
        }
    }

    private func clearOfManeuver(_ trip: Trip) -> Bool {
        guard let m = trip.bannerManeuver else { return true }
        return m.at - trip.distance > FasterRoute.clearOfManeuver
    }

    /// One Overpass request per route for posted speed limits (sign hidden until then).
    private func loadLimits(for trip: Trip) {
        let route = trip.route
        Task {
            let changes = await SpeedLimits.lookup(route)
            trip.setSpeedLimits(changes, forRouteLength: route.length)
        }
    }

    /// Other riders' reports on the road ahead: at Start, then every couple of minutes
    /// (SharedReports.refreshEvery), and right after a reroute (new road, new reports).
    private func refreshSharedReports(_ trip: Trip, force: Bool = false) {
        guard SharedReports.enabled, !fetchingReports,
              force || Date().timeIntervalSince(lastReportsFetch) >= SharedReports.refreshEvery else { return }
        let ahead = trip.route.points(from: trip.distance, metres: 40_000)
        guard let box = SharedReports.box(around: ahead) else { return }
        lastReportsFetch = Date()
        fetchingReports = true
        Task {
            defer { fetchingReports = false }
            if let remote = await SharedReports.fetch(box: box), self.trip === trip { trip.mergeShared(remote) }
        }
    }
    private var lastReportsFetch = Date.distantPast
    private var fetchingReports = false

    func end() {
        location.setNavigating(false)
        liveActivity.end()
        trip = nil
    }

    /// Feed each GPS fix to the trip; reroute (at most every 15 s) after leaving the route, and
    /// right away (at most every 5 s) after the rider reports the road ahead closed.
    func handle(_ fix: CLLocation) {
        startDirection.observe(fix, driving: trip?.live == true)
        startIfAsked(from: fix)
        guard let trip, trip.live else { return }
        trip.update(fix: fix)
        trip.advanceIfIdle()            // screen locked: no display link moving the trip
        if trip.wantsDetour, !rerouting, Date().timeIntervalSince(lastReroute) > 5 {
            reroute(trip, from: fix, detour: true)
            return
        }
        checkForFasterRoute(trip, from: fix)
        refreshSharedReports(trip)
        guard trip.offRoute, !rerouting, Date().timeIntervalSince(lastReroute) > 15 else { return }
        reroute(trip, from: fix, detour: false)
    }
    private var rerouting = false

    private func reroute(_ trip: Trip, from fix: CLLocation, detour: Bool) {
        lastReroute = Date()
        lastFasterCheck = Date()
        rerouting = true
        let dest = trip.route.stops[trip.route.stops.count - 1].coordinate
        let name = trip.route.destination
        Task {
            defer { rerouting = false }
            let r = try? await Router.drive(from: fix.coordinate, to: dest, name: name, moving: Router.Moving(fix),
                                            avoid: trip.avoid, via: trip.stops.map(\.coordinate))
            guard self.trip === trip else { return }
            // A fallback router (no traffic server) can't avoid the reported spot: don't claim a
            // detour that drives straight back into it.
            guard let r, !(detour && trip.avoid.last.map { ClosureCheck.passes(r, $0) } == true)
            else { if detour { trip.detourFailed() }; return }
            if detour { trip.detour(r, around: nil) } else { trip.reroute(r) }
            refreshSharedReports(trip, force: true)
            loadLimits(for: trip)
        }
    }
}

/// "Where to?" in an Apple Maps-style sheet (owner, 11/9): the map at your real location, and a
/// sheet that rests at three heights — search only, Places + Recents, full. Places are Home,
/// Work and saved spots with Apple's drive time; Recents are where you searched. Map buttons:
/// Map Modes (Explore / Driving / Satellite + Traffic), 3D/2D, and back to your location.
struct HomeView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var location: LocationService
    @ObservedObject var places: PlacesStore
    @StateObject private var search = PlaceSearch()
    @State private var camera: MapCameraPosition = .automatic
    @State private var query = ""
    @State private var preview: Route?
    /// The other ways to go, drawn light red with their times; tap one to pick it (owner, 12/6).
    @State private var alternates: [Route] = []
    /// The destination's kind, hours, phone and website for the preview card (owner, 12/6).
    @State private var previewInfo: PlaceInfo?
    @State private var routing = false
    @State private var error: String?
    @State private var detent: PresentationDetent = HomeView.half
    @State private var showSheet = true
    @State private var showModes = false
    @State private var picking: SavedPlace.Kind?
    @State private var etas: [UUID: Int] = [:]
    /// The home map opens flat, like Apple Maps (owner, 11/28: "This should start in 2d").
    @State private var pitched = false
    /// Which way is up on the home map, degrees from north (the beam turns against it).
    @State private var mapHeading: Double = 0
    @State private var category: PlaceCategory?
    @State private var categoryResults: [NearbyPlace] = []
    @State private var showRecents = false
    /// Mirrors the search field's focus (SearchField owns the @FocusState: one declared here,
    /// outside the sheet, never turned true — the search screen never showed, 11/9).
    @State private var searching = false
    @AppStorage(SettingKey.mapMode) private var mapMode = MapMode.explore.rawValue
    @AppStorage(SettingKey.traffic) private var traffic = false

    /// Smallest sheet: just the search field, the same margin on every side (owner, 12/2: "more
    /// clean and flush"; at 96 pt the field sat low and the top of "Places" peeked out under it).
    static let peekHeight: CGFloat = 46 + 2 * peekMargin
    static let peekMargin: CGFloat = 12
    static let peek = PresentationDetent.height(peekHeight)
    /// The chosen route dark red, the others light red (owner, 12/6).
    static let chosenRed = Color(red: 0.72, green: 0.06, blue: 0.10)
    static let altRed = Color(red: 0.95, green: 0.50, blue: 0.52)
    static let half = PresentationDetent.fraction(0.45)

    init(model: AppModel) {
        self.model = model
        self.location = model.location
        self.places = model.places
    }

    private var mode: MapMode { MapMode(rawValue: mapMode) ?? .explore }

    private var mapStyle: MapStyle {
        switch mode {
        case .explore: .standard(elevation: .realistic, pointsOfInterest: .all, showsTraffic: traffic)
        case .driving: .standard(elevation: .realistic, emphasis: .muted, pointsOfInterest: .excludingAll, showsTraffic: true)
        case .satellite: .hybrid(elevation: .realistic, pointsOfInterest: .all, showsTraffic: traffic)
        }
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Map(position: $camera) {
                if let fix = location.fix {
                    Annotation("You", coordinate: fix.coordinate) {
                        // The Beam (owner's pick, 12/2): its cone points where the phone does,
                        // whichever way the map is turned. `-dotStyle` shows the other looks.
                        YouDot(style: HomeStyle.dot, facing: location.heading.map { $0 - mapHeading })
                    }
                }
                // Every NYC street closure on now, and the ones the route goes around: yellow.
                ForEach(Array(shownClosures.flatMap(\.lines).enumerated()), id: \.offset) { _, line in
                    MapPolyline(coordinates: line).stroke(Color(uiColor: ClosureCheck.edge), lineWidth: 8)
                    MapPolyline(coordinates: line).stroke(Color(uiColor: ClosureCheck.yellow), lineWidth: 5)
                }
                if let preview {
                    // Alternatives under the chosen route: light red, each with its time to tap.
                    ForEach(Array(alternates.enumerated()), id: \.offset) { _, alt in
                        MapPolyline(coordinates: alt.points).stroke(Self.altRed, lineWidth: 6)
                        Annotation("", coordinate: alt.position(at: alt.length * 0.5).0) {
                            Button { pick(alt) } label: {
                                Text(TripTime.text(Int(((alt.duration ?? alt.length / alt.etaSpeed) / 60).rounded(.up))))
                                    .scaledFont(13, .bold).foregroundStyle(.white)
                                    .padding(.horizontal, 10).padding(.vertical, 5)
                                    .background(Self.altRed, in: Capsule())
                                    .overlay(Capsule().stroke(.white.opacity(0.9), lineWidth: 1.5))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Other route, \(TripTime.text(Int(((alt.duration ?? alt.length / alt.etaSpeed) / 60).rounded(.up))))")
                            .accessibilityIdentifier("alternate-route")
                        }
                    }
                    MapPolyline(coordinates: preview.points).stroke(Self.chosenRed, lineWidth: 7)
                    Marker(preview.destination, systemImage: previewInfo?.icon ?? "mappin",
                           coordinate: preview.points[preview.points.count - 1])
                        .tint(previewInfo?.tint ?? Color.tripRed(.light))
                } else if category != nil {
                    ForEach(categoryResults) { p in
                        Marker(p.name, systemImage: p.icon, coordinate: p.coordinate).tint(category?.color ?? .red)
                    }
                } else {
                    ForEach(places.row) { p in
                        Marker(p.kind == .home ? "Home" : p.kind == .work ? "Work" : p.name,
                               systemImage: icon(for: p), coordinate: p.coordinate).tint(tint(for: p))
                    }
                }
            }
            .mapStyle(mapStyle)
            .mapControls { MapCompass(); MapScaleView() }
            .onMapCameraChange(frequency: .continuous) { context in
                // Only when it really turned: this fires on every pan and zoom too.
                if abs(context.camera.heading - mapHeading) > 0.5 { mapHeading = context.camera.heading }
            }
            // The sheet covers the bottom of the map: tell the map, so "centre" means the middle
            // of what's left showing and the blue dot sits there, like Apple Maps (owner, 11/30).
            .safeAreaPadding(.bottom, mapBottomPadding(detent))
            .ignoresSafeArea()
            // Full screen; safeAreaInsets here are the ones it ignores (the status bar on top).
            // The proxy's size stops at the safe area even here; add the insets back so this
            // is the whole screen the map covers (12/2: 778 pt, not 874, put the sheet maths off).
            .onGeometryChange(for: CGSize.self) { g in
                CGSize(width: g.size.width + g.safeAreaInsets.leading + g.safeAreaInsets.trailing,
                       height: g.size.height + g.safeAreaInsets.top + g.safeAreaInsets.bottom)
            } action: { mapSize = $0 }
            .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { topInset = $0 }

            mapButtons.padding(.trailing, 12).padding(.top, 6)
        }
        .sheet(isPresented: $showSheet) {
            sheet
                .dynamicTypeSize(...maxTextSize)   // sheets don't reliably inherit the app's cap
                .presentationDetents([Self.peek, Self.half, .large], selection: $detent)
                .presentationBackgroundInteraction(.enabled(upThrough: Self.half))
                // The grabber sat between the sheet's edge and the field; at the smallest size
                // the sheet is only the field (it still drags up).
                .presentationDragIndicator(sheetShown > Self.peekHeight + 24 ? .visible : .hidden)
                .interactiveDismissDisabled()
                .sheet(isPresented: $showModes) {
                    MapModesSheet(mode: $mapMode, traffic: $traffic)
                        .dynamicTypeSize(...maxTextSize)
                        .presentationDetents([.height(560), .large])
                }
                .sheet(isPresented: $showRecents) {
                    RecentsListView(places: places) { r in Task { await route(to: r) } }
                        .dynamicTypeSize(...maxTextSize)
                        .presentationDetents([.large])
                }
        }
        .onAppear { location.start() }
        .onChange(of: location.fix, initial: true) { _, fix in
            guard let fix else { return }
            Task { await model.refreshClosures(near: fix.coordinate) }
            // Search near the rider (a same-named place 2,900 mi away was picked on 11/8).
            search.region = MKCoordinateRegion(center: fix.coordinate, latitudinalMeters: 40_000, longitudinalMeters: 40_000)
            guard preview == nil, !moved else { return }
            moved = true
            recenter(fix.coordinate)
            // -previewTo "lat,lon,Name" (screenshots, QA): open the route preview there.
            if let s = UserDefaults.standard.string(forKey: "previewTo") {
                let p = s.split(separator: ",", maxSplits: 2).map(String.init)
                if p.count == 3, let lat = Double(p[0]), let lon = Double(p[1]) {
                    Task { await route(to: SavedPlace(kind: .recent, name: p[2], subtitle: "",
                                                      coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon))) }
                }
            }
        }
        .onChange(of: query) { _, q in search.query = q }
        // The widget's "Where to?" and the Control Center control (velomaps://search).
        .onChange(of: model.searchRequested, initial: true) { _, on in
            guard on else { return }
            model.searchRequested = false
            preview = nil
            alternates = []
            previewInfo = nil
            cancelSearch()
            searching = true
            withAnimation { detent = .large }
        }
        .onChange(of: model.homeMessage, initial: true) { _, message in
            guard let message else { return }
            model.homeMessage = nil
            error = message
        }
        // Sheet moved between heights: keep the whole route in what's left of the map.
        .onChange(of: detent) { _, d in
            if let preview, d != .large { frame(preview.points, detent: d) }
        }
        .onChange(of: searching) { _, on in if on { withAnimation { detent = .large } } }
        .task(id: etaKey) { await loadETAs() }
        .task {
            while !Task.isCancelled {         // refetches only every 15 min (AppModel)
                await model.refreshClosures(near: location.fix?.coordinate)
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }
    @State private var moved = false
    /// The map's size on screen and its top safe-area inset (status bar), for framing.
    @State private var mapSize: CGSize = .zero
    @State private var topInset: CGFloat = 0

    /// Height of the sheet at `detent` on this screen.
    private func sheetHeight(_ d: PresentationDetent) -> CGFloat {
        d == Self.peek ? peekCovers : d == Self.half ? mapSize.height * 0.45 : mapSize.height
    }

    /// How much of the map the smallest sheet hides. iOS floats it above the bottom edge, so
    /// it covers more than its own height: measured when it settles there (else a guess).
    private var peekCovers: CGFloat { measuredPeek ?? Self.peekHeight + 28 }
    @State private var measuredPeek: CGFloat?
    /// How tall the sheet is on screen right now (live while it's dragged).
    @State private var sheetShown: CGFloat = 0

    /// The bottom of the map the sheet hides, given to the map as safe area so its centre is
    /// the middle of what's showing. The full-screen sheet counts as half: nothing shows then.
    private func mapBottomPadding(_ d: PresentationDetent) -> CGFloat {
        sheetHeight(d == .large ? Self.half : d)
    }

    /// Fit `points` into the map left showing above the sheet and below the status bar, clear
    /// of the map buttons, with Apple Maps' gentle camera move (owner, 11/28: "never being cut
    /// off by the sheet"). The map already keeps a `.rect` inside its safe area (which ends at
    /// the sheet), so the rect is sized for that area — sizing it for the whole screen as well
    /// counted the sheet twice and shrank the route into the top third (11/30).
    private func frame(_ points: [CLLocationCoordinate2D], detent d: PresentationDetent) {
        let pad = mapBottomPadding(detent)          // the safe area the map has right now
        let area = CGSize(width: mapSize.width, height: mapSize.height - pad)
        guard mapSize.width > 0, let rect = MapFraming.rect(
            fitting: points, in: area,
            visible: UIEdgeInsets(top: topInset + 24, left: 28,
                                  bottom: max(sheetHeight(d) - pad, 0) + 28, right: 72))
        else { return }
        withAnimation(.easeInOut(duration: 0.8)) { camera = .rect(rect) }
    }

    private var shownClosures: [CityClosure] {
        ClosureCheck.merged(model.cityClosures, preview?.closures ?? [])
    }

    // MARK: Map buttons

    private var mapButtons: some View {
        VStack(spacing: 0) {
            mapButton("map", label: "Map modes", id: "map-modes") { showModes = true }
            Divider().frame(width: 30)
            Button {
                pitched.toggle()
                if let c = location.fix?.coordinate { recenter(c) }
            } label: {
                Text(pitched ? "2D" : "3D").scaledFont(15, .bold).frame(width: 46, height: 46).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(pitched ? "Show flat map" : "Show 3D map")
            .accessibilityIdentifier("toggle-3d")
            Divider().frame(width: 30)
            mapButton("location.fill", label: "Show my location", id: "locate") {
                if let c = location.fix?.coordinate { recenter(c) }
            }
        }
        .foregroundStyle(Color.primary)
        .readableGlass(in: .rect(cornerRadius: 23))
    }

    private func mapButton(_ symbol: String, label: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).scaledFont(17, .semibold).frame(width: 46, height: 46).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    private func recenter(_ c: CLLocationCoordinate2D) {
        withAnimation { camera = .camera(MapCamera(centerCoordinate: c, distance: 1500, heading: 0, pitch: pitched ? 45 : 0)) }
    }

    // MARK: Sheet

    private var sheet: some View {
        // At the smallest size only the field shows, centred with even margins; the list
        // fades in as the sheet is pulled up, instead of its first line poking out.
        let compact = sheetShown <= Self.peekHeight + 24
        return VStack(alignment: .leading, spacing: 12) {
            // Previewing a route: the sheet is about the place, not a new search (owner, 12/6).
            if let preview {
                if compact { previewPeek(preview) }
            } else {
                searchBar
            }
            if !compact { sheetList.transition(.opacity) }
        }
        .padding(.top, compact ? Self.peekMargin : 18)
        .frame(maxHeight: .infinity, alignment: .top)
        .animation(.easeOut(duration: 0.18), value: compact)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { f in
            sheetShown = f.height
            if detent == Self.peek, mapSize.height > 0, f.height <= Self.peekHeight + 24 {
                let covers = min(max(mapSize.height - f.minY, Self.peekHeight), Self.peekHeight + 60)
                if measuredPeek.map({ abs($0 - covers) > 1 }) ?? true { measuredPeek = covers }
            }
        }
    }

    private var sheetList: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let error {
                        Text(error).scaledFont(14, .semibold).foregroundStyle(Color.tripRed(.light))
                            .accessibilityIdentifier("home-error")
                    }
                    if let name = model.pendingNavigation {
                        // Siri, Shortcuts or the widget asked for a trip; it starts on its own.
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Starting a route to \(name)…").scaledFont(15, .semibold)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("pending-navigation")
                    }
                    if let preview {
                        previewCard(preview)
                    } else if let category {
                        categoryList(category)
                    } else if searching && query.isEmpty && picking == nil {
                        SearchHomeView(places: places, here: location.fix,
                                       onCategory: { c in Task { await show(c) } },
                                       onPlace: { p in searching = false; Task { await route(to: p) } },
                                       onAllRecents: { showRecents = true })
                    } else if searching || !query.isEmpty || picking != nil {
                        if let picking {
                            Text("Search for your \(picking == .home ? "home" : "work") address")
                                .scaledFont(15, .semibold).foregroundStyle(Color.primary.opacity(0.75))
                                .accessibilityIdentifier("picking-hint")
                        }
                        results
                    } else {
                        if location.denied {
                            Text("Turn on Location for Velo Maps in Settings to navigate.")
                                .scaledFont(14, .semibold)
                        }
                        placesSection
                        recentsSection
                        DataCredit(withNotice: true).padding(.top, 8)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            SearchField(query: $query, focused: $searching, routing: routing)
            if searching || !query.isEmpty || picking != nil || category != nil {
                Button("Cancel") { cancelSearch() }
                    .scaledFont(16, .semibold)
                    .foregroundStyle(Color.tripRed(.light))
                    .accessibilityIdentifier("cancel-search")
            }
        }
        .padding(.horizontal, sheetShown <= Self.peekHeight + 24 ? Self.peekMargin : 18)
    }

    private var results: some View {
        VStack(spacing: 0) {
            ForEach(search.results.prefix(8), id: \.self) { r in
                let detail = search.details[PlaceDetailsLookup.key(r.title, r.subtitle)]
                Button { Task { await choose(r) } } label: {
                    HStack(spacing: 12) {
                        // The kind of place, like Apple Maps (owner, 12/6): a shirt for a
                        // clothing store; a red pin for an address or until it's known.
                        let style = detail ?? .address
                        Image(systemName: style.icon)
                            .scaledFont(15, .semibold).foregroundStyle(.white)
                            .frame(width: 32, height: 32)
                            .background(style.tint, in: Circle())
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.title).scaledFont(16, .semibold).foregroundStyle(.primary)
                            if !r.subtitle.isEmpty || detail?.open != nil {
                                OpenLine(detail: detail, address: r.subtitle)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("search-result")
                Divider().padding(.leading, 40)
            }
        }
    }

    // Places: Home, Work, saved spots, then "Add". `-placeStyle` picks the buttons' look
    // (HomeStyles); 0 is the row of circles.
    private var placesSection: some View {
        let style = HomeStyle.place
        return VStack(alignment: .leading, spacing: 10) {
            Text("Places").scaledFont(20, .bold).accessibilityAddTraits(.isHeader)
            switch HomeStyle.layout(style) {
            case .list:
                VStack(spacing: 0) {
                    placeTile(places.home, kind: .home, style: style)
                    Divider().padding(.leading, 48)
                    placeTile(places.work, kind: .work, style: style)
                    ForEach(places.pinned) { p in
                        Divider().padding(.leading, 48)
                        placeTile(p, kind: .pinned, style: style)
                    }
                }
            case let layout:
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: layout == .row ? 14 : 10) {
                        placeTile(places.home, kind: .home, style: style)
                        placeTile(places.work, kind: .work, style: style)
                        ForEach(places.pinned) { placeTile($0, kind: .pinned, style: style) }
                    }
                    // Room for a glow or glass edge: a scroll view clips at its bounds.
                    .padding(.vertical, layout == .row ? 0 : 2)
                }
                .scrollClipDisabled()
            }
        }
    }

    private func placeTile(_ place: SavedPlace?, kind: SavedPlace.Kind, style: Int = 0) -> some View {
        let name = kind == .home ? "Home" : kind == .work ? "Work" : place?.name ?? ""
        let detail = place.map { p in etas[p.id].map(PlaceETA.text) ?? distanceText(to: p) } ?? "Add"
        return Button {
            if let place { Task { await route(to: place) } } else { startPicking(kind) }
        } label: {
            PlaceTileLabel(style: style, icon: kind == .home ? "house.fill" : kind == .work ? "briefcase.fill" : "mappin",
                           name: name, detail: detail, tint: tint(forKind: kind), empty: place == nil)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            if let place {
                if kind != .pinned { Button("Change", systemImage: "pencil") { startPicking(kind) } }
                Button("Remove", systemImage: "trash", role: .destructive) { places.remove(place) }
            }
        }
        // After the context menu: applied before it, the label and identifier were lost.
        .accessibilityLabel(place == nil ? "Add \(name)" : "\(name), \(place!.subtitle), \(detail)")
        .accessibilityIdentifier(kind == .pinned ? "place-pinned" : "place-\(kind.rawValue)")
    }

    @ViewBuilder private var recentsSection: some View {
        if !places.recents.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("Recents").scaledFont(20, .bold).accessibilityAddTraits(.isHeader)
                VStack(spacing: 0) {
                    ForEach(places.recents) { r in
                        HStack(spacing: 12) {
                            Button { Task { await route(to: r) } } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "clock.arrow.circlepath").scaledFont(18, .semibold)
                                        .foregroundStyle(.white).frame(width: 36, height: 36)
                                        .background(Color.tripRed(.light), in: Circle())
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(r.name).scaledFont(16, .semibold).multilineTextAlignment(.leading)
                                            .fixedSize(horizontal: false, vertical: true)
                                        if !r.subtitle.isEmpty {
                                            Text(r.subtitle).scaledFont(13).foregroundStyle(Color.primary.opacity(0.7))
                                                .multilineTextAlignment(.leading)
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                    }
                                    Spacer(minLength: 0)
                                }
                                .frame(minHeight: 56).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("recent-row")
                            Menu {
                                Button("Add to Places", systemImage: "mappin") { places.set(.pinned, to: r) }
                                Button("Remove", systemImage: "trash", role: .destructive) { places.remove(r) }
                            } label: {
                                Image(systemName: "ellipsis").scaledFont(17, .bold).frame(width: 44, height: 44).contentShape(Rectangle())
                            }
                            .foregroundStyle(Color.primary.opacity(0.7))
                            .accessibilityLabel("More for \(r.name)")
                            .accessibilityIdentifier("recent-more")
                        }
                        Divider().padding(.leading, 48)
                    }
                }
            }
        }
    }

    /// A round button beside the place's name (Call, Website, Save).
    private func previewAction(_ symbol: String, label: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).scaledFont(17, .semibold)
                .foregroundStyle(Color.tripRed(.light))
                .frame(width: 44, height: 44)
                .background(Color.primary.opacity(0.08), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    /// The smallest sheet while previewing: the place and the time, no search field.
    private func previewPeek(_ r: Route) -> some View {
        HStack(spacing: 10) {
            Image(systemName: previewInfo?.icon ?? "mappin").scaledFont(15, .semibold).foregroundStyle(.white)
                .frame(width: 32, height: 32).background(previewInfo?.tint ?? Color.tripRed(.light), in: Circle())
                .accessibilityHidden(true)
            Text(r.destination).scaledFont(17, .bold).lineLimit(1)
            Spacer(minLength: 4)
            Text("\(Int(((r.duration ?? r.length / r.etaSpeed) / 60).rounded(.up))) min").scaledFont(17, .semibold).monospacedDigit()
        }
        .frame(minHeight: 46)
        .padding(.horizontal, Self.peekMargin + 6)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("preview-peek")
    }

    private func previewCard(_ r: Route) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            // The place first, like Apple Maps' and Google Maps' place cards (owner, 12/6):
            // name, what kind of place, open now, and Call / Website / Save.
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(r.destination).scaledFont(22, .bold).lineLimit(2)
                        .accessibilityIdentifier("preview-name")
                    if let kind = previewInfo?.kind {
                        Text(kind).scaledFont(15, .medium).foregroundStyle(Color.primary.opacity(0.75))
                            .accessibilityIdentifier("preview-kind")
                    }
                    if let open = previewInfo?.open {
                        HStack(spacing: 0) {
                            Text(open ? "Open" : "Closed")
                                .foregroundStyle(open ? Color(red: 0.13, green: 0.62, blue: 0.30) : Color(red: 0.86, green: 0.20, blue: 0.20))
                                .fontWeight(.semibold)
                            if let when = previewInfo?.statusWhen {
                                Text(" · \(when)").foregroundStyle(Color.primary.opacity(0.75))
                            }
                        }
                        .scaledFont(15)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("preview-open")
                    }
                }
                Spacer(minLength: 0)
                if let phone = previewInfo?.phone,
                   let url = URL(string: "tel:" + phone.filter { $0.isNumber || $0 == "+" }) {
                    previewAction("phone.fill", label: "Call", id: "preview-call") { UIApplication.shared.open(url) }
                }
                if let site = previewInfo?.website {
                    previewAction("safari.fill", label: "Website", id: "preview-website") { UIApplication.shared.open(site) }
                }
                let saved = places.row.contains { $0.sameSpot(as: destinationPlace(r)) }
                previewAction(saved ? "mappin.circle.fill" : "mappin.and.ellipse",
                              label: saved ? "Saved to Places" : "Add to Places", id: "save-place") {
                    if !saved { places.set(.pinned, to: destinationPlace(r)) }
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                BigTripTime(minutes: Int(((r.duration ?? r.length / r.etaSpeed) / 60).rounded(.up)))
                    .accessibilityIdentifier("preview-time")
                Spacer()
                Text(walkDistance(r.length)).scaledFont(17, .semibold).monospacedDigit()
            }
            if r.via != nil || ClosureCheck.note(r.closures) != nil {
                VStack(alignment: .leading, spacing: 2) {
                    if let via = r.via { Text("via \(via)").scaledFont(14, .medium).foregroundStyle(Color.primary.opacity(0.75)) }
                    if let note = ClosureCheck.note(r.closures) {
                        Label(note, systemImage: "road.lanes.curved.right")
                            .scaledFont(14, .semibold).lineLimit(2)
                            .foregroundStyle(Color.primary.opacity(0.85))
                            .accessibilityIdentifier("closure-note")
                    }
                }
            }
            // No Look Around image here (owner, 11/22): it pushed Start off the half sheet.
            HStack(spacing: 10) {
                Button { closePreview() } label: {
                    Text("Cancel").scaledFont(16, .semibold).frame(maxWidth: .infinity, minHeight: 50)
                        .background(Color.primary.opacity(0.08), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("cancel-preview")
                Button { model.start(r, icon: previewInfo?.icon, tint: previewInfo.map { UIColor($0.tint) }) } label: {
                    Text("Start").scaledFont(17, .bold).foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(Color.tripRed(.light), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("start-navigation")
            }
            DataCredit()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("route-preview")
    }

    private func categoryList(_ c: PlaceCategory) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: c.icon).scaledFont(15, .bold).foregroundStyle(.white)
                    .frame(width: 30, height: 30).background(c.color, in: Circle())
                Text(c.title).scaledFont(20, .bold).accessibilityAddTraits(.isHeader)
                Spacer()
                if routing { ProgressView() }
            }
            if categoryResults.isEmpty && !routing {
                Text("Nothing found nearby").scaledFont(15, .semibold).foregroundStyle(Color.primary.opacity(0.7))
            }
            VStack(spacing: 0) {
                ForEach(categoryResults) { p in
                    Button { Task { places.addRecent(p.saved); await route(to: p.saved) } } label: {
                        HStack(spacing: 12) {
                            Image(systemName: p.icon).scaledFont(17, .semibold).foregroundStyle(.white)
                                .frame(width: 38, height: 38).background(c.color, in: Circle())
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.name).scaledFont(16, .semibold).lineLimit(1)
                                Text(p.detail).scaledFont(13).foregroundStyle(Color.primary.opacity(0.7)).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .frame(minHeight: 58).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("category-result")
                    Divider().padding(.leading, 50)
                }
            }
        }
    }

    /// A category button: nearby results in the sheet and as pins on the map.
    private func show(_ c: PlaceCategory) async {
        guard let here = location.fix else { error = "Waiting for your location…"; return }
        category = c
        categoryResults = []
        searching = false
        withAnimation { detent = Self.half }
        routing = true
        defer { routing = false }
        let found = await NearbySearch.category(c, near: here)
        guard category == c else { return }
        categoryResults = found
        if !found.isEmpty {
            frame(found.map(\.coordinate) + [here.coordinate], detent: Self.half)
        }
    }

    // MARK: Actions

    private func startPicking(_ kind: SavedPlace.Kind) {
        picking = kind
        query = ""
        searching = true
        withAnimation { detent = .large }
    }

    private func cancelSearch() {
        category = nil
        categoryResults = []
        query = ""
        picking = nil
        searching = false
        error = nil
        withAnimation { detent = Self.half }
    }

    /// An alternative picked: it becomes the dark red one, the old one an alternative. An Apple
    /// route is matched onto our map then, for its signs and lanes.
    private func pick(_ alt: Route) {
        guard let current = preview else { return }
        withAnimation(.snappy) {
            alternates = alternates.filter { $0.points.first?.latitude != alt.points.first?.latitude || $0.length != alt.length } + [current]
            preview = alt
        }
        guard alt.trafficAware, !alt.enriched, Router.serverEnabled else { return }
        let name = alt.destination
        Task {
            guard let m = await Router.matched(alt, name: name), preview?.length == alt.length else { return }
            preview = m
        }
    }

    private func closePreview() {
        withAnimation {
            preview = nil
            alternates = []
            previewInfo = nil
            detent = Self.half
        }
        if let c = location.fix?.coordinate { recenter(c) }
    }

    private func destinationPlace(_ r: Route) -> SavedPlace {
        SavedPlace(kind: .pinned, name: r.destination, subtitle: r.via.map { "via \($0)" } ?? "", coordinate: r.points[r.points.count - 1])
    }

    private func choose(_ completion: MKLocalSearchCompletion) async {
        searching = false
        error = nil
        guard let from = location.fix?.coordinate else { error = "Waiting for your location…"; return }
        routing = true
        defer { routing = false }
        do {
            let request = MKLocalSearch.Request(completion: completion)
            request.region = MKCoordinateRegion(center: from, latitudinalMeters: 40_000, longitudinalMeters: 40_000)
            let here = CLLocation(latitude: from.latitude, longitude: from.longitude)
            // Of the matches, take the closest one.
            let item = try await MKLocalSearch(request: request).start().mapItems
                .min { $0.location.distance(from: here) < $1.location.distance(from: here) }
            guard let item else { error = "Couldn't find that place"; return }
            let place = SavedPlace(kind: .recent, name: item.name ?? completion.title, subtitle: completion.subtitle,
                                   coordinate: item.location.coordinate)
            if let kind = picking {                // setting Home / Work, not routing
                places.set(kind, to: place)
                cancelSearch()
                return
            }
            places.addRecent(place)
            let detail = search.details[PlaceDetailsLookup.key(completion.title, completion.subtitle)]
            query = ""
            await route(to: place, info: PlaceInfo(item: item, detail: detail, osmKind: detail?.kind))
        } catch {
            self.error = "Couldn't find that place: \(error.localizedDescription)"
        }
    }

    private func route(to place: SavedPlace, info: PlaceInfo? = nil) async {
        error = nil
        guard let fix = location.fix else { error = "Waiting for your location…"; return }
        routing = true
        defer { routing = false }
        do {
            let name = place.kind == .home ? "Home" : place.kind == .work ? "Work" : place.name
            // Leaves the way the car faces, parked or moving (StartDirection).
            let departure = model.startDirection.departure(at: fix)
            let all = try await Router.routes(from: fix.coordinate, to: place.coordinate, name: name,
                                              moving: departure.moving, facing: departure.facing)
            guard let route = all.first else { throw Router.Failure(message: "No route found") }
            let others = Router.alternatives(Array(all.dropFirst()), besides: route)
            // Warm the speed-limit cache while the rider looks at the preview.
            Task.detached(priority: .utility) { _ = await SpeedLimits.lookup(route) }
            category = nil
            withAnimation {
                preview = route
                alternates = others
                previewInfo = info
                detent = Self.half
            }
            frame(route.points + others.flatMap(\.points), detent: Self.half)
            // A saved or recent place: look up what kind of place it is and its hours.
            if info == nil, place.kind == .recent || place.kind == .pinned {
                let found = await PlaceDetailsLookup.info(name: place.name, at: place.coordinate)
                if preview?.points.last?.distance(to: route.points[route.points.count - 1]) == 0 {
                    withAnimation { previewInfo = found }
                }
            }
        } catch {
            self.error = "Couldn't get a route: \(error.localizedDescription)"
        }
    }

    // MARK: Drive times

    /// Re-ask when the places change or the rider moves ~1 km.
    private var etaKey: String {
        let here = location.fix.map { "\(($0.coordinate.latitude * 100).rounded()),\(($0.coordinate.longitude * 100).rounded())" } ?? "-"
        return here + places.row.map(\.id.uuidString).joined()
    }

    private func loadETAs() async {
        guard let from = location.fix?.coordinate else { return }
        for p in places.row.prefix(8) where etas[p.id] == nil {
            if let m = await PlaceETA.minutes(from: from, to: p.coordinate) { etas[p.id] = m }
        }
    }

    private func distanceText(to p: SavedPlace) -> String {
        guard let fix = location.fix else { return p.subtitle }
        return walkDistance(fix.distance(from: CLLocation(latitude: p.latitude, longitude: p.longitude)))
    }

    private func icon(for p: SavedPlace) -> String {
        p.kind == .home ? "house.fill" : p.kind == .work ? "briefcase.fill" : "mappin"
    }

    private func tint(for p: SavedPlace) -> Color { tint(forKind: p.kind) }

    private func tint(forKind k: SavedPlace.Kind) -> Color {
        switch k {
        case .home: Color(red: 0.13, green: 0.45, blue: 0.92)
        case .work: Color(red: 0.55, green: 0.36, blue: 0.20)
        default: Color.tripRed(.light)
        }
    }
}

/// The search field. It owns the focus state because it lives inside the sheet; `focused`
/// mirrors it both ways for HomeView.
struct SearchField: View {
    @Binding var query: String
    @Binding var focused: Bool
    let routing: Bool
    var prompt = "Where to?"
    @FocusState private var field: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").scaledFont(17, .semibold).foregroundStyle(Color.primary.opacity(0.7))
            TextField(prompt, text: $query)
                .scaledFont(17, .medium)
                .focused($field)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .accessibilityIdentifier("where-to")
            if routing { ProgressView() }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 46)
        .background(Color.primary.opacity(0.08), in: Capsule())
        .onChange(of: field) { _, on in if focused != on { focused = on } }
        .onChange(of: focused, initial: true) { _, on in if field != on { field = on } }
    }
}

/// Map Modes: Explore, Driving (traffic always on), Satellite, and a Traffic switch; then the
/// settings for the map while driving (moved here from the driving card, 11/28, when it took
/// Apple Maps' four buttons).
struct MapModesSheet: View {
    @Binding var mode: String
    @Binding var traffic: Bool
    @Environment(\.dismiss) private var dismiss
    @AppStorage(SettingKey.appearance) private var appearance = "Auto"
    @AppStorage(SettingKey.buildings) private var buildings = true
    @AppStorage(SettingKey.potholes) private var potholes = true

    var body: some View {
        ScrollView {
            content
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Map Modes").scaledFont(22, .bold).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark").scaledFont(15, .bold).frame(width: 36, height: 36)
                        .background(Color.primary.opacity(0.1), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
                .accessibilityIdentifier("close-map-modes")
            }
            HStack(spacing: 12) {
                ForEach(MapMode.allCases) { m in
                    let on = mode == m.rawValue
                    Button { mode = m.rawValue } label: {
                        VStack(spacing: 8) {
                            Image(systemName: m.icon).scaledFont(26, .semibold)
                                .foregroundStyle(on ? Color.white : Color.primary)
                                .frame(maxWidth: .infinity, minHeight: 74)
                                .background(on ? Color.tripRed(.light) : Color.primary.opacity(0.08),
                                            in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            Text(m.title).scaledFont(14, .semibold)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                    .accessibilityIdentifier("map-mode-\(m.rawValue)")
                }
            }
            Toggle("Traffic", isOn: Binding(get: { traffic || mode == MapMode.driving.rawValue }, set: { traffic = $0 }))
                .scaledFont(17, .semibold)
                .tint(Color.tripRed(.light))
                .disabled(mode == MapMode.driving.rawValue)
                .accessibilityIdentifier("traffic-toggle")
            Text("While driving").scaledFont(15, .semibold).foregroundStyle(Color.primary.opacity(0.7))
                .textCase(.uppercase).accessibilityAddTraits(.isHeader)
                .padding(.top, 4)
            VStack(alignment: .leading, spacing: 8) {
                Text("Map appearance").scaledFont(17, .semibold)
                Picker("Map appearance", selection: $appearance) {
                    ForEach(["Auto", "Day", "Night"], id: \.self) { Text($0) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("setting-appearance")
            }
            Toggle("3D buildings", isOn: $buildings)
                .scaledFont(17, .semibold)
                .tint(Color.tripRed(.light))
                .accessibilityIdentifier("setting-buildings")
            Toggle("Show reported potholes", isOn: $potholes)
                .scaledFont(17, .semibold)
                .tint(Color.tripRed(.light))
                .accessibilityIdentifier("setting-potholes")
        }
        .padding(22)
    }
}

/// Type-ahead place search near the rider.
@MainActor
final class PlaceSearch: NSObject, ObservableObject, MKLocalSearchCompleterDelegate {
    @Published private(set) var results: [MKLocalSearchCompletion] = []
    private let completer = MKLocalSearchCompleter()
    var query = "" { didSet { completer.queryFragment = query; if query.isEmpty { results = []; details = [:] } } }
    var region: MKCoordinateRegion? { didSet { if let region { completer.region = region } } }

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = [.address, .pointOfInterest]
        completer.regionPriority = .required
    }

    /// Icon and open/closed per row (PlaceDetails), keyed by PlaceDetailsLookup.key.
    @Published private(set) var details: [String: PlaceDetail] = [:]
    private var detailTask: Task<Void, Never>?

    nonisolated func completerDidUpdateResults(_ c: MKLocalSearchCompleter) {
        let r = c.results
        Task { @MainActor in
            results = r
            loadDetails(for: Array(r.prefix(8)))
        }
    }

    /// One Apple search + one server lookup per pause in typing (0.35 s), never per keystroke.
    private func loadDetails(for rows: [MKLocalSearchCompletion]) {
        detailTask?.cancel()
        let q = query, region = region
        detailTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.35))
            guard !Task.isCancelled else { return }
            let found = await PlaceDetailsLookup.details(for: rows, query: q, region: region)
            guard !Task.isCancelled, let self, self.query == q else { return }
            self.details.merge(found) { _, new in new }
        }
    }

    nonisolated func completer(_ c: MKLocalSearchCompleter, didFailWithError error: Error) {}
}

/// Fitting points into part of the map (the part not under the sheet).
enum MapFraming {
    /// A map rect with the map view's own shape that, shown full-screen in a view of `size`,
    /// puts every point inside the view minus `visible` insets (at least 300 m across).
    static func rect(fitting points: [CLLocationCoordinate2D], in size: CGSize, visible: UIEdgeInsets) -> MKMapRect? {
        guard !points.isEmpty, size.width > 0, size.height > 0 else { return nil }
        let box = MKPolyline(coordinates: points, count: points.count).boundingMapRect
        let w = size.width - visible.left - visible.right, h = size.height - visible.top - visible.bottom
        guard w > 40, h > 40 else { return nil }
        let minSide = 300 * MKMapPointsPerMeterAtLatitude(points[0].latitude)
        let scale = max(box.width / w, box.height / h, minSide / min(w, h))   // map points per screen point
        let cx = visible.left + w / 2, cy = visible.top + h / 2                  // where the box's middle goes
        return MKMapRect(x: box.midX - cx * scale, y: box.midY - cy * scale,
                         width: size.width * scale, height: size.height * scale)
    }
}
