import AppIntents
import SwiftUI
import WidgetKit

/// Control Center / Lock Screen / Action button control: opens Velo Maps on search.
struct SearchControl: ControlWidget {
    static let kind = "com.divinedavis.velomaps.search-control"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: OpenSearchIntent()) {
                Label("Where to?", systemImage: "arrow.triangle.turn.up.right.diamond.fill")
            }
        }
        .displayName("Velo Maps Search")
        .description("Opens Velo Maps ready to search for a place.")
    }
}
