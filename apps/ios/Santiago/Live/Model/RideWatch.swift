import CoreLocation
import Foundation

// "Looks like you're on the 12 to Bern" (apps/web/src/app/pill.ts `checkRide`, docs/journeys.md "Another vehicle than planned"): while a
// journey is followed, the fixes are matched against its own rides and against the trips around the traveller. On another one for
// sure, the way on from it is planned, and offered where it makes sense. Another vehicle of the planned line, with the same stops, is not
// asked about: the ride goes by its times at once. The state only: `TrackingStore` asks the engine.

nonisolated struct RideWatch: Sendable {
    /// The vehicles to ask for.
    struct Look: Sendable,
        Equatable
    { var center: CLLocationCoordinate2D; var heading: Double?; var half: Double; var id: Int
        static func == (a: Look,
                        b: Look) -> Bool
        {
            a.center.isSame(as: b.center) && a.heading == b.heading && a.half == b.half
        }
    }
    struct NearTrip: Sendable { var trip: Kante_V1_Trip; var at: Double }
    /// A trip the way on from is to be planned.
    struct Proposal: Sendable { var trip: Kante_V1_Trip; var at: Double; var match: RideMatch; var id: Int
        var key: String { trip.tripKey }
    }
    /// `ride`: they are on the proposal's trip in place of the vehicle planned for ride `n`. `plansOn`: the way on from it is to be planned as well.
    enum Want: Sendable { case look(Look), plan(Proposal), ride(n: Int, Proposal, plansOn: Bool) }
    struct Offer: Sendable {
        var proposal: Proposal
        var journey: Journey
        var words: RideOfferText
        /// The fixes last said it is this one (s).
        var heldAt: Double
        var key: String { proposal.key }
    }

    // Store payloads only. Confirmation, timing, tickets and replacement are local Rust decisions.
    private(set) var offer: Offer?
    private(set) var taken: (key: String, title: String)?
    private var state: String?
    private var since: Double?
    private var near: [(cand: RideCandidate, source: NearTrip)] = []
    private var crowded = false
    private var lookID: Int?

    init(after fixes: [LiveFix] = []) {
        since = fixes.last.map { $0.time + 1 }
    }

    struct Ride: Encodable {
        var keys: [String], exit: UInt32, line: String, stations: [String], got: Bool
        init(_ ride: JourneyRide, got: Bool = false) {
            keys = ride.legs.map { "\($0.tripID)|\($0.serviceDate)" }
            exit = ride.legs[0].to.seq
            line = RideOfferText.key(ride.legs[0].line)
            stations = ride.stops.filter { !$0.skipped }.map(\.quay.stationID)
            self.got = got
        }
    }
    struct Run: Encodable {
        struct Call: Encodable { var station: String, seq: UInt32 }
        var key: String, line: String, cancelled: Bool, calls: [Call]
        init(_ trip: Kante_V1_Trip) {
            key = trip.tripKey
            line = RideOfferText.key(trip.line)
            cancelled = trip.cancelled
            calls = trip.calls.filter { !$0.skipped }.map { Call(station: $0.quay.stationID, seq: $0.seq) }
        }
    }
    struct Way: Encodable {
        var arrival: Double, exit: UInt32?, through: Bool, from: [Double]?, onward: [[Double]]
        init(_ j: Journey) {
            func point(_ c: Kante_V1_StopCall) -> [Double]? {
                let p = c.quay.pos.coordinate
                return c.quay.hasPos ? [p.longitude, p.latitude] : nil
            }
            let first = j.rides.first
            arrival = Double(j.arr) * 1000
            exit = first?.legs.first?.to.seq
            through = (first?.legs.count ?? 0) > 1
            from = first.flatMap { point($0.from) }
            onward = j.rides.dropFirst().first?.stops.compactMap(point) ?? []
        }
    }
    struct Event: Encodable {
        // (declared with it, those after it would have to be given each time)
        var kind: String
        var state: String?, id: Int?, key: String?, active: Bool?, available: Bool?
        var rides: [Ride]?, runs: [Run]?, since: Double?, ok: Bool?, end: Double?, way: Way?
        var down: Bool?
    }
    private struct Output: Decodable {
        struct Box: Decodable { var id: Int, center: [Double], heading: Double?, half: Double }
        var state: String, look: Box?, plan: Int?, replace: [Int]?, decision: RideDetect.Decision?
        var taken: String?, heldAt: Double?, offer: Int?, refresh: Int?, accepted: Bool, rejected: Bool, `switch`: Bool
    }

    @discardableResult private mutating func send(_ event: Event, now: Double = 0,
                                                  fixes: [LiveFix] = [], candidates: [RideCandidate] = []) -> Output?
    {
        var e = event
        e.state = state
        guard let out: Output = RideDetect.ask("watch", fixes, candidates, now * 1000, crowded: crowded, watch: e)
        else { return nil }
        state = out.state
        if taken?.key != out.taken { taken = nil }
        if let at = out.heldAt { offer?.heldAt = at / 1000 } else { offer = nil }
        return out
    }

    private static func rides(_ f: TripFollower) -> [Ride] {
        f.trip.rides.enumerated().map { n, r in
            Ride(r, got: f.step(ofRide: n).map { f.trip.steps[$0].got != nil } ?? true)
        }
    }

    mutating func check(_ f: TripFollower, isHidden: Bool, now: Double) -> Want? {
        let e = Event(kind: "observe", active: f.trackingView(now: now)?.watch == true, available: !isHidden,
                      rides: Self.rides(f), runs: near.map { Run($0.source.trip) }, since: since)
        let planned = Self.planned(f, now: now)
        guard let out = send(e, now: now, fixes: f.recent, candidates: planned + near.map(\.cand)) else { return nil }
        if let m = out.decision?.match, offer?.key == m.key { offer?.proposal.match = m }
        if let l = out.look {
            lookID = l.id
            return .look(Look(center: .init(latitude: l.center[1], longitude: l.center[0]),
                              heading: l.heading, half: l.half, id: l.id))
        }
        guard let index = out.decision?.index, let m = out.decision?.match,
              near.indices.contains(index - planned.count) else { return nil }
        let t = near[index - planned.count].source
        let proposal = Proposal(trip: t.trip, at: t.at, match: m, id: out.plan ?? 0)
        if let n = out.replace?.first {
            let r = f.trip.rides[n]
            taken = (m.key, RideOfferText.title(r.line, trip: t.trip, insteadOf: r))
            return .ride(n: n, proposal, plansOn: out.plan != nil)
        }
        return out.plan == nil ? nil : .plan(proposal)
    }

    mutating func expire(now: Double) {
        send(Event(kind: "tick"), now: now)
    }

    mutating func looked(_ got: (trips: [NearTrip], crowded: Bool, missing: Int)?, now: Double, id: Int? = nil) {
        guard send(Event(kind: "looked", id: id ?? lookID, ok: got != nil), now: now)?.accepted == true else { return }
        near = (got?.trips ?? []).compactMap { source in
            OnboardModel.candidate(source.trip).map { ($0, source) }
        }
        crowded = got.map { $0.crowded || $0.missing > 0 || near.count != $0.trips.count } ?? false
    }

    /// Returns the effect of a refreshed acceptance. A stale completion has no effect.
    @discardableResult mutating func planned(
        _ p: Proposal,
        _ journey: Journey?,
        isDown: Bool = false,
        on f: TripFollower,
        now: Double
    ) -> Bool? {
        let e = Event(kind: "planned", id: p.id, active: f.trackingView(now: now)?.watch == true,
                      end: f.trip.end * 1000, way: journey.map(Way.init), down: isDown)
        guard let out = send(e, now: now) else { return nil }
        if out.offer == p.id, let journey, let at = out.heldAt {
            let words = taken?.key == p.key
                ? RideOfferText(journey, title: taken!.title, on: f)
                : RideOfferText(journey, trip: p.trip, on: f, now: now)
            offer = Offer(proposal: p, journey: journey, words: words, heldAt: at / 1000)
        }
        return out.switch ? true : out.rejected ? false : nil
    }

    mutating func dismiss() {
        if let offer { send(Event(kind: "dismiss", key: offer.key), now: offer.heldAt) }
    }
    /// The offer is accepted: it goes from the screen, and is planned afresh once `refresh` says so.
    mutating func take(now: Double) -> Offer? {
        guard let o = offer,
              send(Event(kind: "take", id: o.proposal.id), now: now)?.accepted == true else { return nil }
        return o
    }
    /// The proposal to plan for the offer that was accepted; nil: it was superseded.
    mutating func refresh(_ o: Offer, now: Double) -> Proposal? {
        guard let id = send(Event(kind: "refresh", id: o.proposal.id), now: now)?.refresh else { return nil }
        var p = o.proposal
        p.id = id
        return p
    }
    mutating func cancel() {
        send(Event(kind: "cancel"))
    }
    /// Out of sight nothing is looked for or planned any more. What they accepted goes on.
    mutating func suspend() {
        send(Event(kind: "suspend"))
    }
    /// Plans made with other settings no longer count, nor do those that found nothing.
    mutating func routingChanged() {
        send(Event(kind: "routing"))
    }
    /// The clock was put right: what the fixes said by the old one no longer counts (`TripFollower.clockMoved`).
    mutating func clockChanged() {
        send(Event(kind: "clock"))
        (near, crowded, taken, since, lookID) = ([], false, nil, nil, nil)
    }
    mutating func replanned() {
        send(Event(kind: "replan"))
        (near, crowded, taken) = ([], false, nil)
    }

    /// The rides of the journey, as candidates.
    static func planned(_ f: TripFollower, now: Double) -> [RideCandidate] {
        f.trip.steps.enumerated().compactMap { i, st in
            guard st.kind == .ride else { return nil }
            let r = f.trip.rides[st.ride!], line = f.layout.steps[i].line, kms = f.layout.steps[i].stops
            let stops = zip(r.stops, kms).map { c, km in RideStop(
                seq: Int(c.seq),
                km: km,
                arr: c.live(arrival: true),
                dep: c.live(arrival: false)
            ) }
            guard line.points.count > 1, stops.count > 1 else { return nil }
            return RideCandidate(
                key: "\(r.legs[0].tripID)|\(r.legs[0].serviceDate)",
                line: r.line.label,
                planned: true,
                live: r.live.contains { LiveText.isLive($0.trip?.liveInfo) },
                path: line,
                stops: stops
            )
        }
    }

}

/// What the offer says.
nonisolated struct RideOfferText: Sendable, Equatable {
    var line: ShownLine
    var title: String
    var body: String
    var accept: String

    init(_ j: Journey, trip: Kante_V1_Trip, on f: TripFollower, now: Double) {
        let line = j.rides.first?.line ?? ShownLine(trip.line, to: trip.headsign), when = Self.when(j, f)
        func ahead(_ rides: [JourneyRide]) -> [String] {
            rides.filter { ($0.to.live(arrival: true) ?? 0) > now - 60 }
                .map { "\(Self.key($0.legs[0].line))>\($0.to.quay.stationID)" }
        }
        self.line = line
        accept = String(localized: "Update route")
        let mine = f.trip.rides.first { ($0.to.live(arrival: true) ?? 0) > now - 60 }
        if f.trip.rides
            .contains(where: { $0.legs.contains { $0.tripID == trip.tripID && $0.serviceDate == trip.serviceDate } })
        {
            title = String(localized: "Still on the \(line.label)?")
            body = String(localized: "Update the route from here? \(when)")
        } else if let mine, ahead(j.rides) == ahead(f.trip.rides), Self.key(mine.legs[0].line) == Self.key(trip.line) {
            title = Self.title(line, trip: trip, insteadOf: mine)
            body = String(localized: "Update the times? \(when)")
            accept = String(localized: "Update times")
        } else {
            title = trip.headsign
                .isEmpty ? String(localized: "Looks like you’re on the \(line.label)") :
                String(localized: "Looks like you’re on the \(line.label) to \(trip.headsign)")
            body = String(localized: "Update the route? \(when)")
        }
    }
    /// The way on from a vehicle whose times the journey has already.
    init(_ j: Journey, title: String, on f: TripFollower) {
        (line, self.title, accept) = (
            j.rides.first?.line ?? f.trip.rides[0].line,
            title,
            String(localized: "Update route")
        )
        body = String(localized: "Update the route? \(Self.when(j, f))")
    }
    private static func when(_ j: Journey, _ f: TripFollower) -> String {
        let arr = Double(j.arr), later = Int(((arr - f.trip.end) / 60).rounded()), at = Guidance.clock(arr)
        return later >= 1 ? String(localized: "Arrive \(at) (\(later) min later)") : later <= -1 ?
            String(localized: "Arrive \(at) (\(-later) min earlier)") : String(localized: "Arrive \(at)")
    }
    static func title(_ line: ShownLine, trip: Kante_V1_Trip, insteadOf ride: JourneyRide) -> String {
        let dep = trip.calls.first { $0.quay.stationID == ride.from.quay.stationID }?.liveDep.map(Double.init),
            plan = ride.from.live(arrival: false)
        guard let dep, let plan,
              abs(dep - plan) >= 30 else { return String(localized: "Looks like you’re on another \(line.label)") }
        return dep > plan ? String(localized: "Looks like you’re on a later \(line.label)") :
            String(localized: "Looks like you’re on an earlier \(line.label)")
    }
    static func key(_ l: Kante_V1_Line) -> String {
        "\(l.mode)|\(l.category)|\(l.name)"
    }

    static let done = String(localized: "Route updated"),
               failed = String(localized: "Couldn’t update the route. Try again.")
    static func tooLate(_ line: String)
        -> String
    {
        String(localized: "\(line) no longer gets you there in time: route not changed")
    }
}
