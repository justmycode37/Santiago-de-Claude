import CoreLocation
import Foundation

// One trip as it is planned (`startJourney` of apps/web/src/app/pill.ts): what is asked for, the via as the engine takes it, and
// which of the ways to ask fits: plain, the journey of a link, or onto a friend's trains.

nonisolated extension JourneyEnd {
    init(_ p: AppPlace) {
        self.init(
            title: p.kind == .currentLocation ? Self.yourLocation : p.name,
            subtitle: p.subtitle,
            at: p.coordinate,
            kanteID: p.kanteID
        )
    }
    /// It as a place to travel from or to. One that was where they stood is that again, not a place they chose: a new way starts where they are by then.
    var place: AppPlace {
        title == Self.yourLocation && kanteID == nil ? .currentLocation(coordinate) : AppPlace(
            id: station ?? kanteID ?? "\(title)|\(latitude),\(longitude)",
            name: title,
            subtitle: subtitle,
            coordinate: coordinate,
            kind: station == nil ? .pin : .stop,
            kanteID: kanteID
        )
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
    /// `trip` for a ride whose times are known already: it fails where only the timetable is there. nil: as `trip`.
    var newsOfTrip: (@Sendable (Kante_V1_TripRequest) async throws -> Kante_V1_Trip)?

    func liveTrip(_ r: Kante_V1_TripRequest) async throws -> Kante_V1_Trip {
        try await (newsOfTrip ?? trip)(r)
    }

    /// It is known to choose the list of journeys itself.
    var chooses: Bool { known()?.features.contains("choose") == true }
}

nonisolated struct JourneyTrip: Sendable {
    var from: JourneyEnd
    var to: JourneyEnd
    var query: JourneyTimeQuery
    var via: JourneyVia?
    var options: Kante_V1_PlanOptions
    var lessOutside = false
    var preferences = Kante_V1_Choose()
    /// The journey a link or a saved one asks for.
    var wanted: SharedJourney?
    /// `wanted` is opened again, not from a link: the time picked (`query`) stays, wherever it is found.
    var isReopened = false
    /// The friend's journey to get onto.
    var friend: Journey?

    enum ViaBy: Sendable { case place, station, none }
    /// How the engine takes these vias: an older one only stations, one before that none. As a place while it has not said.
    static func viaBy(_ via: JourneyVia, _ meta: Kante_V1_Meta?) -> ViaBy {
        guard let meta else { return .place }
        let f = meta.features
        return !f.contains("via") ? .none : f.contains("via_place") ? .place : via.all
            .allSatisfy { $0.place.station != nil } ? .station : .none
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
    @concurrent func plan(_ engine: JourneyEngine, shelter: Shelter, now: Date = AppClock.now) async throws -> Outcome {
        guard let via, friend == nil else { return try await plan(
            engine,
            shelter: shelter,
            via: nil,
            byPlace: true,
            now: now
        ) }
        var by = Self.viaBy(via, engine.known())
        if engine.known() == nil {
            // (beside the question what it can do, not after it; kept unless it turns out not to take a place)
            async let early = plan(engine, shelter: shelter, via: via, byPlace: true, now: now)
            by = Self.viaBy(via, await engine.ready())
            if by == .place { return try await early }
        }
        var out = try await plan(
            engine,
            shelter: shelter,
            via: by == .none ? nil : via,
            byPlace: by == .place,
            now: now
        )
        out.noVia = by == .none
        return out
    }

    private func plan(_ engine: JourneyEngine, shelter: Shelter, via: JourneyVia?, byPlace: Bool,
                      now: Date) async throws -> Outcome
    {
        let planner = JourneyPlanner(plan: engine.plan, shelter: shelter, chooses: engine.chooses)
        func request(_ q: JourneyTimeQuery) -> Kante_V1_PlanRequest {
            var request = JourneyPlanning.request(
                from: from.coordinate,
                to: to.coordinate,
                toKanteID: to.kanteID,
                at: q.date,
                arriveBy: q.arriveBy,
                options: options,
                via: via,
                viaByPlace: byPlace
            )
            request.choose = preferences
            request.choose.windowS = q.windowS ?? 0
            request.choose.strictWalk = true
            return request
        }
        if let friend {
            let join = JoinPlanner(plan: engine.plan, walk: engine.walk, trip: engine.trip)
            if let a = try await join.ways(
                from: from.coordinate,
                to: to,
                friend: friend,
                options: options,
                now: now.timeIntervalSince1970
            ), let first = a.list.first {
                let ask = request(JourneyTimeQuery(arriveBy: true, date: Date(kante: friend.arr)))
                return Outcome(
                    result: PlanResult(list: a.list, best: first, request: ask),
                    query: Self.joinQuery(friend),
                    meetings: a.meetings
                )
            }
            let leaveNow = JourneyTimeQuery()
            return Outcome(
                result: try await planner.journeys(request(leaveNow), lessOutside: lessOutside),
                query: leaveNow
            )
        }
        if let wanted, isReopened, query.windowS != nil {
            let match = PlanResult.Wanted(rides: wanted.rides, core: wanted.core)
            return Outcome(result: try await planner.journeys(request(query), lessOutside: lessOutside, wanted: match))
        }
        if var wanted {
            wanted.via = via
            let f = try await planner.find(
                wanted,
                at: isReopened ? query : nil,
                from: from.coordinate,
                options: options,
                viaByPlace: byPlace,
                lessOutside: lessOutside
            )
            return Outcome(result: f.result, query: f.query, bySender: f.bySender)
        }
        return Outcome(result: try await planner.journeys(request(query), lessOutside: lessOutside))
    }

    /// "Arrive by" when the friend does, to the whole minute.
    static func joinQuery(_ friend: Journey) -> JourneyTimeQuery {
        JourneyTimeQuery(arriveBy: true, date: Date(timeIntervalSince1970: (Double(friend.arr) / 60).rounded(.up) * 60))
    }

    enum Message {
        static var noVia: String { String(localized: "Via stops aren't available right now") }
        static func viaLeftOut(_ name: String)
            -> String
        {
            String(
                localized: "\(name) is too close to the start or destination to route through it. Planned without it this time."
            )
        }
        static var sameEnds: String { String(localized: "Start and destination can't be the same") }
        static var noWay: String { String(localized: "No public transport connection found for this trip.") }
        static var wrong: String { String(localized: "Something went wrong while looking for connections.") }
        static var unavailable: String { String(localized: "Journeys unavailable right now.") }
        static var offline: String { String(localized: "No connection. Journeys load once you're back online.") }
        static var stays: String { String(localized: "Couldn’t replan. Your journey stays as it was.") }
        static func pageFailed(earlier: Bool) -> String {
            earlier ? String(localized: "Earlier journeys could not be loaded.") :
                String(localized: "Later journeys could not be loaded.")
        }
    }
}

nonisolated extension JourneyListModel {
    /// Every departure of the list has left: it was for "Leave now", and the phone was locked meanwhile.
    static func isGone(_ list: [JourneyTimeline], now: Date) -> Bool {
        !list.isEmpty && list
            .allSatisfy {
                ($0.rides.first?.from.live(arrival: false) ?? Double($0.journey.dep)) < now.timeIntervalSince1970
            }
    }
}

/// Which walks to route again as the live times move: one whose ends or platforms have, and a change with another time for it.
nonisolated struct WalkWatch: Sendable {
    private struct Ends: Hashable, Sendable { var a: [Int]; var b: [Int]; var platforms: [String] }
    private struct Asked: Hashable, Sendable { var ends: Ends?; var room: Int? }
    private var asked: [Int: Asked] = [:]
    /// The ends the walk on show was routed for.
    private var routed: [Int: Ends] = [:]

    /// The walks as they are. One to a platform that has moved, and that has no way yet, is due at once.
    init(_ t: JourneyTimeline) {
        for i in t.steps.indices
            where t.steps[i].isFoot && !(t.steps[i].parts == nil && !t.steps[i].routed && t.hasMovedPlatform(i))
        {
            asked[i] = Self.state(t, i)
            routed[i] = asked[i]?.ends
        }
    }

    private static func state(_ t: JourneyTimeline, _ i: Int) -> Asked {
        let st = t.steps[i]
        func e6(_ c: CLLocationCoordinate2D) -> [Int] {
            [
                Int((c.latitude * 1e6).rounded()),
                Int((c.longitude * 1e6).rounded())
            ]
        }
        let platforms = [
            st.prevRide.map { QuayText.label(t.rides[$0].to) ?? "" },
            st.nextRide.map { QuayText.label(t.rides[$0].from) ?? "" }
        ].map { $0 ?? "" }
        // (its ends, not its line: the way is another one once it is routed)
        let ends = st.lines.first?.first.flatMap { a in st.lines.last?.last.map { Ends(
            a: e6(st.kind == .change ? st.off ?? a : a),
            b: e6(st.kind == .change ? st.on ?? $0 : $0),
            platforms: platforms
        ) } }
        return Asked(
            ends: ends,
            room: st.kind == .change && st.reroute == nil && !st.isStations ? t.changeRoomS(i)
                .map { Int($0.rounded()) } : nil
        )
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

    /// Walk `i` got another way, a station's own or one from where the traveller is: nothing to ask again as it stands.
    mutating func took(_ i: Int, in t: JourneyTimeline) {
        asked[i] = Self.state(t, i)
        routed[i] = asked[i]?.ends
    }

    /// The answer for walk `i` was for before: it is due again.
    mutating func askAgain(_ i: Int) {
        asked[i] = nil
    }

    /// The answer for walk `i`: put on the timeline, unless it failed and the way on show still fits. Asked again next time where it failed.
    mutating func answered(_ i: Int, _ walk: Kante_V1_Walk?, in t: inout JourneyTimeline, speed: Double) {
        if walk == nil {
            defer { asked[i] = nil }
            if let ends = routed[i], ends == asked[i]?.ends { return }
            return t.rewalked(i, nil, speed: speed)
        }
        t.rewalked(i, walk, speed: speed)
        if let walk { t.takeEngineWalk(walk, for: i) }
        // (the way's own ends may lie a little beside the platforms')
        asked[i] = Self.state(t, i)
        routed[i] = asked[i]?.ends
    }
}
