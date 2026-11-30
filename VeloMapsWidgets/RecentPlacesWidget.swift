import SwiftUI
import WidgetKit

struct RecentsEntry: TimelineEntry {
    let date: Date
    let places: [WidgetPlace]
}

/// One entry, refreshed by the app whenever its recents change (no polling).
struct RecentsProvider: TimelineProvider {
    static let sample = [
        WidgetPlace(id: UUID(), name: "Symphony Space", subtitle: "2537 Broadway"),
        WidgetPlace(id: UUID(), name: "Zabar's", subtitle: "2245 Broadway"),
        WidgetPlace(id: UUID(), name: "Central Park Zoo", subtitle: "East 64th Street"),
    ]

    func placeholder(in context: Context) -> RecentsEntry { RecentsEntry(date: Date(), places: Self.sample) }

    func getSnapshot(in context: Context, completion: @escaping (RecentsEntry) -> Void) {
        let mine = WidgetPlaces.load(from: WidgetPlaces.shared)
        completion(RecentsEntry(date: Date(), places: context.isPreview && mine.isEmpty ? Self.sample : mine))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<RecentsEntry>) -> Void) {
        completion(Timeline(entries: [RecentsEntry(date: Date(), places: WidgetPlaces.load(from: WidgetPlaces.shared))],
                            policy: .never))
    }
}

/// "Where to?" on the Home Screen: search, and (medium) up to three recent places, each one
/// tap from a trip.
struct RecentPlacesWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetPlaces.widgetKind, provider: RecentsProvider()) { entry in
            RecentPlacesView(entry: entry)
                .containerBackground(for: .widget) { Color(uiColor: .systemBackground) }
        }
        .configurationDisplayName("Where to?")
        .description("Search Velo Maps, or start a trip to a recent place.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct RecentPlacesView: View {
    let entry: RecentsEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .systemMedium: medium
        default: small
        }
    }

    /// Small widgets open one link: search. The newest recent is shown as a reminder.
    private var small: some View {
        VStack(alignment: .leading, spacing: 10) {
            WhereToPill()
            Spacer(minLength: 0)
            if let p = entry.places.first {
                Label { Text(p.name).font(.subheadline.weight(.semibold)).lineLimit(2) } icon: { RecentIcon() }
            } else {
                Text("Places you search for show up here.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .widgetURL(DeepLink.search.url)
    }

    private var medium: some View {
        VStack(alignment: .leading, spacing: 6) {
            Link(destination: DeepLink.search.url) { WhereToPill() }
            if entry.places.isEmpty {
                Spacer(minLength: 0)
                Text("Places you search for show up here, one tap from a trip.")
                    .font(.subheadline).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            } else {
                ForEach(entry.places) { p in
                    Link(destination: DeepLink.navigate(placeID: p.id).url) {
                        HStack(spacing: 10) {
                            RecentIcon()
                            VStack(alignment: .leading, spacing: 0) {
                                Text(p.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                                if !p.subtitle.isEmpty {
                                    Text(p.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "arrow.triangle.turn.up.right.circle.fill")
                                .font(.title3).foregroundStyle(veloRed)
                        }
                    }
                    .accessibilityLabel("Navigate to \(p.name)")
                }
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct WhereToPill: View {
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.subheadline.weight(.semibold))
            Text("Where to?").font(.subheadline.weight(.semibold))
            Spacer(minLength: 0)
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 12)
        .frame(height: 36)
        .background(Color.primary.opacity(0.08), in: Capsule())
        .accessibilityLabel("Search Velo Maps")
    }
}

private struct RecentIcon: View {
    var body: some View {
        Image(systemName: "clock.arrow.circlepath")
            .font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
            .frame(width: 26, height: 26)
            .background(veloRed, in: Circle())
            .accessibilityHidden(true)
    }
}
