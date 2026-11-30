import Foundation

/// Links into the app from its widget and Control Center control (velomaps://…).
///
/// Only two shapes are accepted, and neither carries free-form data: a link can open the
/// search screen, or start a trip to a place that is ALREADY saved on this phone (by its id).
/// Any other app or web page can open these links too, so a link can never route somewhere
/// the rider hasn't chosen before, put text on screen, or reach anything else.
enum DeepLink: Equatable {
    /// Home with the search field open ("Where to?").
    case search
    /// Start a trip to the saved or recent place with this id.
    case navigate(placeID: UUID)

    static let scheme = "velomaps"

    init?(url: URL) {
        guard url.scheme?.lowercased() == Self.scheme,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        switch parts.host?.lowercased() {
        case "search":
            self = .search
        case "navigate":
            guard let raw = parts.queryItems?.first(where: { $0.name == "id" })?.value,
                  raw.count == 36, let id = UUID(uuidString: raw) else { return nil }
            self = .navigate(placeID: id)
        default:
            return nil
        }
    }

    var url: URL {
        switch self {
        case .search: return URL(string: "\(Self.scheme)://search")!
        case .navigate(let id): return URL(string: "\(Self.scheme)://navigate?id=\(id.uuidString)")!
        }
    }
}
