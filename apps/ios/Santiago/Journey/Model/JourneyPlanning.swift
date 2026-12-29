import CoreLocation
import Foundation

// What the app asks the engine for, and how it takes the answer (`plans` and `more` of apps/web/src/engine-journey.ts): which journeys
// are shown, in which order and which one first is the engine's word (`Choice`), alike for every app. It times everything with
// the traveller's settings; nothing is retimed or filtered here.

nonisolated struct UnsupportedPreferences: Error {}

nonisolated enum JourneyPlanning {
    /// Every part of it is there: a ride without the stop to get on or off, or a leg that is neither ride nor walk, is nothing to travel by.
    static func isWhole(_ j: Kante_V1_Journey) -> Bool {
        !j.legs.isEmpty && j.legs
            .allSatisfy { leg in
                leg.rideLeg.map { $0.hasFrom && $0.hasTo && $0.from.hasQuay && $0.to.hasQuay } ?? (leg.walkLeg != nil)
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

    /// Where an old id leads once `new` is the list: a journey with the same rides (or the walk, on foot all the way)
    /// has another id after a live update. What led to an id that has changed again leads on to the latest one, and
    /// what leads to a journey that is gone is dropped. `moved`: what the engine says has become of one with other rides.
    static func aliases(
        old: [Journey],
        known: [String: String],
        new: [Journey],
        moved: [String: String] = [:]
    ) -> [String: String] {
        var out = moved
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
}

/// The journeys to choose from, in order of departure, and the one to show first.
nonisolated struct PlanResult: Sendable {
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
    /// Its rides.
    var wanted: String?
    /// What was asked for, the via included even where it was left out: the pages before and after ask for it again.
    var request = Kante_V1_PlanRequest()
    /// With live data, so by the server. Without, the walks may be guessed (docs/shared-trips.md#without-the-map).
    var isRealtime = false
    /// The engine's choice this is, for the pages before and after; nil: put together here (onto a friend's trains).
    var choice: Kante_V1_Choice?

    var viaLeftOut: Bool { list.contains(where: \.viaLeftOut) || walk?.viaLeftOut == true }
    /// Asked for, and not (or not yet) offered.
    var isSharedMissing: Bool { wanted != nil && shared == nil }
}

nonisolated extension JourneyPlanning {
    /// The request for a trip: from a position to a position (a station found by the engine's search goes as its id,
    /// so the trip ends at the station, not at a door near its middle), at a time ("leave at" or "arrive by"; nil:
    /// now), with the traveller's routing options.
    static func request(from: CLLocationCoordinate2D, fromStation: String? = nil,
                        to: CLLocationCoordinate2D, toKanteID: String?, at time: Date?,
                        arriveBy: Bool,
                        options: Kante_V1_PlanOptions, via: JourneyVia? = nil,
                        linked: Bool = false) -> Kante_V1_PlanRequest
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
        let stops = via?.all ?? []
        r.via = stops.map { via in
            var v = Kante_V1_Via()
            v.stayS = UInt32(clamping: via.stayS)
            v.place = via.place.ref
            return v
        }
        // At a public start, exact asks for the walk from the station's known position to the platform.
        if let fromStation, fromStation.hasPrefix("st:"), dest.hasID,
           stops.allSatisfy({ (linked || $0.place.isPublicStation) && $0.place.station != nil })
        {
            r.from = .with { $0.id = fromStation; $0.exact = true }
            r.to.clearPos()
            for i in r.via.indices { r.via[i].place.clearPos() }
        }
        return r
    }
}

// The engine's own choice.
nonisolated extension JourneyPlanning {
    /// What the engine chooses by; `shown`: its choice so far, for a page.
    static func choose(
        preferences: Kante_V1_Choose = .init(),
        lessOutside: Bool,
        wanted: String?,
        shown: Kante_V1_Choice? = nil
    ) -> Kante_V1_Choose {
        .with { c in
            c.windowS = preferences.windowS
            c.lessWalking = preferences.lessWalking
            c.flatter = preferences.flatter
            c.fewerChanges = preferences.fewerChanges
            c.strictWalk = preferences.strictWalk
            c.lessOutside = lessOutside
            if let wanted { c.wanted.rides = wanted }
            if let shown { c.shown = shown }
        }
    }

    /// The journeys of an answer, and its walk.
    private static func journeys(_ res: Kante_V1_PlanResponse, leftOut: Bool, publicSearch: Bool) -> [Journey] {
        return (res.journeys + (res.hasWalkOnly ? [res.walkOnly] : [])).filter(isWhole).map { api in
            var j = Journey(api)
            j.viaLeftOut = leftOut
            j.allowsPublicRefresh = publicSearch && !api.legs.contains(where: \.ride.onboard)
            return j
        }
    }

    /// The list as the engine chose it; nil when it offers nothing.
    static func chosen(
        _ res: Kante_V1_PlanResponse,
        request: Kante_V1_PlanRequest,
        wanted: String? = nil,
        leftOut: Bool = false
    ) -> PlanResult? {
        let all = journeys(res, leftOut: leftOut, publicSearch: request.stationsOnly && wanted == nil)
        let choice = res.choice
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
            isRealtime: res.realtime,
            choice: choice
        )
    }

    /// `old` with a page the engine chose from. What it does not know of stays: `chosen`, one on show, and those kept here (`keeping`).
    static func adding(
        _ page: Kante_V1_PlanResponse,
        earlier: Bool,
        to old: PlanResult,
        leftOut: Bool,
        chosen: Journey?
    ) -> (result: PlanResult, moved: [String: String]) {
        var r = old
        let fresh = journeys(page, leftOut: leftOut, publicSearch: old.request.stationsOnly && old.wanted == nil)
        let moved = replacements(in: old.list, by: fresh)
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
    func journeys(
        _ request: Kante_V1_PlanRequest,
        lessOutside: Bool,
        wanted: String? = nil
    ) async throws -> PlanResult? {
        var asked = request
        asked.choose = JourneyPlanning.choose(
            preferences: request.choose,
            lessOutside: lessOutside,
            wanted: wanted
        )
        guard let a = try await ask(asked) else { return nil }
        try Task.checkCancellation()
        let c = asked.choose
        if (c.windowS > 0 || c.lessWalking || c.flatter || c.fewerChanges) && !a.answer.choice.ranked {
            throw UnsupportedPreferences()
        }
        return JourneyPlanning.chosen(a.answer, request: request, wanted: wanted, leftOut: a.leftOut)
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
        guard let a = try await ask(page) else {
            // (it has no way there: none is left)
            var r = r
            if earlier { r.earlier = nil } else { r.later = nil }
            return (r, [:])
        }
        return JourneyPlanning.adding(a.answer, earlier: earlier, to: r, leftOut: a.leftOut, chosen: chosen)
    }
}
