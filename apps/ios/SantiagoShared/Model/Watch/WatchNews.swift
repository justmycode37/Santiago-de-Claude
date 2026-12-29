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
    /// When the times of the followed one were heard last, to the second, by the same clock as `at`: its own `asOf` is in steps of ten minutes, so that it is not news
    /// all the time. nil: never yet, or an app that does not say it.
    var heard: Double?
    /// The stops to show: the one opened last, then the starred ones.
    var stops: [OutsideStop] = []
    /// The one opened last on the iPhone, which the complication shows; nil: there is none, or the history was cleared. (Never a starred one in its place.)
    var last: OutsideStop?
    /// How one likes to travel: the engine's `PlanOptions` as the iPhone sends them itself, put into the watch's own requests as they are.
    var options = Data()
    /// The setting "Less outside", which is not among them.
    var lessOutside = false
    /// What the followed trip says now; nil: none is followed.
    var trip: WatchTrip?

    static let key = "news.v1"
    /// So many stops at most; of the journeys as many as the widgets are told (`OutsideStore.maxJourneys`).
    static let maxStops = 12
}

/// The two apps are not always of the same version: what the other one does not know yet, or no longer, is left out, entry by entry, and the rest is still read.
nonisolated extension WatchNews {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self), state = try c.decode(OutsideState.self, forKey: .state)
        let ids = Set(state.places.map(\.id))
        self.init(
            at: try c.decode(Double.self, forKey: .at),
            state: state,
            words: (try? c.decode(WatchWords.self, forKey: .words)) ?? .own,
            // (of a place that is not there nobody has to know where it is)
            spots: (c.readable(byName: WatchSpot.self, forKey: .spots) ?? [:]).filter { ids.contains($0.key) },
            journeys: c.readable(forKey: .journeys, most: OutsideStore.maxJourneys),
            heard: try? c.decode(Double.self, forKey: .heard),
            stops: c.readable(forKey: .stops, most: Self.maxStops),
            last: try? c.decode(OutsideStop.self, forKey: .last),
            options: (try? c.decode(Data.self, forKey: .options)) ?? Data(),
            lessOutside: (try? c.decode(Bool.self, forKey: .lessOutside)) ?? false,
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
    /// Its rides (`Journey.ridesKey`): on the same trip they may be others by now.
    var rides: String?

    /// Whether the rides that came with `other` are those of this one. (What one of them does not say is held for the same.)
    func isSameWay(as other: WatchTrip?) -> Bool {
        func isSame<T: Equatable>(_ a: T?, _ b: T?) -> Bool {
            a == nil || b == nil || a == b
        }
        return isSame(since, other?.since) && isSame(rides, other?.rides)
    }
}

/// What the iPhone says of its trip between two letters.
nonisolated struct WatchTripWord: Codable, Equatable, Sendable {
    /// When it was said, by the same clock as the letters.
    var at: Double
    /// nil: it follows none any more.
    var trip: WatchTrip?
}

/// What the watch asks of the iPhone.
nonisolated enum WatchAsk: Codable, Equatable, Sendable {
    /// Everything anew: the answer is a `WatchNews`.
    case news
    /// Follow no more.
    case end
    /// Open this in the app, once the iPhone is in hand (a notification there: an app cannot come to the front by itself).
    case open(OutsideLink)

    /// Of two that wait for the iPhone the later one counts, where they are of one kind.
    func isSameKind(as other: WatchAsk) -> Bool {
        switch (self, other) {
        case (.news, .news), (.end, .end), (.open, .open): true
        default: false
        }
    }
}

/// How the two put it into a message: one entry, so that what a later version adds does not disturb.
nonisolated enum WatchParcel {
    /// A `WatchNews`, a `WatchTripWord`, a `WatchAsk`.
    static let news = "news", trip = "trip", ask = "ask"
    /// When it was asked (Unix seconds, by the timetable's clock), beside what may arrive much later (`transferUserInfo`): "End" is not for a trip that was begun after it.
    static let at = "at"
    /// What the system hands over off the main thread, one after the other, is taken in the same order. (Of two `Task`s nobody knows which is first.)
    static func inOrder(_ take: @escaping @MainActor @Sendable () -> Void) {
        DispatchQueue.main.async { MainActor.assumeIsolated { take() } }
    }
    static func pack<T: Encodable>(_ value: T, as key: String) -> [String: Any] {
        (try? JSONEncoder().encode(value)).map { [key: $0] } ?? [:]
    }
    static func open<T: Decodable>(_ message: [String: Any], _ key: String, as: T.Type = T.self) -> T? {
        (message[key] as? Data).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
}
