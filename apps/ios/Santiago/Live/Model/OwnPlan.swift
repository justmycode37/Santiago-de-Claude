import CoreLocation
import Foundation

/// The vehicle of a followed journey's ride by itself, without an answer for the map: its hops from its trip as it was asked for last, else from the plan.
nonisolated struct OwnPlan: Sendable {
    /// `tripID|serviceDate`
    var id: String
    /// Each with its own way alone; laid on their tracks later (`TrackWays`).
    var hops: [VehicleHop]
    var line: Kante_V1_Line, headsign: String, isLive: Bool
    /// It was seen at one of its stops within the last minutes (`isSure(_:)`).
    var isSure = false
    /// The ride goes on as another trip: the vehicle is the same one.
    var follows: String?
    /// The numbers of the stops where they get on and off.
    var from: Int, to: Int

    private static func call(_ c: Kante_V1_StopCall) -> OwnWire.Call {
        .init(aimedArr: c.timetabledArr, aimedDep: c.timetabledDep, arr: c.expectedArr.map(Double.init),
              dep: c.expectedDep.map(Double.init), live: c.live, onRequest: c.onRequest,
              pos: c.quay.hasPos ? VehicleBodies.point(c.quay.pos.coordinate) : nil, seq: Int(c.seq),
              skipped: c.skipped)
    }
    private static func service(_ id: String, _ calls: [Kante_V1_StopCall], _ path: [CLLocationCoordinate2D],
                                _ at: [Int], _ trip: Kante_V1_Trip? = nil) -> OwnWire.Service
    {
        let points: [[Double]] = path.map { VehicleBodies.point($0) }
        var out = OwnWire.Service(calls: calls.map { call($0) }, congestion: false, id: id, inaccurate: false,
                                  path: points, pathAt: at, state: 0)
        guard let l = trip?.liveInfo else { return out }
        if l.hasAgeS { out.age = Int(l.ageS) }
        if l.hasObservedSeq { out.observed = Int(l.observedSeq) }
        (out.congestion, out.inaccurate, out.state) = (l.congestion, l.inaccurate, l.state.rawValue)
        return out
    }
    private static func display(_ plan: OwnWire.Plan, _ line: Kante_V1_Line) -> [VehicleHop] {
        plan.hops.map {
            var v = $0.vehicle()
            v.lineName = line.name
            v.way = HopWayData(path: $0.way.path, side: .of(line.mode))
            return v
        }
    }
    /// - Parameter n: the leg of the ride it runs as (`TripFollower.ownRide`)
    init?(_ r: JourneyRide, leg n: Int, trip: Kante_V1_Trip?) {
        let leg = r.legs[n]
        let id = "\(leg.tripID)|\(leg.serviceDate)"
        let follows = n > 0 ? "\(r.legs[n - 1].tripID)|\(r.legs[n - 1].serviceDate)" : nil
        let legData = Self.service(id, leg.calls, Polyline.decode(leg.path), leg.pathAt.map(Int.init))
        let live = trip.map { Self.service("\($0.tripID)|\($0.serviceDate)", $0.calls,
                                           Polyline.decode($0.path), $0.pathAt.map(Int.init), $0) }
        (from, to) = (Int(leg.from.seq), Int(leg.to.seq))
        guard let p = OwnWire.prepare(.init(follows: follows, from: from, leg: legData, length: 0,
                                            mode: OwnWire.mode(leg.line.mode), to: to, trip: live))?.plan
        else { return nil }
        (self.id, line, headsign) = (p.id, leg.line, leg.headsign)
        (self.follows, isLive, isSure) = (p.follows, p.isLive, p.isSure)
        hops = Self.display(p, line)
    }

    static func isSure(_ trip: Kante_V1_Trip) -> Bool {
        let info = service("", [], [], [], trip)
        return OwnWire.prepare(.init(from: 0, leg: info, length: 0, mode: .other, to: 0, trip: info))?.sure == true
    }
    /// What of a trip makes another plan: its stops, their times, and how much is known of it.
    static func mark(_ trip: Kante_V1_Trip) -> Int {
        var h = Hasher()
        for c in trip.calls { h.combine([c.seq, c.arr, c.dep]); h.combine(c.skipped); h.combine(c.quay.id) }
        h.combine(trip.path.utf8.count)
        h.combine(trip.isLive)
        h.combine(isSure(trip))
        return h.finalize()
    }

    static func hops(_ calls: [Kante_V1_StopCall], _ path: [CLLocationCoordinate2D], _ at: [Int],
                     _ line: Kante_V1_Line) -> [VehicleHop]
    {
        let leg = service("", calls, path, at)
        guard let p = OwnWire.prepare(.init(from: 0, leg: leg, length: 0, mode: OwnWire.mode(line.mode),
                                            to: 0))?.plan else { return [] }
        return display(p, line)
    }

    /// The hops as the net of the tracks wants them: each with the one before and after it.
    static func linked(_ hops: [VehicleHop]) -> [VehicleHop] {
        hops.indices.map { k in
            var v = hops[k]
            if k > 0 { v.behind = hops[k - 1].way }
            if k + 1 < hops.count, case let n = hops[k + 1] { v.onward = OnwardHop(
                nextSeq: n.nextSeq,
                to: n.to,
                dep: n.dep,
                arr: n.arr,
                way: n.way ?? HopWayData()
            ) }
            return v
        }
    }
    static func alone(_ hops: [VehicleHop]) -> [VehicleHop] {
        hops.map { var v = $0; (v.behind, v.onward) = (
            nil,
            nil
        ); return v }
    }

    /// Where it is by its times, as an answer would tell it; nil: it does not run yet, or not any more, on the part that is known.
    static func hop(_ hops: [VehicleHop], at t: Double) -> VehicleHop? {
        guard let first = hops.first, let last = hops.last, t > first.dep - 90, t < last.arr + 90 else { return nil }
        let k = hops.lastIndex { $0.dep <= t } ?? 0
        var v = linked(Array(hops[max(0, k - 1) ... min(hops.count - 1, k + 1)]))[k > 0 ? 1 : 0]
        if t < first.dep {
            // (it stands where it begins)
            let n = OnwardHop(
                nextSeq: first.nextSeq,
                to: first.to,
                dep: first.dep,
                arr: first.arr,
                way: first.way ?? HopWayData()
            )
            v = VehicleHop(
                from: first.from,
                to: first.from,
                dep: first.dep,
                arr: first.dep,
                nextSeq: first.nextSeq - 1,
                onward: n,
                mode: first.mode
            )
            v.lineName = first.lineName
        }
        return v
    }

    private static func correction(_ trip: Kante_V1_Trip, _ times: [OwnRide.Times],
                                   isSeen: Bool) -> OwnWire.Correction?
    {
        guard !times.isEmpty else { return nil }
        return OwnWire.correct(.init(calls: trip.calls.map { call($0) }, isSeen: isSeen,
                                     state: trip.liveInfo.state.rawValue, times: times.map(\.wire)))
    }
    /// Whether these times are worth another look at the journey that shows `trip`.
    static func isNews(_ times: [OwnRide.Times], for trip: Kante_V1_Trip) -> Bool {
        correction(trip, times, isSeen: false)?.news == true
    }
    /// The trip with the times that the place of the vehicle makes: what the engine expected stays where it says nothing of a stop.
    /// - Parameter isSeen: the phone has it now; else it is as late as it was when it was seen last, and nobody observes that.
    static func corrected(_ trip: Kante_V1_Trip, by times: [OwnRide.Times], isSeen: Bool = true) -> Kante_V1_Trip {
        guard let correction = correction(trip, times, isSeen: isSeen) else { return trip }
        var out = trip
        for p in correction.patches {
            if let a = p.aimedArr { out.calls[p.index].aimedArr = a }
            if let d = p.aimedDep { out.calls[p.index].aimedDep = d }
            if let a = p.arr { out.calls[p.index].arr = a }
            if let d = p.dep { out.calls[p.index].dep = d }
            out.calls[p.index].live = true
        }
        if out.hasLiveInfo, let state = Kante_V1_LiveState(rawValue: correction.state) { out.liveInfo.state = state }
        return out
    }
}

nonisolated extension JourneyTimeline {
    /// Some of its times are by the place of a vehicle.
    var hasOwnTimes: Bool { rides.contains { $0.live.contains { $0.engine != nil } } }
    /// Whether the times by the place of the vehicle `id` are worth another look, by what is shown of its ride now. Times by a place that makes none any more
    /// are: the engine's hold again (`correct`).
    func isNews(_ times: [OwnRide.Times], of id: String?) -> Bool {
        rides.contains { r in
            zip(r.legs, r.live).contains { leg, live in
                guard !times.isEmpty, "\(leg.tripID)|\(leg.serviceDate)" == id else { return live.engine != nil }
                return live.trip.map { OwnPlan.isNews(times, for: $0) } == true
            }
        }
    }
}

nonisolated extension TripFollower {
    /// The ride that they are in, or get into next, and the leg its vehicle runs as: the one to look for first. The rules decide, for all apps.
    /// - Parameter id: the vehicle they sit in, as its tracker has it
    func ownRide(_ id: String?, now: Double) -> (ride: Int, leg: Int)? {
        var all: [(ride: Int, leg: Int)] = [], legs: [OwnWire.Leg] = []
        for (step, s) in trip.steps.enumerated() {
            guard s.kind == .ride, let n = s.ride else { continue }
            let r = trip.rides[n]
            for (k, leg) in r.legs.enumerated() {
                let end = r.seqIndex[k][leg.to.seq].map { r.stops[$0] } ?? leg.to
                legs.append(.init(cancelled: r.live[k].trip?.cancelled ?? leg.cancelled, end: end.live(arrival: true),
                                  group: step, id: "\(leg.tripID)|\(leg.serviceDate)", step: step))
                all.append((n, k))
            }
        }
        let k = OwnWire.select(.init(from: progress(now: now)?.i ?? 0, id: id, legs: legs, now: now,
                                     off: gotOff?.step ?? passed ?? -1))
        return k.map { all[$0] }
    }
}
