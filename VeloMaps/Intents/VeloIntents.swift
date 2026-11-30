import AppIntents
import Foundation

// Siri and Shortcuts on iOS 26 and later. Each intent hands its work to IntentActions, which
// drives the same trip code as the buttons on screen. iOS 27 adds Apple's maps-schema
// versions of these (MapsSchemaIntents.swift), which Siri understands without set phrases.

/// The four things the "+" menu reports, for Siri and Shortcuts.
enum IncidentKind: String, AppEnum {
    case pothole, police, accident, roadClosed

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Incident"
    // Literal symbol names (the metadata needs them at build time); the same as ReportKind.icon.
    static let caseDisplayRepresentations: [IncidentKind: DisplayRepresentation] = [
        .pothole: DisplayRepresentation(title: "Pothole", image: .init(systemName: "exclamationmark.triangle.fill")),
        .police: DisplayRepresentation(title: "Police", image: .init(systemName: "light.beacon.max.fill")),
        .accident: DisplayRepresentation(title: "Accident", image: .init(systemName: "car.side.rear.and.collision.and.car.side.front")),
        .roadClosed: DisplayRepresentation(title: "Road closed", image: .init(systemName: "xmark.octagon.fill")),
    ]

    var report: ReportKind {
        switch self {
        case .pothole: .pothole
        case .police: .police
        case .accident: .accident
        case .roadClosed: .closure
        }
    }
}

/// Start turn-by-turn directions from here to a place. Opens the app on the driving screen.
struct NavigateIntent: AppIntent {
    static let title: LocalizedStringResource = "Navigate to a Place"
    static let description = IntentDescription("Starts turn-by-turn directions in Velo Maps from where you are.")
    static let supportedModes: IntentModes = .foreground(.immediate)

    @Parameter(title: "Place", requestValueDialog: "Where to?")
    var place: VeloPlaceEntity

    static var parameterSummary: some ParameterSummary { Summary("Navigate to \(\.$place)") }

    init() {}
    init(place: VeloPlaceEntity) { self.place = place }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let said = try await IntentActions.navigate(to: place.place, using: IntentActions.controller())
        return .result(value: said, dialog: "\(said)")
    }
}

/// Share the trip's ETA: opens the app's share sheet with where you're going and when you'll
/// get there (the same text as the Share ETA button on the trip card).
struct ShareETAIntent: AppIntent {
    static let title: LocalizedStringResource = "Share ETA"
    static let description = IntentDescription("Shares where you're driving to and when you'll arrive.")
    static let supportedModes: IntentModes = .foreground(.immediate)

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let said = try IntentActions.shareETA(using: IntentActions.controller())
        return .result(value: said, dialog: "\(said)")
    }
}

/// Report something on the road where the car is now, like the "+" menu.
struct ReportIncidentIntent: AppIntent {
    static let title: LocalizedStringResource = "Report an Incident"
    static let description = IntentDescription("Marks a pothole, police, an accident or a closed road where you are on your trip.")
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Incident", requestValueDialog: "What do you want to report?")
    var kind: IncidentKind

    static var parameterSummary: some ParameterSummary { Summary("Report \(\.$kind)") }

    init() {}
    init(kind: IncidentKind) { self.kind = kind }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let said = try IntentActions.report(kind.report, using: IntentActions.controller())
        return .result(value: said, dialog: "\(said)")
    }
}

/// One step, no questions: a pothole where the car is now (owner, 11/7: pothole is one tap).
struct ReportPotholeIntent: AppIntent {
    static let title: LocalizedStringResource = "Report a Pothole"
    static let description = IntentDescription("Marks a pothole where you are on your trip.")
    static let supportedModes: IntentModes = .background

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let said = try IntentActions.report(.pothole, using: IntentActions.controller())
        return .result(value: said, dialog: "\(said)")
    }
}

/// End the trip under way.
struct StopNavigationIntent: AppIntent {
    static let title: LocalizedStringResource = "Stop Navigation"
    static let description = IntentDescription("Ends the trip under way in Velo Maps.")
    static let supportedModes: IntentModes = .background

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let said = try IntentActions.stop(using: IntentActions.controller())
        return .result(value: said, dialog: "\(said)")
    }
}

/// Phrases that work with no setup ("Report a pothole in Velo Maps").
struct VeloShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: NavigateIntent(), phrases: [
            "Navigate to \(\.$place) with \(.applicationName)",
            "Take me to \(\.$place) with \(.applicationName)",
            "Directions to \(\.$place) in \(.applicationName)",
            "Navigate with \(.applicationName)",
        ], shortTitle: "Navigate", systemImageName: "arrow.triangle.turn.up.right.diamond.fill")
        AppShortcut(intent: ReportPotholeIntent(), phrases: [
            "Report a pothole in \(.applicationName)",
            "Report a pothole with \(.applicationName)",
            "Mark a pothole in \(.applicationName)",
        ], shortTitle: "Report Pothole", systemImageName: "exclamationmark.triangle.fill")
        AppShortcut(intent: ReportIncidentIntent(), phrases: [
            "Report \(\.$kind) in \(.applicationName)",
            "Report an incident in \(.applicationName)",
        ], shortTitle: "Report Incident", systemImageName: "exclamationmark.bubble.fill")
        AppShortcut(intent: ShareETAIntent(), phrases: [
            "Share my ETA with \(.applicationName)",
            "Share my ETA in \(.applicationName)",
        ], shortTitle: "Share ETA", systemImageName: "person.wave.2.fill")
        AppShortcut(intent: StopNavigationIntent(), phrases: [
            "Stop navigation in \(.applicationName)",
            "End my trip in \(.applicationName)",
        ], shortTitle: "Stop Navigation", systemImageName: "xmark.circle.fill")
        AppShortcut(intent: OpenSearchIntent(), phrases: [
            "Search in \(.applicationName)",
        ], shortTitle: "Search", systemImageName: "magnifyingglass")
    }
}
