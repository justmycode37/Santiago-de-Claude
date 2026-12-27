import ActivityKit
import AppIntents

/// The followed journey as a Live Activity (docs/live.md).
nonisolated struct TripActivityAttributes: ActivityAttributes {
    typealias ContentState = TripNow
    var words: TripNowWords
}

/// What the buttons of the Live Activity do. They run in the app, which sets this as it starts; in the extension it stays empty.
@MainActor enum TripActivityActions {
    static var end: (() async -> Void)?
    static var next: (() async -> Void)?
}

/// "End": the journey is followed no more.
struct EndTripIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "End following"
    static let isDiscoverable = false
    init() {}
    func perform() async throws -> some IntentResult {
        await TripActivityActions.end?()
        return .result()
    }
}

/// "Next": a look at the step after the one shown.
struct NextStepIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Next step"
    static let isDiscoverable = false
    init() {}
    func perform() async throws -> some IntentResult {
        await TripActivityActions.next?()
        return .result()
    }
}
