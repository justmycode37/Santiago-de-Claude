import CoreLocation
import Foundation

// What the app makes of the engine's answer to a Plan (`offers`, `pick`, `prune`, `plans` and `more` of
// apps/web/src/engine-journey.ts): which journeys are worth showing, which one first, and the earlier / later pages. The
// engine times everything with the traveller's settings; nothing is retimed or filtered by them afterwards.
//
// An engine with the feature "choose" says all of that itself (`chosen`, `adding(_:chosen:)`), alike for every app: its
// word counts. The rules here are for one that does not yet, and go once the live one does.

/// What the engine offers for a trip: journeys by public transport, and walking all the way where that is near enough
/// (up to about 3.5 km and 50 minutes).
nonisolated struct Offers: Sendable {
    var list: [Journey]
    var walk: Journey?
}

nonisolated struct UnsupportedPreferences: Error {}

nonisolated enum JourneyPlanning {
    /// A ride of the journey is cancelled; one with a cancelled ride stays in the list, marked, but is never the one
    /// shown first and never pushes another out.
    static func isCancelled(_ j: Kante_V1_Journey) -> Bool {
        j.legs.contains { $0.rideLeg?.cancelled == true }
    }
    static func isMissed(_ j: Kante_V1_Journey) -> Bool {
        j.alerts.contains { $0.kind == .missedConnection }
    }

    /// The engine's journeys worth showing, and walking all the way when it offers it. A journey whose change is
    /// missed with the current delays is left out where another one works.
    static func offers(_ res: Kante_V1_PlanResponse, arriveBy: Bool, time: UInt32?, via: Bool = false) -> Offers {
        let sound: (Kante_V1_Journey) -> Bool = { !isCancelled($0) && !isMissed($0) }
        var list = res.journeys.filter { isWhole($0) && runsForward($0) }
        if list.contains(where: sound) { list = list.filter { isCancelled($0) || !isMissed($0) } }
        var walk: Kante_V1_Journey?
        // (on foot all the way does not go by the via)
        if !via, res.hasWalkOnly, res.walkOnly.legs.count == 1, var only = res.walkOnly.legs[0].walkLeg {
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

    /// Every part of it is there: a ride without the stop to get on or off, or a leg that is neither ride nor walk, is nothing to travel by.
    static func isWhole(_ j: Kante_V1_Journey) -> Bool {
        !j.legs.isEmpty && j.legs
            .allSatisfy { leg in
                leg.rideLeg.map { $0.hasFrom && $0.hasTo && $0.from.hasQuay && $0.to.hasQuay } ?? (leg.walkLeg != nil)
            }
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
            !lessOutside || (b.outside ?? OutsideModel.outside(of: b, shelter: shelter))
                .cost <= (a.outside ?? OutsideModel.outside(
                    of: a,
                    shelter: shelter
                )).cost + 30
        }
        return list.filter { a in
            a.cancelled || !list.contains { b in
                b.id != a.id && !b.cancelled && !(long[b.id] == true && long[a.id] != true)
                    && b.dep >= a.dep && b.arr <= a.arr && b.transfers <= a.transfers
                    && (b.dep > a.dep || b.arr < a.arr || b.transfers < a.transfers) && warmer(b, a)
            }
        }
    }

    static func byDeparture(_ a: Journey, _ b: Journey) -> Bool {
        a.dep < b.dep
    }

    /// Which journey of `fresh` takes the place of one of `list`: it makes the same rides (its times moved by a live
    /// update since: another id). Old id to new id, only where the ids differ.
    static func replacements(in list: [Journey], by fresh: [Journey]) -> [String: String] {
        let again = Dictionary(
            fresh.filter { !$0.ridesKey.isEmpty }.map { ($0.ridesKey, $0) },
            uniquingKeysWith: { _, b in b }
        )
        var out: [String: String] = [:]
        for old in list where !old.ridesKey.isEmpty {
            if let j = again[old.ridesKey], j.id != old.id { out[old.id] = j.id }
        }
        return out
    }

    /// Merges a page of earlier or later journeys into the list: one that makes the same rides as one already there
    /// (its times moved by a live update since: another id) replaces it. `keep` are ids that stay in the list; one
    /// that has been replaced stays as its replacement.
    static func merge(_ list: [Journey], with fresh: [Journey], keep: [String], lessOutside: Bool,
                      shelter: Shelter) -> [Journey]
    {
        let again = Dictionary(
            fresh.filter { !$0.ridesKey.isEmpty }.map { ($0.ridesKey, $0) },
            uniquingKeysWith: { _, b in b }
        )
        let moved = replacements(in: list, by: fresh)
        let kept = list.filter { again[$0.ridesKey] == nil || $0.ridesKey.isEmpty }
        var out = prune(kept + fresh, lessOutside: lessOutside, shelter: shelter)
        // the one shown first stays, whatever the new page beats
        for id in keep.map({ moved[$0] ?? $0 }) {
            if let j = list.first(where: { $0.id == id }) ?? again.values.first(where: { $0.id == id }),
               !out.contains(where: { $0.id == j.id }) { out.append(j) }
        }
        return out.sorted(by: byDeparture)
    }

    /// Where an old id leads once `new` is the list: a journey with the same rides (or the walk, on foot all the way)
    /// has another id after a live update. What led to an id that has changed again leads on to the latest one, and
    /// what leads to a journey that is gone is dropped.
    static func aliases(old: [Journey], known: [String: String], new: [Journey]) -> [String: String] {
        var out: [String: String] = [:]
        for o in old {
            let match = o.isWalkOnly ? new
                .first(where: \.isWalkOnly) : (o.ridesKey.isEmpty ? nil : new.first { $0.ridesKey == o.ridesKey })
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
        if !keep.ridesKey.isEmpty, let j = result.list.first(where: { $0.ridesKey == keep.ridesKey }) { return (
            result.list,
            j
        ) }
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
    /// Which rides a link or a saved journey asks for.
    struct Wanted: Hashable, Sendable { var rides: String; var core: String? }

    var list: [Journey]
    /// On foot all the way, when that is near enough.
    var walk: Journey?
    /// The one shown first: one of `list`, or `walk`.
    var best: Journey
    /// Where to ask on for journeys before and after these (nil: none left).
    var earlier: String?
    var later: String?
    /// The journey a link or a saved one asked for, once it is found.
    var shared: Journey?
    var wanted: Wanted?
    /// What was asked for, the via included even where it was left out: the pages before and after ask for it again.
    var request = Kante_V1_PlanRequest()
    /// The engine's choice this is, for the pages before and after; nil: made here.
    var choice: Kante_V1_Choice?

    var viaLeftOut: Bool { list.contains(where: \.viaLeftOut) || walk?.viaLeftOut == true }
    /// Asked for, and not (or not yet) offered.
    var isSharedMissing: Bool { wanted != nil && shared == nil }
}

nonisolated extension JourneyPlanning {
    /// The request for a trip: from a position to a position (a station found by the engine's search goes as its id,
    /// so the trip ends at the station, not at a door near its middle), at a time ("leave at" or "arrive by"; nil:
    /// now), with the traveller's routing options.
    /// `viaByPlace`: the engine takes any place as a via (or has not said yet); an older one only stations.
    static func request(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D, toKanteID: String?, at time: Date?,
                        arriveBy: Bool,
                        options: Kante_V1_PlanOptions, via: JourneyVia? = nil,
                        viaByPlace: Bool = true) -> Kante_V1_PlanRequest
    {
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
        r.via = (via?.all ?? []).map { via in
            var v = Kante_V1_Via()
            v.stayS = UInt32(clamping: via.stayS)
            if viaByPlace { v.place = via.place.ref } else { v.station = via.place.kanteID ?? "" }
            return v
        }
        return r
    }

    /// The request for "less outside": the journeys that walk less to and from the stops and leave more time at
    /// changes are asked for too (the engine's answer has the quickest ones).
    static func closerRequest(_ r: Kante_V1_PlanRequest) -> Kante_V1_PlanRequest {
        var c = r
        c.clearChoose()
        c.options.maxWalkMin = min(r.options.hasMaxWalkMin ? r.options.maxWalkMin : 20, 8)
        c.options.transferMarginS = (r.options.hasTransferMarginS ? r.options.transferMarginS : 0) + 120
        return c
    }

    /// Every journey the engine offers for the trip, the walk, and the one shown first; nil when it offers nothing.
    /// With `lessOutside` the one shown first is the one with the least time outside that is little later
    /// (`OutsideModel.pickLessOutside`).
    static func result(
        answer: Kante_V1_PlanResponse,
        extra: Kante_V1_PlanResponse?,
        request: Kante_V1_PlanRequest,
        lessOutside: Bool,
        shelter: Shelter,
        wanted: PlanResult.Wanted? = nil,
        leftOut: (answer: Bool, extra: Bool) = (false, false)
    ) -> PlanResult? {
        let res = lessOutside ? combine(answer, extra: extra) : answer
        let arriveBy = request.arriveBy, own = Set(answer.journeys.map(Journey.ridesKey))
        var offers = offers(
            res,
            arriveBy: arriveBy,
            time: request.hasTime ? request.time : nil,
            via: !request.via.isEmpty && !leftOut.answer
        )
        for i in offers.list.indices {
            offers.list[i].outside = OutsideModel.outside(of: offers.list[i], shelter: shelter)
            offers.list[i].viaLeftOut = own.contains(offers.list[i].ridesKey) ? leftOut.answer : leftOut.extra
        }
        if offers.walk != nil {
            offers.walk!.outside = OutsideModel.outside(of: offers.walk!, shelter: shelter)
            offers.walk!.viaLeftOut = leftOut.answer
        }
        let maxWalk = Double(request.options.hasMaxWalkMin ? request.options.maxWalkMin : 20)
        guard let first = pick(offers, arriveBy: arriveBy, maxWalkMin: maxWalk) else { return nil }
        // (rides asked for that are not here: nil; asked for on foot: the walk)
        let shared = wanted.flatMap { $0.rides.isEmpty ? offers.walk : find($0, in: offers.list, arriveBy: arriveBy) }
        var best = shared ?? first
        if wanted == nil, lessOutside, best.id != offers.walk?.id {
            best = OutsideModel.pickLessOutside(
                offers.list.filter { !$0.cancelled && !$0.missedConnection },
                fastest: best,
                arriveBy: arriveBy,
                shelter: shelter
            )
        }
        var list = prune(offers.list, lessOutside: lessOutside, shelter: shelter)
        // the one shown first stays, whatever else there is
        if best.id != offers.walk?.id, !list.contains(where: { $0.id == best.id }) { list.append(best) }
        list.sort(by: byDeparture)
        return PlanResult(list: list, walk: offers.walk, best: best,
                          earlier: res.hasEarlier && !res.earlier.isEmpty ? res.earlier : nil,
                          later: res.hasLater && !res.later.isEmpty ? res.later : nil,
                          shared: shared, wanted: wanted, request: request)
    }

    /// The journey with exactly the rides asked for; else one that has them all, with others before or after; else
    /// one that has the long ones (the bus to the train is another). The one that costs least of several.
    static func find(_ want: PlanResult.Wanted, in all: [Journey], arriveBy: Bool) -> Journey? {
        best(all.filter { SharedJourney.sameRides($0.ridesKey, want.rides) }, arriveBy: arriveBy)
            ?? best(all.filter { SharedJourney.makesRides($0.ridesKey, want.rides) }, arriveBy: arriveBy)
            ?? want.core.flatMap { core in best(
                all.filter { SharedJourney.makesRides($0.ridesKey, core) },
                arriveBy: arriveBy
            ) }
    }

    /// `old` with a page of earlier or later journeys. `chosen`: one on show that stays in the list.
    static func adding(
        _ page: Kante_V1_PlanResponse?,
        earlier: Bool,
        to old: PlanResult,
        leftOut: Bool,
        chosen: Journey? = nil,
        lessOutside: Bool,
        shelter: Shelter
    )
        -> (result: PlanResult, moved: [String: String])
    {
        var r = old
        let arriveBy = old.request.arriveBy, seen = Set(old.list.map(\.id))
        var fresh = page
            .map {
                offers($0, arriveBy: arriveBy, time: old.request.hasTime ? old.request.time : nil).list
                    .filter { !seen.contains($0.id) }
            } ?? []
        for i in fresh.indices {
            fresh[i].outside = OutsideModel.outside(of: fresh[i], shelter: shelter)
            fresh[i].viaLeftOut = leftOut
        }
        // a journey the page makes again under a new id (its times moved): the new one takes its place
        let moved = replacements(in: old.list, by: fresh)
        func now(_ j: Journey) -> Journey {
            moved[j.id].flatMap { id in fresh.first { $0.id == id } } ?? j
        }
        r.best = now(old.best)
        r.shared = old.shared.map(now)
        if r.shared == nil, let want = old.wanted, !want.rides.isEmpty, let found = find(
            want,
            in: fresh,
            arriveBy: arriveBy
        ) {
            r.shared = found
            r.best = found
        }
        r.list = merge(
            old.list,
            with: fresh,
            keep: [r.best.id, r.shared?.id, chosen?.id].compactMap { $0 },
            lessOutside: lessOutside,
            shelter: shelter
        )
        let next = page.flatMap { earlier ? ($0.hasEarlier ? $0.earlier : nil) : ($0.hasLater ? $0.later : nil) }
            .flatMap { $0.isEmpty ? nil : $0 }
        if earlier { r.earlier = next } else { r.later = next }
        return (r, moved)
    }
}

// The engine's own choice.
nonisolated extension JourneyPlanning {
    /// What the engine chooses by; `shown`: its choice so far, for a page.
    static func choose(
        preferences: Kante_V1_Choose = .init(),
        lessOutside: Bool,
        asSent: Bool = false,
        wanted: PlanResult.Wanted?,
        shown: Kante_V1_Choice? = nil
    ) -> Kante_V1_Choose {
        .with { c in
            c.windowS = preferences.windowS
            c.lessWalking = preferences.lessWalking
            c.flatter = preferences.flatter
            c.fewerChanges = preferences.fewerChanges
            c.strictWalk = preferences.strictWalk
            c.lessOutside = lessOutside
            c.asSent = asSent
            if let wanted {
                c.wanted.rides = wanted.rides
                if let core = wanted.core { c.wanted.core = core }
            }
            if let shown { c.shown = shown }
        }
    }

    /// The journeys of an answer (and its walk), with the engine's word on the time outside.
    private static func journeys(_ res: Kante_V1_PlanResponse, leftOut: Bool) -> [Journey] {
        let weighed = Dictionary(
            res.choice.offers.map { ($0.id, Double($0.outsideMs) / 1000) },
            uniquingKeysWith: { a, _ in a }
        )
        return (res.journeys + (res.hasWalkOnly ? [res.walkOnly] : [])).filter(isWhole).map { api in
            var j = Journey(api)
            if api.hasOutside { j.outside = Outside(api.outside, cost: weighed[api.id] ?? 0) }
            j.viaLeftOut = leftOut
            return j
        }
    }

    /// The list as the engine chose it; nil when it offers nothing.
    static func chosen(
        _ res: Kante_V1_PlanResponse,
        request: Kante_V1_PlanRequest,
        wanted: PlanResult.Wanted? = nil,
        leftOut: Bool = false
    ) -> PlanResult? {
        let all = journeys(res, leftOut: leftOut), choice = res.choice
        func of(_ id: String) -> Journey? {
            all.first { $0.id == id }
        }
        guard let best = of(choice.best) else { return nil }
        return PlanResult(
            list: choice.offers.compactMap { of($0.id) },
            walk: res.hasWalkOnly ? of(res.walkOnly.id) : nil,
            best: best,
            earlier: res.earlier.isEmpty ? nil : res.earlier,
            later: res.later.isEmpty ? nil : res.later,
            shared: choice.hasWanted ? of(choice.wanted) : nil,
            wanted: wanted,
            request: request,
            choice: choice
        )
    }

    /// `old` with a page the engine chose from. What it does not know of stays: `chosen`, one on show, and those kept here (`keeping`).
    static func adding(
        _ page: Kante_V1_PlanResponse,
        earlier: Bool,
        toChoice old: PlanResult,
        leftOut: Bool,
        chosen: Journey?
    ) -> (result: PlanResult, moved: [String: String]) {
        var r = old
        let fresh = journeys(page, leftOut: leftOut), moved = replacements(in: old.list, by: fresh)
        func of(_ id: String) -> Journey? {
            (fresh + old.list + [old.walk].compactMap { $0 }).first { $0.id == id }
        }
        r.list = page.choice.offers.compactMap { of($0.id) }
        let known = Set((old.choice?.offers ?? []).map(\.id)), listed = Set(r.list.map(\.id)),
            rides = Set(r.list.map(\.ridesKey))
        let kept = old.list
            .filter {
                ($0.id == chosen?.id || !known.contains($0.id)) && !listed
                    .contains($0.id) && ($0.ridesKey.isEmpty || !rides.contains($0.ridesKey))
            }
        if !kept.isEmpty { r.list = (r.list + kept).sorted(by: byDeparture) }
        r.best = of(page.choice.best) ?? old.best
        if page.choice.hasWanted { r.shared = of(page.choice.wanted) ?? old.shared }
        r.choice = page.choice
        if earlier { r.earlier = page.earlier.isEmpty ? nil : page.earlier }
        else { r.later = page.later.isEmpty ? nil : page.later }
        return (r, moved)
    }
}

/// Asks the engine for journeys (`plans`, `more`, `ask` of apps/web/src/engine-journey.ts). The calls are handed in, so the
/// tests answer them.
nonisolated struct JourneyPlanner: Sendable {
    var plan: @Sendable (Kante_V1_PlanRequest) async throws -> Kante_V1_PlanResponse
    var shelter: Shelter = .empty
    /// The engine is known to choose the list itself: nothing is searched for here on top.
    var chooses = false

    /// What the engine says where the via is too close to an end to route through it.
    static func isViaAtEnd(_ e: Error) -> Bool {
        (e as? KanteError)?.message?
            .contains("a via station or place is an end of the journey") == true
    }

    /// Why the engine plans nothing through several vias, in words; nil for anything else. (A single one too close to an end is left out instead.)
    static func viaRefusal(_ e: Error) -> String? {
        if isViaAtEnd(e) {
            return String(
                localized: "A via stop is too close to the start or destination. Remove it, or choose one further away."
            )
        }
        guard (e as? KanteError)?.message?.contains("two via places in a row") == true else { return nil }
        return String(
            localized: "Two via stops in a row are within walking distance of each other. Keep one of them, with a stay long enough for both."
        )
    }

    /// The engine's answer, and whether the via was left out for it; nil when it has no way (it refuses). Throws when it
    /// is off or down, has no timetable for that day, or does not take the vias as they are (`viaRefusal`).
    func ask(_ request: Kante_V1_PlanRequest) async throws -> (answer: Kante_V1_PlanResponse, leftOut: Bool)? {
        do { return (try await plan(request), false) } catch let e as KanteError {
            if request.via.count == 1, Self.isViaAtEnd(e) {
                var bare = request
                bare.via = []
                return try await ask(bare).map { ($0.answer, true) }
            }
            if e.reason == .refused, !e.isOutsideTimetable, Self.viaRefusal(e) == nil { return nil }
            throw e
        }
    }

    /// The journeys for a request; `wanted`: the rides of a link or a saved journey, shown first where they are offered.
    /// `asSent`: the request has the sender's options, so what it finds is not changed by "Less outside".
    func journeys(
        _ request: Kante_V1_PlanRequest,
        lessOutside: Bool,
        wanted: PlanResult.Wanted? = nil,
        asSent: Bool = false
    ) async throws -> PlanResult? {
        var asked = request
        asked.choose = JourneyPlanning.choose(
            preferences: request.choose,
            lessOutside: lessOutside,
            asSent: asSent,
            wanted: wanted
        )
        async let first = ask(asked)
        async let second = lessOutside && !asSent && !chooses ? (try? ask(JourneyPlanning.closerRequest(request))) ??
            nil : nil
        let (a, e) = try await (first, second)
        try Task.checkCancellation()
        guard let a else { return nil }
        let c = asked.choose
        if (c.windowS > 0 || c.lessWalking || c.flatter || c.fewerChanges) && !a.answer.choice.ranked {
            throw UnsupportedPreferences()
        }
        if a.answer.hasChoice { return JourneyPlanning.chosen(
            a.answer,
            request: request,
            wanted: wanted,
            leftOut: a.leftOut
        ) }
        return JourneyPlanning.result(
            answer: a.answer,
            extra: e?.answer,
            request: request,
            lessOutside: lessOutside,
            shelter: shelter,
            wanted: wanted,
            leftOut: (a.leftOut, e?.leftOut ?? false)
        )
    }

    /// The page before or after; nil where there is none.
    @concurrent func more(_ r: PlanResult, earlier: Bool, chosen: Journey? = nil,
                          lessOutside: Bool) async throws -> (result: PlanResult, moved: [String: String])?
    {
        guard let cursor = earlier ? r.earlier : r.later else { return nil }
        var page = r.request
        page.page = cursor
        page.choose = JourneyPlanning.choose(
            preferences: r.request.choose,
            lessOutside: lessOutside,
            wanted: r.wanted,
            shown: r.choice
        )
        let res = try await ask(page)
        if let res, res.answer.hasChoice { return JourneyPlanning.adding(
            res.answer,
            earlier: earlier,
            toChoice: r,
            leftOut: res.leftOut,
            chosen: chosen
        ) }
        return JourneyPlanning.adding(
            res?.answer,
            earlier: earlier,
            to: r,
            leftOut: res?.leftOut ?? false,
            chosen: chosen,
            lessOutside: lessOutside,
            shelter: shelter
        )
    }
}
