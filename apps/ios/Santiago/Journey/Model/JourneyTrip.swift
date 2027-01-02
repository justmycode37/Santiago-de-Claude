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
    /// What a place is called: a station, or what stands at a point.
    var reverse: @Sendable (Kante_V1_ReverseRequest) async throws -> Kante_V1_Place
    /// For a trip whose times are known already. The timetable alone is no news.
    var newsOfTrip: (@Sendable (Kante_V1_TripRequest) async throws -> Kante_V1_Trip)?
    /// What its vehicles do now, by a question of the shared rules (`TimelineWire.ask`), whose answer is for them too.
    var refresh: @Sendable (String) async throws -> String

    func liveTrip(_ r: Kante_V1_TripRequest) async throws -> Kante_V1_Trip {
        try await (newsOfTrip ?? trip)(r)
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
    /// The friend's journey to get onto.
    var friend: Journey?

    struct Outcome: Sendable {
        var result: PlanResult?
        /// The time it is for, where that is not the one asked for.
        var query: JourneyTimeQuery?
        var meetings: [String: Meeting] = [:]
    }

    private func request(_ q: JourneyTimeQuery) -> Kante_V1_PlanRequest {
        var request = JourneyPlanning.request(
            from: from.coordinate,
            to: to.coordinate,
            toKanteID: to.kanteID,
            at: q.date,
            arriveBy: q.arriveBy,
            options: options,
            via: friend == nil ? via : nil
        )
        var choice = preferences
        choice.windowS = q.windowS ?? 0
        choice.strictWalk = true
        request.choose = JourneyPlanning.choose(preferences: choice, lessOutside: lessOutside, wanted: wanted)
        return request
    }

    /// (beside the main thread; a friend's trains are not joined by a via)
    @concurrent func plan(_ engine: JourneyEngine, now: Date = AppClock.now) async throws -> Outcome {
        let planner = JourneyPlanner(plan: engine.plan)
        if let friend {
            let join = JoinPlanner(plan: engine.plan, walk: engine.walk, trip: engine.trip,
                                   refresh: engine.refresh)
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
        /// "Bern, Rosengarten is behind you, so it was taken off the trip."
        static func behind(_ names: [String]) -> String {
            let all = names.formatted(.list(type: .and))
            return names.count == 1 ? String(localized: "\(all) is behind you, so it was taken off the trip.") :
                String(localized: "\(all) are behind you, so they were taken off the trip.")
        }
        static var sameEnds: String { String(localized: "Start and destination can't be the same") }
        static var noWay: String { String(localized: "No public transport connection found for this trip.") }
        static var wrong: String { String(localized: "Something went wrong while looking for connections.") }
        static var unavailable: String { String(localized: "Journeys unavailable right now.") }
        static var missingData: String {
            String(
                localized: "This trip needs data that’s missing on this iPhone. Try again after the timetable updates."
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

/// The walks that the rules want another way of: each is asked for once, and again only when it leads elsewhere or there is another time for it.
nonisolated struct WalkWatch: Sendable {
    private var asked: [Int: String] = [:]
    private var guesses: Set<Int> = []

    /// The walks to ask for now.
    mutating func due(_ t: JourneyTimeline) -> [Int] {
        t.steps.indices.filter { i in
            guard let ends = t.steps[i].ends, t.steps[i].due || guesses.contains(i),
                  asked[i] != ends else { return false }
            asked[i] = ends
            guesses.remove(i)
            return true
        }
    }
    /// The walks whose way was not known are asked for once more: there may be one by now. Without an answer they stay as they are.
    mutating func askGuesses(_ t: JourneyTimeline) {
        guesses = Set(t.steps.indices.filter { t.steps[$0].isGuess })
        for i in guesses { asked[i] = nil }
    }
    /// Nobody has answered for walk `i`: it is asked for again next time.
    mutating func failed(_ i: Int) {
        asked[i] = nil
    }
    /// One of them leads elsewhere by now than it was asked for.
    func isBehind(_ t: JourneyTimeline) -> Bool {
        asked.contains { i, ends in t.steps.indices.contains(i) && t.steps[i].due && t.steps[i].ends != ends }
    }
}
