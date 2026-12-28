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

    /// So many stops before the one where they get on, and after the one where they get off, are known too: it is seen coming, and stands with half of its length beyond.
    private static let more = (before: 3, after: 1)

    /// - Parameter trip: its trip as the engine told it last
    init?(_ r: JourneyRide, trip: Kante_V1_Trip?, now: Double) {
        let n = TripVehicle.leg(of: r, now: now), leg = r.legs[n]
        (id, line, headsign) = ("\(leg.tripID)|\(leg.serviceDate)", leg.line, leg.headsign)
        (from, to) = (Int(leg.from.seq), Int(leg.to.seq))
        follows = n > 0 ? "\(r.legs[n - 1].tripID)|\(r.legs[n - 1].serviceDate)" : nil
        isLive = trip?.isLive ?? leg.calls.contains { $0.live }
        isSure = trip.map(Self.isSure) ?? false
        hops = []
        if let trip, trip.pathAt.count == trip.calls.count,
           let a = trip.calls.firstIndex(where: { $0.seq == leg.from.seq }),
           let b = trip.calls.lastIndex(where: { $0.seq == leg.to.seq }), a < b
        {
            let some = max(0, a - Self.more.before) ... min(trip.calls.count - 1, b + Self.more.after)
            hops = Self.hops(Array(trip.calls[some]), Polyline.decode(trip.path), trip.pathAt[some].map(Int.init), line)
        }
        if hops.isEmpty {
            // (by the plan's times then, as with a trip that was kept while the app was closed: nobody has seen it at those)
            (isLive, isSure) = (leg.calls.contains { $0.live }, false)
            hops = Self.hops(leg.calls, Polyline.decode(leg.path), leg.pathAt.map(Int.init), line)
        }
        guard !hops.isEmpty else { return nil }
    }

    /// Its times are those of somebody who has seen it, and not long ago: it is not a quarter of an hour elsewhere.
    static func isSure(_ trip: Kante_V1_Trip) -> Bool {
        guard trip.hasLiveInfo, case let l = trip.liveInfo, !l.inaccurate, !l.congestion, l.hasAgeS,
              l.ageS <= 300 else { return false }
        return l.state == .observed || l.state == .predicted && l.hasObservedSeq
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
        let hasWay = path.count > 1 && at.count == calls.count && at.allSatisfy(path.indices.contains) && zip(
            at,
            at.dropFirst()
        ).allSatisfy { $0 <= $1 }
        let stops = calls.indices.filter { !calls[$0].skipped && calls[$0].quay.hasPos }
        var out: [VehicleHop] = [], last = -Double.infinity
        for (a, b) in zip(stops, stops.dropFirst()) {
            let from = calls[a], to = calls[b]
            guard let dep = from.live(arrival: false) ?? from.live(arrival: true),
                  let arr = to.live(arrival: true) ?? to.live(arrival: false) else { continue }
            let points = hasWay && at[b] > at[a] ? Array(path[at[a] ... at[b]]) : nil, leaves = max(dep, last),
                comes = max(
                    arr,
                    leaves
                )
            last = comes
            let way = points.map { p in HopWayData(
                path: Polyline.encode(p, precision: Polyline.hopPrecision),
                side: .of(line.mode)
            ) } ?? HopWayData()
            var hop = VehicleHop(
                from: from.quay.pos.coordinate,
                to: to.quay.pos.coordinate,
                dep: leaves,
                arr: comes,
                nextSeq: Int(to.seq),
                way: way,
                mode: line.mode
            )
            (hop.lineName, hop.onRequest) = (line.name, to.onRequest)
            out.append(hop)
        }
        return out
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

    /// The trip with the times that the place of the vehicle makes: what the engine expected stays where it says nothing of a stop.
    /// - Parameter isSeen: the phone has it now; else it is as late as it was when it was seen last, and nobody observes that.
    static func corrected(_ trip: Kante_V1_Trip, by times: [OwnRide.Times], isSeen: Bool = true) -> Kante_V1_Trip {
        guard !times.isEmpty else { return trip }
        var out = trip
        let by = Dictionary(times.map { ($0.seq, $0) }) { a, _ in a }
        for k in out.calls.indices {
            guard let x = by[Int(out.calls[k].seq)], !out.calls[k].skipped else { continue }
            func time(_ t: Double) -> UInt32 {
                UInt32(max(0, t.rounded(.down)))
            }
            if out.calls[k].hasArr {
                if !out.calls[k].hasAimedArr { out.calls[k].aimedArr = out.calls[k].arr }
                out.calls[k].arr = time(x.arr)
            }
            if out.calls[k].hasDep, let dep = x.dep {
                if !out.calls[k].hasAimedDep { out.calls[k].aimedDep = out.calls[k].dep }
                out.calls[k].dep = time(dep)
            }
            out.calls[k].live = true
        }
        if out
            .hasLiveInfo
        {
            if isSeen { out.liveInfo.state = .observed } else if !out.isLive { out.liveInfo.state = .predicted }
        }
        return out
    }
}

/// The times of a ride by the place of its vehicle, with those of the stops it has left: "Get off" goes by how long it takes from the last one, and one it left five
/// minutes late, of which the engine knows nothing, would make that five minutes longer than it is. What is on the screen is steady: another minute is said only once it is clearly another one.
nonisolated struct OwnTimes: Sendable {
    private var id: String?, all: [Int: OwnRide.Times] = [:]

    /// - Parameter ahead: what is said now, of the stops to come
    mutating func take(_ ahead: [OwnRide.Times], of id: String) -> [OwnRide.Times] {
        if id != self.id { (self.id, all) = (id, [:]) }
        guard let next = ahead.first?.seq else { return [] }
        let before = all
        all = all.filter { $0.key < next }
        for var t in ahead {
            if let was = before[t.seq] {
                t.arr = Self.steady(t.arr, was: was.arr)
                if let dep = t.dep { t.dep = max(t.arr, was.dep.map { Self.steady(dep, was: $0) } ?? dep) }
            }
            all[t.seq] = t
        }
        return all.values.sorted { $0.seq < $1.seq }
    }

    /// Seconds beyond the edge of a minute from which on it is another one.
    static let clearly = 20.0
    /// A time in the minute that was said, unless it is clearly in another one.
    static func steady(_ t: Double, was: Double) -> Double {
        let from = (was / 60).rounded(.down) * 60
        return t >= from + 60 && t < from + 60 + clearly ? from + 59 : t < from && t >= from - clearly ? from : t
    }
}
