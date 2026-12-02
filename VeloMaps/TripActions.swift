import SwiftUI
import MapKit

/// What swiping the driving card up shows (owner, 11/28, from Apple Maps): large buttons
/// — Add Stop, Share ETA, Voice Controls. The map settings that used to live here moved to
/// the Map Modes sheet on the home screen. Report an Incident left on 12/2 (owner): the "+"
/// on the map already opens the same menu.
struct TripActions: View {
    @ObservedObject var trip: Trip
    let onAddStop: () -> Void
    @AppStorage(SettingKey.voice) private var voice = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !trip.live { demoPicker }
            VStack(spacing: 0) {
                // Always "Add Stop" (owner, 12/2: "Change stop should be 'add a stop'"): another
                // tap adds another stop; the ones on the trip are listed, and removed, in the sheet.
                Button(action: onAddStop) {
                    ActionRow(icon: "plus", tint: ActionRow.blue, title: "Add Stop",
                              detail: trip.stops.count > 1 ? "\(trip.stops.count) stops" : trip.stop?.name)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("add-stop")
                divider
                // The iPhone share sheet: where the rider is going, minutes left, arrival time.
                ShareLink(item: trip.shareText) {
                    ActionRow(icon: "person.wave.2.fill", tint: ActionRow.green, title: "Share ETA")
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("share-trip")
                divider
                // One tap turns the voice off or on (owner, 12/2: "it should toggle off and on.
                // Not give me a second button to click"). It was a menu with two choices.
                Button { voice.toggle() } label: {
                    ActionRow(icon: voice ? "speaker.wave.2.fill" : "speaker.slash.fill", tint: .gray,
                              title: "Voice Controls", detail: voice ? "On" : "Off")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Voice Controls")
                .accessibilityValue(voice ? "On" : "Off")
                .accessibilityHint(voice ? "Turns spoken directions off" : "Turns spoken directions on")
                .accessibilityIdentifier("voice-controls")
            }
            // Solid, not see-through glass: the audit measured this text against the red route
            // line on the map behind the card (11/28). Apple uses solid grouped rows here too.
            .background(Color(uiColor: .secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
    }

    private var divider: some View { Divider().padding(.leading, 58) }

    /// The scripted demo only (previews, tests): switch between the bus and the drive.
    private var demoPicker: some View {
        Picker("Demo ride", selection: Binding(
            get: { trip.route.kind == .drive ? "Drive" : "Bus" },
            set: { trip.useRoute($0 == "Drive" ? .hhDrive : .m10) })) {
            ForEach(["Bus", "Drive"], id: \.self) { Text($0) }
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("demo-ride")
    }
}

/// One large row: a coloured icon, the action, and (optionally) its current value.
private struct ActionRow: View {
    /// Apple's blue and green are too light on the light glass card (accessibility audit,
    /// 11/28); deeper in light mode, the system colours in dark.
    static let blue = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? .systemBlue : UIColor(red: 0, green: 0.33, blue: 0.78, alpha: 1) })
    static let green = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? .systemGreen : UIColor(red: 0.05, green: 0.45, blue: 0.18, alpha: 1) })

    let icon: String
    let tint: Color
    let title: String
    var detail: String?

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .scaledFont(20, .semibold)
                .foregroundStyle(tint)
                .frame(width: 30)
                .accessibilityHidden(true)
            Text(title).scaledFont(17, .semibold).foregroundStyle(.primary)
            Spacer(minLength: 8)
            if let detail {
                Text(detail).scaledFont(15, .medium).foregroundStyle(Color.primary.opacity(0.7)).lineLimit(1)
            }
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// Add Stop, laid out like Apple Maps' (owner, 12/2, with a screenshot: "It should look like
/// this"): a large title and a close button, the search field, then the stops already on the
/// trip and the rider's own places and recents in grouped lists. Picking one, or a search
/// result, adds it as the next stop; the trip then goes via every stop to the destination.
struct AddStopSheet: View {
    let near: CLLocationCoordinate2D?
    /// Home, Work, saved places and recents to offer before anything is typed.
    var places: PlacesStore?
    /// The stops on the trip now, in order.
    var stops: [TripStop] = []
    /// Adds the stop; nil when done, else what went wrong.
    let add: (TripStop) async -> String?
    /// Takes a stop off the trip; nil when done, else what went wrong.
    var remove: (TripStop) async -> String? = { _ in nil }
    @Environment(\.dismiss) private var dismiss
    @StateObject private var search = PlaceSearch()
    @State private var query = ""
    @State private var focused = true
    @State private var adding = false
    @State private var error: String?

    /// Home and Work first, then saved places, then recents; nothing twice, nothing already a stop.
    private var suggestions: [SavedPlace] {
        guard let places else { return [] }
        var seen = Set<String>(), out: [SavedPlace] = []
        for p in [places.home, places.work].compactMap({ $0 }) + places.pinned + places.recents {
            let key = String(format: "%.5f,%.5f", p.latitude, p.longitude)
            if seen.insert(key).inserted, !stops.contains(TripStop(name: p.name, coordinate: p.coordinate)) { out.append(p) }
        }
        return Array(out.prefix(12))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Add Stop").scaledFont(32, .bold).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark").scaledFont(17, .bold).frame(width: 44, height: 44)
                        .background(Color.primary.opacity(0.12), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
                .accessibilityIdentifier("close-add-stop")
            }
            SearchField(query: $query, focused: $focused, routing: adding, prompt: "Search for a stop")
            if let error {
                Text(error).scaledFont(14, .semibold).foregroundStyle(Color.tripRed(.light))
                    .accessibilityIdentifier("add-stop-error")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if query.isEmpty {
                        if !stops.isEmpty { onThisTrip }
                        if !suggestions.isEmpty { recents }
                    } else {
                        results
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .padding(20)
        .onAppear {
            if let near {
                search.region = MKCoordinateRegion(center: near, latitudinalMeters: 20_000, longitudinalMeters: 20_000)
            }
        }
        .onChange(of: query) { _, q in search.query = q }
    }

    private func header(_ text: String) -> some View {
        Text(text).scaledFont(17, .semibold).foregroundStyle(Color.primary.opacity(0.7)).accessibilityAddTraits(.isHeader)
    }

    /// Rows in one rounded group, a hairline between them, like a system grouped list.
    private func group<Rows: View>(@ViewBuilder _ rows: () -> Rows) -> some View {
        VStack(spacing: 0) { rows() }
            .background(Color(uiColor: .secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func line(icon: String, tint: Color, title: String, subtitle: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).scaledFont(17, .semibold).foregroundStyle(.white)
                .frame(width: 38, height: 38).background(tint, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).scaledFont(17, .semibold).foregroundStyle(.primary).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if !subtitle.isEmpty {
                    Text(subtitle).scaledFont(15).foregroundStyle(Color.primary.opacity(0.7)).multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var separator: some View { Divider().padding(.leading, 68) }

    private var onThisTrip: some View {
        VStack(alignment: .leading, spacing: 8) {
            header("On This Trip")
            group {
                ForEach(Array(stops.enumerated()), id: \.offset) { i, stop in
                    if i > 0 { separator }
                    HStack(spacing: 0) {
                        line(icon: "\(i + 1).circle.fill", tint: Color(red: 0.13, green: 0.45, blue: 0.92), title: stop.name, subtitle: "Stop \(i + 1)")
                            .accessibilityElement(children: .combine)
                        Button { Task { await drop(stop) } } label: {
                            Image(systemName: "minus.circle.fill").scaledFont(22, .semibold)
                                .foregroundStyle(Color.tripRed(.light)).frame(width: 52, height: 52).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(adding)
                        .accessibilityLabel("Remove \(stop.name)")
                        .accessibilityIdentifier("remove-stop")
                    }
                }
            }
        }
    }

    private var recents: some View {
        VStack(alignment: .leading, spacing: 8) {
            header("Recents")
            group {
                ForEach(Array(suggestions.enumerated()), id: \.element.id) { i, p in
                    if i > 0 { separator }
                    Button { Task { await pick(TripStop(name: p.name, coordinate: p.coordinate)) } } label: {
                        line(icon: p.kind == .home ? "house.fill" : p.kind == .work ? "briefcase.fill" : "mappin",
                             tint: p.kind == .home ? Color(red: 0.13, green: 0.45, blue: 0.92)
                                 : p.kind == .work ? Color(red: 0.55, green: 0.36, blue: 0.20) : Color.tripRed(.light),
                             title: p.name, subtitle: p.subtitle)
                    }
                    .buttonStyle(.plain)
                    .disabled(adding)
                    .accessibilityIdentifier("stop-recent")
                }
            }
        }
    }

    private var results: some View {
        group {
            ForEach(Array(search.results.prefix(8).enumerated()), id: \.element) { i, r in
                if i > 0 { separator }
                Button { Task { await choose(r) } } label: {
                    line(icon: "mappin", tint: Color.tripRed(.light), title: r.title, subtitle: r.subtitle)
                }
                .buttonStyle(.plain)
                .disabled(adding)
                .accessibilityIdentifier("stop-result")
            }
        }
    }

    private func pick(_ stop: TripStop) async {
        adding = true
        defer { adding = false }
        error = nil
        if let problem = await add(stop) { error = problem } else { dismiss() }
    }

    private func drop(_ stop: TripStop) async {
        adding = true
        defer { adding = false }
        error = await remove(stop)
    }

    private func choose(_ completion: MKLocalSearchCompletion) async {
        adding = true
        defer { adding = false }
        error = nil
        do {
            let request = MKLocalSearch.Request(completion: completion)
            if let near { request.region = MKCoordinateRegion(center: near, latitudinalMeters: 20_000, longitudinalMeters: 20_000) }
            let items = try await MKLocalSearch(request: request).start().mapItems
            let here = near.map { CLLocation(latitude: $0.latitude, longitude: $0.longitude) }
            let item = here.map { h in items.min { $0.location.distance(from: h) < $1.location.distance(from: h) } } ?? items.first
            guard let item else { error = "Couldn't find that place"; return }
            if let problem = await add(TripStop(name: item.name ?? completion.title, coordinate: item.location.coordinate)) {
                error = problem
            } else {
                dismiss()
            }
        } catch {
            self.error = "Couldn't find that place: \(error.localizedDescription)"
        }
    }
}
