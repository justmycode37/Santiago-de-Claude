// LOGIC_TEST
import CoreLocation
import Foundation
@testable import Santiago

/// A trip out of a recording (`RideLog`): the journey as far as the recording has it, what came to the app, and what really happened as far as the fixes tell.
///
/// A recording has the vehicles of a journey and where they go, and nothing of the walks: here they go straight. The names of the stops are not in it either.
struct RecordedTrip {
    private(set) var events: [(t: Double, what: TripReplay.Event)] = [], truth = TripTruth(), from = 0.0, to = 0.0
    /// What was found out about it, to be looked over by whoever reads the result.
    private(set) var words: [String] = []

    fileprivate struct Ride {
        var id: String, plans: [(t: Double, p: OwnTracker.Plan)], board = 0, alight = 0
        /// All of its stops, from the plan that has the most of them.
        var stops: [(seq: Int, at: CLLocationCoordinate2D)] = []
        func times(_ p: OwnTracker.Plan) -> [(arr: Double, dep: Double)] {
            stops.map { s in
                let into = p.hops.first { $0.nextSeq == s.seq }?.arr, out = zip(
                    [nil] + p.hops.map { Optional($0.nextSeq) },
                    p.hops
                )
                .first { ($0 ?? $1.nextSeq - 1) == s.seq }?.1.dep
                return (into ?? out ?? 0, out ?? into ?? 0)
            }
        }
    }

    init?(_ all: [(t: Double, what: RideLog.Event)]) {
        guard let first = all.first, let last = all.last else { return nil }
        (from, to) = (first.t.rounded(.down), last.t)
        let fixes = all
            .compactMap { e -> (t: Double, f: LiveFix)? in if case .fix(let f, _) = e.what { (e.t, f) } else { nil } }
        var rides: [Ride] = [], gaps: [(Double, Double)] = [], none: Double?
        for (t, e) in all {
            guard case .plan(let p) = e else { continue }
            guard let p, !p.hops.isEmpty else { if !rides.isEmpty { none = none ?? t }; continue }
            if let n = none { gaps.append((n, t)); none = nil }
            if let k = rides.firstIndex(where: { $0.id == p.id }) { rides[k].plans.append((t, p)) }
            else { rides.append(.init(id: p.id, plans: [(t, p)])) }
        }
        for k in rides.indices {
            let most = rides[k].plans.max { $0.p.hops.count < $1.p.hops.count }!.p,
                final = rides[k].plans.last { $0.p.hops.count == most.hops.count }!.p
            rides[k].stops = [(most.hops[0].nextSeq - 1, most.hops[0].from)] + most.hops.map { ($0.nextSeq, $0.to) }
            let times = rides[k].times(final),
                off = rides[k].stops.firstIndex { $0.seq == most.to } ?? rides[k].stops.count - 1
            // (where they were when it left, or, of a plan by the journey's own times, its first stop)
            func far(_ n: Int) -> Double {
                let near = fixes.filter { $0.t > times[n].dep - 60 && $0.t < times[n].dep }.map { LiveGeo.distM(
                    $0.f.coordinate,
                    rides[k].stops[n].at
                ) }
                return near.min() ?? .infinity
            }
            let short = rides[k].plans.first { $0.p.hops.count < most.hops.count }.map { $0.p.hops[0].nextSeq - 1 }
            rides[k].alight = off
            rides[k].board = short.flatMap { s in rides[k].stops.firstIndex { $0.seq == s } } ?? (0 ..< max(1, off))
                .first { far($0) < 60 } ?? 0
        }
        // (the last one is gone where nothing but the end comes: that was the app's word, and not theirs)
        let legs = rides.map { r in r.plans.map { (t: $0.t, trip: Self.trip(r.id, r.stops, r.times($0.p), $0.p)) } }
        for e in all {
            switch e.what {
            case .fix(let f, let asked): events.append((e.t, .fix(f, asked)))
            case .know(let near): events.append((e.t, .near(near)))
            case .walks: events.append((e.t, .walks))
            case .isInFront(let on): events.append((e.t, .front(on)))
            default: if let s = ReplayApp.steps(e.what) { events.append((e.t, .steps(s.n, up: s.up, isRaw: false))) }
            }
        }
        for l in legs.joined() { events.append((l.t, .live(l.trip))) }

        // The journeys: one ride after the other; one that begins where the last did is another way for the same.
        var k = 0, isFirst = true
        while k < rides.count {
            let t = rides[k].plans[0].t, isAgain = k > 0 && LiveGeo.distM(rides[k].start, rides[k - 1].start) < 60
            var some = [k]
            while let n = some.last, n + 1 < rides.count,
                  LiveGeo.distM(rides[n + 1].start, rides[n].start) >= 60 { some.append(n + 1) }
            var l: [Kante_V1_Leg] = [], place = fixes.last { $0.t <= t }?.f.coordinate ?? fixes.first?.f.coordinate,
                at = t, lengths: [String: Double] = [:]
            for n in some {
                let r = rides[n], trip = legs[n][0].trip
                lengths[r.id] = r.plans[0].p.length
                let ride = Self.leg(trip, r.board, r.alight, n)
                if let p = place, LiveGeo.distM(p, r.start) > 5 {
                    let s = LiveGeo.distM(p, r.start) * 1.2 / 1.3
                    l.append(Town.walk(
                        l.isEmpty ? .access : .transfer,
                        [p, r.start],
                        dep: l.isEmpty ? max(at, Double(ride.ride.from.dep) - s - 60) : at,
                        seconds: s.rounded(),
                        from: l.last?.ride.to,
                        to: ride.ride.from
                    ))
                }
                l.append(ride)
                (place, at) = (r.stops[r.alight].at, Double(ride.ride.to.arr))
            }
            var pin: CLLocationCoordinate2D?
            if some.last == rides.count - 1, let end = fixes.last(where: { $0.f.accuracy < 30 })?.f.coordinate,
               let p = place, LiveGeo.distM(
                   p,
                   end
               ) > 60
            {
                l.append(Town.walk(
                    .egress,
                    [p, end],
                    dep: at,
                    seconds: (LiveGeo.distM(p, end) * 1.2 / 1.3).rounded(),
                    from: l.last?.ride.to
                ))
                pin = end
            }
            let plan = TripReplay.Plan(
                legs: l,
                to: pin == nil ? "Stop \(rides.count)" : "Destination",
                pin: pin ?? place,
                lengths: lengths
            )
            events.append((t, isAgain ? .replan(plan) : .start(plan)))
            words
                .append(
                    "\(Int(t - from)) s: \(isFirst ? "journey" : isAgain ? "another way" : "another journey") of \(some.count) rides, \(l.count) parts"
                )
            for (a, b) in gaps where rides[some.last!].plans.contains(where: { $0.t == b }) && b - a > 20 {
                events.append((a, .stop)); events.append((b, .start(plan)))
                words.append("\(Int(a - from)) to \(Int(b - from)) s: not followed")
            }
            (k, isFirst) = (some.last! + 1, false)
        }
        events = events.enumerated().sorted { (Int($0.element.t * 1000), $0.element.what.order, $0.offset) < (
            Int($1.element.t * 1000),
            $1.element.what.order,
            $1.offset
        ) }
        .map(\.element)
        find(rides, fixes)
        for (a, b) in gaps where b - a > 20 { truth.parts.append(.init(from: a, to: b, what: .elsewhere)) }
    }

    /// What really happened, by the fixes: a vehicle goes with them along its way, and it stood where they got on and off.
    private mutating func find(_ rides: [Ride], _ fixes: [(t: Double, f: LiveFix)]) {
        let start = rides.first?.plans.first?.t ?? to
        var free = start
        truth.speed = { t in
            let some = fixes.filter { abs($0.t - t) < 2 && $0.f.accuracy < 60 }.compactMap(\.f.speed)
            return some.isEmpty ? nil : some.max()
        }
        for (n, r) in rides.enumerated() {
            let p = r.plans.last!.p, times = r.times(p),
                hops = p.hops.filter { $0.nextSeq > r.stops[r.board].seq && $0.nextSeq <= r.stops[r.alight].seq }
            let line = LiveLine(hops.flatMap { h -> [CLLocationCoordinate2D] in
                let w = h.driven
                return w.count > 1 ? w : [h.from, h.to]
            }), length = line.lengthKm * 1000
            let on = fixes.compactMap { x -> (t: Double, m: Double, v: Double)? in
                guard x.t > free, x.f.accuracy < 60, let q = line.project(x.f.coordinate),
                      q.d < 40 + x.f.accuracy else { return nil }
                return (x.t, q.km * 1000, x.f.speed ?? -1)
            }
            // It rolls: ten seconds faster than anybody walks, and 150 m on in the minute after.
            let begins = on.first { a in
                let next = on.filter { $0.t >= a.t && $0.t < a.t + 10 }
                return a.v > 4 && next.count > 5 && next.allSatisfy { $0.v > 3.5 } && on
                    .contains { $0.t > a.t && $0.t < a.t + 60 && $0.m > a.m + 100 }
            }
            guard let begins, abs(begins.t - times[r.board].dep) < 400 else {
                truth.missed[r.id] = times[r.board].dep
                words.append("ride \(n + 1): left without them at \(Int(times[r.board].dep - from)) s")
                continue
            }
            let rolls = on.last { $0.t < begins.t && $0.v < 1 }?.t ?? begins.t
            // It stands: the first time it does so at its end; without fixes there, as the engine had it.
            let seen = on.first { $0.t > rolls && $0.m > length - 60 && (0 ..< 1).contains($0.v) }?.t,
                stands = seen ?? max(
                    times[r.alight].arr,
                    rolls
                )
            let gone = fixes
                .first { $0.t > stands + 3 && $0.f.accuracy < 60 && ($0.f.speed ?? 0) > 0.7 && LiveGeo.distM(
                    $0.f.coordinate,
                    r.stops[r.alight].at
                ) > 15 }?.t
            let leaves = min(gone ?? stands + 25, stands + 40)
            let there = fixes
                .last { $0.t < rolls && $0.t > free && LiveGeo.distM($0.f.coordinate, r.start) > 45 + $0.f.accuracy }?
                .t ?? free
            let waits = min(there, rolls)
            truth.parts.append(.init(from: free, to: waits, what: .walks))
            truth.parts.append(.init(from: waits, to: rolls, what: .waits(n)))
            truth.parts.append(.init(from: rolls, to: leaves, what: .rides(n)))
            truth.rides[n] = .init(
                vehicle: r.id,
                rolls: rolls,
                stands: stands,
                leaves: leaves,
                lastStop: r.alight > r.board + 1 ? times[r.alight - 1].dep : nil
            )
            words
                .append(
                    "ride \(n + 1): at its stop from \(Int(waits - from)) s, rolls \(Int(rolls - from)) s, stands \(Int(stands - from)) s\(seen == nil ? " (by the engine, no fix)" : ""), off it \(Int(leaves - from)) s, \(Int(length)) m"
                )
            free = leaves
        }
        if free < to { truth.parts.append(.init(from: free, to: to, what: truth.rides.isEmpty ? .elsewhere : .walks)) }
    }

    private static func trip(
        _ id: String,
        _ stops: [(seq: Int, at: CLLocationCoordinate2D)],
        _ times: [(arr: Double, dep: Double)],
        _ p: OwnTracker.Plan
    ) -> Kante_V1_Trip {
        let parts = id.split(separator: "|").map(String.init)
        var x = Kante_V1_Trip(), way: [CLLocationCoordinate2D] = [], at: [UInt32] = []
        (x.tripID, x.serviceDate) = (parts[0], parts.last ?? "")
        x.line = Fx.line("Line", category: p.mode == .rail ? "S" : "T", mode: p.mode)
        x.live = p.isSure ? .observed : p.isLive ? .predicted : .timetable
        x.liveInfo.state = x.live
        if p.isSure { (x.liveInfo.observedSeq, x.liveInfo.ageS) = (UInt32(max(0, stops[0].seq)), 30) }
        for (k, s) in stops.enumerated() {
            if k > 0, let h = p.hops.first(where: { $0.nextSeq == s.seq }) {
                let w = h.driven
                way += (w.count > 1 ? w : [h.from, h.to]).dropFirst(way.isEmpty ? 0 : 1)
            } else if way.isEmpty { way.append(s.at) }
            at.append(UInt32(max(0, way.count - 1)))
        }
        // (a plan of only some of its stops has no way for the others)
        if way.count > 1, p.hops.count == stops.count - 1 { (x.path, x.pathAt) = (Polyline.encode(way), at) }
        x.calls = zip(stops, times).filter { $1.arr > 0 }.map { s, t in
            Fx.call(
                UInt32(max(0, s.seq)),
                "Stop \(s.seq)",
                id: "st:\(parts[0])-\(s.seq)",
                arr: UInt32(t.arr),
                dep: UInt32(max(t.arr, t.dep)),
                live: p.isLive,
                pos: s.at,
                quay: "\(parts[0])-\(s.seq)"
            )
        }
        return x
    }
    private static func leg(_ trip: Kante_V1_Trip, _ board: Int, _ alight: Int, _ n: Int) -> Kante_V1_Leg {
        let all = trip.calls, isWhole = trip.pathAt.count == all.count
        // (a first plan of only the ride's own stops begins where they get on)
        let b = isWhole ? board : 0, a = isWhole ? alight : all.count - 1
        var leg = Town.ride(
            "\(n)",
            all[b],
            all[a],
            via: Array(all[(b + 1) ..< a]),
            category: trip.line.category,
            mode: trip.line.mode
        )
        leg.ride.tripID = trip.tripID
        leg.ride.serviceDate = trip.serviceDate
        leg.ride.line = trip.line
        if isWhole, case let way = Polyline.decode(trip.path), way.count > 1 {
            leg.ride.path = Polyline.encode(Array(way[Int(trip.pathAt[b]) ... Int(trip.pathAt[a])]))
            leg.ride.pathAt = trip.pathAt[b ... a].map { $0 - trip.pathAt[b] }
        }
        return leg
    }
}

private extension RecordedTrip.Ride {
    var start: CLLocationCoordinate2D { stops[board].at }
}
private extension VehicleHop {
    /// Its part of the way it is on.
    var driven: [CLLocationCoordinate2D] {
        guard let way, let line = way.path?.line, line.points.count > 1 else { return [] }
        return way.start <= 0 && way.end >= 1 ? line.points : line.part(
            way.start * line.lengthKm,
            way.end * line.lengthKm
        ).points
    }
}
private extension TripReplay.Event {
    /// What comes first at the same moment: what is known, then the journey, then what the phone measures.
    var order: Int { switch self { case .live: 0; case .stop: 1; case .start, .replan: 2; default: 3 } }
}
