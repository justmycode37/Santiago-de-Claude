import Foundation

// What the iPhone and the watch tell each other (docs/watch.md). The watch asks the engine itself; from the iPhone it has what only that knows: the saved
// places, the journeys, how one likes to travel, and what the followed trip says now.

/// All the watch has from the iPhone, the newest in place of the one before (`updateApplicationContext`).
nonisolated struct WatchNews: Codable, Equatable, Sendable {
    /// When it was written, by the iPhone's clock (Unix seconds): an older one never takes the place of a newer one.
    var at: Double
    /// Words, engine and the saved places without where they are: the same the widgets have.
    var state: OutsideState
    var words: WatchWords
    /// Where the saved places are, by `OutsidePlace.id`. Only between the two devices, and on the watch only in the app's own store.
    var spots: [String: WatchSpot] = [:]
    /// The followed one and the next of the saved ones.
    var journeys: [OutsideJourney] = []
    /// The stops that are starred, and the one opened last.
    var stops: [OutsideStop] = []
    /// How one likes to travel: the engine's `PlanOptions` as the iPhone sends them itself, put into the watch's own requests as they are.
    var options = Data()
    /// What the followed trip says now; nil: none is followed.
    var trip: WatchTrip?

    static let key = "news.v1"
}

/// The two apps are not always of the same version: what the other one does not know yet, or no longer, is left out, and the rest is still read.
nonisolated extension WatchNews {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            at: try c.decode(Double.self, forKey: .at),
            state: try c.decode(OutsideState.self, forKey: .state),
            words: OutsideState.filled(.own, try? c.decode([String: String].self, forKey: .words)),
            spots: (try? c.decode([String: WatchSpot].self, forKey: .spots)) ?? [:],
            journeys: (try? c.decode([OutsideJourney].self, forKey: .journeys)) ?? [],
            stops: (try? c.decode([OutsideStop].self, forKey: .stops)) ?? [],
            options: (try? c.decode(Data.self, forKey: .options)) ?? Data(),
            trip: try? c.decode(WatchTrip.self, forKey: .trip)
        )
    }
}

/// Where a saved place is.
nonisolated struct WatchSpot: Codable, Hashable, Sendable {
    var latitude: Double
    var longitude: Double
    /// The engine's id of a station.
    var station: String?
}

/// The followed trip as the Live Activity says it, sent as it changes while the watch app is in front (`sendMessage`), and with the news.
nonisolated struct WatchTrip: Codable, Equatable, Sendable {
    /// By the iPhone's clock.
    var at: Double
    var now: TripNow
    var words: TripNowWords
    /// When following it began, by the same clock: of two trips the one that was started last counts, and an "End" from the watch is only for what was followed by then.
    var since: Double?
}

/// What the watch asks of the iPhone.
nonisolated enum WatchAsk: Codable, Equatable, Sendable {
    /// Everything anew: the answer is a `WatchNews`.
    case news
    /// Follow no more.
    case end
    /// Open this in the app, once the iPhone is in hand (a notification there: an app cannot come to the front by itself).
    case open(OutsideLink)
}

/// How the two put it into a message: one entry, so that what a later version adds does not disturb.
nonisolated enum WatchParcel {
    static let news = "news", trip = "trip", ask = "ask"
    /// When it was asked (Unix seconds), beside what may arrive much later (`transferUserInfo`): "End" is not for a trip that was begun after it.
    static let at = "at"
    static func pack<T: Encodable>(_ value: T, as key: String) -> [String: Any] {
        (try? JSONEncoder().encode(value)).map { [key: $0] } ?? [:]
    }
    static func open<T: Decodable>(_ message: [String: Any], _ key: String, as: T.Type = T.self) -> T? {
        (message[key] as? Data).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
}
