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
    var late: Int { live && aimed > 0 ? OutsideClock.delay(dep, aimed) : 0 }
    var time: String { OutsideClock.hm(date) }

    /// All of it in one sentence, for VoiceOver.
    func spoken(_ w: OutsideWords) -> String {
        var parts = [time, "\(w.mode(line.mode)) \(line.label)", OutsideWords.fill(w.to, to)]
        if cancelled { parts.append(w.cancelled) }
        else if late > 0 { parts.append(OutsideWords.fill(
            w.late,
            String(late)
        )) } else if late < 0 { parts.append(SignedNumber.text(
            late,
            amount: "\(abs(late)) \(w.minutes)",
            isRightToLeft: false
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
        Rules.ask(.board, ["delay": [expected, planned]], as: Int.self)!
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
                departures: snapshot(now, rows: d).keep.map { d[$0] },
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
    private struct Snapshot: Decodable {
        struct Row: Decodable { let index: Int }
        let rows: [Row]
        let keep: [Int]
        let dates: [Double]
        let next: Double
        let listed: Int
        let limit: Int
    }

    private func snapshot(_ now: Date, rows: [OutsideDeparture]? = nil) -> Snapshot {
        struct Departure: Encodable {
            let dep, aimed: UInt32
            let live: Bool
        }
        struct Input: Encodable {
            let now: Double
            let rows: [Departure]
            let night, unknown: Bool
            let fails, same: Int
        }
        let input = Input(now: now.timeIntervalSince1970, rows: (rows ?? departures).map {
            Departure(dep: $0.dep, aimed: $0.aimed, live: $0.live)
        }, night: OutsideClock.isNight(now), unknown: isUnknown, fails: fails, same: same)
        return Rules.ask(.board, ["snapshot": input], as: Snapshot.self)!
    }

    func upcoming(_ now: Date) -> [OutsideDeparture] {
        snapshot(now).rows.map { departures[$0.index] }
    }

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

    /// Rust supplies the departures that fit this timeline and a final frame after the last one leaves.
    func ahead(from now: Date) -> (board: KeptBoard, dates: [Date], next: Date, limit: Int) {
        let result = snapshot(now)
        var board = self
        if result.listed > 0 {
            board.departures = result.rows.prefix(result.listed).map { departures[$0.index] }
        }
        return (board, result.dates.map { Date(timeIntervalSince1970: $0) },
                Date(timeIntervalSince1970: result.next), result.limit)
    }

    func nextAsk(_ now: Date) -> Date {
        Date(timeIntervalSince1970: snapshot(now).next)
    }
}

nonisolated enum OutsideBoardError: Error, Equatable {
    /// The engine has no stop of that id.
    case unknownStop
    /// No answer, or not one of the engine's.
    case noAnswer(String)
}
