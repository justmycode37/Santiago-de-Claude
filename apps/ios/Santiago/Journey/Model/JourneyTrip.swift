import CoreLocation
import Foundation

// One trip as it is planned (`startJourney` of apps/web/src/app/pill.ts): what is asked for, and which of the ways to ask fits: plain, or onto a friend's trains.

nonisolated extension JourneyEnd {
    init(_ p: AppPlace) {
        self.init(
            title: p.kind == .currentLocation ? Self.yourLocation : p.name,
            subtitle: p.subtitle,
            at: p.coordinate,
            kanteID: p.kind == .currentLocation ? nil : p.kanteID
        )
        isPublicStation = p.kind == .stop && p.isPublicStation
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
    var planLink: (@Sendable (Kante_V1_PlanRequest) async throws -> Kante_V1_PlanResponse)? = nil
    var walk: @Sendable (Kante_V1_WalkRequest) async throws -> Kante_V1_Walk
    var cachedTrip: @Sendable (Kante_V1_TripRequest) async throws -> Kante_V1_Trip
    /// Only for journeys from a fresh public station search.
    var publicRefresh: @Sendable ([Kante_V1_HeldJourney]) async throws -> Kante_V1_RefreshResponse
    /// What a place is called: a station, or what stands at a point.
    var reverse: @Sendable (Kante_V1_ReverseRequest) async throws -> Kante_V1_Place
    /// For a trip whose times are known already. The timetable alone is no news.
    var newsOfTrip: (@Sendable (Kante_V1_TripRequest) async throws -> Kante_V1_Trip)?
    var cachedRefresh: @Sendable ([Kante_V1_HeldJourney]) async throws -> Kante_V1_RefreshResponse

    func planner(linked: Bool) -> JourneyPlanner {
        JourneyPlanner(plan: linked ? planLink ?? plan : plan)
    }

    func cachedLiveTrip(_ r: Kante_V1_TripRequest) async throws -> Kante_V1_Trip {
        try await (newsOfTrip ?? cachedTrip)(r)
    }
}

nonisolated struct JourneyTrip: Sendable {
    var from: JourneyEnd
    var to: JourneyEnd
    var query: JourneyTimeQuery
    var via: JourneyVia?
    var options: Kante_V1_PlanOptions
    var lessOutside = false
    var preferences = Kante_V1_Choose()
    /// The rides of a link or a saved journey: the engine shows it again, whatever the time.
    var wanted: String?
    /// Only an incoming link can request specific rides online, by station IDs alone.
    var linkedStart: String?
    /// The friend's journey to get onto.
    var friend: Journey?

    struct Outcome: Sendable {
        var result: PlanResult?
        /// The time it is for, where that is not the one asked for.
        var query: JourneyTimeQuery?
        var meetings: [String: Meeting] = [:]
    }

    /// (beside the main thread; a friend's trains are not joined by a via)
    @concurrent func plan(_ engine: JourneyEngine, now: Date = AppClock.now) async throws -> Outcome {
        let planner = engine.planner(linked: linkedStart != nil), via = friend == nil ? via : nil
        func request(_ q: JourneyTimeQuery) -> Kante_V1_PlanRequest {
            var request = JourneyPlanning.request(
                from: from.coordinate,
                fromStation: linkedStart ?? (friend == nil && wanted == nil ? from.publicStart(to: to) : nil),
                to: to.coordinate,
                toKanteID: to.kanteID,
                at: q.date,
                arriveBy: q.arriveBy,
                options: options,
                via: via, linked: linkedStart != nil
            )
            if wanted == nil || q.windowS != nil {
                request.choose = preferences
                request.choose.windowS = q.windowS ?? 0
                request.choose.strictWalk = true
            }
            return request
        }
        if let friend {
            // Keep the start as a position through the solo fallback. The transport routes it only to CachedPlan.
            let join = JoinPlanner(plan: engine.plan, walk: engine.walk, trip: engine.cachedTrip,
                                   refresh: engine.cachedRefresh)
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
        return Outcome(result: try await planner.journeys(request(query), lessOutside: lessOutside, wanted: wanted))
    }

    /// "Arrive by" when the friend does, to the whole minute.
    static func joinQuery(_ friend: Journey) -> JourneyTimeQuery {
        JourneyTimeQuery(arriveBy: true, date: Date(timeIntervalSince1970: (Double(friend.arr) / 60).rounded(.up) * 60))
    }

    enum Message {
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
        static var privateData: String {
            String(
                localized: "This trip needs data that is not available on this device. Try choosing two stops in search."
            )
        }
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

    /// The walks whose way was not known are asked for once more: there may be one by now. Without an answer they stay as they are.
    mutating func askGuesses(_ t: JourneyTimeline) {
        for i in t.steps.indices where t.steps[i].isGuess { asked[i] = nil }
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
            // (one that was a guess already is asked for again only now and then, `askGuesses`; to another platform it is estimated anew)
            if t.steps.indices.contains(i), t.steps[i].isWayUnknown, t.steps[i].walks.contains(where: \.approximate) {
                guard routed[i] != asked[i]?.ends else { return }
                t.rewalked(i, nil, speed: speed)
                asked[i] = Self.state(t, i)
                routed[i] = asked[i]?.ends
                return
            }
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
