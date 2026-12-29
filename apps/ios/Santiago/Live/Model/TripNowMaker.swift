import Foundation

// Turn the current guidance into the Live Activity's text, symbol and times.

nonisolated extension Guidance {
    /// The step's sign, on the card over the map and on the Live Activity.
    func symbol() -> String {
        switch action {
        case .walk: "figure.walk"
        case .alight where isGetOff: "figure.walk.departure"
        case .wait, .ride, .alight: line?.mode.symbol ?? "tram"
        case .arrived, .ended: "flag.checkered"
        case .offRoute: "arrow.triangle.turn.up.right.diamond"
        case .missed, .cancelled, .skipped, .noTime: "exclamationmark.triangle"
        }
    }
}

nonisolated extension TripNow {
    /// What to do now. Distances in steps that are worth an update.
    /// - Parameter stale: that the live times are old
    init(_ f: TripFollower, _ g: Guidance, stale: String? = nil, now: Double) {
        self.init(
            tone: Self.tone(g, now: now),
            symbol: "",
            title: g.title,
            start: Date(timeIntervalSince1970: f.trip.start),
            end: Date(timeIntervalSince1970: f.trip.end),
            arrival: ""
        )
        symbol = g.symbol()
        (asOf, asOfText) = (Date(timeIntervalSince1970: now), String(localized: "As of \(Guidance.clock(now))"))
        trip(f)
        switch g.action {
        case .walk, .wait:
            if let n = g.step.flatMap({ f.trip.steps[$0].ride ?? f.trip.steps[$0].nextRide }),
               let leavesAt = g.leavesAt
            { board(
                f,
                g,
                ride: n,
                leavesAt: leavesAt,
                now: now
            ) } else { walkOn(f, g) }
        case .ride, .alight: ride(f, g, now: now)
        case .arrived, .ended: (verb, place) = (g.title, f.trip.destination)
        case .offRoute, .missed, .cancelled, .skipped, .noTime:
            let off = g.action == .cancelled || g.action == .skipped ? g.step.flatMap { f.trip.steps[$0].ride }
                .map { f.trip.rides[$0].from } : nil
            badge = g.line.map { Badge($0) }
            detail = g.departureText ?? g.metres
                .map { String(localized: "\(JourneyTimeline.distance($0)) away") } ?? off.flatMap { c in Self.join([
                    c.live(arrival: false).map(Guidance.clock),
                    c.stopName
                ]) }
        }
        // (the sign says which platform it is now)
        warning = g.moved.map { m in sign == nil ? g.movedText! : String(localized: "Changed, was \(m.from)") } ?? g
            .hurry.map { Self.afterColon($0.text) }
        haste = g.hurry.map { $0.level == .late ? .late : .tight }
        warningLevel = g.moved == nil && g.hurry?.level != .late ? .tight : .late
        // (the line stays, so that they know which one to look for; where it goes does not)
        if let stale, tone != .arrived, tone != .trouble { (detail, isThen, badge) = (
            stale,
            nil,
            g.line.map { Badge($0) }
        ) }
    }

    /// On the way to a ride, or waiting for it.
    private mutating func board(_ f: TripFollower, _ g: Guidance, ride n: Int, leavesAt: Double, now: Double) {
        let trip = f.trip, r = trip.rides[n], q = QuayInfo(r, arrival: false), step = trip.steps[g.step!],
            isFar = g.place == r.from.stopName
        badge = Badge(r.line)
        // Before the trip what counts is when to set out, not when the train leaves.
        // (seen where it is boarded, they have set out already)
        let isBefore = now < trip.start && trip.steps.first?.kind == .walk && !(g.kind == .gps && g.action == .wait)
        let isWalk = g.action == .walk || isBefore,
            metres = g.metres ?? (isBefore ? f.layout.lens.first.map { $0 * 1000 } : nil)
        verb = !isWalk ? String(localized: "Get on") : step
            .kind == .change ? String(localized: "Change here") : String(localized: "Walk")
        if isBefore { symbol = "figure.walk" }
        let distance = isWalk ? metres.flatMap { $0 >= 10 ? JourneyTimeline.distance(Self.rounded($0)) : nil } : nil
        let sectors = q.sectors.isEmpty ? nil : String(localized: "sectors \(q.sectors)")
        if isFar || isBefore || q.label.isEmpty { (place, sign, how) = (r.from.stopName, nil, distance) } else {
            (place, sign) = (q.word, q.label)
            // (how far it is they see, how deep it is they do not)
            how = Self.join([isWalk ? Self.level(r) : nil, distance, sectors])
        }
        let toward = g.towardText ?? Self.toward(r.headsign)
        let isDue = leavesAt <= now // (it should have left: that is said in place of a clock at 0:00)
        detail = Self.join([
            isBefore ? Guidance.clock(leavesAt) : nil,
            isDue ? g.leaves : nil,
            g.cue,
            sign == nil && !q.label.isEmpty ? Guidance.sign(q.kind, q.label) : nil,
            toward
        ])
        if isBefore { count(to: trip.start, .leave) } else { count(to: leavesAt, .departure, late: g.late) }
    }

    /// The last way, to where they want to go.
    private mutating func walkOn(_ f: TripFollower, _ g: Guidance) {
        let isBefore = f.trip.rides.isEmpty && g.metres == nil
        (verb, place) = (String(localized: "Walk"), g.place.flatMap { $0.isEmpty ? nil : $0 } ?? f.trip.destination)
        (how, detail) = (g.metres.map { JourneyTimeline.distance(Self.rounded($0)) }, g.cue)
        if !isBefore, f.trip.steps.indices.contains(g.step ?? -1), f.trip.steps[g.step!].via != .to { count(
            to: f.trip.end,
            .arrival,
            late: f.trip.arrivesLate
        ) }
    }

    /// On board: where to get off, and what comes then.
    private mutating func ride(_ f: TripFollower, _ g: Guidance, now: Double) {
        (verb, how, place) = (String(localized: "Get off"), g.stopsText, g.place)
        if let t = g.arrivesAt {
            count(to: t, .arrival, late: g.late)
        }
        // (each from the second its notification comes: `Guidance.soonS`, `GetOffNow`)
        let isSoon = g.isSoonOff(now: now), stop = g.place ?? ""
        if tone == .getOff {
            (isNow, verb, verbShort, how) = (true, String(localized: "Get off now"), verb, nil)
            title = String(localized: "Get off now: \(stop)")
        } else if isSoon {
            (verb, how, title) = (String(localized: "Next stop"), nil, String(localized: "Next stop: \(stop)"))
        }
        badge = g.line.map { Badge($0) }
        detail = g.nextStop.map { String(localized: "Next stop \($0)") } ?? g.towardText
        guard let i = g.step, f.trip.steps.indices.contains(i + 1) else { return }
        let after = f.trip.steps[i + 1], own = QuayInfo(f.trip.rides[f.trip.steps[i].ride!], arrival: true)
        if after.kind == .change, let n = after.nextRide {
            let r = f.trip.rides[n], q = QuayInfo(r, arrival: false)
            (badge, isThen) = (Badge(r.line), true)
            // "Platform 11 → 41/42" once they get up, before that where to is enough
            let from = (isSoon || tone == .getOff) && !own.label.isEmpty && own.label != q.label && own.kind == q
                .kind ? "\(own.label) → " : ""
            detail = Self.join([
                q.label.isEmpty ? r.headsign : Guidance.sign(q.kind, from + q.label),
                r.from.live(arrival: false).map(Guidance.clock),
                Self.level(r)
            ])
        } else if let cue = g.cue { detail = cue } else if after.kind == .walk, f.layout.lens[i + 1] >= 0.05 {
            (badge, isThen) = (nil, true)
            detail = Self.join([
                JourneyTimeline.distance(Self.rounded(f.layout.lens[i + 1] * 1000)),
                after.via == .to ? after.toName : nil
            ])
        }
    }

    /// The step `i` of the trip, looked at ahead of its time.
    init?(ahead i: Int, of f: TripFollower) {
        guard f.trip.steps.indices.contains(i) else { return nil }
        let st = f.trip.steps[i], trip = f.trip
        self.init(
            tone: .walk,
            symbol: "figure.walk",
            title: "",
            start: Date(timeIntervalSince1970: trip.start),
            end: Date(timeIntervalSince1970: trip.end),
            arrival: "",
            isAhead: true
        )
        self.trip(f)
        let n = st.ride ?? st.nextRide
        if let n {
            let r = trip.rides[n], q = QuayInfo(r, arrival: false)
            badge = Badge(r.line)
            (place, sign) = q.label.isEmpty ? (r.from.stopName, nil) : (q.word, q.label)
            // (a time, not a clock that runs: it is not what they wait for now)
            (untilText, clock) = (r.from.live(arrival: false).map(Guidance.clock), .departure)
            detail = Self.toward(TrainSplit(legs: r.legs)?.destination ?? r.headsign)
            how = Self.join([
                st.isFoot ? Self.level(r) : nil,
                st.isFoot || q.sectors.isEmpty ? nil : String(localized: "sectors \(q.sectors)")
            ])
        }
        switch st.kind {
        case .ride:
            let r = trip.rides[st.ride!]
            (tone, symbol, verb) = (.ride, r.line.mode.symbol, String(localized: "Get on"))
            title = String(localized: "\(r.line.label) to \(TrainSplit(legs: r.legs)?.destination ?? r.headsign)")
        case .walk, .change:
            let to = sign
                .flatMap { s in n.map { Guidance.sign(QuayInfo(trip.rides[$0], arrival: false).kind, s) } } ?? place ??
                (st.toName.isEmpty ? trip.destination : st.toName)
            title = String(localized: "Walk to \(to)")
            verb = st.kind == .change ? String(localized: "Change here") : String(localized: "Walk")
            if place == nil { (place, untilText, clock) = (to, st.isFinal ? Guidance.clock(trip.end) : nil, .arrival) }
            let km = f.layout.lens[i]
            how = Self.join([how, km > 0 ? JourneyTimeline.distance(Self.rounded(km * 1000)) : nil])
        case .arrive: return nil
        }
    }

    // MARK: Its parts

    /// What the clock runs down to, and the same as a time.
    private mutating func count(to t: Double, _ what: Clock, late: Int = 0) {
        let text = Guidance.clock(t)
        (until, untilText, clock) = (Date(timeIntervalSince1970: t), text, what)
        untilLabel = what == .departure ? String(localized: "Leaves \(text)") : what == .arrival ?
            "\(String(localized: "Arrival")) \(text)" : nil
        untilLate = late > 0 ? SwissTime.shortDelay(late) : nil
    }

    private mutating func trip(_ f: TripFollower) {
        arrival = Guidance.clock(f.trip.end)
        late = f.trip.arrivesLate > 0 ? SwissTime.shortDelay(f.trip.arrivesLate) : nil
        legs = Self.legs(TripLine(f.trip))
    }

    /// The trip's bar as the app has it, for the card, where it is about 290 points wide.
    static func legs(_ line: TripLine) -> [Leg] {
        let width = 290.0
        return zip(line.parts, line.spans(width: width)).map { p, s in
            let c = p.line.map { LineColors.color(for: $0) }
            return Leg(
                color: c?.line,
                dark: c?.darkLine,
                to: Int((s.to / width * 1000).rounded()),
                ends: Int((p.end - line.departure).rounded())
            )
        }
    }

    /// "level −3", where a ride is not boarded at street level.
    private static func level(_ r: JourneyRide) -> String? {
        let q = r.from.quay
        return q.hasLevel && q.level.rounded() != 0 ? String(localized: "level \(QuayText.level(q.level))") : nil
    }
    private static func toward(_ s: String) -> String? {
        s.isEmpty ? nil : String(localized: "to \(s)")
    }
    /// "Hurry: less than 1 min to spare" without its first word, which the colour says: "Less than 1 min to spare".
    static func afterColon(_ s: String) -> String {
        guard let colon = s.firstIndex(where: { $0 == ":" || $0 == "：" }) else { return s }
        let rest = s[s.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        return rest.isEmpty ? s : rest.prefix(1).uppercased() + rest.dropFirst()
    }
    private static func join(_ parts: [String?]) -> String? {
        let s = parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        return s.isEmpty ? nil : s
    }

    private static func tone(_ g: Guidance, now: Double) -> Tone {
        if g.kind == .trouble { return .trouble }
        switch g.action {
        case .walk: return .walk
        case .alight where g.isGetOff: return .getOff
        case .arrived, .ended: return .arrived
        default: return .ride
        }
    }
    static func rounded(_ m: Double) -> Double {
        m >= 1000 ? (m / 100).rounded() * 100 : m >= 200 ? (m / 50)
            .rounded() * 50 : (m / 10).rounded() * 10
    }
}
