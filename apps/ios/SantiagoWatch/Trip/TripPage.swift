import Foundation

/// The trip as its pages draw it.
struct TripPage: Equatable {
    var now: TripNow
    var words: TripNowWords
    /// Its rides and times; nil: they are not known here.
    var journey: OutsideJourney?
    var isStale = false
    /// "As of 13:20", where nothing new has come for a while.
    var age: String? { isStale ? now.asOfText : nil }
    /// When it is drawn in another way: from then on to the second, and once the time has come.
    var turns: [Double] {
        now.until.map { [$0.timeIntervalSince1970 - TripNow.secondsS + 0.1, $0.timeIntervalSince1970] } ?? []
    }
}

extension WatchModel {
    /// nil: none is followed.
    var tripPage: TripPage? {
        #if DEBUG
            if let made = made.trip { return made }
        #endif
        return trip.now.map {
            TripPage(
                now: $0,
                words: trip.words ?? .own(words, watchWords, destination: trip.journey?.destination ?? ""),
                journey: trip.journey,
                isStale: trip.isStale
            )
        }
    }
    /// The watch would tell when to get off, and watchOS may not show it.
    var isSilent: Bool {
        #if DEBUG
            if made.isSilent { return true }
        #endif
        return trip.isSilent
    }
}

nonisolated extension TripNowWords {
    /// Of a trip the iPhone has not said a word of.
    static func own(_ w: OutsideWords, _ watch: WatchWords, destination: String) -> TripNowWords {
        TripNowWords(
            destination: destination, next: w.then, end: watch.end, stale: w.offline, arrival: w.arrival,
            then: w.then, minutes: w.minutes, leaveAt: w.leaveAt, leaveIn: w.leaveIn, otherWay: watch.otherWay
        )
    }
}
