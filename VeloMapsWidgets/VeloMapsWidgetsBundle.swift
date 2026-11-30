import SwiftUI
import WidgetKit

@main
struct VeloMapsWidgetsBundle: WidgetBundle {
    var body: some Widget {
        RecentPlacesWidget()
        NavLiveActivity()
        SearchControl()
    }
}
