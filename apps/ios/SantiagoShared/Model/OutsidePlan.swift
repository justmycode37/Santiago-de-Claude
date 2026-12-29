import Foundation

/// Engine/Plan as the watch asks it: the next ways from here to a place, read as `OutsideTrip` reads a ride, without the app's generated messages. Each is an
/// `OutsideJourney`, so that what it says and how its live times are asked for is written once.
nonisolated enum OutsidePlan {
    /// - Parameters:
    ///   - options: the engine's `PlanOptions` as the iPhone sends them (`WatchNews.options`)
    ///   - time: when to leave (Unix seconds); nil: now
    static func load(
        from: WatchSpot,
        to: WatchSpot,
        name: String,
        options: Data,
        time: Double? = nil,
        engine: String,
        send: (URLRequest) async throws -> (Data, URLResponse) = OutsideBoard.send
    ) async throws -> [OutsideJourney] {
        []
    }
}
