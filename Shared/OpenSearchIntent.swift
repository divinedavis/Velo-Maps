import AppIntents
import Foundation

/// Opens Velo Maps on the search screen ("Where to?"). Used by the Control Center control and
/// available in Shortcuts. It runs in the app (foreground), which opens search at once; it
/// also hands the system the app's search link, for when it runs in the widget extension.
struct OpenSearchIntent: AppIntent {
    static let title: LocalizedStringResource = "Search in Velo Maps"
    static let description = IntentDescription("Opens Velo Maps ready to search for a place.")
    static let supportedModes: IntentModes = .foreground(.immediate)

    @MainActor
    func perform() async throws -> some IntentResult & OpensIntent {
        SearchRequests.post()
        return .result(opensIntent: OpenURLIntent(DeepLink.search.url))
    }
}

/// Search asked for by an intent. The app installs `handler` at launch; until then (or in the
/// widget extension, where there is no app) a request waits in `pending`.
@MainActor
enum SearchRequests {
    static var handler: (() -> Void)? {
        didSet { if pending, let handler { pending = false; handler() } }
    }
    private(set) static var pending = false

    static func post() {
        if let handler { handler() } else { pending = true }
    }
}
