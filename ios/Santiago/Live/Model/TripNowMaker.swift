import Foundation

// The followed journey for the Live Activity, in words (src/app/trip-reminders.ts `syncOngoing`, `chipText`).

nonisolated extension TripNow.Badge {
    init(_ line: ShownLine) {
        let c = LineColors.color(for: line)
        self.init(label: line.label, symbol: line.mode.symbol, word: line.mode.word, background: c.bg, foreground: c.fg, edge: c.darkEdge)
    }
}

nonisolated extension Guidance {
    /// The step's sign, on the card over the map and on the Live Activity.
    func symbol(isSoonOff: Bool) -> String {
        switch action {
        case .walk: "figure.walk"
        case .alight where isSoonOff: "figure.walk.departure"
        case .wait, .ride, .alight: line?.mode.symbol ?? "tram"
        case .arrived, .ended: "flag.checkered"
        case .offRoute: "arrow.triangle.turn.up.right.diamond"
        case .missed, .cancelled, .skipped, .noTime: "exclamationmark.triangle"
        }
    }
}

nonisolated extension TripNow {
    /// The clock is in the way of what is wrong, and over once they are there.
    static func until(_ f: TripFollower, now: Double) -> Double? {
        if f.track?.arrived == true || now > f.trip.end + 60 { return nil }
        guard let st = f.trip.steps.first(where: { s in s.kind == .ride && s.t0.map { now < $0 || now <= s.t1 ?? 0 } == true }) else { return f.trip.end }
        if f.trip.rides[st.ride!].trouble() != nil { return nil }
        return now < st.t0! ? st.t0 : st.t1
    }

    /// What to do now. Distances in steps that are worth an update.
    /// - Parameter stale: that the live times are old, first in the line, which may be cut off at its end
    init(_ f: TripFollower, _ g: Guidance, stale: String? = nil, now: Double) {
        self.init(tone: Self.tone(g, now: now), symbol: "", title: g.title, start: Date(timeIntervalSince1970: f.trip.start), end: Date(timeIntervalSince1970: f.trip.end), arrival: "")
        symbol = g.symbol(isSoonOff: tone == .getOff)
        trip(f)
        distance = g.metres.map { JourneyTimeline.distance(Self.rounded($0)) }
        badge = g.line.map(Badge.init)
        let early = f.trip.start - now >= 3600
        detail = [stale, early ? String(localized: "Starts \(Guidance.clock(f.trip.start))") : nil, g.departureText, g.stopsText, g.towardText, g.second, g.nextStop.map { String(localized: "Next stop \($0)") }, g.cue]
            .compactMap { $0 }.joined(separator: " · ")
        if detail == "" { detail = nil }
        warning = g.movedText ?? g.hurry?.text
        warningLevel = g.moved == nil && g.hurry?.level != .late ? .tight : .late
        next = g.changeText
        if g.kind != .trouble, let t = Self.until(f, now: now) { (until, untilText) = (Date(timeIntervalSince1970: t), Guidance.clock(t)) }
    }

    /// The step `i` of the trip, looked at ahead of its time.
    init?(ahead i: Int, of f: TripFollower) {
        guard f.trip.steps.indices.contains(i) else { return nil }
        let st = f.trip.steps[i], trip = f.trip
        self.init(tone: .walk, symbol: "figure.walk", title: "", start: Date(timeIntervalSince1970: trip.start), end: Date(timeIntervalSince1970: trip.end), arrival: "", isAhead: true)
        self.trip(f)
        switch st.kind {
        case .ride:
            let r = trip.rides[st.ride!], q = QuayInfo(r, arrival: false)
            (tone, symbol, badge) = (.ride, r.line.mode.symbol, Badge(r.line))
            title = String(localized: "\(r.line.label) to \(TrainSplit(legs: r.legs)?.destination ?? r.headsign)")
            detail = [st.t0.map(Guidance.clock), q.label.isEmpty ? r.from.stopName : Guidance.sign(q.kind, q.label)].compactMap { $0 }.joined(separator: " · ")
            next = String(localized: "Get off at \(r.to.stopName)")
        case .walk, .change:
            let to = st.nextRide.map { n -> String in
                let q = QuayInfo(trip.rides[n], arrival: false)
                return q.label.isEmpty ? trip.rides[n].from.stopName : Guidance.sign(q.kind, q.label)
            }
            title = String(localized: "Walk to \(to ?? (st.toName.isEmpty ? trip.destination : st.toName))")
            let km = f.layout.lens[i]
            distance = km > 0 ? JourneyTimeline.distance(km * 1000) : nil
        case .arrive: return nil
        }
    }

    private mutating func trip(_ f: TripFollower) {
        arrival = Guidance.clock(f.trip.end)
        late = f.trip.arrivesLate > 0 ? SwissTime.delay(f.trip.arrivesLate) : nil
    }
    private static func tone(_ g: Guidance, now: Double) -> Tone {
        if g.kind == .trouble { return .trouble }
        switch g.action {
        case .walk: return .walk
        case .alight where g.isSoonOff(now: now): return .getOff
        case .arrived, .ended: return .arrived
        default: return .ride
        }
    }
    static func rounded(_ m: Double) -> Double { m >= 1000 ? (m / 100).rounded() * 100 : m >= 200 ? (m / 50).rounded() * 50 : (m / 10).rounded() * 10 }
}
