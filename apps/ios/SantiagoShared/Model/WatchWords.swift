import Foundation

/// The watch app's own texts. Like `OutsideWords` written by the iPhone's app in its language, and in the watch's before that.
nonisolated struct WatchWords: Codable, Hashable, Sendable {
    var nearby, search, start, end, steps, places, onPhone, noWay, asking, noPlace, allowPosition, tryAgain, now: String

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
            now: String(localized: "Now")
        )
    }
}
