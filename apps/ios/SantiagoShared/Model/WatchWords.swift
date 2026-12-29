import Foundation

/// The watch app's own texts. Like `OutsideWords` written by the iPhone's app in its language, and in the watch's before that.
nonisolated struct WatchWords: Codable, Hashable, Sendable {
    var nearby, search, start, end, steps, places, onPhone, noWay, asking, noPlace, allowPosition, tryAgain, now: String
    var way, otherWay, nothing, locating, noTrip: String

    static var own: WatchWords {
        WatchWords(
            nearby: String(localized: "Nearby"), search: String(localized: "Search"),
            start: String(localized: "Start"), end: String(localized: "End"),
            steps: String(localized: "Steps"), places: String(localized: "Places"),
            onPhone: String(localized: "Open on iPhone"),
            noWay: String(localized: "No connections found."),
            asking: String(localized: "Looking for connections…"),
            noPlace: String(localized: "Set Home and Work in Santiago on your iPhone. They then show here."),
            allowPosition: String(localized: "Santiago needs your position for this. Allow it in the watch’s Settings."),
            tryAgain: String(localized: "Try again"),
            now: String(localized: "Now"),
            way: String(localized: "Directions"),
            otherWay: String(localized: "Find another way"),
            nothing: String(localized: "No results"),
            locating: String(localized: "Finding where you are…"),
            noTrip: String(localized: "No journey is being followed.")
        )
    }
}

/// What an earlier version of the iPhone's app wrote is still read: a text it did not have comes in the watch's language until the two have spoken again.
nonisolated extension WatchWords {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self), own = Self.own
        func told(_ key: CodingKeys, _ mine: String) -> String {
            (try? c.decode(String.self, forKey: key)) ?? mine
        }
        self.init(
            nearby: told(.nearby, own.nearby), search: told(.search, own.search),
            start: told(.start, own.start), end: told(.end, own.end),
            steps: told(.steps, own.steps), places: told(.places, own.places),
            onPhone: told(.onPhone, own.onPhone), noWay: told(.noWay, own.noWay), asking: told(.asking, own.asking),
            noPlace: told(.noPlace, own.noPlace), allowPosition: told(.allowPosition, own.allowPosition),
            tryAgain: told(.tryAgain, own.tryAgain), now: told(.now, own.now),
            way: told(.way, own.way), otherWay: told(.otherWay, own.otherWay), nothing: told(.nothing, own.nothing),
            locating: told(.locating, own.locating), noTrip: told(.noTrip, own.noTrip)
        )
    }
}
