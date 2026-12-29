import AppIntents

/// What the intents that open the app hand to it. They run in the app, which sets this as it starts (`AppRouter`); in the extensions it
/// stays empty.
@MainActor enum OutsideActions {
    static var open: ((OutsideLink) -> Void)?
}

#if !os(watchOS) // (the watch has no search control or search shortcut)
    /// "Search": the search field, with the text where one is given.
    struct SearchIntent: AppIntent {
        static let title: LocalizedStringResource = "Search"
        static let description = IntentDescription("Searches for a stop, a place or an address in Santiago.")
        static let supportedModes: IntentModes = .foreground
        static var parameterSummary: some ParameterSummary { Summary("Search for \(\.$text)") }

        @Parameter(title: "Text") var text: String?

        init() {}
        @MainActor func perform() async throws -> some IntentResult {
            OutsideActions.open?(.search(text ?? ""))
            return .result()
        }
    }
#endif

/// "Trip home", from where you are.
struct TripHomeIntent: AppIntent {
    static let title: LocalizedStringResource = "Trip home"
    static let description = IntentDescription("Plans the trip home from where you are.")
    static let supportedModes: IntentModes = .foreground

    init() {}
    @MainActor func perform() async throws -> some IntentResult {
        OutsideActions.open?(.home)
        return .result()
    }
}

/// The board of the stop nearest to you.
struct NearbyDeparturesIntent: AppIntent {
    static let title: LocalizedStringResource = "Departures near you"
    static let description = IntentDescription("Shows the departures of the stop nearest to you.")
    static let supportedModes: IntentModes = .foreground

    init() {}
    @MainActor func perform() async throws -> some IntentResult {
        OutsideActions.open?(.departures)
        return .result()
    }
}

/// The round arrow of a departures widget. iOS draws the widget again once it has run, and the widget then asks the engine.
struct RefreshBoardIntent: AppIntent {
    static let title: LocalizedStringResource = "New departures"
    static let isDiscoverable = false

    init() {}
    func perform() async throws -> some IntentResult {
        .result()
    }
}
