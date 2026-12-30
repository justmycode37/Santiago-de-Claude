import CoreLocation
import Foundation

// What the journey sheet says (apps/web/src/app/sheet-content.ts, docs/journeys.md): each step as a value with its words, times
// and notes, ready for a view to lay out. No view decides what is said.

/// What the words depend on besides the journey.
nonisolated struct SheetContext: Sendable {
    var now: Double
    var stepFree = false
    /// Few stairs, or none, are asked for.
    var fewerStairs = false
    var lessOutside = false
    var maxWalkMin = 20
    /// The name of the start.
    var origin = JourneyEnd.yourLocation
    /// The journey was planned from on board the vehicle the traveller is in.
    var onboard = false
    /// The rides a position has shown the traveller on.
    var riding: Set<Int> = []
    /// The steps before this one are behind the traveller: nothing more is said of boarding them.
    var firstUnboarded = 0
    /// Where a friend is met.
    var meeting: Meeting?
    /// The trip's own times where an add-on covers its start or its end.
    var span = TripSpan()
}

/// When a trip starts or ends with an add-on's part ("Ski down to Furi"); nil: as its journey does.
nonisolated struct TripSpan: Hashable, Sendable {
    var start: Double?
    var end: Double?
}

/// A quiet line under a step.
nonisolated struct StepNote: Hashable, Sendable {
    enum Icon: Sendable { case alert, info, clock, shelter, temperature, stay, join }
    var icon: Icon?
    var warning = false
    var text: String
    /// Written by an operator or the engine, in a language of its own (`OperatorTexts`).
    var isOperators = false
    /// A line's badge, a name or a time that follows the text.
    var line: ShownLine?
    var name: String?
    var time: String?
    /// The part of the ride among whose stops it stands too: once those are open, they say it.
    var openedIn: Int?
}

/// The time to spare at a change, as its line says it.
nonisolated struct SpareLine: Hashable, Sendable {
    var level: Spare.Level
    var text: String
    var note: String?

    init(_ s: Spare) {
        level = s.level
        text = s.level != .missed ? s.text
            : s
            .estimated ?
            String(localized: "Change may be missed — about \(max(1, Int((-s.seconds / 60).rounded()))) min short")
            : String(localized: "Missed change — \(SwissTime.exactDuration(Int((-s.seconds).rounded()))) too late")
        note = s.level == .missed ? nil : s
            .short ? String(localized: "less than your \(s.extraMin) min extra change time") : s
            .estimated ? String(localized: "the walk is estimated") : nil
    }
}

/// A time with how late it is.
nonisolated struct SheetTime: Hashable, Sendable {
    var clock: String
    /// Whole minutes late (below zero: early); 0 without a forecast.
    var late: Int

    init?(_ c: Kante_V1_StopCall, arrival: Bool) {
        guard let t = c.live(arrival: arrival) ?? c.live(arrival: !arrival) else { return nil }
        clock = SwissTime.clock(UInt32(t))
        late = c.lateMinutes(arrival: arrival)
    }
    var delay: String? { late == 0 ? nil : SwissTime.delay(late) }
    var spokenDelay: String? { Self.spoken(late: late) }
    /// "3 minutes late", "1 minute early"; nil on time.
    static func spoken(late: Int) -> String? {
        switch late {
        case 0: return nil
        case 1: return String(localized: "1 minute late")
        case -1: return String(localized: "1 minute early")
        default: return late > 0 ? String(localized: "\(late) minutes late") :
            String(localized: "\(-late) minutes early")
        }
    }
}

nonisolated enum SheetItem: Sendable {
    case place(SheetPlace)
    case walk(WalkItem)
    case ladder(LadderItem)
    case ride(RideItem)
}

nonisolated struct SheetPlace: Hashable, Sendable {
    enum Kind: Sendable { case from, via, to }
    var kind: Kind
    var clock: String
    var name: String
    var note: String?
}

nonisolated struct WalkItem: Sendable {
    /// The step's place on the trip.
    var step: Int
    var isChange: Bool
    /// "Change to" or "Walk to", and where: "Platform 7" (`word`) or a place's own name.
    var lead: String
    var target: String
    var targetIsName: Bool
    var duration: String
    /// "Pl. 7 → 3", "350 m", "↑ 25 m", "up to street level", "30 steps up", "5 min to spare".
    var meta: [String]
    var stepFree: Bool
    /// Said by itself when it is not easy.
    var spare: SpareLine?
    /// The ride after the via is missed.
    var onward: SpareLine?
    var notes: [StepNote]
    var overMaximum: SpareLine?
    var directions: [WalkDirection]
    var spoken: String
    /// A change on the very same platform: "Change at the same platform", with the time to spare.
    var samePlatform = false
}

nonisolated struct LadderItem: Sendable {
    enum Row: Sendable {
        /// A stop where the change works, or (`works` false) does not.
        case stop(Stop)
        /// A stop of the next ride alone: "S3 only".
        case passed(name: String, note: String)
        case fold(more: Bool, text: String)
    }
    struct Stop: Hashable, Sendable {
        var clock: String, name: String
        var planned: Bool, works: Bool
        var walk: String?
        /// "S3 12:50"; the stop it is boarded at when that is another one.
        var next: String, board: String?
        /// "tight", "4 min to spare"; nil where the planned stop's own line says it.
        var spare: String?
        var isEnd: Bool
        /// "Via · Stay 30 min": the change is at a via (`viaMark`).
        var via: String?
    }
    var step: Int
    var from: ShownLine
    var to: ShownLine
    /// The ride left, the ride boarded does not run.
    var fromCancelled: Bool, toCancelled: Bool
    var headsign: String
    var rows: [Row]
    var features: [String]
    var stepFree: Bool
    /// The planned change when it is not easy; shown at its stop, else first.
    var warning: SpareLine?
    var warnsAtStop: Bool
    var notes: [StepNote]
    var directions: [WalkDirection]
    /// "IC 8 goes on to", "S3 ends at" and the place.
    var tail: String
    var tailName: String
    var endsHere: Bool
}

nonisolated struct RideItem: Sendable {
    struct Stop: Hashable,
        Sendable { var clock: String; var name: String; var onRequest: Bool; var isVia: Bool; var skipped = false }
    /// A stretch under one line: from boarding or the stop where the vehicle goes on as it.
    struct Part: Sendable {
        var line: ShownLine
        var headsign: String
        /// "6 stops · 24 min", "Non-stop · 9 min"; it can be opened when there are stops.
        var summary: String
        var stops: [Stop]
        /// How it starts, for all but the first: "Stay on board", "at Olten" or "Train splits at Spiez".
        var turn: Turn?
    }
    struct Turn: Sendable {
        var time: SheetTime?; var text: String; var stop: String; var splits: Bool; var via: String?
    }
    struct Stand: Hashable, Sendable {
        var side: String?, sectors: String?, level: String?
        var access: String?, accessOK = true
        var next: String?, compass: Double?, compassWord: String?
        /// "Changed today: Platform 8 (was 7)".
        var changed: String?
        var unknown: String?
        /// Shown without asking: a changed or unknown platform, or no step-free boarding.
        var urgent: Bool
    }
    struct Ways: Sendable {
        struct Way: Sendable {
            var kind: JourneyNotes.Way.Kind
            var line: ShownLine?
            /// "12:04", "Stay on to Bern", "Walk 9 min".
            var title: String
            var details: [String]
        }
        var badges: [ShownLine]
        var onFoot: Bool
        var note: String
        var ways: [Way]
    }
    enum Board: Sendable {
        case stop(SheetTime?, name: String, platform: QuayInfo)
        /// Already on it since a stop.
        case aboard(since: String)
        /// The ladder above says it.
        case ladder
    }
    var step: Int
    var ride: Int
    var line: ShownLine
    var headsign: String
    var board: Board
    var trouble: String?
    var isCancelled: Bool
    var split: StepNote?
    var notes: [StepNote]
    /// No live times: "Timetable".
    var timetableOnly: Bool
    var parts: [Part]
    var stand: Stand?
    /// A train still to board: the coach strip is offered ("Platform & coaches", else "Where to board").
    var hasCoaches: Bool
    var boardingTitle: String?
    var otherWays: Ways?
    /// nil where the ladder below says it.
    var alight: (time: SheetTime?, name: String, platform: QuayInfo)?
    /// "Via", "Via · Stay 30 min": the stop it is boarded at, or left at, is a via too (`viaMark`).
    var boardVia: String?, alightVia: String?
}

nonisolated extension JourneyTimeline {
    private func clock(_ t: Double?) -> String {
        t.map { SwissTime.clock(UInt32(max(0, $0))) } ?? "--:--"
    }
    private func dur(_ s: Double) -> String {
        SwissTime.shortDuration(Int(s.rounded()))
    }
    static func distance(_ m: Double) -> String {
        let text = (m / 10).rounded() >= 100 ? String(format: "%.1f km", (m / 100).rounded(
        ) / 10) : "\(max(10, Int((m / 10).rounded()) * 10)) m"
        return Distance.shown(kept: text) ?? text
    }

    // MARK: Walks

    /// Metres of a walk; nil where they are not known.
    func walkMetres(_ i: Int) -> Int? {
        steps[i].lines.isEmpty ? 0 : steps[i].parts?.metres ?? estimatedMetres(i)
    }
    func walkClimb(_ i: Int) -> Int {
        (steps[i].parts?.climb ?? 0) >= 10 ?
            Int((Double(steps[i].parts!.climb) / 5).rounded()) * 5 : 0
    }
    private func features(_ i: Int, _ c: SheetContext) -> (text: [String], stepFree: Bool) {
        guard let p = steps[i].parts else { return ([], false) }
        var f = WalkParts.features([p.facts], unchecked: p.isUnchecked, stepFreeAsked: c.stepFree)
        // (a station's model has stairs, not how many steps)
        if steps[i].isStations, p.directions.contains(where: { $0.connector == "stairs" }),
           p.facts.stairsUp + p.facts.stairsDown == 0
        { f.text.insert(
            String(localized: "stairs"),
            at: 0
        ) }
        return f
    }

    /// Where a walk goes: "Platform 7" (said), or a place by its name.
    func walkTarget(_ i: Int) -> (text: String, isName: Bool) {
        let st = steps[i]
        if st.kind == .change || !st.isFinal, let n = st.nextRide {
            let q = QuayInfo(rides[n], arrival: false)
            return q.title.map { ($0, false) } ?? (rides[n].from.stopName, true)
        }
        return st.toName.isEmpty ? (String(localized: "your destination"), false) : (st.toName, true)
    }

    /// The directions of a walk, with a change of floor its line does not have, and the arrival.
    func directions(_ i: Int) -> [WalkDirection] {
        let st = steps[i], line = st.lines.flatMap { $0 }
        // (of a way that is not known only where it leads to: no turns)
        if st.isWayUnknown {
            let far = Double(walkMetres(i) ?? 0)
            guard let a = line.first, let b = line.last, let head = WalkWords.towards(a, b) else { return [] }
            return [
                WalkDirection(
                    kind: .depart,
                    text: [head, far > 0 ? Self.distance(far) : nil].compactMap(\.self).joined(separator: " · "),
                    coordinates: [a]
                ),
                WalkDirection(
                    kind: .arrive,
                    text: String(localized: "Arrive at \(walkTarget(i).text)"),
                    coordinates: [b]
                )
            ]
        }
        var out = st.parts?.directions ?? []
        if st.parts?.floors.isEmpty ?? true, let l = levelChange(i) {
            let at = st.kind == .walk ? (st.isFinal || st.via == .to ? 0 : out.count) : (out.count + 1) / 2
            out.insert(
                WalkDirection(kind: l.to < l.from ? .stairsDown : .stairsUp, text: l.text, from: l.from, to: l.to),
                at: at
            )
        }
        if !out.isEmpty { out.append(WalkDirection(
            kind: .arrive,
            text: String(localized: "Arrive at \(walkTarget(i).text)"),
            coordinates: line.last.map { [$0] } ?? []
        )) }
        return out
    }

    static func waitText(_ w: OutsideWait) -> String? {
        if w.secs < 120 { return nil }
        if w
            .refuge
        {
            return String(localized: "Wait indoors, \(max(1, Int(((w.refugeS ?? 0) / 60).rounded()))) min away")
        }
        switch w.cover {
        case .indoor: return String(localized: "Stop indoors")
        case .under: return String(localized: "Stop underground")
        case .roof: return String(localized: "Roof at the stop")
        default: return String(localized: "No roof known at the stop")
        }
    }

    private func walkNotes(_ i: Int, spare: Spare?, _ c: SheetContext) -> [StepNote] {
        let st = steps[i], calm = spare?.easy ?? true
        var out: [StepNote] = []
        if st.kind == .change, let last = st.walks.last {
            let wait = st.t0.flatMap { t0 in rides[st.next!].from.live(arrival: false).map { Int($0 - t0) } }
            let text = JourneyNotes.officialShort(
                waitS: wait,
                officialMinS: last.hasOfficialMinS ? last.officialMinS : nil
            )
            if !text.isEmpty { out.append(StepNote(icon: calm ? .alert : nil, warning: calm, text: text)) }
        }
        if st.kind == .change, c.lessOutside, let w = journey.outside?.waits.first(where: { $0.ride == st.next }),
           let text = Self.waitText(w)
        {
            out.append(StepNote(icon: w.refuge || w.cover != .open ? .shelter : .temperature, text: text))
        }
        if st.kind == .walk, !st.isFinal, let n = st.nextRide, st.reroute == nil, let t0 = st.t0, let t1 = st.t1,
           rides[n].trouble() != .cancelled, let dep = rides[n].from.live(arrival: false)
        {
            let early = JourneyNotes.earlyText(walkArrival: UInt32(max(0, t1)), rideDeparture: UInt32(dep))
            if !early.isEmpty { out.append(StepNote(text: String(localized: "Leave by \(clock(t0)) \(early)"))) }
        }
        if st.awaitingPlatformWalk {
            out.append(StepNote(
                icon: .alert,
                warning: true,
                text: String(localized: "Platform changed. Check the station signs for the new walking route.")
            ))
        }
        if let notice = st.notice { out.append(StepNote(icon: .alert, warning: true, text: notice)) }
        let said = st.walks.flatMap { JourneyNotes.walkAlerts(journey, $0) }
        out += said.map { a in
            let serious = a.severity.rawValue > Kante_V1_AlertSeverity.info.rawValue
            return StepNote(icon: serious ? .alert : .info, warning: serious, text: a.text, isOperators: true)
        }
        // (none of it was looked at for stairs, however few of them are asked for)
        if st.isWayUnknown, c.stepFree || c.fewerStairs {
            out.append(StepNote(icon: .alert, warning: c.stepFree, text: JourneyNotes.stairsUnknownText))
        } else if c.stepFree, st.parts?.isUnchecked == true,
                  !said.contains(where: { $0.severity.rawValue > Kante_V1_AlertSeverity.info.rawValue })
        {
            out.append(StepNote(icon: .alert, warning: true, text: JourneyNotes.stepFreeUnknownText))
        }
        return out
    }

    private func walkItem(_ i: Int, _ c: SheetContext) -> WalkItem {
        let st = steps[i], change = st.kind == .change, seconds = st.minutes > 0 ? Double(st.minutes * 60) : max(
            1,
            st.walkS ?? 0
        )
        let target = walkTarget(i), spare = spare(at: i, now: c.now),
            emptyDestination = !change && st.toName.isEmpty && (st.isFinal || st.nextRide == nil),
            lead = emptyDestination ? String(localized: "Walk to your destination") :
            change ? String(localized: "Change to") : String(localized: "Walk to"),
            targetText = emptyDestination ? "" : target.text
        if change {
            let a = rides[st.from!], b = rides[st.next!], p = QuayInfo(a, arrival: true), q = QuayInfo(
                b,
                arrival: false
            )
            if st.minutes == 0, st.lines.isEmpty, a.to.stopName == b.from.stopName, p.kind == q.kind,
               Station.samePlatform(p.label, q.label)
            {
                let text = q.kind.sameChange
                return WalkItem(
                    step: i,
                    isChange: true,
                    lead: text,
                    target: "",
                    targetIsName: false,
                    duration: "",
                    meta: [],
                    stepFree: false,
                    spare: spare.map(SpareLine.init),
                    notes: [],
                    directions: [],
                    spoken: text,
                    samePlatform: true
                )
            }
        }
        let metres = walkMetres(i) ?? 0, climb = walkClimb(i), level = levelChange(i), feats = features(i, c)
        var meta: [String] = [], platforms: String?
        if change, st.minutes == 0 {
            let p = QuayInfo(rides[st.from!], arrival: true), q = QuayInfo(rides[st.next!], arrival: false)
            if !p.label.isEmpty, !q.label.isEmpty {
                meta
                    .append(p.kind == q
                        .kind ? "\(p.word) \(p.label) → \(q.label)" : "\(p.short) \(p.label) → \(q.short) \(q.label)")
                platforms = String(localized: "\("\(p.word) \(p.label)") to \("\(q.word) \(q.label)")")
            }
        }
        if metres > 0 { meta.append(Self.distance(Double(metres))) }
        if st.isGuess { meta.append(JourneyNotes.guessText) }
        if climb > 0 { meta.append("↑ \(climb) m") }
        if let level { meta.append(level.short) }
        if !feats.text.isEmpty { meta.append(feats.text.joined(separator: ", ")) }
        if let spare, spare.easy { meta.append(spare.text) }
        var spoken = "\(targetText.isEmpty ? lead : "\(lead) \(targetText)"), \(dur(seconds))"
        if let platforms { spoken += ", \(platforms)" }
        if metres > 0 { spoken += ", \(Self.distance(Double(metres)))" }
        if st.isGuess { spoken += ", \(JourneyNotes.guessText)" }
        if climb > 0 { spoken += ", \(String(localized: "\(climb) m uphill"))" }
        if let level { spoken += ", \(SignedNumber.spoken(level.short))" }
        if !feats.text.isEmpty { spoken += ", \(feats.text.joined(separator: ", "))" }
        if feats.stepFree { spoken += ", \(String(localized: "step-free"))" }
        if let spare, spare.easy { spoken += ", \(spare.text)" }
        let onward = viaSpare(at: i, now: c.now).flatMap { $0.level == .missed ? SpareLine($0) : nil }
        let kind: Kante_V1_WalkKind = st.via == .to ? .toVia : st.via == .from ? .fromVia : st
            .isFinal ? .egress : .access
        var over: SpareLine?
        if !change, journey.longWalks(st.walks).contains(kind) {
            over = SpareLine(Spare(0, estimated: false, extraMin: 0))
            (over!.text, over!.note) = (
                String(localized: "Longer than your maximum walk"),
                SwissTime.minutes(c.maxWalkMin)
            )
        }
        return WalkItem(
            step: i,
            isChange: change,
            lead: lead,
            target: targetText,
            targetIsName: target.isName,
            duration: dur(seconds),
            meta: meta,
            stepFree: feats.stepFree,
            spare: spare.flatMap { $0.easy ? nil : SpareLine($0) },
            onward: onward,
            notes: walkNotes(i, spare: spare, c),
            overMaximum: over,
            directions: directions(i),
            spoken: spoken
        )
    }

    // MARK: Other stops for a change

    /// The stops two rides share, where the change works at more than one of them (or needs no walk at the planned one).
    func ladder(_ i: Int) -> [Kante_V1_ChangeStop] {
        guard steps.indices.contains(i), steps[i].kind == .change,
              let last = rides[steps[i].from!].legs.last else { return [] }
        let all = last.changeStops.filter { $0.hasAlight && $0.hasBoard }
        return all.filter { $0.planned || $0.spareS >= 0 }.count > 1 || all
            .contains { $0.planned && $0.walkS == 0 } ? all : []
    }

    private func ladderItem(_ i: Int, _ stops: [Kante_V1_ChangeStop], open: Bool, _ c: SheetContext) -> LadderItem {
        let st = steps[i], a = rides[st.from!], b = rides[st.next!], leg = a.legs[a.legs.count - 1]
        let la = a.legs.count > 1 ? ShownLine(leg.line, to: leg.headsign) : a.line, lb = b.line
        let works = stops.filter { $0.planned || $0.spareS >= 0 }, planned = stops.first(where: \.planned) ?? works[0]
        let folds = works.count > 2, ends = stops[stops.count - 1].alight.stopName == leg.headsign
        let spare = spare(at: i, now: c.now), warning = spare.flatMap { $0.easy ? nil : SpareLine($0) },
            feats = features(
                i,
                c
            )
        func isOff(_ r: JourneyRide) -> Bool {
            r.trouble() == .cancelled
        }
        func row(_ s: Kante_V1_ChangeStop, last: Bool) -> LadderItem.Row {
            let arr = s.alight.live(arrival: true), dep = s.board.live(arrival: false),
                works = s.planned || s.spareS >= 0
            let gone = !works && dep != nil && arr != nil && dep! < arr!, here = s.alight.stopName,
                board = s.board.stopName
            return .stop(.init(
                clock: clock(arr),
                name: here,
                planned: s.planned,
                works: works,
                walk: works && s.walkS > 0 ? dur(Double(s.walkS)) : nil,
                next: gone ? String(localized: "\(lb.label) leaves first") : "\(lb.label) \(clock(dep))",
                board: works && board != here ? board : nil,
                spare: gone || (s.planned && warning != nil) ? nil : JourneyNotes.spareText(Int(s.spareS)),
                isEnd: last && ends,
                via: s.alight.seq == planned.alight.seq ? viaMark(.alight(st.from!)) ?? viaMark(.board(st.next!)) : nil
            ))
        }
        var rows: [LadderItem.Row] = []
        if folds && !open {
            rows = [
                row(planned, last: false),
                .fold(
                    more: true,
                    text: String(
                        localized: "Also at \(works.filter { $0.alight.seq != planned.alight.seq }.map(\.alight.stopName).joined(separator: ", "))"
                    )
                )
            ]
        } else {
            for (n, s) in stops.enumerated() {
                let prior = n > 0 ? Int(stops[n - 1].board.seq) : -1
                for (seq, k) in b.seqIndex[0].sorted(by: { $0.key < $1.key })
                    where Int(seq) > prior && seq < s.board.seq && !stops.contains(where: { $0.board.seq == seq })
                {
                    rows.append(.passed(name: b.stops[k].stopName, note: String(localized: "\(lb.label) only")))
                }
                rows.append(row(s, last: n == stops.count - 1))
            }
            if folds { rows.append(.fold(more: false, text: String(localized: "Fewer stops"))) }
        }
        return LadderItem(
            step: i,
            from: la,
            to: lb,
            fromCancelled: isOff(a),
            toCancelled: isOff(b),
            headsign: b.headsign,
            rows: rows,
            features: feats.text,
            stepFree: feats.stepFree,
            warning: warning,
            warnsAtStop: stops.contains(where: \.planned),
            notes: walkNotes(i, spare: spare, c),
            directions: directions(i),
            tail: ends ? String(localized: "\(la.label) ends at") : String(localized: "\(la.label) goes on to"),
            tailName: leg.headsign,
            endsHere: ends && !(folds && !open)
        )
    }

    // MARK: Rides

    /// Other ways to do a ride, those of one line between the same stops together.
    func otherWays(_ i: Int) -> RideItem.Ways? {
        guard steps[i].kind == .ride, let n = steps[i].ride else { return nil }
        let ways = JourneyNotes.otherWays(rides[n])
        guard !ways.isEmpty else { return nil }
        let last = !steps[(i + 1)...].contains { $0.kind == .ride },
            next = steps[i].nextRide.flatMap { rides[$0].from.live(arrival: false) }
        var order: [String] = [], groups: [String: [JourneyNotes.Way]] = [:], badges: [ShownLine] = []
        for w in ways {
            let key = w
                .kind == .ride ? "ride|\(w.line!.category)|\(w.line!.number)|\(w.board ?? "")|\(w.alight ?? "")" : "\(w.kind)"
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(w)
        }
        func end(_ w: JourneyNotes.Way) -> String {
            last ? String(localized: "there \(clock(Double(w.arr)))") : next
                .map { JourneyNotes.spareText(Int($0) - Int(w.arr)) } ?? ""
        }
        let shown = order.map { key -> RideItem.Ways.Way in
            let list = groups[key]!, w = list[0],
                foot = w.walkS >= 60 ? String(localized: "\(dur(Double(w.walkS))) on foot") : ""
            if let line = w.line, badges.count < 4,
               !badges
                   .contains(where: { $0.category == line.category && $0.number == line.number })
            { badges.append(line)
            }
            let title: String, details: [String]
            switch w.kind {
            case .ride:
                let later = list.dropFirst().map { "\(clock(Double($0.dep))) (\(end($0)))" }
                title = clock(Double(w.dep))
                details = [
                    "\(w.board ?? "") → \(w.alight ?? "")",
                    foot,
                    end(w),
                    later.isEmpty ? "" : String(localized: "also \(later.joined(separator: ", "))")
                ]
            case .stay: (title, details) = (
                    String(localized: "Stay on to \(w.alight ?? "")"),
                    [foot.isEmpty ? "" : String(localized: "then \(foot)"), end(w)]
                )
            case .walk: (title, details) = (String(localized: "Walk \(dur(Double(w.walkS)))"), [end(w)])
            }
            return .init(kind: w.kind, line: w.line, title: title, details: details.filter { !$0.isEmpty })
        }
        return .init(
            badges: badges,
            onFoot: groups["walk"] != nil,
            note: last ? String(localized: "Each gets you there about as soon") :
                String(localized: "Each still makes the next connection"),
            ways: shown
        )
    }

    private func stand(_ r: JourneyRide, _ q: QuayInfo, _ c: SheetContext) -> RideItem.Stand? {
        let access = c.stepFree ? r.from.quay.access : .unspecified, a = JourneyNotes.access(access)
        let next = r.stops.count > 1 ? r.stops[1].stopName : nil
        let s = RideItem.Stand(
            side: q.edge.flatMap { $0.side.isEmpty ? nil : $0.side.prefix(1).uppercased() + $0.side.dropFirst() },
            sectors: q.sectors.isEmpty ? nil : q.sectors.filter(\.isLetter)
                .count == 1 ? String(localized: "Sector \(q.sectors)") : String(localized: "Sectors \(q.sectors)"),
            level: q.edge?.level.flatMap { $0 == 0 ? nil : String(localized: "Level \(QuayText.level(Float($0)))") },
            access: a?.text, accessOK: a?.ok ?? true,
            next: next, compass: next == nil ? nil : q.travel, compassWord: next == nil ? nil : q.leavesTowards,
            changed: q.planned.map { String(localized: "Changed today: \(q.word) \(q.label) (was \($0))") },
            unknown: q.edge == nil ? String(localized: "Platform or bay unknown. Map pin shows the stop.") : nil,
            urgent: q.planned != nil || q.edge == nil || (access != .unspecified && a?.ok != true)
        )
        return s
    }

    private func rideItem(_ i: Int, _ c: SheetContext) -> RideItem {
        let st = steps[i], n = st.ride!, r = rides[n], stops = r.stops, before = ladder(i - 1), after = ladder(i + 1)
        let lo = max(1, before.last.map { (r.seqIndex[0][$0.board.seq] ?? 0) + 1 } ?? 1)
        let hi = max(
            lo,
            min(
                stops.count - 1,
                after.first.map { r.seqIndex[r.seqIndex.count - 1][$0.alight.seq] ?? stops.count - 1 } ?? stops
                    .count - 1
            )
        )
        let t0 = before.last.map { $0.board.live(arrival: false) } ?? st.t0,
            t1 = after.first.map { $0.alight.live(arrival: true) } ?? st.t1
        let aboard = c.onboard && n == 0, q = QuayInfo(r, arrival: false), split = TrainSplit(legs: r.legs)
        // where the vehicle goes on as another line
        struct Turn { var k: Int; var line: ShownLine; var to: String; var splits: Bool }
        let turns = r.legs.indices.dropFirst().compactMap { k -> Turn? in
            let line = ShownLine(r.legs[k].line, to: r.legs[k].headsign), was = r.legs[k - 1]
            guard line.label != ShownLine(was.line, to: was.headsign).label || r.legs[k].headsign != was.headsign
            else { return nil }
            return Turn(
                k: r.seqIndex[k][r.legs[k].from.seq] ?? -1,
                line: line,
                to: r.legs[k].headsign,
                splits: split?.next == k
            )
        }
        let shown = turns.filter { $0.k >= lo && $0.k < hi }, onward = turns.filter { $0.k < lo || $0.k >= hi }
        // the vias it goes through while they stay on
        let viaKs = (via?.all ?? []).compactMap { v in spot(v.number).flatMap { $0.i == i ? $0.stop : nil } }
            .filter { $0 > 0 && $0 < stops.count - 1 }
        func part(_ m: Int) -> RideItem.Part {
            let turn = m > 0 ? shown[m - 1] : nil, a = turn.map { $0.k + 1 } ?? lo,
                b = m < shown.count ? shown[m].k : hi
            let count = b - a + (m < shown.count || (before.isEmpty && after.isEmpty) ? 1 : 0)
            let from = turn.map { stops[$0.k].live(arrival: false) } ?? t0,
                to = m < shown.count ? stops[shown[m].k].live(arrival: true) : t1
            let time = SwissTime.shortDuration(from: from ?? 0, to: to ?? 0)
            return .init(line: turn?.line ?? r.line, headsign: turn?.to ?? r.headsign,
                         summary: b > a ?
                             (count == 1 ? String(localized: "1 stop · \(time)") :
                                 String(localized: "\(count) stops · \(time)")) : count > 0 ?
                             String(localized: "Non-stop · \(time)") : time,
                         stops: a < b ? (a ..< b).map { k in
                             .init(
                                 clock: clock(stops[k].live(arrival: true) ?? stops[k].live(arrival: false)),
                                 name: stops[k].stopName,
                                 onRequest: stops[k].onRequest,
                                 isVia: viaKs.contains(k),
                                 skipped: stops[k].skipped
                             )
                         } : [],
                         turn: turn.map { .init(
                             time: SheetTime(stops[$0.k], arrival: true),
                             text: $0.splits ? String(localized: "Train splits at") : String(
                                 localized: "at",
                                 comment: "before a stop’s name"
                             ),
                             stop: stops[$0.k].stopName,
                             splits: $0.splits,
                             via: viaKs.contains($0.k) ? String(localized: "Via") : nil
                         ) })
        }
        let trouble = r.trouble(aboard: c.riding.contains(n)), boarding = !aboard && i >= c.firstUnboarded
        var notes = onward.filter { !$0.splits }.map { StepNote(
            text: String(localized: "Stay on board, it goes on as"),
            line: $0.line,
            name: $0.to
        ) }
        // (where the vehicle goes on as another line there, that row says it)
        for viaK in viaKs where !shown.contains(where: { $0.k == viaK }) {
            notes.append(StepNote(
                icon: .stay,
                text: String(localized: "Via"),
                name: stops[viaK].stopName,
                time: clock(stops[viaK].live(arrival: true) ?? stops[viaK].live(arrival: false)),
                openedIn: viaK >= lo && viaK < hi ? shown.filter { $0.k < viaK }.count : nil
            ))
        }
        if let m = c.meeting, r.legs.contains(where: { $0.tripID == m.tripID }) { notes.append(StepNote(
            icon: .join,
            text: String(localized: "Together from"),
            name: m.stop,
            time: clock(m.at)
        )) }
        let headway = JourneyNotes.headwayText(r)
        if boarding, !headway.isEmpty { notes.append(StepNote(icon: .clock, text: headway)) }
        if boarding, c.stepFree, JourneyNotes.boardingNotice([r])?.unknown == true {
            notes.append(StepNote(icon: .alert, warning: true,
                                  text: String(
                                      localized: "Step-free boarding and paths can’t be guaranteed. Check with the operator."
                                  )))
        }
        let stand = boarding ? stand(r, q, c) : nil, train = boarding && r.line.mode == .train
        return RideItem(
            step: i, ride: n, line: r.line, headsign: r.headsign,
            board: !before.isEmpty ? .ladder : aboard ? .aboard(since: r.from.stopName) : .stop(
                SheetTime(r.from, arrival: false),
                name: r.from.stopName,
                platform: q
            ),
            trouble: trouble.map(r.words), isCancelled: trouble == .cancelled,
            split: trouble == nil ? split
                .map {
                    StepNote(icon: .alert, warning: true,
                             text: boarding ? String(
                                 localized: "Board the section for \($0.destination). Train splits at \($0.at)."
                             )
                                 :
                                 String(
                                     localized: "Stay in the section for \($0.destination). Train splits at \($0.at)."
                                 ))
                } :
                nil,
            notes: notes, timetableOnly: !r.from.hasForecast(arrival: false) && !r.to.hasForecast(arrival: true),
            parts: (0 ... shown.count).map(part),
            stand: stand, hasCoaches: train && r.mode == .rail,
            boardingTitle: train ? String(localized: "Platform & coaches") : stand != nil && !stand!
                .urgent ? String(localized: "Where to board") : nil,
            otherWays: boarding ? otherWays(i) : nil,
            alight: after.isEmpty ? (SheetTime(r.to, arrival: true), r.to.stopName, QuayInfo(r, arrival: true)) : nil,
            boardVia: viaMark(.board(n)), alightVia: viaMark(.alight(n))
        )
    }

    // MARK: The whole sheet

    /// The journey from top to bottom; `open`: the changes whose other stops are unfolded (by their step).
    func items(_ c: SheetContext, open: Set<Int> = []) -> [SheetItem] {
        var out: [SheetItem] = []
        if let first = steps.first, first.kind == .walk { out.append(.place(.init(
            kind: .from,
            clock: clock(first.t0),
            name: JourneyEnd.shown(c.origin),
            note: viaMark(.start, origin: c.origin)
        ))) }
        // (one where they get on or off, start or end anyway is said on that row)
        let vias = (via?.all ?? []).filter { viaHost($0.number, origin: c.origin) == nil }.map { (
            via: $0,
            spot: spot($0.number),
            arrival: viaArrival($0.number, now: c.now)
        ) }
        for (i, st) in steps.enumerated() where st.kind != .arrive {
            /// The rows of the vias before this step, or after it.
            func rows(after: Bool) -> [SheetItem] {
                vias.compactMap { v in
                    guard let spot = v.spot, spot.i == i else { return nil }
                    let side: Bool? = if let walk = spot.walk { walk == .to }
                    else if st.kind == .change { !isOnGettingOff(st, v.via) }
                    else if spot.stop == 0 { false }
                    else if spot.stop == rides[st.ride!].stops.count - 1 { true } else { nil }
                    guard side == after else { return nil }
                    return .place(.init(
                        kind: .via,
                        clock: clock(v.arrival?.t ?? (after ? st.t1 : st.t0)),
                        name: v.via.place.title,
                        note: v.via
                            .stayS > 0 ? String(localized: "Via · stay at least \(dur(Double(v.via.stayS)))") :
                            String(localized: "Via")
                    ))
                }
            }
            out += rows(after: false)
            let stops = ladder(i)
            out.append(st.kind == .ride ? .ride(rideItem(i, c)) : !stops.isEmpty ? .ladder(ladderItem(
                i,
                stops,
                open: open.contains(i),
                c
            )) : .walk(walkItem(i, c)))
            out += rows(after: true)
        }
        if let last = steps.last(where: { $0.kind != .arrive }), last.kind == .walk,
           last.isFinal
        { out.append(.place(.init(
            kind: .to,
            clock: clock(end),
            name: JourneyEnd.shown(destination),
            note: viaMark(.end)
        ))) }
        return out
    }

    /// What stands above the steps: the engine's warnings, and the vias the live times no longer go through.
    func notices() -> [StepNote] {
        var out = JourneyNotes.topAlerts(journey).map { StepNote(
            icon: .alert,
            warning: true,
            text: $0.text,
            isOperators: true
        ) }
        for via in via?.all ?? [] where spot(via.number) == nil { out.append(StepNote(
            icon: .alert,
            warning: true,
            text: String(localized: "No longer goes through"),
            name: via.place.title
        )) }
        return out
    }
}
