import Foundation

// The list of journeys and the sheet's head (`optionRow`, `buildChain`, `firstAction`, `listBody` of
// apps/web/src/app/sheet-content.ts).

/// A journey's rides, longer walks and via, one after the other.
nonisolated struct JourneyChain: Hashable, Sendable {
    enum Item: Hashable, Sendable {
        /// `over`: longer than the maximum walk.
        case walk(minutes: Int, over: Bool)
        case ride(ShownLine)
        /// `seated`: the ride before goes through it.
        case via(String, seated: Bool)
    }
    var items: [Item]
    /// What did not fit: "+2".
    var more = 0
}

/// A row of the list.
nonisolated struct JourneyRowModel: Identifiable, Sendable {
    struct Board: Hashable, Sendable { var clock: String; var late: Int; var platform: QuayInfo }
    var id: String
    /// "Leave in 5 min", "On board", "Cancelled" or the time it starts.
    var title: String
    /// When it starts, on foot or from the platform: "09:32".
    var leave: String
    var cancelled: Bool
    /// Left, or cancelled: dimmed.
    var gone: Bool
    var arrive: String
    var nights: String?
    var gap: String?
    var warnings: [String] = []
    var chain: JourneyChain
    /// "56 min", "1 change".
    var duration: String
    var changes: String
    var board: Board?
    /// "Tight connection", "Missed connection".
    var flag: Spare.Level?
    /// "No longer stops at Olten": the stop where the traveller gets on or off.
    var skipped: String?
    var alert: (text: String, severity: Kante_V1_AlertSeverity)?
    /// Its text is not as the operator wrote it.
    var isAlertTranslated = false
    /// "walk estimated": the engine did not know the way of one.
    var guess: String?
    /// "This walk was not checked for stairs", where few of them or none are asked for.
    var stairs: String?
    var boardingNotice: JourneyNotes.BoardingNotice?
    /// "12 min outside", when asked for.
    var outside: String?
    var meeting: Meeting?
    /// "Tomorrow", above the first row of another day.
    var day: String?
    /// How full its fullest train is expected to be, where that is worth a word (`Crowding.row`).
    var crowd: Int?

    /// How strong a row is drawn that is `gone`; never the word "Cancelled".
    static let pale = 0.55

    /// "Leaves in 5 min", "On board": what the times do not say yet.
    var state: String? { title == leave || cancelled ? nil : title }
    /// When the first ride leaves, where the way to it comes before.
    var boards: String? { board.flatMap { $0.clock == leave ? nil : $0.clock } }

    var canRecommend: Bool { !cancelled && flag != .missed && skipped == nil }

    var flagText: String? {
        flag.map { $0 == .tight ? String(localized: "Tight connection") : String(localized: "Missed connection") }
    }
}

/// "Leave in 5 min": what to do first, on the sheet's head.
nonisolated struct FirstAction: Sendable {
    /// `lost`: the journey runs, and cannot be made any more.
    enum State: Sendable { case plain, onTime, late, gone, cancelled, lost }
    var text: String
    /// The stop after "On board · get off at".
    var stop: String?
    var state: State
    /// Where the engine holds it for worth a word (`Journey.saidLate`).
    var late: Int
    var platform: QuayInfo?
}

nonisolated extension JourneyTimeline {
    static func changesText(_ rides: Int, onFoot: String = String(localized: "On foot")) -> String {
        rides == 0 ? onFoot : rides == 1 ? String(localized: "Direct") : rides == 2 ? String(localized: "1 change") :
            String(localized: "\(rides - 1) changes")
    }

    private struct Departure: Decodable {
        enum Kind: String, Decodable { case clock, cancelled, aboard, left, now, soon }
        let kind: Kind, seconds: Int, gone: Bool

        static func read(_ seconds: Double, aboard: Bool = false, cancelled: Bool = false,
                         blocked: Bool = false) -> Departure
        {
            struct Query: Encodable { let seconds: Double, aboard: Bool, cancelled: Bool, blocked: Bool }
            let query = Query(seconds: seconds, aboard: aboard, cancelled: cancelled, blocked: blocked)
            return Rules.ask(.journey, ["departure": query]) ??
                Departure(kind: cancelled ? .cancelled : aboard ? .aboard : .clock, seconds: 0, gone: cancelled)
        }

        func text(onFoot: Bool) -> String {
            switch kind {
            case .clock: return ""
            case .cancelled: return String(localized: "Cancelled")
            case .aboard: return String(localized: "On board")
            case .left: return String(localized: "Left \(SwissTime.shortDuration(seconds)) ago")
            case .now: return onFoot ? String(localized: "Leave now") : String(localized: "Leaves now")
            case .soon:
                let left = SwissTime.shortDuration(seconds)
                return onFoot ? String(localized: "Leave in \(left)") : String(localized: "Leaves in \(left)")
            }
        }
    }

    func chain(limit: Int = .max, showLong: Bool = false) -> JourneyChain {
        let marks = viaMarks
        var items: [JourneyChain.Item] = []
        for (i, st) in steps.enumerated() {
            let here = marks.filter { $0.i == i }
            items += here.filter { !$0.after }.map { .via($0.via.place.title, seated: false) }
            if let n = st.ride { items.append(.ride(rides[n].line)) }
            else if st.isFoot {
                let long = showLong ? journey.longWalks(st.walks) : [],
                    over = st.walks.contains { long.contains($0.kind) }
                if rides.isEmpty || st.minutes > 3 || over { items.append(.walk(minutes: st.minutes, over: over)) }
            }
            items += here.filter(\.after).map { .via($0.via.place.title, seated: $0.seated) }
        }
        return limit < .max && items.count > limit + 1 ? JourneyChain(
            items: Array(items.prefix(limit)),
            more: items.count - limit
        ) : JourneyChain(items: items)
    }

    /// The spares a row warns of: every change, and the ride after the via once it is missed.
    func rowSpares(now: Double) -> [Spare] {
        steps.indices.compactMap { i in
            let s = steps[i].kind == .change ? spare(at: i, now: now) : viaSpare(at: i, now: now)
            return s.flatMap { steps[i].kind == .change || $0.level == .missed ? $0 : nil }
        }
    }
    /// The first ride ahead that cannot be reached in time, by its change or after the via, as while the trip is followed (`TripFollower.brokenChange`):
    /// a change that the engine holds for one that can be made is never lost.
    func lostChange(now: Double) -> Int? {
        for i in steps.indices {
            let isChange = steps[i].kind == .change
            guard let n = isChange ? steps[i].next : viaOnward(i), let s = isChange ? spare(at: i, now: now) : viaSpare(
                at: i,
                now: now
            ), s.level == .missed else { continue }
            // (behind the traveller, however they went on)
            let before = n > 0 ? rides[n - 1].to.live(arrival: true) : nil
            if now < max(rides[n].from.live(arrival: false) ?? 0, before ?? 0) { return n }
        }
        return nil
    }
    /// A change of it cannot be made any more.
    func isBroken(now: Double) -> Bool {
        lostChange(now: now) != nil
    }

    /// The first ride that does not run any more or leaves out the traveller's stop, and what of it (on board, the rest of the trip still counts).
    private func trouble(_ c: SheetContext) -> (ride: JourneyRide, what: RideTrouble)? {
        guard !c.onboard else { return nil }
        var first: (ride: JourneyRide, what: RideTrouble)?
        for (n, r) in rides.enumerated() {
            guard let what = r.trouble(aboard: c.riding.contains(n)) else { continue }
            if what == .cancelled { return (r, what) }
            if first == nil { first = (r, what) }
        }
        return first
    }
    /// A ride of it does not run: it is not to be set out on.
    func isCancelled(_ c: SheetContext) -> Bool {
        trouble(c)?.what == .cancelled
    }
    /// Every ride of it runs and stops where it is to, and every change can be made. (On board the rest of the trip still counts: it is followed, and
    /// planned again from there.)
    func canBeMade(_ c: SheetContext) -> Bool {
        c.onboard || (trouble(c) == nil && !isBroken(now: c.now))
    }

    /// Its first ride has left, with the traveller on it as far as anyone knows. (One that is cancelled or left their stop out has not.)
    private func isUnderWay(now: Double) -> Bool {
        guard let first = rides.first, let dep = first.from.live(arrival: false), dep <= now else { return false }
        return first.trouble()?.takesNobody != true
    }
    /// Whether another journey is offered in Start's place: this one cannot be made, and they have not set out on it. From a train that is late the way on
    /// is the trip itself with its "Replan", not a journey from the stop they have left.
    func needsAnother(_ c: SheetContext,
                      isFollowed: Bool) -> Bool
    {
        !isFollowed && !isUnderWay(now: c.now) && !canBeMade(c)
    }
    /// Whether it can be followed: also on the way, where a later ride is cancelled.
    func canStart(_ c: SheetContext,
                  isFollowed: Bool) -> Bool
    {
        isFollowed || isUnderWay(now: c.now) || !isCancelled(c)
    }

    /// Why a journey whose rides all run cannot be made: "S1 no longer stops at Thun", "Not enough time to change at Olten · IC 5 leaves 12:04".
    private func lostText(_ c: SheetContext) -> String? {
        guard !c.onboard else { return nil }
        if let t = trouble(c) {
            return t
                .what == .cancelled ? nil :
                String(
                    localized: "\(LiveNews.name(t.ride.line)) no longer stops at \((t.what == .from ? t.ride.from : t.ride.to).stopName)"
                )
        }
        guard let n = lostChange(now: c.now), case let r = rides[n] else { return nil }
        let text = String(localized: "Not enough time to change at \(r.from.stopName)")
        guard let dep = r.from.live(arrival: false), dep > c.now else { return text }
        return "\(text) · \(String(localized: "\(LiveNews.name(r.line)) leaves \(SwissTime.clock(UInt32(dep)))"))"
    }

    private struct Summary: Decodable {
        let showDay: Bool
        let sectors: String
        let nights: Int
        let gapS: Int?
        let minimum: Bool
        let warnings: [String]

        var nightLabel: String? { nights > 0 ? "+\(nights)" : nil }
        var gap: String? { gapS.map { (minimum ? "≥ " : "") + SwissTime.exactDuration($0) } }
        var labels: [String] {
            warnings.compactMap { warning in
                switch warning {
                case "longWalk": String(localized: "Longer than your maximum walk")
                case "platform": String(
                        localized: "Platform changed. Check the station signs for the new walking route."
                    )
                default: nil
                }
            }
        }
    }

    private func summary(_ c: SheetContext, missed: Bool = false) -> Summary? {
        struct Change: Encodable { let arr: Int?, dep: Int?, stayS: UInt32 }
        struct Query: Encodable {
            let today: Int, startDay: Int, endDay: Int
            let changes: [Change], sectors: String
            let missed: Bool, longWalk: Bool, changedWalk: Bool
        }
        func day(_ seconds: Double) -> Int {
            // (not `ordinality(of:in:for:)`: its days begin at midnight UTC, whatever the calendar's time zone)
            let ahead = SwissTime.zone.secondsFromGMT(for: Date(timeIntervalSince1970: seconds))
            return Int(((seconds + Double(ahead)) / 86_400).rounded(.down))
        }
        let changes = rides.indices.dropFirst().map { n in
            Change(arr: rides[n - 1].to.live(arrival: true).map { Int($0) },
                   dep: rides[n].from.live(arrival: false).map { Int($0) },
                   stayS: journey.saidChange(to: n)?.stayS ?? 0)
        }
        let query = Query(today: day(c.now), startDay: day(c.span.start ?? start), endDay: day(c.span.end ?? end),
                          changes: changes, sectors: rides.first?.from.quay.sectors ?? "", missed: missed,
                          longWalk: journey.alerts.contains { $0.kind == .longWalk },
                          changedWalk: steps.contains(where: \.awaitingPlatformWalk))
        return Rules.ask(.journey, ["summary": query])
    }

    func row(_ c: SheetContext) -> JourneyRowModel {
        let first = rides.first, t0 = c.span.start ?? start, t1 = max(c.span.end ?? end, t0 + 60),
            onFoot = c.span.start != nil || steps.first?.kind == .walk, dep = first?.from.live(arrival: false)
        let secs = (onFoot ? t0 : dep ?? t0) - c.now, notes = JourneyNotes.rowNotes(
            journey,
            spares: rowSpares(now: c.now)
        )
        let trouble = self.trouble(c), cancelled = trouble?.what == .cancelled
        // (nobody is to set out on it: when it leaves, and in red why it does not work)
        let clock = SwissTime.clock(UInt32(max(0, t0)))
        let departure = Departure.read(secs, aboard: c.onboard, cancelled: cancelled, blocked: !canBeMade(c))
        let phrase = departure.text(onFoot: onFoot)
        var board: JourneyRowModel.Board?
        if let first, let dep, !c.onboard, !cancelled { board = .init(
            clock: SwissTime.clock(UInt32(dep)),
            late: journey.saidLate,
            platform: QuayInfo(first, arrival: false)
        ) }
        let info = summary(c, missed: notes.flag == .missed)
        if let sectors = info?.sectors, !sectors.isEmpty { board?.platform.sectors = sectors }
        return JourneyRowModel(
            id: journey.id,
            title: phrase.isEmpty ? clock : phrase,
            leave: clock, cancelled: cancelled,
            gone: departure.gone, arrive: SwissTime.clock(UInt32(max(0, c.span.end ?? end))),
            nights: info?.nightLabel, gap: info?.gap, warnings: info?.labels ?? [],
            chain: chain(showLong: true),
            duration: SwissTime.shortDuration(from: t0, to: t1), changes: Self.changesText(rides.count), board: board,
            flag: notes.flag,
            skipped: cancelled ? nil : trouble.map { $0.ride.words($0.what) },
            alert: notes.alert.map { ($0.text, $0.severity) },
            guess: steps.contains(where: \.isGuess) ? JourneyNotes.guessText : nil,
            stairs: (c.stepFree || c.fewerStairs) && steps.contains(where: \.isWayUnknown) ? JourneyNotes
                .stairsUnknownText : nil,
            boardingNotice: c.stepFree ? JourneyNotes.boardingNotice(rides) : nil,
            outside: outsideText(c), meeting: c.meeting,
            crowd: c.onboard ? nil : Crowding.row(rides)
        )
    }

    /// "Leave in 5 min" and the platform of the first ride; for a journey that cannot be made, why.
    func firstAction(_ c: SheetContext) -> FirstAction {
        let i = steps.firstIndex { $0.kind == .ride }, ride = i.map { rides[steps[$0].ride!] },
            platform = ride.map { QuayInfo(
                $0,
                arrival: false
            ) }
        if c.onboard, let i, let t1 = steps[i].t1, c.now <= t1 + 60 {
            return FirstAction(
                text: String(localized: "On board · get off at"),
                stop: ride!.to.stopName,
                state: .plain,
                late: 0
            )
        }
        if isCancelled(c) { return FirstAction(text: String(localized: "Cancelled"), state: .cancelled, late: 0) }
        if let lost = lostText(c) { return FirstAction(text: lost, state: .lost, late: 0) }
        let onFoot = c.span.start != nil || steps.first?.kind == .walk
        guard let when = c.span.start ?? (onFoot ? steps[0].t0 : i.flatMap({ steps[$0].t0 })) else { return FirstAction(
            text: "",
            state: .plain,
            late: 0,
            platform: platform
        ) }
        let departure = Departure.read(when - c.now)
        if departure.gone, let onWay = onWay(now: c.now) { return onWay }
        let late = ride?.from.lateMinutes(arrival: false) ?? 0,
            forecast = ride?.from.hasForecast(arrival: false) ?? false
        return FirstAction(
            text: departure.text(onFoot: onFoot),
            state: departure.gone ? .gone : !forecast ? .plain : late > 0 ? .late : .onTime,
            late: departure.gone ? 0 : journey.saidLate,
            platform: platform
        )
    }

    /// The train is on its way by its times, and they may be on it: "IC 81 Next stop: Thun · 08:23".
    private func onWay(now: Double) -> FirstAction? {
        struct Times: Encodable { let dep: Double?, arr: Double?, stops: [Double?] }
        struct Query: Encodable { let now: Double, rides: [Times] }
        struct Progress: Decodable { let ride: Int, ahead: Int }
        let times = rides.map { r in
            Times(dep: r.from.live(arrival: false), arr: r.to.live(arrival: true),
                  stops: r.stops.dropFirst()
                      .map { $0.skipped ? nil : $0.live(arrival: true) ?? $0.live(arrival: false) })
        }
        let query = Query(now: now, rides: times)
        guard let current: Progress = Rules.ask(.journey, ["progress": query]),
              rides.indices.contains(current.ride), let arr = times[current.ride].arr else { return nil }
        let r = rides[current.ride], ahead = current.ahead, stop = r.to.stopName,
            at = SwissTime.clock(UInt32(arr)), late = r.to.lateMinutes(arrival: true)
        let text = ahead > 1 ? [
            String(localized: "Get off at \(stop)"),
            String(localized: "\(ahead) stops"),
            at
        ].joined(separator: " · ") : String(localized: "Next stop: \(stop) · \(at)")
        return FirstAction(text: "\(r.line.label) \(text)", state: .plain, late: late >= 2 ? late : 0)
    }

    /// "12:04 – 13:10", "1 h 06 min · 2 changes · 9 min outside", and the day it starts, where that is not today.
    func head(_ c: SheetContext) -> (day: String?, times: String, summary: String, nights: String?) {
        let info = summary(c)
        let metres = rides.isEmpty ? walkMetres(0) ?? 0 : 0, start = c.span.start ?? start, end = c.span.end ?? end
        var summary = "\(SwissTime.shortDuration(from: start, to: end)) · \(Self.changesText(rides.count, onFoot: metres > 0 ? String(localized: "\(Self.distance(Double(metres))) on foot") : String(localized: "On foot")))"
        if let outside = outsideText(c) { summary += " · \(outside)" }
        let now = Date(timeIntervalSince1970: c.now), day = SwissTime.dayLabel(
            Date(timeIntervalSince1970: start),
            now: now
        )
        return (
            (info?.showDay ?? (day != SwissTime.dayLabel(now, now: now))) ? day : nil,
            "\(SwissTime.clock(UInt32(max(0, start)))) – \(SwissTime.clock(UInt32(max(0, end))))",
            summary, info?.nightLabel
        )
    }
    /// With Less outside on, where the engine has worked it out: not for a trip put together here (onto a friend's trains).
    private func outsideText(_ c: SheetContext) -> String? {
        guard c.lessOutside, let outside = journey.outside else { return nil }
        return String(localized: "\(outside.minutes) min outside")
    }
    /// Two minutes past its end: "This journey has ended".
    func hasEnded(now: Double, _ span: TripSpan = TripSpan()) -> Bool {
        now > (span.end ?? end) + 120
    }
}

nonisolated enum JourneyListModel {
    /// The rows with the day above the first of each other day, without the ways together not worth their time
    /// (`all` shows them); `hidden`: how many "More ways to meet" there are.
    static func rows(_ list: [JourneyTimeline], meetings: [String: Meeting] = [:], all: Bool = false,
                     open: String? = nil,
                     onboard: Set<String> = [], spans: [String: TripSpan] = [:],
                     _ c: SheetContext) -> (rows: [JourneyRowModel], hidden: Int)
    {
        let shown = list.filter { all || $0.journey.id == open || meetings[$0.journey.id]?.offered != false }
        let now = Date(timeIntervalSince1970: c.now)
        var last = SwissTime.dayLabel(now, now: now)
        let rows = shown.map { t -> JourneyRowModel in
            var own = c
            own.meeting = meetings[t.journey.id]
            own.onboard = onboard.contains(t.journey.id)
            own.span = spans[t.journey.id] ?? TripSpan()
            var r = t.row(own)
            let day = SwissTime.dayLabel(t.journey.departure, now: now)
            if day != last { r.day = day }
            last = day
            return r
        }
        return (rows, list.count - shown.count)
    }

    /// What to take instead of the journey `id` that cannot be made, and when it leaves: of the list what leaves after now and can be made, the first
    /// after that journey; where there is none, the last before it. "05:12 tomorrow" where that is not today.
    /// - Parameter deadline: when they want to be there; one that is later than that comes last
    static func next(
        _ list: [JourneyTimeline],
        insteadOf id: String,
        spans: [String: TripSpan] = [:],
        by deadline: Double? = nil,
        _ c: SheetContext
    ) -> (id: String, clock: String)? {
        func leaves(_ t: JourneyTimeline) -> Double {
            spans[t.journey.id]?.start ?? t.start
        }
        let was = list.first { $0.journey.id == id }.map(leaves) ?? c.now
        let ways = list.filter { t in
            var own = c
            (own.onboard, own.meeting, own.span) = (false, nil, spans[t.journey.id] ?? TripSpan())
            return t.journey.id != id && !t.rides.isEmpty && leaves(t) > c.now && t.canBeMade(own)
        }.sorted { leaves($0) < leaves($1) }
        let inTime = ways.filter { t in deadline.map { (spans[t.journey.id]?.end ?? t.end) <= $0 } ?? true }
        guard let t = inTime.first(where: { leaves($0) >= was }) ?? inTime.last ?? ways
            .first(where: { leaves($0) >= was }) ?? ways.last else { return nil }
        return (t.journey.id, clock(leaves(t), now: c.now))
    }
    /// "05:12", and "05:12 tomorrow" on another day than now.
    private static func clock(_ t: Double, now: Double) -> String {
        let at = Date(timeIntervalSince1970: t), now = Date(timeIntervalSince1970: now),
            clock = SwissTime.clock(at.kanteSeconds)
        return SwissTime.calendar.isDate(at, inSameDayAs: now) ? clock : "\(clock) \(SwissTime.dayLabel(at, now: now, inSentence: true))"
    }

    /// What VoiceOver says once they are there: "5 journeys found, the first at 12:04", the first being one that can still be made. nil: there is none.
    static func found(_ list: [JourneyTimeline], _ c: SheetContext) -> String? {
        guard let first = list.first(where: { $0.start > c.now - 45 && $0.canBeMade(c) }) ?? list.first
        else { return nil }
        let at = clock(first.start, now: c.now)
        return list
            .count == 1 ? String(localized: "1 journey found, at \(at)") :
            String(localized: "\(list.count) journeys found, the first at \(at)")
    }
    /// The same of a page of earlier or later ones.
    static func added(_ count: Int) -> String {
        count == 1 ? String(localized: "1 more journey") :
            String(localized: "\(count) more journeys")
    }

    /// Set where nothing later came since the timetable ends: "No later journeys: the timetable ends on Sat 12 Dec."
    static func timetableEnd(last: Date, validTo: String, now: Date = AppClock.now) -> String? {
        guard !validTo.isEmpty, SwissTime.date(last) >= validTo,
              let day = SwissTime.moment(date: validTo, time: "12:00") else { return nil }
        return String(
            localized: "No later journeys: the timetable ends on \(SwissTime.dayLabel(day, now: now, inSentence: true))."
        )
    }

    /// The timetable does not cover the day asked for.
    static func notCovered(asked: Date, validFrom: String, validTo: String, now: Date = AppClock.now) -> String {
        func day(_ d: String) -> String {
            SwissTime.moment(date: d, time: "12:00").map { SwissTime.dayLabel(
                $0,
                now: now,
                inSentence: true
            ) } ?? d
        }
        let date = SwissTime.date(asked)
        if !validTo.isEmpty,
           date >
           validTo
        {
            return String(
                localized: "The timetable for \(day(date)) isn't available yet — it covers trips until \(day(validTo))."
            )
        }
        if !validFrom.isEmpty,
           date <
           validFrom
        {
            return String(
                localized: "The timetable for \(day(date)) isn't available — it covers trips from \(day(validFrom))."
            )
        }
        return String(localized: "The timetable for \(day(date)) isn't available.")
    }
}

nonisolated extension JourneyChain {
    /// "Walk 5 minutes, Train IC 8, via Olten".
    var spoken: String {
        var parts = items.map { item -> String in
            switch item {
            case .walk(let minutes, let over):
                let walk = minutes == 1 ? String(localized: "Walk 1 minute") :
                    String(localized: "Walk \(minutes) minutes")
                return over ? "\(walk), \(String(localized: "longer than your maximum walk"))" : walk
            case .ride(let line): return "\(line.mode.word) \(line.label)"
            case .via(let name, _): return String(localized: "via \(name)")
            }
        }
        if more > 0 { parts.append(String(localized: "and \(more) more")) }
        return parts.joined(separator: ", ")
    }
}

nonisolated extension JourneyRowModel {
    /// The row in one sentence, for VoiceOver.
    var spoken: String {
        var out = [
            title,
            title == leave ? "" : String(localized: "Starts at \(leave)"),
            String(localized: "arrive \(arrive)") + (nights.map { " " + $0 } ?? ""),
            chain.spoken,
            duration,
            changes
        ]
        if let gap { out.append(gap) }
        if let board {
            out.append([
                String(localized: "Board \(board.clock)"),
                SheetTime.spoken(late: board.late),
                board.platform.spoken, board.platform.sectors.isEmpty ? nil : board.platform.sectors
            ].compactMap { $0 }.joined(separator: ", "))
        }
        if let skipped { out.append(skipped) }
        if let flagText { out.append(flagText) }
        if let alert {
            out.append(isAlertTranslated ? "\(alert.text) (\(String(localized: "Translated")))" : alert.text)
        }
        if let crowd { out.append(Crowding.text(crowd)) }
        if let guess { out.append(guess) }
        if let stairs { out.append(stairs) }
        out += warnings
        if let boardingNotice { out.append(boardingNotice.text) }
        if let outside { out.append(outside) }
        if let meeting {
            out
                .append(
                    "\(String(localized: "Meet at \(meeting.stop)")), \(SwissTime.clock(UInt32(max(0, meeting.at)))), \(meeting.text)"
                )
        }
        return out.filter { !$0.isEmpty }.joined(separator: ". ")
    }
}

/// The two trips of a meeting on one scale of time, as shares of the width: theirs above, yours joining it.
nonisolated struct JoinScale: Equatable, Sendable {
    var theirsStart: Double, mineStart: Double, meet: Double, end: Double

    /// `all`: the meetings of the rows shown, which share the scale.
    init?(_ m: Meeting, among all: [Meeting]) {
        let list = all.isEmpty ? [m] : all
        let t0 = list.map { min($0.mineStart, $0.theirsStart) }.min()!, t1 = list.map(\.until).max()!
        guard t1 > t0 else { return nil }
        func x(_ t: Double) -> Double {
            min(1, max(0, (t - t0) / (t1 - t0)))
        }
        (theirsStart, mineStart, meet, end) = (x(m.theirsStart), x(m.mineStart), x(m.at), x(m.until))
    }
}
