import Foundation
import SwiftProtobuf

/// A journey as it was planned, as it is kept on the device with a reminder to leave: its live times can be asked for whatever is on the page,
/// also after the app was ended, and it can be shown again once the planner offers it no more, for a ride of it is cancelled.
nonisolated struct KeptJourney: Codable, Sendable, Hashable {
    /// The rides it makes (`Journey.ridesKey`).
    var rides: String
    /// When it was kept.
    var at: Date
    /// The engine's record, and the walks that are others than its own (through a station, say), by part.
    private var record: Data
    /// It as it was planned (`Journey.held`): the record has the vehicles they have taken since.
    private var held: Data
    private var walks: [Int: Data]
    private var via: JourneyVia?
    private var extraMin: Int
    /// What was heard last of its rides: delays, other platforms, cancellations. nil: it is kept by the plan alone.
    private var heard: [Heard]?
    private struct Heard: Codable, Sendable, Hashable { var ride: Int, leg: Int, at: Date, trip: Data }

    private struct Layout: Decodable { var skip: Int, ranges: [[UInt32]] }
    private struct Shape: Encodable {
        var legs: [[String]?], held: [Bool], ranges: [[UInt32]]
        var board: Bool, identity: [String]?
        let full = true
    }

    private static func layout(
        _ api: Kante_V1_Journey, _ held: Kante_V1_HeldJourney, board: Bool = false, identity: [String]? = nil
    ) -> Layout? {
        var shape = Shape(
            legs: [], held: [], ranges: api.said.rides.map { [$0.firstLeg, $0.lastLeg] },
            board: board, identity: identity
        )
        for leg in api.legs {
            switch leg.kind {
            case .ride(let ride)?: shape.legs.append([ride.tripID, ride.serviceDate])
            case .walk?: shape.legs.append(nil)
            case nil: return nil
            }
        }
        for leg in held.legs {
            switch leg.kind {
            case .ride?: shape.held.append(true)
            case .walk?: shape.held.append(false)
            case nil: return nil
            }
        }
        return Rules.ask(.savedTrips, ["layout": shape])
    }

    /// - Parameter withLive: with what was heard live, for the journey that is followed. (A reminder to leave knows that itself.)
    init?(_ t: JourneyTimeline, at: Date = AppClock.now, withLive: Bool = false, fromBoard: Bool = false) {
        var api = t.journey.api, asked = t.journey.held
        if let said = t.journey.engineSaid { api.said = said }
        // A bookmark from the traveller's position starts at the boarding stop. Drop the way there.
        guard let layout = Self.layout(api, asked, board: fromBoard) else { return nil }
        let skip = layout.skip
        if skip > 0 {
            api.legs.removeFirst(skip)
            asked.legs.removeFirst(skip)
            api.dep = api.legs[0].ride.from.dep
            if api.hasSaid {
                api.said.leave = t.rides[0].from.dep
                api.said.clearBeThere()
                api.said.clearFirst()
                for i in api.said.rides.indices {
                    api.said.rides[i].firstLeg = layout.ranges[i][0]
                    api.said.rides[i].lastLeg = layout.ranges[i][1]
                }
                if asked.hasSaid { asked.said = api.said }
            }
        }
        guard let record = try? api.serializedData(),
              let held = try? asked.serializedData() else { return nil }
        (rides, self.at, self.record, self.held, via, extraMin) = (
            t.journey.ridesKey,
            at,
            record,
            held,
            t.via,
            t.extraMin
        )
        // (a walk that was for another platform than now, or from where they stood, is none to go on with: it is asked for again)
        let old = Set(!withLive ? [] : t.steps.indices.filter { i in
            t.steps[i].isFoot && (t.steps[i].parts == nil || (t.hasMovedPlatform(i) && t.steps[i].reroute != nil))
        }
        .compactMap { JourneyStations.part(ofStep: $0, in: t) })
        walks = t.journey.engineWalks.keys
            .reduce(into: [:]) { out, p in
                if p >= skip, !old.contains(p) { out[p - skip] = try? t.journey.parts[p].walk?.serializedData() }
            }
        guard withLive else { return }
        heard = t.rides.enumerated().flatMap { i, r in
            r.live.enumerated().compactMap { n, l in (try? l.told?.kept(for: r.legs[n]).serializedData()).map { Heard(
                ride: i,
                leg: n,
                at: l.at,
                trip: $0
            ) } }
        }
    }
    var isWithLive: Bool { heard != nil }
    /// What stands where a stop on the way was set is known by now.
    mutating func nameVias(_ named: (JourneyEnd) -> JourneyEnd) {
        via = via?.renamed(named)
    }

    /// It as steps, by the plan and what was heard live, where that is kept.
    func timeline(to destination: String, expected: String? = nil) -> JourneyTimeline? {
        guard let api = try? Kante_V1_Journey(serializedBytes: record),
              let held = try? Kante_V1_HeldJourney(serializedBytes: held),
              Self.layout(api, held, identity: expected.map { [$0, rides] }) != nil else { return nil }
        var j = Journey(api)
        j.held = held
        var t = JourneyTimeline(j, destination: destination, via: via, extraMin: extraMin)
        for h in heard ?? [] { if let trip = try? Kante_V1_Trip(serializedBytes: h.trip) { t.apply(
            trip,
            ride: h.ride,
            leg: h.leg,
            at: h.at
        ) } }
        // (first the platforms, then the walks to them)
        if heard?.isEmpty == false { _ = t.requay() }
        for i in t.steps.indices where t.steps[i].isFoot && t.steps[i].walks.count == 1 {
            guard let p = JourneyStations.part(ofStep: i, in: t), let kept = walks[p],
                  let walk = try? Kante_V1_Walk(serializedBytes: kept) else { continue }
            t.rewalked(i, walk, speed: 1)
            t.setWalk(walk, part: p)
        }
        t.applyLiveTimes()
        return t
    }
}

nonisolated extension Kante_V1_Trip {
    /// What of it says something of the ride `leg`: the calls from where they board to the one after they get off, and not its line, which is most of it
    /// and is the plan's too. Only where it makes a stop that the plan has not, that stop's place on the line is known from here alone.
    func kept(for leg: Kante_V1_RideLeg) -> Kante_V1_Trip {
        guard let a = calls.firstIndex(where: { $0.seq == leg.from.seq }),
              let b = calls.firstIndex(where: { $0.seq == leg.to.seq }), a <= b else { return self }
        let planned = Set(leg.calls.map(\.seq)), part = a ... min(b + 1, calls.count - 1)
        var t = self
        t.calls = Array(calls[part])
        (t.geometry, t.straightHops) = ("", [])
        t.clearPosition()
        if pathAt.count == calls.count,
           leg.pathAt.count != leg.calls.count || calls[a ... b]
               .contains(where: { !$0.skipped && !planned.contains($0.seq) })
        {
            t.pathAt = Array(pathAt[part])
        } else { (t.path, t.pathAt) = ("", []) }
        return t
    }
}

/// The journey a reminder to leave is set for, as it is now: its own, whatever the page shows or the list has by now (`JourneyStore.keepAwaited`).
nonisolated struct AwaitedJourney: Sendable {
    /// The reminder's trip (`TripReminders.tripID`).
    var trip: String
    private(set) var timeline: JourneyTimeline
    /// Made from what was kept: until something is heard of it, the reminder knows more than this.
    private(set) var isRebuilt = false
    let fromPublicPlan: Bool

    init(trip: String, _ timeline: JourneyTimeline, isRebuilt: Bool = false, fromPublicPlan: Bool = false) {
        self.fromPublicPlan = fromPublicPlan && (isRebuilt || timeline.journey.fromPublicPlan)
        (
            self.trip,
            self.timeline,
            self.isRebuilt
        ) = (trip, timeline, isRebuilt)
    }

    /// Whether the reminder can go by it.
    var isKnown: Bool { !isRebuilt || timeline.hasHeard(ride: 0) || timeline.rides.contains { $0.trouble() != nil } }

    /// `t` makes the same rides: what is heard of the one is heard of the other.
    func hasRides(of t: JourneyTimeline) -> Bool {
        !t.rides.isEmpty && t.journey.ridesKey == timeline.journey.ridesKey
    }
    /// A private trip can use the same trains but include a walk from the traveller's location.
    func canUse(_ t: JourneyTimeline) -> Bool {
        !fromPublicPlan || t.journey.fromPublicPlan
    }
    /// It is the same trip.
    func isSame(as t: JourneyTimeline) -> Bool {
        t.destination == timeline.destination && hasRides(of: t)
    }

    /// Its destination was a pin, and has its name by now.
    mutating func name(_ destination: String) {
        timeline.destination = destination
    }
    mutating func take(_ answer: Kante_V1_RefreshResponse?, to q: JourneyTimeline.LiveQuestion, at: Date) {
        timeline.take(answer, to: q, at: at)
    }
    /// The page has it by a new plan, or with newer walks or live times: its walks and planned times count, and what was heard live since is put on
    /// them again. (A journey with other rides is not the reminder's.)
    mutating func take(from t: JourneyTimeline) {
        guard isSame(as: t), canUse(t) else { return }
        var new = t, isMissing = false
        if !fromPublicPlan { new.keepPrivate() }
        for (i, r) in timeline.rides.enumerated() where new.rides.indices.contains(i) {
            for (n, own) in r.live.enumerated()
                where new.rides[i].live.indices.contains(n) && own.at > new.rides[i].live[n].at
            {
                guard let trip = own.told else { continue }
                new.apply(trip, ride: i, leg: n, at: own.at)
                isMissing = true
            }
        }
        if isMissing {
            // (and what the engine said by it, as much later than planned: the walks may be others)
            if timeline.journey.api.hasSaid {
                var said = timeline.journey.engineSaid ?? timeline.journey.api.said
                let by = Int(said.leave) - Int(timeline.journey.api.dep)
                said.leave = UInt32(clamping: Int(new.journey.api.dep) + by)
                said.clearFreeAt()
                // (its rides are counted with the walks between them, of which the new plan may have more or fewer)
                said.rides = said.rides.compactMap { r in
                    var r = r
                    guard let n = timeline.rides.firstIndex(where: { r.firstLeg == $0.leg }) else { return nil }
                    let last = r.lastLeg - r.firstLeg
                    r.firstLeg = UInt32(new.rides[n].leg)
                    r.lastLeg = r.firstLeg + last
                    return r
                }
                new.hear(said)
            }
            _ = new.requay()
            new.applyLiveTimes()
        }
        // (the page may show the very plan that was kept)
        isRebuilt = isRebuilt && t.journey.held == timeline.journey.held
        timeline = new
    }
}
