import SwiftUI
import UIKit
import CoreLocation

@main
struct VeloMapsApp: App {
    @StateObject private var model = AppModel.shared

    init() {
        Metrics.shared.start()
        // Closed from the app switcher mid-trip: the trip leaves the island with the app.
        NotificationCenter.default.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: nil) { _ in
            NavActivityController.endAllBeforeTermination()
        }
        // -resetSettings YES (UI tests): start from the default navigation settings.
        if UserDefaults.standard.bool(forKey: "resetSettings") {
            [SettingKey.voice, SettingKey.stopAlert, SettingKey.appearance, SettingKey.buildings, SettingKey.potholes,
             SettingKey.mapMode, SettingKey.traffic, SettingKey.showSpeed, PlacesStore.key]
                .forEach { UserDefaults.standard.removeObject(forKey: $0) }
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
        }
    }
}

/// Home ("Where to?") until a trip starts; the navigation screen while one runs.
struct RootView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var location: LocationService

    init(model: AppModel) {
        self.model = model
        self.location = model.location
    }

    var body: some View {
        Group {
            if let trip = model.trip {
                RideScreen(trip: trip, walk: model.walk, here: { model.location.fix?.coordinate },
                           addStop: { await model.addStop($0) }, removeStop: { await model.removeStop($0) },
                           places: model.places, searchRequested: $model.searchRequested) { model.end() }
                    .id(ObjectIdentifier(trip))
            } else {
                HomeView(model: model)
            }
        }
        .onChange(of: location.fix) { _, fix in if let fix { model.handle(fix) } }
        // velomaps:// links from the widget and the Control Center control (DeepLink).
        .onOpenURL { model.open($0) }
        // Share ETA from Siri or Shortcuts.
        .sheet(item: $model.shareRequest) { request in
            ShareETASheet(request: request) { model.shareRequest = nil }
                .ignoresSafeArea()
        }
    }
}

struct RideScreen: View {
    @ObservedObject var trip: Trip
    @ObservedObject var walk: Walk
    /// Where the car is now (Add Stop searches near it).
    var here: () -> CLLocationCoordinate2D? = { nil }
    /// Add Stop: reroute via the stop; nil when done, else what went wrong.
    var addStop: (TripStop) async -> String? = { _ in "Stops can be added on a real drive" }
    /// Takes a stop off the trip; nil when done, else what went wrong.
    var removeStop: (TripStop) async -> String? = { _ in nil }
    /// The rider's places and recents, offered in the Add Stop sheet.
    var places: PlacesStore?
    /// A widget or Control Center search link arrived while driving: open Add Stop's search.
    var searchRequested: Binding<Bool> = .constant(false)
    /// Live: the trip ended (End ride, or arrived) — back to "Where to?".
    var onExit: () -> Void = {}
    @State private var showAddStop = false
    @State private var cardTop: CGFloat = 0
    @State private var showReportMenu = false
    @State private var toast: String?
    @AppStorage(SettingKey.appearance) private var appearance = "Auto"
    @AppStorage(SettingKey.buildings) private var buildings3D = true
    @AppStorage(SettingKey.potholes) private var showPotholes = true

    private var scheme: ColorScheme? { resolvedScheme(appearance: appearance, forcedNight: trip.night) }

    var body: some View {
        Group {
            if trip.walking { walkScreen } else { rideScreen }
        }
        .preferredColorScheme(scheme)
        .dynamicTypeSize(...maxTextSize)
        .onChange(of: trip.ended) { _, ended in if ended { onExit() } }
        // -addStop YES (previews): open the Add Stop sheet at launch.
        .onAppear { if UserDefaults.standard.bool(forKey: "addStop") { showAddStop = true } }
        .onChange(of: searchRequested.wrappedValue, initial: true) { _, on in
            guard on else { return }
            searchRequested.wrappedValue = false
            showAddStop = true
        }
        .onChange(of: trip.announcement) { _, a in
            guard let a else { return }
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            showToast(a.text, keep: false)
        }
        .sheet(isPresented: $showAddStop) {
            AddStopSheet(near: here(), places: places, stops: trip.stops, add: addStop, remove: removeStop)
                .dynamicTypeSize(...maxTextSize)
                .presentationDetents([.large])
        }
    }

    private var walkScreen: some View {
        ZStack {
            WalkMapView(walk: walk, style: scheme.uiStyle).ignoresSafeArea()
            walkLayout
                .padding(.horizontal, 10)
                .padding(.bottom, 4)
        }
        .environment(\.endWalk) {
            walk.reset()
            trip.endWalk()
        }
        .task { await walk.load(from: trip.route.stops.last!.coordinate) }
    }

    @ViewBuilder private var walkLayout: some View {
        switch trip.walkStyle {
        case 2: WalkHandoffLayout(walk: walk, line: trip.route.line, stop: trip.route.destination)
        case 3: WalkStepsLayout(walk: walk)
        case 4: WalkGlanceLayout(walk: walk)
        case 5: WalkActivityLayout(walk: walk)
        default: WalkTurnLayout(walk: walk)
        }
    }

    private var rideScreen: some View {
        ZStack(alignment: .bottom) {
            TransitMapView(trip: trip, cardTop: cardTop, style: scheme.uiStyle,
                           buildings3D: buildings3D, showPotholes: showPotholes)
                .ignoresSafeArea()
            if showReportMenu {
                // Tap anywhere else to close the report menu.
                Color.clear.contentShape(Rectangle()).ignoresSafeArea()
                    .onTapGesture { withAnimation(.easeOut(duration: 0.2)) { showReportMenu = false } }
            }
            VStack(spacing: 8) {
                // Hidden while settings are open: the tall card would push them under the
                // turn banner, and reporting isn't what you're doing in settings.
                if !trip.cardExpanded {
                    // Right edge beside the vehicle, leaving the line above the card for the road name.
                    // Everything is reported from "+", Pothole first (still one tap, no form).
                    HStack(alignment: .bottom) {
                        // Moved the map (pinch, pan, twist)? Back behind the vehicle, like Apple Maps.
                        // Looking ahead at a turn (a swipe on the card): the same button, on the
                        // left of the sheet, reads "Back to drive" (owner, 12/2).
                        if !trip.followsVehicle {
                            RecenterButton(lookingAhead: trip.previewTurn != nil) { trip.followsVehicle = true }
                                .transition(.scale(scale: 0.6).combined(with: .opacity))
                        }
                        Spacer(minLength: 0)
                        ReportMenuButton(isOpen: $showReportMenu) { kind in
                            if kind == .pothole { reportPothole() } else {
                                trip.report(kind)
                                showToast("\(kind.rawValue) reported for all riders")
                            }
                        }
                    }
                    .animation(.spring(response: 0.3, dampingFraction: 0.8), value: trip.followsVehicle)
                    .transition(.opacity)
                    // The road the vehicle is on, centred on the route line just above the card.
                    if trip.roadStyle > 0 {
                        CurrentRoadLabel(trip: trip, style: trip.roadStyle)
                            .frame(maxWidth: .infinity)
                            .transition(.opacity)
                    }
                }
                card
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { cardTop = $0 }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 4)
        }
        .overlay(alignment: .top) {
            VStack(alignment: .leading, spacing: 8) {
                turnBanner
                // Speed limit (and the pothole alert beside it) directly under the turn banner,
                // or under the status bar when there is none (owner, 11/28: "closer. Directly
                // under it"; was a fixed spot below the tallest banner, 11/8).
                HStack(alignment: .top, spacing: 8) {
                    if trip.speedStyle > 0 { SpeedLimitView(trip: trip, style: trip.speedStyle) }
                    if !trip.cardExpanded, showPotholes, let (_, metres) = trip.potholeAhead() {
                        PotholeAheadPill(metres: metres)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .padding(.leading, 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                if let toast {
                    ReportToast(text: toast)
                        .frame(maxWidth: .infinity)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .padding(.horizontal, 10)
            .animation(.spring(response: 0.38, dampingFraction: 0.86), value: trip.bannerManeuver?.id)
        }
        // Tapped a report marker: confirm it for everyone, or say it's gone.
        .confirmationDialog(trip.question.map { questionTitle($0) } ?? "",
                            isPresented: Binding(get: { trip.question != nil }, set: { if !$0 { trip.question = nil } }),
                            titleVisibility: .visible, presenting: trip.question) { q in
            if q.mine {
                Button("Remove my report", role: .destructive) { trip.answer(q, stillThere: false) }
            } else {
                Button("Still there") { trip.answer(q, stillThere: true) }
                Button("Not there anymore", role: .destructive) { trip.answer(q, stillThere: false) }
            }
            Button("Cancel", role: .cancel) { trip.question = nil }
        }
        .onAppear {
            if trip.startPotholeTap { reportPothole(keepToast: true) }
            if trip.startReportMenu {
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.8)) { showReportMenu = true }
                }
            }
        }
    }


    /// Turn-by-turn banner in the chosen design (4 lives inside the card instead).
    @ViewBuilder private var turnBanner: some View {
        switch trip.turnStyle {
        case 1: TurnBannerClassic(trip: trip)
        case 2: TurnBannerLanes(trip: trip)
        case 3: TurnBannerIsland(trip: trip)
        case 5: TurnBannerThen(trip: trip)
        default: EmptyView()
        }
    }

    private func questionTitle(_ q: ReportQuestion) -> String {
        q.mine ? "Your \(q.kind.rawValue.lowercased()) report" : "\(q.kind.rawValue) — still there?"
    }

    private func reportPothole(keepToast: Bool = false) {
        trip.reportPothole()
        showToast("Pothole reported for all riders", keep: keepToast)
    }

    private func showToast(_ text: String, keep: Bool = false) {
        withAnimation(.spring) { toast = text }
        guard !keep else { return }
        Task {
            try? await Task.sleep(for: .seconds(3))
            withAnimation(.easeOut) { if toast == text { toast = nil } }
        }
    }

    @ViewBuilder private var card: some View {
        switch trip.cardStyle {
        case 1: GlassSheetCard(trip: trip)
        case 2: GlassPillCard(trip: trip)
        case 3: GlassClusterCard(trip: trip)
        case 4: GlassHeroCard(trip: trip, onAddStop: { showAddStop = true })
        case 5: GlassActivityCard(trip: trip)
        default: TripCard(trip: trip)
        }
    }
}
