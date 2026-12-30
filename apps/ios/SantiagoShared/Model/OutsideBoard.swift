import Foundation

/// The extension reads this snapshot prepared by the app’s departure board.
nonisolated struct OutsideDeparture: Codable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable { case platform, bay, pier }

    /// When it is expected to leave and when it was planned to, in Unix seconds (0: not known).
    var dep: UInt32
    var aimed: UInt32
    var live: Bool
    var cancelled: Bool
    var category: String
    var number: String
    var `operator`: String
    /// Where it goes: its headsign, else the direction.
    var to: String
    /// "7", "7AB", "H"; nil at a stop without them.
    var platform: String?
    /// The planned one, where it leaves from another today.
    var planned: String?
    var kind: Kind
    /// Whether `to` is its headsign: only that tells lines of the same number apart.
    var isSigned = true

    var date: Date { Date(timeIntervalSince1970: TimeInterval(dep)) }
    var line: ShownLine { ShownLine(category: category, number: number, operator: `operator`, to: isSigned ? to : "") }
    var late: Int { live && aimed > 0 ? max(0, OutsideClock.delay(dep, aimed)) : 0 }
    var time: String { OutsideClock.hm(date) }

    /// All of it in one sentence, for VoiceOver.
    func spoken(_ w: OutsideWords) -> String {
        var parts = [time, "\(w.mode(line.mode)) \(line.label)", OutsideWords.fill(w.to, to)]
        if cancelled { parts.append(w.cancelled) } else if late > 0 { parts.append(OutsideWords.fill(
            w.late,
            String(late)
        )) }
        if let platform { parts.append("\(w.noun(kind)) \(platform)"); if let planned { parts.append(OutsideWords.fill(
            w.instead,
            planned
        )) } }
        return parts.joined(separator: ", ")
    }
}

nonisolated enum OutsideClock {
    static func delay(_ expected: UInt32, _ planned: UInt32) -> Int {
        Int(expected / 60) - Int(planned / 60)
    }
    private static let format: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Europe/Zurich")
        f.dateFormat = "HH:mm"
        return f
    }()
    /// "14:05" in Swiss time, as everywhere in the app.
    static func hm(_ d: Date) -> String {
        format.string(from: d)
    }
    /// From 23 to 5 o'clock, when little runs.
    static func isNight(_ d: Date) -> Bool {
        Int(hm(d).prefix(2)).map { $0 >= 23 || $0 < 5 } ?? false
    }
}

/// A stop's board as a widget keeps it: the last answer, when it came, and what has gone wrong since.
nonisolated struct KeptBoard: Codable, Equatable, Sendable {
    var departures: [OutsideDeparture] = []
    /// When they were read; nil: never yet.
    var at: Date?
    /// When it was asked last, and how often in a row that failed.
    var tried: Date
    var fails = 0
    /// The engine does not know the stop.
    var isUnknown = false
    /// The last failure was the network's, not the engine's.
    var isOffline = false
    /// How often in a row an answer said nothing new.
    var same = 0

    /// The board after an ask.
    func after(_ answer: Result<[OutsideDeparture], Error>, now: Date) -> KeptBoard {
        switch answer {
        case .success(let d):
            var b = KeptBoard(
                departures: d.filter { $0.date < now.addingTimeInterval(Self.keepsS) },
                at: now,
                tried: now
            )
            let old = upcoming(now), new = b.upcoming(now)
            if fails == 0, at != nil, new.count >= old.count, zip(old, new).allSatisfy(==) { b.same = same + 1 }
            return b
        case .failure(let e):
            var b = self
            (b.tried, b.fails, b.isUnknown, b.isOffline, b.same) = (
                now,
                fails + 1,
                (e as? OutsideBoardError) == .unknownStop,
                e is URLError,
                0
            )
            return b
        }
    }
    /// What leaves later is not kept.
    static let keepsS = 12 * 3600.0

    /// Those not gone yet, soonest first; one leaving now stays half a minute.
    func upcoming(_ now: Date) -> [OutsideDeparture] {
        departures
            .filter { $0.date >= now.addingTimeInterval(-Self.staysS) }.sorted { $0.dep < $1.dep }
    }
    static let staysS = 30.0

    // MARK: What it says

    /// "As of 09:41", "No connection · as of 09:41". (An engine that gives no answer is not a missing connection: the age says enough.)
    func status(_ w: OutsideWords) -> String {
        if isUnknown { return "" }
        let time = at.map(OutsideClock.hm)
        if fails > 0, isOffline { return time.map { OutsideWords.fill(w.offlineAsOf, $0) } ?? w.offline }
        return time.map { OutsideWords.fill(w.asOf, $0) } ?? ""
    }
    /// In place of the departures, where none is left to show.
    func empty(_ w: OutsideWords) -> String {
        isUnknown ? w.unknown : fails > 0 || at == nil ? w.failed : departures
            .isEmpty ? w.noDepartures : w.ranOut
    }

    // MARK: When

    /// The most pictures made ahead, and how far they are apart at least: an hour or more, long after the next ask should have come.
    static let maxEntries = 60, apartS = 60.0

    /// When the picture changes by itself: now, and each time a departure has gone (within a minute). However late iOS lets the widget ask
    /// again, none that has gone stays: the board that comes with the dates lists only those that go before the last of them, so that nothing
    /// is left in the last picture ("Tap for new departures.").
    func ahead(from now: Date) -> (board: KeptBoard, dates: [Date]) {
        var dates = [now], listed: [OutsideDeparture] = []
        for d in upcoming(now) {
            let gone = d.date.addingTimeInterval(Self.staysS + 1), last = dates.last ?? now
            if gone > last {
                if dates.count == Self.maxEntries { break }
                dates.append(max(gone, last.addingTimeInterval(Self.apartS)))
            }
            listed.append(d)
        }
        var board = self
        if !listed.isEmpty { board.departures = listed }
        return (board, dates)
    }

    /// When to ask again. iOS gives a widget some 40 to 70 asks a day, so: every 20 minutes while delays are known, else every half an hour,
    /// ten minutes later each time nothing was new, and once an hour at night, but sooner where the list ends before. Half an hour before the
    /// first departure where that is a while away, at the latest after three hours; after a failure in 5, 10, 20, 30 minutes.
    func nextAsk(_ now: Date) -> Date {
        if isUnknown { return now.addingTimeInterval(6 * 3600) }
        if fails > 0 { return now.addingTimeInterval(min(5 * pow(2, Double(min(fails, 4) - 1)), 30) * 60) }
        let next = upcoming(now), hour = 3600.0
        guard let first = next.first, let last = next.last else { return now.addingTimeInterval(hour) }
        let least = next.contains(where: \.live) ? 20 * 60.0 : 30 * 60
        let every = OutsideClock.isNight(now) ? hour : min(least + Double(same) * 600, hour)
        let ends = last.date.timeIntervalSince(now) + Self.staysS
        return now.addingTimeInterval(max(
            least,
            min(every, ends),
            min(first.date.timeIntervalSince(now) - 1800, 3 * hour)
        ))
    }
}

nonisolated enum OutsideBoardError: Error, Equatable {
    /// The engine has no stop of that id.
    case unknownStop
    /// No answer, or not one of the engine's.
    case noAnswer(String)
}
