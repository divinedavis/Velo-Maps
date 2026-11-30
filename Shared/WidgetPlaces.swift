import Foundation

/// What the Home Screen widget shows: up to three recent places, newest first. The app writes
/// this small copy into the shared App Group whenever its recents change; the widget only
/// reads it. Names and ids only, no coordinates: a widget tap opens the app, which looks the
/// place up in its own store by id (DeepLink.navigate).
struct WidgetPlace: Codable, Equatable, Identifiable {
    let id: UUID
    let name: String
    let subtitle: String
}

enum WidgetPlaces {
    static let appGroup = "group.com.divinedavis.velomaps"
    static let key = "widget.recents.v1"
    static let max = 3
    /// WidgetKit kind of the "Where to?" widget (the app reloads it after writing).
    static let widgetKind = "com.divinedavis.velomaps.recents"

    /// The App Group's defaults; nil if the group isn't in the signing entitlements.
    static var shared: UserDefaults? { UserDefaults(suiteName: appGroup) }

    static func save(_ places: [WidgetPlace], to defaults: UserDefaults?) {
        guard let defaults else { return }
        let list = Array(places.prefix(max))
        if let data = try? JSONEncoder().encode(list) { defaults.set(data, forKey: key) }
    }

    static func load(from defaults: UserDefaults?) -> [WidgetPlace] {
        guard let data = defaults?.data(forKey: key),
              let list = try? JSONDecoder().decode([WidgetPlace].self, from: data) else { return [] }
        return Array(list.prefix(max))
    }
}
