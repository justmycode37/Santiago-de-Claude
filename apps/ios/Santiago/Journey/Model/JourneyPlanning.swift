import CoreLocation
import Foundation

// What the app asks the engine for, and how it takes the answer (`plans` and `more` of apps/web/src/engine-journey.ts): which journeys
// are shown, in which order and which one first is the engine's word (`Choice`), alike for every app. It times everything with
// the traveller's settings; nothing is retimed or filtered here.

/// The device retains protobufs, opaque cursors and task handles. A bridge failure invalidates all its old tickets.
nonisolated struct PlanFlow {
    final class Epoch: Sendable {}
    struct Ticket: Sendable {
        let id: UInt32, remote: Bool, epoch: Epoch
    }
    private var epoch = Epoch()
    private var state: PlanWire.State?
    var cancelWork: (() -> Void)?
    init() {}
    var publicTrip: Bool { state?.publicTrip == true }
    var loadingMore: Bool { state?.phase == .earlier || state?.phase == .later }
    var isLoadingEarlier: Bool { state?.phase == .earlier }

    @discardableResult private mutating func step(
        _ event: PlanWire.Event, ticket: Ticket? = nil, allowed: Bool = false, result: PlanResult? = nil,
        retry: Bool = false,
        results: PlanRows? = nil
    ) -> PlanWire.Reply? {
        if let ticket, ticket.epoch !== epoch { return nil }
        let input = PlanWire.Question(
            allowed: allowed,
            earlier: result?.earlier?.isEmpty == false,
            event: event,
            id: ticket?.id,
            later: result?.later?.isEmpty == false,
            results: results,
            retry: retry,
            state: state
        )
        guard let out = PlanWire.step(input) else {
            cancelWork?()
            cancelWork = nil
            state = nil
            epoch = Epoch()
            return nil
        }
        if out.cancel != nil { cancelWork?() }
        if out.release { cancelWork = nil }
        state = out.state
        return out.accepted ? out : nil
    }

    mutating func begin(retry: Bool, allowed: Bool) -> Ticket? {
        guard let out = step(.begin, allowed: allowed, retry: retry) else { return nil }
        return Ticket(id: out.state.id, remote: out.remote, epoch: epoch)
    }

    mutating func page(earlier: Bool, allowed: Bool) -> Ticket? {
        guard let out = step(earlier ? .earlier : .later, allowed: allowed) else { return nil }
        return Ticket(id: out.state.id, remote: out.remote, epoch: epoch)
    }

    mutating func current(_ ticket: Ticket) -> Bool {
        step(.current, ticket: ticket) != nil
    }

    @discardableResult mutating func finish(_ ticket: Ticket, result: PlanResult?) -> Bool {
        step(result == nil ? .failure : .success, ticket: ticket, result: result) != nil
    }

    mutating func complete(_ ticket: Ticket, _ rows: PlanRows) -> PlanRows.Answer? {
        step(.complete, ticket: ticket, results: rows)?.rows
    }

    mutating func cancel() {
        step(.cancel)
    }
    mutating func restore(_ result: PlanResult, allowed: Bool) {
        step(.restore, allowed: allowed, result: result)
    }
    mutating func refresh(allowed: Bool) -> Bool {
        step(.refresh, allowed: allowed)?.remote == true
    }
}

/// Only identities and times cross the rules door. The output refers back to these same journey objects.
typealias PlanRows = PlanWire.Results

nonisolated extension PlanWire.Results {
    typealias Answer = PlanWire.Reconciled
    func answer() -> Answer? {
        PlanWire.reconcile(self)
    }
}

nonisolated extension PlanWire.Row {
    init(_ j: Journey, dated: Bool = false) {
        self.init(arr: Int(j.arr), cancelled: j.cancelled, day: dated ? SwissTime.date(j.departure) : nil,
                  dep: Int(j.dep), id: j.id, missed: j.alerts.contains { $0.kind == .missedConnection },
                  rides: j.ridesKey, transfers: j.transfers, walk: j.isWalkOnly)
    }
}

nonisolated extension PlanWire.Outcome {
    var result: PlanWire.OutcomeDecision? { PlanWire.outcome(self) }
}

nonisolated extension PlanWire.Replan {
    var effect: PlanWire.ReplanDecision? { PlanWire.replan(self) }
}

nonisolated struct UnsupportedPreferences: Error {}

nonisolated enum JourneyPlanning {
    /// Every part of it is there: a ride without the stop to get on or off, or a leg that is neither ride nor walk, is nothing to travel by.
    static func isWhole(_ j: Kante_V1_Journey) -> Bool {
        !j.legs.isEmpty && j.legs
            .allSatisfy { leg in
                leg.rideLeg.map { $0.hasFrom && $0.hasTo && $0.from.hasQuay && $0.to.hasQuay } ?? (leg.walkLeg != nil)
            }
    }

    static func reconcile(
        _ result: PlanResult, old: [Journey] = [], aliases: [String: String] = [:], keep: Journey? = nil,
        aboard: Bool = false, followWanted: Bool = false, requireLive: Bool = false,
        decide: (PlanRows) -> PlanRows.Answer? = { $0.answer() }
    ) -> (rows: PlanRows.Answer, list: [Journey])? {
        let incoming = result.all
        let query = PlanRows(
            aboard: aboard,
            aliases: aliases,
            arriveBy: result.request.arriveBy,
            best: result.best.id,
            cursors: .init(earlier: result.earlier, later: result.later),
            followWanted: followWanted,
            incoming: incoming.map { .init($0) },
            previous: old.map { .init($0) },
            realtime: result.isRealtime,
            requireLive: requireLive,
            selected: keep.map { .init($0) },
            wanted: result.shared?.id
        )
        guard let rows = decide(query) else { return nil }
        let byID = Dictionary(
            (incoming + [keep].compactMap { $0 }).map { ($0.id, $0) },
            uniquingKeysWith: { a, _ in a }
        )
        return (rows, rows.list.map { byID[$0]! })
    }
}

/// The journeys to choose from, in order of departure, and the one to show first.
nonisolated struct PlanResult: Sendable {
    var list: [Journey]
    var all: [Journey] { list + [walk].compactMap { $0 } }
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
    /// The local engine had live data. Without, the walks may be guessed (docs/shared-trips.md#without-the-map).
    var isRealtime = false
    /// The engine's choice this is, for the pages before and after; nil: put together here (onto a friend's trains).
    var choice: Kante_V1_Choice?

    /// Also clear the copies used by tracking and reminders if the planner lost its grant mid-request.
    mutating func keepPrivate() {
        for index in list.indices { list[index].fromPublicPlan = false }
        best.fromPublicPlan = false
        walk?.fromPublicPlan = false
        shared?.fromPublicPlan = false
    }

    func pageRequest(earlier: Bool, lessOutside: Bool) -> Kante_V1_PlanRequest? {
        let target = PlanWire.Page(direction: earlier ? .earlier : .later, earlier: self.earlier, later: later)
        guard let next = PlanWire.page(target) else { return nil }
        let cursor = next.cursor
        var page = request
        page.page = cursor
        page.choose = JourneyPlanning.choose(preferences: request.choose, lessOutside: lessOutside,
                                             wanted: wanted, shown: choice, page: cursor)
        return page
    }

    var viaLeftOut: Bool { list.contains(where: \.viaLeftOut) || walk?.viaLeftOut == true }
    /// Asked for, and not (or not yet) offered.
    var isSharedMissing: Bool { wanted != nil && shared == nil }
}

nonisolated extension PlanWire.Projected {
    func apply(_ coordinate: CLLocationCoordinate2D) -> Kante_V1_PlaceRef {
        .with { ref in
            if positioned { ref.pos = Kante_V1_Coord(coordinate) }
            if let id { ref.id = id }
            ref.exact = exact
        }
    }
}

nonisolated extension PlanWire.Preferences {
    init(_ c: Kante_V1_Choose) {
        self.init(
            fewerChanges: c.fewerChanges,
            flatter: c.flatter,
            lessWalking: c.lessWalking,
            strictWalk: c.strictWalk,
            windowS: c.windowS
        )
    }
}

nonisolated extension JourneyPlanning {
    static func request(from: CLLocationCoordinate2D, fromStation: String? = nil,
                        to: CLLocationCoordinate2D, toKanteID: String?, at time: Date?,
                        arriveBy: Bool,
                        options: Kante_V1_PlanOptions, via: JourneyVia? = nil,
                        linked: Bool = false) -> Kante_V1_PlanRequest
    {
        let stops = via?.all ?? []
        let intent = PlanWire.Trip(
            arriveBy: arriveBy,
            from: PlanWire.Point(id: fromStation, positioned: true, public: fromStation != nil),
            linked: linked,
            time: time?.kanteSeconds,
            to: PlanWire.Point(id: toKanteID, positioned: true, public: fromStation != nil),
            via: stops.map { PlanWire.Point(
                id: $0.place.kanteID,
                positioned: true,
                public: $0.place.isPublicStation,
                stayS: $0.stayS
            ) }
        )
        guard let recipe = PlanWire.prepare(intent), let start = recipe.from else { return .init() }
        return .with { r in
            r.from = start.apply(from)
            r.to = recipe.to.apply(to)
            r.options = options
            if let time = recipe.time { r.time = time }
            r.arriveBy = recipe.arriveBy
            r.via = zip(recipe.via, stops).map { ref, stop in
                .with { $0.place = ref.apply(stop.place.coordinate); $0.stayS = ref.stayS }
            }
        }
    }

    static func choose(
        preferences: Kante_V1_Choose = .init(),
        lessOutside: Bool,
        wanted: String?,
        shown: Kante_V1_Choice? = nil,
        page: String? = nil
    ) -> Kante_V1_Choose {
        let input = PlanWire.Choice(
            lessOutside: lessOutside,
            page: page,
            preferences: .init(preferences),
            shown: shown != nil,
            wanted: wanted
        )
        guard let choice = PlanWire.choose(input) else { return .init() }
        return .with { c in
            c.windowS = choice.preferences.windowS
            c.lessWalking = choice.preferences.lessWalking
            c.flatter = choice.preferences.flatter
            c.fewerChanges = choice.preferences.fewerChanges
            c.strictWalk = choice.preferences.strictWalk
            c.lessOutside = choice.lessOutside
            if let wanted = choice.wanted { c.wanted.rides = wanted }
            if choice.shown, let shown { c.shown = shown }
        }
    }

    /// The journeys of an answer, and its walk.
    private static func journeys(_ res: Kante_V1_PlanResponse, leftOut: Bool, publicSearch: Bool) -> [Journey] {
        return (res.journeys + (res.hasWalkOnly ? [res.walkOnly] : [])).filter(isWhole).map { api in
            var j = Journey(api)
            j.viaLeftOut = leftOut
            j.fromPublicPlan = publicSearch && !api.legs.contains(where: \.ride.onboard)
            return j
        }
    }

    /// The list as the engine chose it; nil when it offers nothing.
    static func chosen(
        _ res: Kante_V1_PlanResponse,
        request: Kante_V1_PlanRequest,
        wanted: String? = nil,
        leftOut: Bool = false,
        publicSearch: Bool = true
    ) -> PlanResult? {
        let all = journeys(res, leftOut: leftOut, publicSearch: publicSearch && request.stationsOnly && wanted == nil)
        let choice = res.choice
        let byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        func of(_ id: String) -> Journey {
            byID[id]!
        }
        let query = PlanRows(
            arriveBy: request.arriveBy,
            best: choice.best,
            cursors: .init(earlier: res.earlier, later: res.later),
            incoming: all.map { .init($0) },
            offers: choice.offers.map(\.id),
            wanted: choice.hasWanted ? choice.wanted : nil
        )
        guard let rows = query.answer(), let best = rows.best.map(of) else { return nil }
        return PlanResult(
            list: rows.list.map(of),
            walk: rows.walk.map(of),
            best: best,
            earlier: rows.cursors.earlier,
            later: rows.cursors.later,
            shared: rows.shared.map(of),
            wanted: wanted,
            request: request,
            isRealtime: res.realtime,
            choice: choice
        )
    }

    static func pageRows(
        _ answer: (answer: Kante_V1_PlanResponse, leftOut: Bool)?, for old: PlanResult, publicSearch: Bool
    ) -> [Journey] {
        answer.map {
            journeys($0.answer, leftOut: $0.leftOut,
                     publicSearch: publicSearch && old.request.stationsOnly && old.wanted == nil)
        } ?? []
    }

    struct Page: Sendable {
        let result: PlanResult, rows: PlanRows.Answer
        var moved: [String: String] { rows.moved }
    }

    static func adding(
        _ page: Kante_V1_PlanResponse?, fresh: [Journey], earlier: Bool, to old: PlanResult, chosen: Journey?,
        aliases: [String: String] = [:], missing: Bool = false, meta: Kante_V1_Meta? = nil,
        decide: (PlanRows) -> PlanRows.Answer? = { $0.answer() }
    ) -> Page? {
        let query = PlanRows(
            aliases: aliases,
            arriveBy: old.request.arriveBy,
            best: page?.choice.best,
            cursors: .init(earlier: page?.earlier, later: page?.later),
            direction: earlier ? .earlier : .later,
            followWanted: missing,
            incoming: fresh.map { .init($0) },
            offers: page?.hasChoice == true ? page?.choice.offers.map(\.id) : nil,
            previous: old.all.map { .init($0, dated: meta != nil) },
            previousBest: old.best.id,
            previousCursors: .init(earlier: old.earlier, later: old.later),
            previousWanted: old.shared?.id,
            selected: chosen.map { .init($0) },
            shown: old.choice?.offers.map(\.id) ?? [],
            validFrom: meta?.validFrom,
            validTo: meta?.validTo,
            wanted: page?.choice.wanted
        )
        guard let rows = decide(query) else { return nil }
        let byID = Dictionary((old.all + fresh).map { ($0.id, $0) }, uniquingKeysWith: { _, b in b })
        var r = old
        r.list = rows.list.map { byID[$0]! }
        if let id = rows.best { r.best = byID[id]! }
        r.shared = rows.shared.map { byID[$0]! }
        if rows.useIncomingChoice { r.choice = page?.choice }
        (r.earlier, r.later) = (rows.cursors.earlier, rows.cursors.later)
        return Page(result: r, rows: rows)
    }
}

/// Asks the engine for journeys (`plans`, `more`, `ask` of apps/web/src/engine-journey.ts). The calls are handed in, so the
/// tests answer them.
nonisolated struct JourneyPlanner: Sendable {
    var plan: @Sendable (Kante_V1_PlanRequest) async throws -> Kante_V1_PlanResponse
    var publicSearch = true

    private static func review(_ e: KanteError, viaCount: Int = 0) -> PlanWire.ReviewDecision? {
        PlanWire.review(PlanWire.Review(
            error: e.message ?? "",
            outside: e.isOutsideTimetable,
            refused: e.reason == .refused,
            viaCount: viaCount
        ))
    }
    static func viaRefusal(_ e: Error) -> String? {
        guard let error = e as? KanteError else { return nil }
        switch review(error) {
        case .viaAtEnd:
            return String(
                localized: "A via stop is too close to the start or destination. Remove it, or choose one further away."
            )
        case .adjacentVias:
            return String(
                localized: "Two via stops in a row are within walking distance of each other. Keep one of them, with a stay long enough for both."
            )
        default: return nil
        }
    }

    func ask(_ request: Kante_V1_PlanRequest) async throws -> (answer: Kante_V1_PlanResponse, leftOut: Bool)? {
        var query = request
        var omitted = false
        while true {
            try Task.checkCancellation()
            do {
                let answer = try await plan(query)
                try Task.checkCancellation()
                let review = PlanWire.Review(preferences: .init(query.choose), ranked: answer.choice.ranked)
                let effect = PlanWire.review(review)
                guard effect == .accept else { throw UnsupportedPreferences() }
                return (answer, omitted)
            } catch let e as KanteError {
                switch Self.review(e, viaCount: query.via.count) {
                case .omitVia:
                    omitted = true
                    query.via = []
                case .noRoute: return nil
                default: throw e
                }
            }
        }
    }

    func more(_ old: PlanResult, earlier: Bool, chosen: Journey? = nil, lessOutside: Bool)
        async throws -> JourneyPlanning.Page?
    {
        guard let request = old.pageRequest(earlier: earlier, lessOutside: lessOutside) else { return nil }
        let answer = try await ask(request)
        let fresh = JourneyPlanning.pageRows(answer, for: old, publicSearch: publicSearch)
        return JourneyPlanning.adding(answer?.answer, fresh: fresh, earlier: earlier, to: old, chosen: chosen)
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
        return JourneyPlanning.chosen(
            a.answer,
            request: request,
            wanted: wanted,
            leftOut: a.leftOut,
            publicSearch: publicSearch
        )
    }
}
