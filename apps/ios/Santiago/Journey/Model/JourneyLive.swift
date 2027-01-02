import CoreLocation
import Foundation

// What the live data changes on a journey (apps/web/src/app/live-engine.ts, ride-trouble.ts, routing.ts and the places of
// journey-steps.ts): which trips to ask for, a ride cancelled or your stop left out, the news to say, walks to route
// again, and where the traveller is on the via's stay.

/// What live data takes from a ride since it was planned: the ride itself, or your stop on it.
typealias RideTrouble = OutsideJourney.Ride.Trouble

nonisolated extension JourneyRide {
    /// Your stop on it that is left out now: where you get on (not once you are on board), else where you get off.
    func skippedStop(aboard: Bool) -> RideTrouble? {
        !aboard && said?.board.leftOut == true ? .from : said?.alight.leftOut == true ? .to : nil
    }

    /// By what was heard last, however long ago (`cancelled`), without a signal too.
    func trouble(aboard: Bool = false) -> RideTrouble? {
        cancelled ? .cancelled : skippedStop(aboard: aboard)
    }

    /// "Cancelled", "No longer stops at Olten".
    func words(_ trouble: RideTrouble) -> String {
        trouble == .cancelled ? String(localized: "Cancelled") :
            String(localized: "No longer stops at \((trouble == .from ? from : to).stopName)")
    }

    /// Whether leg `n`'s vehicle is seen or predicted live.
    func liveTrip(_ n: Int, now: Date) -> Kante_V1_Trip? {
        live[n].fresh(now: now).flatMap { $0.isLive ? $0 : nil }
    }
}

nonisolated extension Kante_V1_Trip {
    var isLive: Bool { hasLiveInfo && (liveInfo.state == .observed || liveInfo.state == .predicted) }
}

nonisolated extension JourneyTimeline {
    // MARK: Asking

    static let pollS = Double(StartupPolicy.journeyPollS)

    /// All times use Unix seconds. The schedule uses the end of each individual leg for
    /// refreshing it, and the end of its through ride for the notice on the sheet.
    private func liveSchedule(
        now: Double, early: Bool = false, offline: Bool = false, asking: Bool = false,
        failed: Bool = false, lowPower: Bool = false, includeLegs: Bool = false
    ) -> LiveWire.Schedule? {
        var legs: [LiveWire.Leg] = []
        if includeLegs {
            for r in rides {
                let planned = r.stops.contains(where: \.live), rideEnd = r.to.live(arrival: true) ?? 0
                for n in r.legs.indices {
                    let live = r.live[n]
                    legs.append(LiveWire.Leg(
                        at: live.at.timeIntervalSince1970,
                        end: legEnd(r, n),
                        live: live.trip?.isLive == true,
                        plannedLive: planned,
                        rideEnd: rideEnd
                    ))
                }
            }
        }
        return LiveWire.poll(.init(
            asking: asking, early: early, end: end, failed: failed, legs: legs, lowPower: lowPower, now: now,
            offline: offline, start: start
        ))
    }

    func isLiveTime(now: Double) -> Bool {
        liveSchedule(now: now)?.active == true
    }

    func pollDelay(now: Double, failed: Bool, lowPower: Bool) -> Double {
        liveSchedule(now: now, failed: failed, lowPower: lowPower)?.delayS ?? Self.pollS
    }

    func awaitedS(now: Double, failed: Bool = false, lowPower: Bool = false) -> Double {
        liveSchedule(now: now, early: true, failed: failed, lowPower: lowPower)?.delayS ?? Self.pollS
    }

    struct LiveAsk: Hashable, Sendable { var ride: Int; var leg: Int; var trip: String; var date: String }
    /// The journey as it is asked for again, and of which rides news is waited for.
    struct LiveQuestion: Sendable { var journey: Kante_V1_HeldJourney; var asks: [LiveAsk] }
    /// What to ask the engine now; nil: nothing.
    func question(now: Double, isEarly: Bool = false) -> LiveQuestion? {
        let asks = toAsk(now: now, isEarly: isEarly)
        return asks.isEmpty ? nil : LiveQuestion(journey: journey.asked(), asks: asks)
    }
    /// All of it, whenever it runs.
    var wholeQuestion: LiveQuestion {
        LiveQuestion(journey: journey.asked(), asks: allAsks)
    }

    private var allAsks: [LiveAsk] {
        rides.indices.flatMap { n in rides[n].legs.indices.map { ask(n, $0) } }
    }
    func ask(_ ride: Int, _ leg: Int) -> LiveAsk {
        let l = rides[ride].legs[leg]
        return LiveAsk(ride: ride, leg: leg, trip: l.tripID, date: l.serviceDate)
    }
    /// When leg `n` of a ride gets there: with a train change one sits through, each ends where the next begins.
    func legEnd(_ r: JourneyRide, _ n: Int) -> Double {
        let to = r.legs[n].to
        return (n == r.legs.count - 1 ? r.to : r.live[n].trip?.calls.first { $0.seq == to.seq } ?? to)
            .live(arrival: true) ?? 0
    }
    /// When it gets there as the engine told it last: by that the engine holds it for over, also while the phone still has them on it.
    private func toldEnd(_ r: JourneyRide, _ n: Int) -> Double {
        guard r.live[n].engine != nil else { return legEnd(r, n) }
        let to = r.legs[n].to
        return (r.live[n].told?.calls.first { $0.seq == to.seq } ?? to).live(arrival: true) ?? 0
    }
    /// The schedule returns indices in the same ride and leg order as the held journey.
    func toAsk(now: Double, isEarly: Bool = false) -> [LiveAsk] {
        guard let poll = liveSchedule(now: now, early: isEarly, includeLegs: true)
        else { return [] }
        let asks = allAsks
        return poll.due.map { asks[$0] }
    }

    /// Writes the engine's answer to `q` on it (nil: none came); `lay` follows. With several journeys in one question `n` is this one's
    /// place there. What was asked for a ride they are not on any more is not for the one in its place.
    mutating func write(_ answer: Kante_V1_RefreshResponse?, to q: LiveQuestion, _ n: Int = 0, at: Date) {
        let isSame = journey.asked().trips == q.journey.trips
        for a in q.asks where rides.indices.contains(a.ride) && rides[a.ride].legs.indices.contains(a.leg) {
            let r = rides[a.ride], leg = r.legs[a.leg], was = r.live[a.leg].at
            guard (leg.tripID, leg.serviceDate) == (a.trip, a.date) else { continue }
            if let trip = answer?.trips.first(where: { $0.tripID == a.trip && $0.serviceDate == a.date }) {
                // (without live data an arrival by the timetable says nothing of when it is over)
                apply(trip, ride: a.ride, leg: a.leg, at: answer?.realtime == true ? at : was)
            } else if answer?.realtime == true, toldEnd(r, a.leg) < at.timeIntervalSince1970 {
                // (there already, and the engine has nothing more of it)
                noteOver(ride: a.ride, leg: a.leg, at: at)
            } else { noteFailure(ride: a.ride, leg: a.leg) }
        }
        if isSame, let said = answer?.said, said.indices.contains(n) { hear(said[n]) }
    }
    /// Puts what the engine has answered to `q` on it (nil: nothing came).
    mutating func take(_ answer: Kante_V1_RefreshResponse?, to q: LiveQuestion, _ n: Int = 0, at: Date) {
        write(answer, to: q, n, at: at)
        lay(now: at.timeIntervalSince1970)
    }
    /// Its trips have been answered for, at some time.
    func hasHeard(ride n: Int) -> Bool {
        rides.indices.contains(n) && rides[n].live.allSatisfy { $0.trip != nil }
    }

    func stale(now: Date, offline: Bool, asking: Bool = false) -> String? {
        guard let poll = liveSchedule(
            now: now.timeIntervalSince1970, offline: offline, asking: asking, includeLegs: true
        ) else { return nil }
        return Self.words(poll.notice)
    }
    static func words(_ notice: LiveWire.Notice) -> String? {
        switch notice {
        case .none: return nil
        case .offline: return String(localized: "Offline · check times at the stop")
        case .stale: return String(localized: "Live times unavailable")
        }
    }

    // MARK: Walks

    /// The request for the way of walk `i` by what is known now: to the platforms as they are, within the time there is for it, and from where they are once they
    /// go another way.
    func walkRequest(_ i: Int, options: Kante_V1_PlanOptions, now: Double) -> Kante_V1_WalkRequest? {
        let st = steps[i]
        guard st.isFoot, let a = st.start, let b = st.goal else { return nil }
        var r = Kante_V1_WalkRequest()
        r.from.pos = Kante_V1_Coord(CLLocationCoordinate2D(a))
        r.to.pos = Kante_V1_Coord(CLLocationCoordinate2D(b))
        if st.walked == nil, let n = st.prevRide, let q = rides[n].stops.last?.quay.id, !q.isEmpty { r.from.quay = q }
        if let n = st.nextRide, let q = rides[n].stops.first?.quay.id, !q.isEmpty { r.to.quay = q }
        r.options = options
        if let room = st.room { r.limitS = Float(room) }
        if st.walked != nil { r.time = UInt32(max(0, now)) }
        return r
    }

    /// "Go up to street level", where a walk ends on another floor than it starts and its line does not say so.
    func levelChange(_ i: Int) -> (from: Double, to: Double, text: String, short: String)? {
        let st = steps[i]
        guard st.isFoot, !st.isWayUnknown else { return nil }
        let toRide = st.kind == .walk && !st.isFinal && st.via != .to
        let before = st.prevRide.map { rides[$0].platform(at: rides[$0].stops.count - 1).level } ?? 0
        let after = st.nextRide.map { rides[$0].platform(at: 0).level } ?? 0
        let from = toRide || st.walked != nil ? 0 : before, to = st.kind == .walk && !toRide ? 0 : after
        guard from != to else { return nil }
        let floor = QuayText.level(Float(to))
        switch (to < from, to == 0) {
        case (true, true): return (
                from,
                to,
                String(localized: "Go down to street level"),
                String(localized: "down to street level")
            )
        case (false, true): return (
                from,
                to,
                String(localized: "Go up to street level"),
                String(localized: "up to street level")
            )
        case (true, false): return (
                from,
                to,
                String(localized: "Go down to level \(floor)"),
                String(localized: "down to level \(floor)")
            )
        case (false, false): return (
                from,
                to,
                String(localized: "Go up to level \(floor)"),
                String(localized: "up to level \(floor)")
            )
        }
    }
}

/// What changed on the rides since it was last said, for VoiceOver.
nonisolated struct LiveNews: Sendable {
    private var state: [LiveWire.Memory]?

    static func row(_ ride: JourneyRide, aboard: Bool) -> LiveWire.Ride {
        .init(
            aboard: aboard,
            arr: ride.to.live(arrival: true).map { $0 * 1000 },
            cancelled: ride.cancelled,
            dep: ride.from.live(arrival: false).map { $0 * 1000 },
            late: ride.from.lateMinutes(arrival: false),
            platform: QuayText.label(ride.from),
            skipFrom: ride.said?.board.leftOut == true,
            skipTo: ride.said?.alight.leftOut == true
        )
    }

    static func name(_ line: ShownLine) -> String {
        switch line.mode {
        case .train: return line.label
        case .tram: return String(localized: "Tram \(line.label)")
        case .boat: return String(localized: "Boat \(line.label)")
        case .cable: return String(localized: "Cable car \(line.label)")
        default: return String(localized: "Bus \(line.label)")
        }
    }

    /// The journey as it is on show now: nothing of it is news.
    init(_ rides: [JourneyRide]) {
        state = LiveWire.news(.init(now: 0, rides: rides.map { Self.row($0, aboard: false) }))?.state
    }

    /// The news of the rides as they are now; `aboard`: whether the traveller is on ride `n`; `isOffSaid`: a notification says which ride is
    /// cancelled or leaves out their stop, and it is not said twice.
    mutating func changes(
        _ rides: [JourneyRide],
        now: Date,
        isOffSaid: Bool = false,
        aboard: (Int) -> Bool = { _ in false }
    ) -> [String] {
        let rows = rides.enumerated().map { Self.row($0.element, aboard: aboard($0.offset)) }
        let poll = LiveWire.News(now: now.timeIntervalSince1970 * 1000, offSaid: isOffSaid, rides: rows, state: state)
        guard let changes = LiveWire.news(poll) else {
            state = nil
            return []
        }
        state = changes.state
        return changes.news.map { change in
            let r = rides[change.ride], row = rows[change.ride], name = Self.name(r.line)
            switch change.kind {
            case .cancelled: return String(localized: "\(name) is cancelled.")
            case .from, .to:
                let stop = change.kind == .from ? r.from : r.to
                return String(localized: "\(name) no longer stops at \(stop.stopName).")
            case .platform: return QuayText.Kind(r.line).nowLeaves(name, from: row.platform!)
            case .timing:
                let late = row.late, at = SwissTime.clock(UInt32(row.dep! / 1000))
                return late >= 1 ? String(localized: "\(name) is \(late) min late, leaves at \(at).")
                    : late <= -1 ? String(localized: "\(name) leaves \(-late) min early, at \(at).") :
                    String(localized: "\(name) is on time again, leaves at \(at).")
            }
        }
    }
}
