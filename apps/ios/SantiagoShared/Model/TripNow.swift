import Foundation

/// What the Live Activity shows of the followed journey. The app writes every word of it, in its own language, so that the extension
/// needs neither the journey nor the texts.
///
/// It answers the same questions at the same places in every state: what to do (`verb`), where (`place` and `sign`), by when (`until`),
/// with which line (`badge`, `detail`), and how far along the trip is (`legs`).
nonisolated struct TripNow: Codable, Hashable, Sendable {
    /// A line's badge, its colours as 0xRRGGBB.
    struct Badge: Codable, Hashable, Sendable {
        var label: String
        var symbol: String
        /// "Train", said before the label.
        var word: String
        var background: UInt32
        var foreground: UInt32
        /// An outline where the colour is the background's: on a dark card, and on a white one.
        var edge: UInt32?
        var lightEdge: UInt32?
    }
    /// A part of the trip's line: a ride in its colours, by day and by night, or a way on foot, a change or a wait (without any).
    struct Leg: Codable, Hashable, Sendable {
        var color: UInt32?
        var dark: UInt32?
        /// Where it ends on the line, in thousandths, and when, in seconds since the trip's start. It begins where the one before it ends.
        var to: Int
        var ends: Int
        /// (short: an activity holds 4 KB in all)
        enum CodingKeys: String, CodingKey { case color = "c", dark = "d", to = "w", ends = "t" }
    }
    /// How a warning looks: orange where there is little time, red where something has moved or is too late.
    enum Level: String, Codable, Sendable { case tight, late }
    enum Tone: String, Codable, Sendable { case walk, ride, getOff, trouble, arrived }
    /// What `until` is: when to set out, when the ride leaves, when they are there.
    enum Clock: String, Codable, Sendable { case leave, departure, arrival }

    var tone: Tone
    var symbol: String
    /// The whole of it in a sentence, for VoiceOver: "Walk to Platform 8", "Get off at Olten".
    var title: String
    /// What to do, in a word or two: "Walk", "Get off". Like all that follows here nil in an activity begun by an earlier version.
    var verb: String?
    /// The same where that has no room: "Get off" of "Get off now".
    var verbShort: String?
    /// After it, quiet: "240 m · level −3", "3 stops".
    var how: String?
    /// Where, as large as nothing else: "Platform", "Zürich HB".
    var place: String?
    /// The platform's number, drawn as its sign: "41/42".
    var sign: String?
    /// The line it is about, and what there is to know of it, what counts most first: what has no room is left out from the end.
    var badge: Badge?
    var detail: String?
    /// These two are about the way after this ride. Without a badge it is on foot.
    var isThen: Bool?
    /// A change of platform, not enough time: in place of `detail`.
    var warning: String?
    var warningLevel = Level.late
    /// What the clock runs down to. nil: there is nothing to wait for.
    var until: Date?
    var clock: Clock?
    /// The same as a time: "07:53", what it is the time of: "Leaves 07:53", and how late that is: "+3".
    var untilText: String?
    var untilLabel: String?
    var untilLate: String?
    /// There is little time to get there, or too little: the clock has that colour, wherever it stands.
    var haste: Level?
    /// The trip from its start to its end.
    var start: Date
    var end: Date
    var legs: [Leg]?
    /// "13:27", "+2".
    var arrival: String
    var late: String?
    /// It is time to get up and get off.
    var isNow: Bool?
    /// When the app looked at it last. Once nothing new comes, "As of 20:29" is said, and the traveller stays where they were on the line.
    var asOf: Date?
    var asOfText: String?
    /// One of the steps to come is shown for a moment, not the present one.
    var isAhead = false
    /// "Tomorrow", "Thu 31 Dec": the day of `untilText`, where that is not today (the widgets).
    var day: String?

    /// It with its times as the phone's clock has them, where that is `ahead` seconds behind the trip's. (What it says as text stays.)
    func onPhone(ahead: Double) -> TripNow {
        guard ahead != 0 else { return self }
        var n = self
        (n.until, n.start, n.end, n.asOf) = (
            until?.addingTimeInterval(-ahead),
            start.addingTimeInterval(-ahead),
            end.addingTimeInterval(-ahead),
            asOf?.addingTimeInterval(-ahead)
        )
        return n
    }

    // MARK: The clock

    /// How the time left is shown. It runs by itself between two looks of the app.
    enum Left: Equatable, Sendable {
        case none
        /// Long until then, or past: the time itself.
        case time(String)
        /// "24 min". (Not "24:10": beside a departure at 21:14 that is read as a time of day.)
        case minutes(ClosedRange<Date>)
        /// "4:12", where every second counts.
        case seconds(ClosedRange<Date>)
    }
    static let countsS = 3600.0, secondsS = 300.0

    /// (From one look at the time: a range that ends before it begins ends the extension.)
    func left(now: Date) -> Left {
        if let until, until > now,
           until.timeIntervalSince(now) < Self
               .countsS
        {
            return until.timeIntervalSince(now) < Self.secondsS ? .seconds(now ... until) : .minutes(now ... until)
        }
        return untilText.map { .time($0) } ?? .none
    }

    // MARK: The line

    /// Where on the line, 0…1, the traveller is by the clock; nil before the trip and after it.
    func place(now: Date) -> Double? {
        let t = now.timeIntervalSince(start)
        guard let legs, t >= 0, t < end.timeIntervalSince(start) else { return nil }
        var from = (at: 0.0, ends: 0.0)
        for l in legs {
            let to = (at: Double(l.to) / 1000, ends: Double(l.ends))
            if t < to.ends { return from.at + (to.at - from.at) * max(0, t - from.ends) / max(1, to.ends - from.ends) }
            from = to
        }
        return 1
    }

    /// What `detail` says, shorter from one to the next: the parts that count least go first, and before a time goes, "Platform 11 → 41/42" is
    /// "Platform 41/42".
    static func shorter(_ detail: String) -> [String] {
        let parts = detail.components(separatedBy: " · ")
        return parts.indices.reversed().flatMap { n -> [String] in
            let s = parts[...n].joined(separator: " · "), to = s.replacing(#/\S+ → /#, with: "")
            return s == to ? [s] : [s, to]
        }
    }
}

nonisolated extension TripNow.Badge {
    /// - Parameters:
    ///   - label: what it is called, where that is not what the timetable says
    ///   - word: "Train" in the app's language, where whoever asks speaks another one
    init(_ line: ShownLine, label: String? = nil, word: String? = nil) {
        let c = LineColors.color(for: line)
        self.init(
            label: label ?? line.label,
            symbol: line.mode.symbol,
            word: word ?? line.mode.word,
            background: c.bg,
            foreground: c.fg,
            edge: c.darkEdge,
            lightEdge: c.edge
        )
    }
}

/// What stays the same while the journey is followed.
nonisolated struct TripNowWords: Codable, Hashable, Sendable {
    var destination: String
    var next: String
    var end: String
    /// Shown once nothing new has come for a while, where it is not known since when.
    var stale: String
    var arrival: String
    /// They are of a language written from right to left. Like all that follows here nil in an activity begun by an earlier version.
    var isRightToLeft: Bool?
    /// "Then", before what comes after this ride; "min"; "Leave at" 07:42, "Leave in" 25 min.
    var then: String?
    var minutes: String?
    var leaveAt: String?
    var leaveIn: String?
    /// "Find another way", what is left to do where the trip no longer works.
    var otherWay: String?

    /// A line of parts ("200 m · Platform 7") in the order of their language.
    func line(_ s: String) -> String {
        LineOrder.line(s, isRightToLeft: isRightToLeft == true)
    }
}

// (Reading.swift)
nonisolated extension TripNow.Tone: OpenCases { static var other: Self { .ride } }
nonisolated extension TripNow.Level: OpenCases { static var other: Self { .late } }
nonisolated extension TripNow.Clock: OpenCases { static var other: Self { .arrival } }
