import Foundation

/// The watch app's own texts. Like `OutsideWords` written by the iPhone's app in its language, and in the watch's before that.
nonisolated struct WatchWords: Codable, Hashable, Sendable {
    var nearby, search, start, end, steps, places, onPhone, noWay, asking, noPlace, allowPosition, exactPosition,
        noPosition, tryAgain, now: String
    /// Of the trip: "Time to leave", "Your ride leaves soon", "Get off now", "Arrived".
    var timeToLeave, rideSoon, getOffNow, arrived: String
    /// With "%@" where the stop goes.
    var changeAt, getOffAt: String
    var way, otherWay, nothing, locating, noTrip, noNotices: String
    /// With "%@" where the other trip goes to.
    var insteadOf: String
    /// The ways to a place: the server did not answer. With "%@" the stop they leave from, where that is not where one is.
    var failed, from: String
    /// "By the timetable, no live data"
    var timetable: String

    static var own: WatchWords {
        let x = "%@"
        return WatchWords(
            nearby: String(localized: "Nearby"), search: String(localized: "Search"),
            start: String(localized: "Start"), end: String(localized: "End"),
            steps: String(localized: "Steps"), places: String(localized: "Places"),
            onPhone: String(localized: "Open on iPhone"),
            noWay: String(localized: "No connections found."),
            asking: String(localized: "Looking for connections…"),
            noPlace: String(localized: "Set Home and Work in Santiago on your iPhone. They then show here."),
            allowPosition: String(
                localized: "Santiago needs your position for this. Allow it in the watch’s Settings."
            ),
            exactPosition: String(
                localized: "Santiago needs your exact position for this. Switch on Precise Location in the watch’s Settings."
            ),
            noPosition: String(localized: "No location found"),
            tryAgain: String(localized: "Try again"),
            now: String(localized: "Now"),
            timeToLeave: String(localized: "Time to leave"), rideSoon: String(localized: "Your ride leaves soon"),
            getOffNow: String(localized: "Get off now"), arrived: String(localized: "Arrived"),
            changeAt: String(localized: "Change at \(x)"), getOffAt: String(localized: "Get off at \(x)"),
            way: String(localized: "Directions"), otherWay: String(localized: "Find another way"),
            nothing: String(localized: "No results"), locating: String(localized: "Finding where you are…"),
            noTrip: String(localized: "No journey is being followed."),
            noNotices: String(localized: "Notifications are off"),
            insteadOf: String(localized: "Instead of the journey to \(x)?"),
            failed: String(localized: "Connections could not be loaded"), from: String(localized: "from \(x)"),
            timetable: String(localized: "By the timetable, no live data")
        )
    }
}

/// iPhone and watch are not updated at the same moment: a text the other one does not have yet comes in the watch's own language, and the rest of the letter is read.
nonisolated extension WatchWords {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self = .own
        func read(_ key: CodingKeys, _ text: WritableKeyPath<WatchWords, String>) {
            if let s = try? c.decode(String.self, forKey: key) { self[keyPath: text] = s }
        }
        read(.nearby, \.nearby); read(.search, \.search); read(.start, \.start); read(.end, \.end)
        read(.steps, \.steps); read(.places, \.places); read(.onPhone, \.onPhone); read(.noWay, \.noWay)
        read(.asking, \.asking); read(.noPlace, \.noPlace); read(.allowPosition, \.allowPosition)
        read(.exactPosition, \.exactPosition); read(.noPosition, \.noPosition); read(.tryAgain, \.tryAgain); read(
            .now,
            \.now
        )
        read(.timeToLeave, \.timeToLeave); read(.rideSoon, \.rideSoon); read(.getOffNow, \.getOffNow)
        read(.arrived, \.arrived); read(.changeAt, \.changeAt); read(.getOffAt, \.getOffAt)
        read(.way, \.way); read(.otherWay, \.otherWay); read(.nothing, \.nothing); read(.locating, \.locating)
        read(.noTrip, \.noTrip); read(.noNotices, \.noNotices); read(.insteadOf, \.insteadOf)
        read(.failed, \.failed); read(.from, \.from); read(.timetable, \.timetable)
    }
}
