import CoreLocation
import Foundation

// "Looks like you're on the 12 to Bern" (apps/web/src/app/pill.ts `checkRide`, docs/journeys.md "Another vehicle than planned"): while a
// journey is followed, the fixes are matched against its own rides and against the trips around the traveller. On another one for
// sure, the way on from it is planned, and offered where it makes sense. Another vehicle of the planned line, with the same stops, is not
// asked about: the ride goes by its times at once. The state only: `TrackingStore` asks the engine.

nonisolated struct RideWatch: Sendable {
    /// The vehicles to ask for.
    struct Look: Sendable, Equatable { var center: CLLocationCoordinate2D; var heading: Double?; var half: Double
        static func == (a: Look,
                        b: Look) -> Bool
        {
            a.center.isSame(as: b.center) && a.heading == b.heading && a.half == b.half
        }
    }
    struct NearTrip: Sendable { var trip: Kante_V1_Trip; var at: Double }
    /// A trip the way on from is to be planned.
    struct Proposal: Sendable { var trip: Kante_V1_Trip; var at: Double; var match: RideMatch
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

    static let lookS = 20.0, offerS = 60.0, namedS = 20.0, failedS = 120.0, laterS = 1800.0, backM = 200.0

    private(set) var offer: Offer?
    /// The way on from a trip is being planned; the offered one is being taken.
    private(set) var isPlanning = false
    var isTaking = false

    private var fixesFrom: Double, lastFixAt = 0.0
    private var seen: RideDetect.Seen?
    private var named: (key: String, at: Double)?
    private var dismissed: Set<String> = [], failed: [String: Double] = [:]
    /// The vehicle the journey goes by in place of the planned one, and what is said of it.
    private(set) var taken: (key: String, title: String)?

    private var near: [RideCandidate] = [], trips: [String: NearTrip] = [:]
    private var isLooking = false, nextLook = 0.0, idle = 0.0, hit = false, crowded = false, hasLooked = false

    /// Only fixes after those that were there at the start count.
    init(after fixes: [LiveFix] = []) {
        fixesFrom = (fixes.last?.time ?? 0) + (fixes.isEmpty ? 0 : 1)
    }

    // MARK: A fix

    /// Whether the journey is one to look at now.
    static func isFollowing(_ f: TripFollower, now: Double) -> Bool {
        f.isLive(now: now) && f.hasPosition(now: now) && f.track?
            .arrived != true && !(f.startsElsewhere && f.track == nil)
    }

    /// Looks at the last fixes. What the engine is to be asked for, if anything.
    mutating func check(_ f: TripFollower, isHidden: Bool, now: Double) -> Want? {
        expire(now: now)
        guard Self.isFollowing(f, now: now) else { (seen, named, offer) = (nil, nil, nil); return nil }
        let fixes = f.recent.filter { $0.time >= fixesFrom }
        guard let at = fixes.last?.time, at > lastFixAt else { return nil }
        lastFixAt = at
        let ms = now * 1000, win = RideDetect.recentFixes(fixes, now: ms)
        guard let motion = RideDetect.motion(win, now: ms) else { seen = nil; return nil }
        let planned = Self.planned(f, now: now)
        switch RideDetect.decide(fixes, planned, now: ms) {
        case .planned(let key, let score) where score < RideTuning.rivalS:
            // (the way on from the vehicle the ride goes by now stays offered)
            if offer?.key == key, taken?.key == key { offer!.heldAt = now } else { offer = nil }
            seen = nil
            return nil
        case .unsure: (seen, offer) = (nil, nil); return nil
        default: break
        }
        var look: Want?
        if offer == nil, !isHidden, !isLooking, now >= nextLook, let z = win.last {
            idle = hasLooked ? (hit ? 0 : idle + 1) : idle
            (hit, isLooking) = (false, true)
            look = .look(Look(
                center: z.coordinate,
                heading: RideDetect.headingOf(win),
                half: NearVehicles.half(speed: motion.speed)
            ))
        }
        let own = Set(f.trip.rides.flatMap { $0.legs.map(Self.key) }), first = Set(planned.map(\.key))
        let others = hasLooked ? near.filter { !own.contains($0.key) || first.contains($0.key) } : []
        let d = hasLooked && crowded ? RideDecision.unsure : RideDetect.decide(fixes, planned + others, now: ms)
        switch d {
        case .unsure: hit = true
        case .ride(let c, _) where !dismissed.contains(c.key) && failed[c.key] ?? 0 <= now: hit = true
        default: break
        }
        let sure: Bool
        (seen, sure) = RideDetect.confirm(seen, d, fixAt: at)
        guard case .ride(let c, let match) = d else { return look }
        named = (c.key, now)
        if offer?.key == c.key { (offer!.proposal.match, offer!.heldAt) = (match, now) }
        guard sure, !isTaking, let had = trips[c.key] else { return look }
        let isWanted = !isPlanning && !dismissed.contains(c.key) && failed[c.key] ?? 0 <= now
        if !own.contains(c.key), let n = Self.ride(on: had.trip, match, f) {
            let plansOn = isWanted && n < f.trip.rides.count - 1
            taken = (c.key, RideOfferText.title(f.trip.rides[n].line, trip: had.trip, insteadOf: f.trip.rides[n]))
            (offer, seen, isPlanning) = (nil, nil, isPlanning || plansOn)
            if look != nil { isLooking = false }
            return .ride(n: n, Proposal(trip: had.trip, at: had.at, match: match), plansOn: plansOn)
        }
        guard offer == nil, isWanted else { return look }
        // (their own ride, before they are to get off it: the plan holds)
        if let mine = f.trip.rides.first(where: { Self.key($0.legs[0]) == c.key }),
           match.lastSeq < Int(mine.legs[0].to.seq) { return look }
        // (they stayed on it past their stop)
        if taken?.key == c.key { taken = nil }
        isPlanning = true
        if look != nil { isLooking = false }
        return .plan(Proposal(trip: had.trip, at: had.at, match: match))
    }

    /// An offer the fixes no longer speak for goes.
    mutating func expire(now: Double) {
        if let o = offer, now - o.heldAt > Self.offerS { offer = nil }
    }

    // MARK: Answers

    /// The trips around them; nil: no answer. `missing`: trips that could not be had.
    mutating func looked(_ got: (trips: [NearTrip], crowded: Bool, missing: Int)?, now: Double) {
        isLooking = false
        nextLook = now + Self.lookS * (1 + min(2, idle))
        guard let got else { hasLooked = false; return }
        let cands = got.trips.compactMap { OnboardModel.candidate($0.trip) }
        (near, crowded, hasLooked) = (cands, got.crowded || got.missing > 0 || cands.count != got.trips.count, true)
        trips = Dictionary(got.trips.map { ($0.trip.tripKey, $0) }) { a, _ in a }
    }

    /// The way on from the trip; nil: none.
    mutating func planned(_ p: Proposal, _ journey: Journey?, on f: TripFollower, now: Double) {
        isPlanning = false
        guard Self.isFollowing(f, now: now) else { return }
        if let taken, taken.key == p.key {
            // (the ride has its times: only a way that gets there earlier is news)
            guard let journey, Double(journey.arr) <= f.trip.end - 60, Self.isSensible(
                journey,
                p.match,
                trip: p.key,
                on: f,
                now: now
            ), !dismissed.contains(p.key) else { return }
            offer = Offer(
                proposal: p,
                journey: journey,
                words: RideOfferText(journey, title: taken.title, on: f),
                heldAt: now
            )
            return
        }
        guard let journey,
              Self.isSensible(journey, p.match, trip: p.key, on: f, now: now)
        else { failed[p.key] = now + Self.failedS; return }
        guard seen?.key == p.key, !dismissed.contains(p.key), let named, named.key == p.key,
              now - named.at <= Self.namedS else { return }
        offer = Offer(
            proposal: p,
            journey: journey,
            words: RideOfferText(journey, trip: p.trip, on: f, now: now),
            heldAt: now
        )
    }

    /// "No, keep the route": not asked about this trip again.
    mutating func dismiss() {
        if let o = offer { dismissed.insert(o.key) }
        offer = nil
    }
    /// The offer is accepted: it goes from the screen.
    mutating func take() -> Offer? {
        defer { offer = nil }
        return offer
    }
    /// Another plan for the same trip is followed from here.
    mutating func replanned() {
        (offer, seen, taken, isPlanning, isTaking, isLooking) = (nil, nil, nil, false, false, false)
        (near, trips, hasLooked, crowded, hit) = ([], [:], false, false, false)
    }

    // MARK: Whether it makes sense

    private static func key(_ l: Kante_V1_RideLeg) -> String {
        "\(l.tripID)|\(l.serviceDate)"
    }

    /// The ride that `trip` makes as well, where they are on it between its stops, and have not got off it yet.
    static func ride(on trip: Kante_V1_Trip, _ m: RideMatch, _ f: TripFollower) -> Int? {
        f.trip.rides.indices.first { n in
            guard let next = m.nextSeq, let leg = f.trip.rides[n].on(trip)?.legs[0], let i = f.step(ofRide: n),
                  f.trip.steps[i].got == nil else { return false }
            return m.lastSeq >= Int(leg.from.seq) && next <= Int(leg.to.seq)
        }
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
                key: key(r.legs[0]),
                line: r.line.label,
                planned: true,
                live: r.live.contains { LiveText.isLive($0.trip?.liveInfo) },
                path: line,
                stops: stops
            )
        }
    }

    /// It gets there within half an hour of the plan, and does not turn back at the next stop to where they come from.
    static func isSensible(_ j: Journey, _ m: RideMatch, trip key: String, on f: TripFollower, now: Double) -> Bool {
        let rides = j.rides
        guard let first = rides.first, Double(j.arr) <= max(f.trip.end, now) + laterS else { return false }
        if f.trip.rides.contains(where: { $0.legs.contains { self.key($0) == key } }) { return true }
        let was = first.from.quay.pos.coordinate, leg = first.legs[0]
        let turnsBack = rides.count > 1 && first.legs.count == 1 && (m.nextSeq.map { Int(leg.to.seq) <= $0 } ?? true)
            && rides[1].stops.contains { LiveGeo.distM($0.quay.pos.coordinate, was) < backM }
        return !turnsBack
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
    private static func key(_ l: Kante_V1_Line) -> String {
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
