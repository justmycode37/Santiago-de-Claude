import AppIntents
import SwiftUI

/// "Trip to work", from where you are. (Those the controls run too are in SantiagoShared/Intents.)
struct TripToWorkIntent: AppIntent {
    static let title: LocalizedStringResource = "Trip to work"
    static let description = IntentDescription("Plans the trip to work from where you are.")
    static let supportedModes: IntentModes = .foreground

    @MainActor func perform() async throws -> some IntentResult {
        OutsideActions.open?(.work)
        return .result()
    }
}

/// The trip to one of the saved places; also what a tap on one in Spotlight does.
struct PlanTripIntent: OpenIntent {
    static let title: LocalizedStringResource = "Trip to a saved place"
    static let description = IntentDescription("Plans the trip to one of your saved places from where you are.")
    static let supportedModes: IntentModes = .foreground
    /// (Siri would else name your places to anybody who holds the locked iPhone)
    static let authenticationPolicy = IntentAuthenticationPolicy.requiresAuthentication
    static var parameterSummary: some ParameterSummary { Summary("Plan a trip to \(\.$target)") }

    @Parameter(title: "Place", requestValueDialog: "Where to?") var target: SavedPlaceEntity

    @MainActor func perform() async throws -> some IntentResult {
        OutsideActions.open?(target.place.link)
        return .result()
    }
}

/// A stop's board in the app.
struct OpenDeparturesIntent: AppIntent {
    static let title: LocalizedStringResource = "Open departures"
    static let description = IntentDescription("Opens the departures of a stop in Santiago.")
    static let supportedModes: IntentModes = .foreground
    static var parameterSummary: some ParameterSummary { Summary("Open the departures of \(\.$stop)") }

    @Parameter(title: "Stop", requestValueDialog: "Which stop?") var stop: StopEntity

    @MainActor func perform() async throws -> some IntentResult {
        OutsideActions.open?(stop.stop.link)
        return .result()
    }
}

/// The next departures of a stop, said and shown without opening the app.
struct NextDeparturesIntent: AppIntent {
    static let title: LocalizedStringResource = "Next departures"
    static let description = IntentDescription("Says and shows the next departures of a stop.")
    static let supportedModes: IntentModes = .background
    static var parameterSummary: some ParameterSummary { Summary("Next departures of \(\.$stop)") }

    @Parameter(title: "Stop", requestValueDialog: "Which stop?") var stop: StopEntity

    func perform() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetView {
        let state = OutsideStore.shared.state, answer = await OutsideBoard.load(stop.stop, client: .shared)
        // (which are still to come is told by the timetable's time, also where the phone's clock is wrong; the times said are the timetable's own)
        let now = Date.now.addingTimeInterval(OutsideStore.shared.clockError)
        let kept = OutsideStore.shared.board(of: stop.stop.uic) ?? KeptBoard(tried: now)
        let board = kept.after(answer, now: now)
        let shown = BoardShown(stop: stop.stop, board: board, words: state.words, now: now)
        return .result(
            dialog: dialog(board, now: now),
            view: BoardSnippet(shown: shown, isRightToLeft: state.isRightToLeft)
        )
    }

    /// In the language of Siri, not the app's: it is said.
    private func dialog(_ board: KeptBoard, now: Date) -> IntentDialog {
        let next = board.upcoming(now).filter { !$0.cancelled }
        guard let a = next.first else {
            return board.isUnknown ? "Santiago has no departures for this stop." : board
                .fails > 0 ? "Departures could not be loaded." : "No departures in the next hours."
        }
        guard next.count > 1
        else { return "The next departure from \(stop.stop.name): \(a.line.label) to \(a.to) at \(a.time)." }
        let b = next[1]
        return "The next departures from \(stop.stop.name): \(a.line.label) to \(a.to) at \(a.time), then \(b.line.label) to \(b.to) at \(b.time)."
    }
}

/// What Siri, Spotlight and the Shortcuts app offer without being set up. The phrases in the other languages: Resources/AppShortcuts.xcstrings.
struct SantiagoShortcuts: AppShortcutsProvider {
    static let shortcutTileColor = ShortcutTileColor.teal

    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: TripHomeIntent(), phrases: [
            "Take me home with \(.applicationName)", "Trip home with \(.applicationName)",
            "Plan my trip home in \(.applicationName)",
        ], shortTitle: "Trip home", systemImageName: "house") // (only the system's symbols can stand here)
        AppShortcut(intent: TripToWorkIntent(), phrases: [
            "Take me to work with \(.applicationName)", "Trip to work with \(.applicationName)",
            "Plan my trip to work in \(.applicationName)",
        ], shortTitle: "Trip to work", systemImageName: "briefcase")
        AppShortcut(intent: PlanTripIntent(), phrases: [
            "Plan a trip with \(.applicationName)", "Take me to \(\.$target) with \(.applicationName)",
            "Plan a trip to \(\.$target) with \(.applicationName)",
        ], shortTitle: "Trip to a saved place", systemImageName: "star")
        AppShortcut(intent: NearbyDeparturesIntent(), phrases: [
            "Departures near me in \(.applicationName)", "Show departures near me in \(.applicationName)",
            "What leaves near me in \(.applicationName)",
        ], shortTitle: "Departures near you", systemImageName: "tram")
        AppShortcut(intent: NextDeparturesIntent(), phrases: [
            "Next departures in \(.applicationName)", "Next departures from \(\.$stop) in \(.applicationName)",
            "What leaves from \(\.$stop) in \(.applicationName)",
        ], shortTitle: "Next departures", systemImageName: "clock")
        AppShortcut(intent: SearchIntent(), phrases: [
            "Search in \(.applicationName)", "Find a place in \(.applicationName)",
            "Search for a trip in \(.applicationName)",
        ], shortTitle: "Search", systemImageName: "magnifyingglass")
    }
}
