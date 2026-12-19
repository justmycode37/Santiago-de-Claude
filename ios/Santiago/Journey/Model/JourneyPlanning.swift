import CoreLocation
import Foundation

// What the app makes of the engine's answer to a Plan (`offers`, `pick`, `prune`, `plans` and `more` of
// src/engine-journey.ts): which journeys are worth showing, which one first, and the earlier / later pages. The
// engine times everything with the traveller's settings; nothing is retimed or filtered by them afterwards.

/// What the engine offers for a trip: journeys by public transport, and walking all the way where that is near enough
/// (up to about 3.5 km and 50 minutes).
nonisolated struct Offers: Sendable {
    var list: [Journey]
    var walk: Journey?
}

nonisolated enum JourneyPlanning {
    /// A ride of the journey is cancelled; one with a cancelled ride stays in the list, marked, but is never the one
    /// shown first and never pushes another out.
    static func isCancelled(_ j: Kante_V1_Journey) -> Bool { j.legs.contains { $0.rideLeg?.cancelled == true } }
    static func isMissed(_ j: Kante_V1_Journey) -> Bool { j.alerts.contains { $0.kind == .missedConnection } }

    /// The engine's journeys worth showing, and walking all the way when it offers it. A journey whose change is
    /// missed with the current delays is left out where another one works.
    static func offers(_ res: Kante_V1_PlanResponse, arriveBy: Bool, time: UInt32?) -> Offers {
        let sound: (Kante_V1_Journey) -> Bool = { !isCancelled($0) && !isMissed($0) }
        var list = res.journeys.filter { !$0.legs.isEmpty && runsForward($0) }
        if list.contains(where: sound) { list = list.filter { isCancelled($0) || !isMissed($0) } }
        var walk: Kante_V1_Journey?
        if res.hasWalkOnly, res.walkOnly.legs.count == 1, var only = res.walkOnly.legs[0].walkLeg {
            var j = res.walkOnly
            if arriveBy, let time, time > 0 {
                // the engine starts this walk when its last journey leaves: move it to end at the chosen time
                let dep = time - min(time, UInt32(max(0, only.durationS))), arr = time
                only.dep = dep
                only.arr = arr
                j.dep = dep
                j.arr = arr
                var leg = Kante_V1_Leg()
                leg.walk = only
                j.legs = [leg]
            }
            walk = j
        }
        return Offers(list: list.map(Journey.init), walk: walk.map(Journey.init))
    }

    /// A journey that goes back in time (a ride reaching a stop before the one before it, a ride or walk starting
    /// before the ride before it has arrived) is no journey: live data gone wrong. A change walk that ends after the
    /// next ride has left is no time travel: the engine times it so on purpose, with a missed-connection alert.
    static func runsForward(_ j: Kante_V1_Journey) -> Bool {
        var arrived = -Double.infinity
        guard j.dep <= j.arr else { return false }
        for leg in j.legs {
            if let w = leg.walkLeg {
                if Double(w.dep) < arrived || w.arr < w.dep { return false }
                if w.kind != .transfer { arrived = max(arrived, Double(w.arr)) }
                continue
            }
            guard let l = leg.rideLeg else { continue }
            var times: [Double] = []
            if !l.onboard, l.hasFrom, l.from.hasDep { times.append(Double(l.from.dep)) }
            for c in l.intermediate where !c.skipped {
                if c.hasArr { times.append(Double(c.arr)) }
                if c.hasDep { times.append(Double(c.dep)) }
            }
            if l.hasTo, l.to.hasArr { times.append(Double(l.to.arr)) }
            for (i, t) in times.enumerated() where t < (i > 0 ? times[i - 1] : arrived) { return false }
            if let last = times.last { arrived = last }
        }
        return true
    }

    /// Leaving now or at a set time: the one that gets there first; "arrive by": the one that leaves last. One change
    /// less is worth three minutes. Walking all the way wins when it is no slower and within the maximum walk (or the
    /// journey it beats has a walk beyond the maximum itself).
    static func cost(_ j: Journey, arriveBy: Bool) -> Double {
        (arriveBy ? -Double(j.dep) : Double(j.arr)) + Double(j.transfers) * 180
    }

    static func best(_ js: [Journey], arriveBy: Bool) -> Journey? {
        js.reduce(nil) { a, b in a.map { cost($0, arriveBy: arriveBy) <= cost(b, arriveBy: arriveBy) ? $0 : b } ?? b }
    }

    static func pick(_ o: Offers, arriveBy: Bool, maxWalkMin: Double) -> Journey? {
        // (a cancelled one only when there is nothing else)
        let fine = o.list.contains { !$0.cancelled } ? o.list.filter { !$0.cancelled } : o.list
        let best = best(fine, arriveBy: arriveBy)
        guard let walk = o.walk, let best else { return best ?? o.walk }
        if best.cancelled { return walk } // every ride cancelled: walking does run
        let noSlower = arriveBy ? walk.dep >= best.dep : walk.arr <= best.arr
        return noSlower && (Double(walk.durationS) <= maxWalkMin * 60 || !best.longWalks.isEmpty) ? walk : best
    }

    /// Journeys that another one beats outright (leaving no earlier, arriving no later, with no more changes) are left
    /// out. A journey with a walk beyond the maximum walk beats none that keeps to it: it is offered beside them. A
    /// cancelled one neither beats another nor is beaten. With "Less outside" on, a journey beats another only when it
    /// also keeps you outside no longer.
    static func prune(_ list: [Journey], lessOutside: Bool, shelter: Shelter) -> [Journey] {
        let long = Dictionary(list.map { ($0.id, !$0.longWalks.isEmpty) }, uniquingKeysWith: { a, _ in a })
        func warmer(_ b: Journey, _ a: Journey) -> Bool {
            !lessOutside || (b.outside ?? OutsideModel.outside(of: b, shelter: shelter)).cost <= (a.outside ?? OutsideModel.outside(of: a, shelter: shelter)).cost + 30
        }
        return list.filter { a in
            a.cancelled || !list.contains { b in
                b.id != a.id && !b.cancelled && !(long[b.id] == true && long[a.id] != true)
                    && b.dep >= a.dep && b.arr <= a.arr && b.transfers <= a.transfers
                    && (b.dep > a.dep || b.arr < a.arr || b.transfers < a.transfers) && warmer(b, a)
            }
        }
    }

    static func byDeparture(_ a: Journey, _ b: Journey) -> Bool { a.dep < b.dep }

    /// Which journey of `fresh` takes the place of one of `list`: it makes the same rides (its times moved by a live
    /// update since: another id). Old id to new id, only where the ids differ.
    static func replacements(in list: [Journey], by fresh: [Journey]) -> [String: String] {
        let again = Dictionary(fresh.filter { !$0.ridesKey.isEmpty }.map { ($0.ridesKey, $0) }, uniquingKeysWith: { _, b in b })
        var out: [String: String] = [:]
        for old in list where !old.ridesKey.isEmpty {
            if let j = again[old.ridesKey], j.id != old.id { out[old.id] = j.id }
        }
        return out
    }

    /// Merges a page of earlier or later journeys into the list: one that makes the same rides as one already there
    /// (its times moved by a live update since: another id) replaces it. `keep` are ids that stay in the list; one
    /// that has been replaced stays as its replacement.
    static func merge(_ list: [Journey], with fresh: [Journey], keep: [String], lessOutside: Bool, shelter: Shelter) -> [Journey] {
        let again = Dictionary(fresh.filter { !$0.ridesKey.isEmpty }.map { ($0.ridesKey, $0) }, uniquingKeysWith: { _, b in b })
        let moved = replacements(in: list, by: fresh)
        let kept = list.filter { again[$0.ridesKey] == nil || $0.ridesKey.isEmpty }
        var out = prune(kept + fresh, lessOutside: lessOutside, shelter: shelter)
        // the one shown first stays, whatever the new page beats
        for id in keep.map({ moved[$0] ?? $0 }) {
            if let j = list.first(where: { $0.id == id }) ?? again.values.first(where: { $0.id == id }), !out.contains(where: { $0.id == j.id }) { out.append(j) }
        }
        return out.sorted(by: byDeparture)
    }

    /// Where an old id leads once `new` is the list: a journey with the same rides (or the walk, on foot all the way)
    /// has another id after a live update. What led to an id that has changed again leads on to the latest one, and
    /// what leads to a journey that is gone is dropped.
    static func aliases(old: [Journey], known: [String: String], new: [Journey]) -> [String: String] {
        var out: [String: String] = [:]
        for o in old {
            let match = o.isWalkOnly ? new.first(where: \.isWalkOnly) : (o.ridesKey.isEmpty ? nil : new.first { $0.ridesKey == o.ridesKey })
            if let j = match, j.id != o.id { out[o.id] = j.id }
        }
        for (k, v) in known {
            let target = out[v] ?? v
            if target != k, new.contains(where: { $0.id == target }) { out[k] = target }
        }
        return out
    }

    /// The list of a new answer with the chosen journey kept on, and the journey that is the chosen one afterwards.
    /// A journey the engine has no more (it has left) stays in the list, but a walk does not: where the answer has a
    /// walk, that is the chosen one, else none.
    static func keeping(_ keep: Journey?, in result: PlanResult) -> (list: [Journey], kept: Journey?) {
        guard let keep else { return (result.list, nil) }
        if keep.isWalkOnly { return (result.list, result.walk) }
        if !keep.ridesKey.isEmpty, let j = result.list.first(where: { $0.ridesKey == keep.ridesKey }) { return (result.list, j) }
        return ((result.list + [keep]).sorted(by: byDeparture), keep)
    }

    /// The journeys with the extra ones of a second request added where they make other rides.
    static func combine(_ answer: Kante_V1_PlanResponse, extra: Kante_V1_PlanResponse?) -> Kante_V1_PlanResponse {
        guard let extra, !extra.journeys.isEmpty else { return answer }
        var res = answer
        let seen = Set(answer.journeys.map(Journey.ridesKey))
        res.journeys += extra.journeys.filter { !seen.contains(Journey.ridesKey($0)) }
        return res
    }
}

/// What `JourneyPlanning.result` makes of the engine's answer: every journey to choose from, in order of departure,
/// and the one to show first.
nonisolated struct PlanResult: Sendable {
    var list: [Journey]
    /// On foot all the way, when that is near enough.
    var walk: Journey?
    /// The one shown first: one of `list`, or `walk`.
    var best: Journey
    /// Where to ask on for journeys before and after these (nil: none left).
    var earlier: String?
    var later: String?
}

nonisolated extension JourneyPlanning {
    /// The request for a trip: from a position to a position (a station found by the engine's search goes as its id,
    /// so the trip ends at the station, not at a door near its middle), at a time ("leave at" or "arrive by"; nil:
    /// now), with the traveller's routing options.
    static func request(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D, toKanteID: String?, at time: Date?, arriveBy: Bool,
                        options: Kante_V1_PlanOptions) -> Kante_V1_PlanRequest {
        var r = Kante_V1_PlanRequest()
        var origin = Kante_V1_PlaceRef()
        origin.pos = Kante_V1_Coord(from)
        r.from = origin
        var dest = Kante_V1_PlaceRef()
        dest.pos = Kante_V1_Coord(to)
        if let id = toKanteID, id.hasPrefix("st:") { dest.id = id }
        r.to = dest
        r.options = options
        if let time {
            r.time = time.kanteSeconds
            r.arriveBy = arriveBy
        }
        return r
    }

    /// The request for "less outside": the journeys that walk less to and from the stops and leave more time at
    /// changes are asked for too (the engine's answer has the quickest ones).
    static func closerRequest(_ r: Kante_V1_PlanRequest) -> Kante_V1_PlanRequest {
        var c = r
        c.options.maxWalkMin = min(r.options.hasMaxWalkMin ? r.options.maxWalkMin : 20, 8)
        c.options.transferMarginS = (r.options.hasTransferMarginS ? r.options.transferMarginS : 0) + 120
        return c
    }

    /// Every journey the engine offers for the trip, the walk, and the one shown first; nil when it offers nothing.
    /// With `lessOutside` the one shown first is the one with the least time outside that is little later
    /// (`OutsideModel.pickLessOutside`).
    static func result(answer: Kante_V1_PlanResponse, extra: Kante_V1_PlanResponse?, request: Kante_V1_PlanRequest,
                       lessOutside: Bool, shelter: Shelter) -> PlanResult? {
        let res = lessOutside ? combine(answer, extra: extra) : answer
        let arriveBy = request.arriveBy
        var offers = offers(res, arriveBy: arriveBy, time: request.hasTime ? request.time : nil)
        for i in offers.list.indices { offers.list[i].outside = OutsideModel.outside(of: offers.list[i], shelter: shelter) }
        if offers.walk != nil { offers.walk!.outside = OutsideModel.outside(of: offers.walk!, shelter: shelter) }
        let maxWalk = Double(request.options.hasMaxWalkMin ? request.options.maxWalkMin : 20)
        guard var best = pick(offers, arriveBy: arriveBy, maxWalkMin: maxWalk) else { return nil }
        if lessOutside, best.id != offers.walk?.id {
            best = OutsideModel.pickLessOutside(offers.list.filter { !$0.cancelled && !$0.missedConnection }, fastest: best, arriveBy: arriveBy, shelter: shelter)
        }
        var list = prune(offers.list, lessOutside: lessOutside, shelter: shelter)
        // the one shown first stays, whatever else there is
        if best.id != offers.walk?.id, !list.contains(where: { $0.id == best.id }) { list.append(best) }
        list.sort(by: byDeparture)
        return PlanResult(list: list, walk: offers.walk, best: best,
                          earlier: res.hasEarlier ? res.earlier : nil, later: res.hasLater ? res.later : nil)
    }
}
