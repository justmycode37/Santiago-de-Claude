import CoreLocation
import Foundation

// One trip as it is planned (`startJourney` of src/app/pill.ts): what is asked for, the via as the engine takes it, and
// which of the ways to ask fits: plain, the journey of a link, or onto a friend's trains.

nonisolated extension JourneyEnd {
    init(_ p: AppPlace) {
        self.init(title: p.kind == .currentLocation ? Self.yourLocation : p.name, subtitle: p.subtitle, at: p.coordinate, kanteID: p.kanteID)
    }
    /// It as a place to travel from or to.
    var place: AppPlace {
        AppPlace(id: station ?? kanteID ?? "\(title)|\(latitude),\(longitude)", name: title, subtitle: subtitle, coordinate: coordinate, kind: station == nil ? .pin : .stop, kanteID: kanteID)
    }
}

nonisolated extension AppPlace {
    /// Its name in the app's language, where it is the traveller's own position too.
    var shownName: String { JourneyEnd.shown(kind == .currentLocation ? JourneyEnd.yourLocation : name) }
}

/// What the engine is asked. Handed in, so the tests answer it.
nonisolated struct JourneyEngine: Sendable {
    /// What it said of itself; nil while it has not.
    var known: @Sendable () -> Kante_V1_Meta?
    var ready: @Sendable () async -> Kante_V1_Meta?
    var plan: @Sendable (Kante_V1_PlanRequest) async throws -> Kante_V1_PlanResponse
    var walk: @Sendable (Kante_V1_WalkRequest) async throws -> Kante_V1_Walk
    var trip: @Sendable (Kante_V1_TripRequest) async throws -> Kante_V1_Trip
    var saveShare: @Sendable (Kante_V1_SharedJourney) async throws -> Kante_V1_SaveShareResponse
    var share: @Sendable (Kante_V1_GetShareRequest) async throws -> Kante_V1_SharedJourney
}

nonisolated struct JourneyTrip: Sendable {
    var from: JourneyEnd
    var to: JourneyEnd
    var query: JourneyTimeQuery
    var via: JourneyVia?
    var options: Kante_V1_PlanOptions
    var lessOutside = false
    /// The journey a link or a saved one asks for.
    var wanted: SharedJourney?
    /// The friend's journey to get onto.
    var friend: Journey?

    enum ViaBy: Sendable { case place, station, none }
    /// How the engine takes this via: an older one only stations, one before that none. As a place while it has not said.
    static func viaBy(_ via: JourneyVia, _ meta: Kante_V1_Meta?) -> ViaBy {
        guard let meta else { return .place }
        let f = meta.features
        return !f.contains("via") ? .none : f.contains("via_place") ? .place : via.place.station != nil ? .station : .none
    }

    struct Outcome: Sendable {
        var result: PlanResult?
        /// The time it is for, where that is not the one asked for.
        var query: JourneyTimeQuery?
        var bySender = false
        var meetings: [String: Meeting] = [:]
        /// The engine takes no such via: planned without it.
        var noVia = false
    }

    /// (beside the main thread: the answers are weighed and compared, with the shelter on the way)
    @concurrent func plan(_ engine: JourneyEngine, shelter: Shelter? = nil, now: Date = AppClock.now) async throws -> Outcome {
        let resolvedShelter: Shelter? = if let shelter { shelter } else if !PerfFlags.useOld && !lessOutside { .empty } else { nil }
        guard let via, friend == nil else { return try await plan(engine, shelter: resolvedShelter, via: nil, byPlace: true, now: now) }
        var by = Self.viaBy(via, engine.known())
        if engine.known() == nil {
            // (beside the question what it can do, not after it; kept unless it turns out not to take a place)
            async let early = plan(engine, shelter: resolvedShelter, via: via, byPlace: true, now: now)
            by = Self.viaBy(via, await engine.ready())
            if by == .place { return try await early }
        }
        var out = try await plan(engine, shelter: resolvedShelter, via: by == .none ? nil : via, byPlace: by == .place, now: now)
        out.noVia = by == .none
        return out
    }

    private func plan(_ engine: JourneyEngine, shelter: Shelter?, via: JourneyVia?, byPlace: Bool, now: Date) async throws -> Outcome {
        let shelterTask: Task<Shelter, Never>? = shelter == nil ? Task.detached(priority: .userInitiated) { Shelter.bundled } : nil
        func getShelter() async -> Shelter {
            if let shelter { return shelter }
            return await shelterTask!.value
        }
        func request(_ q: JourneyTimeQuery) -> Kante_V1_PlanRequest {
            JourneyPlanning.request(from: from.coordinate, to: to.coordinate, toKanteID: to.kanteID, at: q.date, arriveBy: q.arriveBy, options: options, via: via, viaByPlace: byPlace)
        }
        if let friend {
            let join = JoinPlanner(plan: engine.plan, walk: engine.walk, trip: engine.trip)
            if let a = try await join.ways(from: from.coordinate, to: to, friend: friend, options: options, now: now.timeIntervalSince1970), let first = a.list.first {
                let ask = request(JourneyTimeQuery(arriveBy: true, date: Date(kante: friend.arr)))
                return Outcome(result: PlanResult(list: a.list, best: first, request: ask), query: Self.joinQuery(friend), meetings: a.meetings)
            }
            let leaveNow = JourneyTimeQuery()
            let planner = JourneyPlanner(plan: engine.plan, shelter: await getShelter())
            return Outcome(result: try await planner.journeys(request(leaveNow), lessOutside: lessOutside), query: leaveNow)
        }
        if var wanted {
            wanted.via = via
            let planner = JourneyPlanner(plan: engine.plan, shelter: await getShelter())
            let f = try await planner.find(wanted, from: from.coordinate, options: options, viaByPlace: byPlace, lessOutside: lessOutside)
            return Outcome(result: f.result, query: f.query, bySender: f.bySender)
        }
        if !PerfFlags.useOld, let shelterTask {
            // Load Shelter.bundled in parallel with the Kante Plan RPC instead of sequentially before sending it!
            let req = request(query)
            let p = JourneyPlanner(plan: engine.plan, shelter: .empty)
            async let first = p.ask(req)
            async let second = lessOutside ? (try? p.ask(JourneyPlanning.closerRequest(req))) ?? nil : nil
            let (a, e) = try await (first, second)
            try Task.checkCancellation()
            guard let a else { return Outcome(result: nil) }
            let loadedShelter = await shelterTask.value
            return Outcome(result: JourneyPlanning.result(answer: a.answer, extra: e?.answer, request: req, lessOutside: lessOutside, shelter: loadedShelter,
                                                          leftOut: (a.leftOut, e?.leftOut ?? false)))
        }
        let planner = JourneyPlanner(plan: engine.plan, shelter: await getShelter())
        return Outcome(result: try await planner.journeys(request(query), lessOutside: lessOutside))
    }

    /// "Arrive by" when the friend does, to the whole minute.
    static func joinQuery(_ friend: Journey) -> JourneyTimeQuery {
        JourneyTimeQuery(arriveBy: true, date: Date(timeIntervalSince1970: (Double(friend.arr) / 60).rounded(.up) * 60))
    }

    enum Message {
        static var noVia: String { String(localized: "Via stops aren't available right now") }
        static func viaLeftOut(_ name: String) -> String { String(localized: "\(name) is too close to the start or destination to route through it. Planned without it this time.") }
        static var sameEnds: String { String(localized: "Start and destination can't be the same") }
        static var noWay: String { String(localized: "No public transport connection found for this trip.") }
        static var wrong: String { String(localized: "Something went wrong while looking for connections.") }
        static var stays: String { String(localized: "Couldn’t replan. Your journey stays as it was.") }
        static func pageFailed(earlier: Bool) -> String {
            earlier ? String(localized: "Earlier journeys could not be loaded.") : String(localized: "Later journeys could not be loaded.")
        }
    }
}

nonisolated extension JourneyListModel {
    /// Every departure of the list has left: it was for "Leave now", and the phone was locked meanwhile.
    static func isGone(_ list: [JourneyTimeline], now: Date) -> Bool {
        !list.isEmpty && list.allSatisfy { ($0.rides.first?.from.live(arrival: false) ?? Double($0.journey.dep)) < now.timeIntervalSince1970 }
    }
}

/// Which walks to route again as the live times move: one whose ends or platforms have, and a change with another time for it.
nonisolated struct WalkWatch: Sendable {
    private struct Ends: Hashable, Sendable { var a: [Int]; var b: [Int]; var platforms: [String] }
    private struct Asked: Hashable, Sendable { var ends: Ends?; var room: Int? }
    private var asked: [Int: Asked] = [:]
    /// The ends the walk on show was routed for.
    private var routed: [Int: Ends] = [:]

    /// The walks as the engine planned them.
    init(_ t: JourneyTimeline) {
        for i in t.steps.indices where t.steps[i].isFoot {
            asked[i] = Self.state(t, i)
            routed[i] = asked[i]?.ends
        }
    }

    private static func state(_ t: JourneyTimeline, _ i: Int) -> Asked {
        let st = t.steps[i]
        func e6(_ c: CLLocationCoordinate2D) -> [Int] { [Int((c.latitude * 1e6).rounded()), Int((c.longitude * 1e6).rounded())] }
        let platforms = [st.prevRide.map { QuayText.label(t.rides[$0].to) ?? "" }, st.nextRide.map { QuayText.label(t.rides[$0].from) ?? "" }].map { $0 ?? "" }
        // (its ends, not its line: the way is another one once it is routed)
        let ends = st.lines.first?.first.flatMap { a in st.lines.last?.last.map { Ends(a: e6(st.kind == .change ? st.off ?? a : a), b: e6(st.kind == .change ? st.on ?? $0 : $0), platforms: platforms) } }
        return Asked(ends: ends, room: st.kind == .change && st.reroute == nil ? t.changeRoomS(i).map { Int($0.rounded()) } : nil)
    }

    /// The walks to ask for now; each is asked for once until something about it changes.
    mutating func due(_ t: JourneyTimeline) -> [Int] {
        t.steps.indices.filter { i in
            guard t.steps[i].isFoot else { return false }
            let now = Self.state(t, i)
            if asked[i] == now { return false }
            asked[i] = now
            return now.ends != nil
        }
    }

    /// Walk `i` got another way from where the traveller is: nothing to ask again as it stands.
    mutating func took(_ i: Int, in t: JourneyTimeline) {
        asked[i] = Self.state(t, i)
        routed[i] = asked[i]?.ends
    }

    /// The answer for walk `i`: put on the timeline, unless it failed and the way on show still fits. Asked again next time where it failed.
    mutating func answered(_ i: Int, _ walk: Kante_V1_Walk?, in t: inout JourneyTimeline, speed: Double) {
        if walk == nil {
            defer { asked[i] = nil }
            if let ends = routed[i], ends == asked[i]?.ends { return }
            return t.rewalked(i, nil, speed: speed)
        }
        t.rewalked(i, walk, speed: speed)
        // (the way's own ends may lie a little beside the platforms')
        asked[i] = Self.state(t, i)
        routed[i] = asked[i]?.ends
    }
}
