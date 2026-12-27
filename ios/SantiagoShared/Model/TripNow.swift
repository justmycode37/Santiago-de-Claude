import Foundation

/// What the Live Activity shows of the followed journey. The app writes every word of it, in its own language, so that the extension
/// needs neither the journey nor the texts.
nonisolated struct TripNow: Codable, Hashable, Sendable {
    /// A line's badge, its colours as 0xRRGGBB.
    struct Badge: Codable, Hashable, Sendable {
        var label: String
        var symbol: String
        /// "Train", said before the label.
        var word: String
        var background: UInt32
        var foreground: UInt32
        /// An outline where the colour is the background's.
        var edge: UInt32?
    }
    /// How a warning looks: orange where there is little time, red where something has moved or is too late.
    enum Level: String, Codable, Sendable { case tight, late }
    enum Tone: String, Codable, Sendable { case walk, ride, getOff, trouble, arrived }

    var tone: Tone
    var symbol: String
    /// "Walk to Platform 8", "Get off at Olten".
    var title: String
    /// "120 m", before the title.
    var distance: String?
    var badge: Badge?
    /// "to St. Gallen · Platform 8", "3 stops · Next stop Olten".
    var detail: String?
    /// A change of platform, not enough time.
    var warning: String?
    var warningLevel = Level.late
    /// "Change to S11 at Platform 43/44, 13:28".
    var next: String?
    /// What the clock runs down to: the departure waited for, the arrival on board. nil: there is nothing to wait for.
    var until: Date?
    /// The same as a time: shown when it is long until then.
    var untilText: String?
    /// The trip from its start to its end, for the bar that goes on by itself.
    var start: Date
    var end: Date
    /// "13:27", "+2 min".
    var arrival: String
    var late: String?
    /// One of the steps to come is shown for a moment, not the present one.
    var isAhead = false

    /// It with its times as the phone's clock has them, where that is `ahead` seconds behind the trip's. (What it says as text stays.)
    func onPhone(ahead: Double) -> TripNow {
        guard ahead != 0 else { return self }
        var n = self
        (n.until, n.start, n.end) = (until?.addingTimeInterval(-ahead), start.addingTimeInterval(-ahead), end.addingTimeInterval(-ahead))
        return n
    }

    /// The clock runs in minutes and seconds for the last hour.
    static let countsS = 3600.0
    /// From `now` to what it waits for, where the clock runs. (From one look at the time: a range that ends before it begins ends the extension.)
    func countdown(now: Date) -> ClosedRange<Date>? { until.flatMap { $0 > now && $0.timeIntervalSince(now) < Self.countsS ? now...$0 : nil } }
}

/// What stays the same while the journey is followed.
nonisolated struct TripNowWords: Codable, Hashable, Sendable {
    var destination: String
    var next: String
    var end: String
    /// Shown once nothing new has come for a while.
    var stale: String
    var arrival: String
    /// They are of a language written from right to left; nil in an activity begun by an earlier version.
    var isRightToLeft: Bool?

    /// A line of parts ("200 m · Platform 7") in the order of their language.
    func line(_ s: String) -> String { LineOrder.line(s, isRightToLeft: isRightToLeft == true) }
}
