import SwiftUI
import MapKit

/// What swiping the driving card up shows (owner, 11/28, from Apple Maps): four large buttons
/// — Add Stop, Share ETA, Report an Incident, Voice Controls. The map settings that used to
/// live here moved to the Map Modes sheet on the home screen.
struct TripActions: View {
    @ObservedObject var trip: Trip
    let onAddStop: () -> Void
    let onReport: () -> Void
    @AppStorage(SettingKey.voice) private var voice = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !trip.live { demoPicker }
            VStack(spacing: 0) {
                Button(action: onAddStop) {
                    ActionRow(icon: "plus", tint: ActionRow.blue, title: trip.stop == nil ? "Add Stop" : "Change Stop",
                              detail: trip.stop?.name)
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
                Button(action: onReport) {
                    ActionRow(icon: "exclamationmark.bubble.fill", tint: Color.tripRed(.light), title: "Report an Incident")
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("report-incident")
                divider
                Menu {
                    Picker("Voice", selection: $voice) {
                        Label("Voice On", systemImage: "speaker.wave.2.fill").tag(true)
                        Label("No Voice", systemImage: "speaker.slash.fill").tag(false)
                    }
                } label: {
                    ActionRow(icon: voice ? "speaker.wave.2.fill" : "speaker.slash.fill", tint: .gray,
                              title: "Voice Controls", detail: voice ? "On" : "Off")
                }
                .buttonStyle(.plain)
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

/// Add Stop: search for a place near the car; the trip then goes via it to the destination.
struct AddStopSheet: View {
    let near: CLLocationCoordinate2D?
    /// Adds the stop; nil when done, else what went wrong.
    let add: (TripStop) async -> String?
    @Environment(\.dismiss) private var dismiss
    @StateObject private var search = PlaceSearch()
    @State private var query = ""
    @State private var focused = true
    @State private var adding = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Add Stop").scaledFont(22, .bold).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark").scaledFont(15, .bold).frame(width: 36, height: 36)
                        .background(Color.primary.opacity(0.1), in: Circle())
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
                VStack(spacing: 0) {
                    ForEach(search.results.prefix(8), id: \.self) { r in
                        Button { Task { await choose(r) } } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "mappin.circle.fill").scaledFont(28).foregroundStyle(.blue)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(r.title).scaledFont(16, .semibold).foregroundStyle(.primary)
                                    if !r.subtitle.isEmpty {
                                        Text(r.subtitle).scaledFont(13).foregroundStyle(Color.primary.opacity(0.7)).lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(adding)
                        .accessibilityIdentifier("stop-result")
                        Divider().padding(.leading, 40)
                    }
                }
            }
        }
        .padding(20)
        .onAppear {
            if let near {
                search.region = MKCoordinateRegion(center: near, latitudinalMeters: 20_000, longitudinalMeters: 20_000)
            }
        }
        .onChange(of: query) { _, q in search.query = q }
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
