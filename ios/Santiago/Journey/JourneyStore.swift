import CoreLocation
import Foundation
import Observation

/// The journey planner's state: the journeys the engine offers from `app.origin` to `app.to`, the one the traveller
/// has chosen, and the time they asked for. Other features read `journeys`, `selected` and `journey(id:)`, and call
/// `plan()` after changing the trip's ends (src/engine-journey.ts `plans()`, `more()`; src/app/routing.ts).
@Observable
final class JourneyStore {
    typealias TimeQuery = JourneyTimeQuery

    enum Phase: Equatable {
        /// No trip yet: an end is missing.
        case idle
        case loading
        case loaded
        /// The engine found no route.
        case noRoute
        /// The engine is off or cannot be reached, or has no timetable for that day: the message says so.
        case failed(String)
    }

    // MARK: State

    /// Every journey by public transport, in order of departure.
    private(set) var journeys: [Journey] = []
    /// On foot all the way, when that is near enough (up to about 3.5 km and 50 minutes).
    private(set) var walkOnly: Journey?
    /// The one the engine and the traveller's settings put first.
    private(set) var bestID: String?
    private(set) var selectedID: String?
    /// The journey from on board the vehicle the traveller is on ("Already on board?", Live/OnboardStore.swift): offered beside
    /// the planned ones until the trip changes.
    private(set) var onboardJourney: Journey?
    private(set) var phase: Phase = .idle
    var query = TimeQuery()
    /// A part of the chosen journey the traveller is looking at (its index in `Journey.parts`); the map keeps its
    /// colour and fades the rest. nil: the whole journey.
    var focusedPart: Int?
    /// More journeys before and after these can be asked for.
    private(set) var canEarlier = false
    private(set) var canLater = false
    private(set) var loadingMore = false

    /// The ends the journeys were planned for (the pins of the map, what a share says).
    private(set) var plannedFrom: AppPlace?
    private(set) var plannedTo: AppPlace?
    /// Whether the plan was "arrive by" (what a share records).
    private(set) var plannedArriveBy = false
    /// Counts the plans answered: the journeys on screen are new (what add-ons offer for them is worked out anew).
    private(set) var answers = 0
    /// Another start or end for the plan while an add-on covers part of the trip (Journey/TripAddons.swift).
    private(set) var detour: TripDetour?

    /// The journey the traveller looks at: the chosen one, else the first.
    var selected: Journey? {
        selectedID.flatMap(journey(id:)) ?? bestID.flatMap(journey(id:))
    }

    /// Every journey offered, the walk included, in the order the screen lists them.
    var all: [Journey] { journeys + (walkOnly.map { [$0] } ?? []) }

    func journey(id: String) -> Journey? {
        let id = aliases[id] ?? id
        return journeys.first { $0.id == id } ?? (walkOnly?.id == id ? walkOnly : nil) ?? (onboardJourney?.id == id ? onboardJourney : nil)
    }

    /// Offers the journey from on board a vehicle and chooses it; nil forgets it.
    func showOnboard(_ journey: Journey?) {
        onboardJourney = journey
        if let journey { selectedID = journey.id; focusedPart = nil }
    }

    /// The journey by the rides it makes (an id changes when live times move).
    func journey(ridesKey key: String) -> Journey? {
        key.isEmpty ? nil : journeys.first { $0.ridesKey == key }
    }

    // MARK: Plumbing

    unowned let app: AppModel
    private var task: Task<Void, Never>?
    /// What the last plan was for (the ends and the time): a screen that appears again does not plan again.
    private var planKey: String?
    /// The trip the detour is for.
    private var detourKey: String?
    /// A journey's id changes when its live times move: where a new plan has the same rides, the old id leads to it.
    private var aliases: [String: String] = [:]
    /// Counts the trips planned (a refresh of the times is not a new one): the map fits a new trip.
    private(set) var tripNumber = 0
    private var request: Kante_V1_PlanRequest?
    /// Counts the plans (and clears): an answer for an earlier one is not for the journeys now on screen.
    private var generation = 0
    private var earlierToken: String?
    private var laterToken: String?
    private let shelter: Shelter

    init(app: AppModel, shelter: Shelter = .bundled) {
        self.app = app
        self.shelter = shelter
    }

    // MARK: Choosing

    func select(_ journey: Journey) {
        if selectedID != journey.id { focusedPart = nil }
        selectedID = journey.id
    }
    func select(id: String) { if self.journey(id: id) != nil { selectedID = id } }

    // MARK: Planning

    /// What decides that the journeys are planned again: the two ends, as chosen, and the time.
    private var tripKey: String {
        "\(app.from?.id ?? "here")|\(app.to?.id ?? "")|\(app.origin != nil)|\(query.arriveBy)|\(query.date?.kanteSeconds ?? 0)|\(app.settings.settings.lessOutside)"
    }

    /// Plans where the trip, the time or Less outside have changed since the last plan, or the last one failed.
    func planIfNeeded() {
        if planKey == tripKey, phase != .idle, !isFailed { return }
        plan()
    }

    /// Plans the trip from or to somewhere else, for an add-on that covers the rest; nil: the whole trip again.
    func take(_ detour: TripDetour?) {
        self.detour = detour
        detourKey = tripKey
        plan()
    }

    /// Whether a journey is one of those planned for the detour.
    func isOnDetour(_ journey: Journey) -> Bool {
        detour?.covers(from: plannedFrom, to: plannedTo) == true && all.contains { $0.id == journey.id }
    }

    /// The plan for a detour came to nothing: the whole trip is planned instead, unless journeys for the detour are on screen.
    private func isBackFromDetour(noRoute: Bool) -> Bool {
        guard let detour, noRoute || all.isEmpty || !detour.covers(from: plannedFrom, to: plannedTo) else { return false }
        take(nil)
        return true
    }

    private var isFailed: Bool { if case .failed = phase { return true } else { return false } }

    /// Plans from `app.origin` to `app.to` with the traveller's settings and `query`. The journeys of the last plan
    /// stay on screen until the new answer is in. `keepSelection`: the chosen journey stays chosen, and on screen
    /// where the new answer no longer has it (it has left, say): a plan to refresh the times, not a new trip.
    func plan(keepSelection: Bool = false) {
        task?.cancel()
        generation += 1
        if !keepSelection { tripNumber += 1; onboardJourney = nil }
        if detour != nil, detourKey != tripKey { detour = nil }
        guard let from = app.to == nil ? nil : detour?.from ?? app.origin, let to = detour?.to ?? app.to else {
            clear()
            return
        }
        let keep = keepSelection ? selected : nil
        let q = detour?.leaves(now: Date()).map { TimeQuery(date: $0) } ?? query
        let settings = app.settings.settings
        planKey = tripKey
        phase = .loading
        task = Task { [weak self] in
            await self?.run(from: from, to: to, query: q, lessOutside: settings.lessOutside, options: settings.planOptions, keep: keep)
        }
    }

    /// Plans again and waits for the answer (pull to refresh).
    func refresh() async {
        plan(keepSelection: true)
        await task?.value
    }

    /// Forgets the journeys (the trip has no end).
    func clear() {
        task?.cancel()
        generation += 1
        tripNumber += 1
        onboardJourney = nil
        detour = nil
        journeys = []
        walkOnly = nil
        bestID = nil
        selectedID = nil
        canEarlier = false
        canLater = false
        request = nil
        planKey = nil
        aliases = [:]
        plannedFrom = nil
        plannedTo = nil
        phase = .idle
    }

    private func run(from: AppPlace, to: AppPlace, query: TimeQuery, lessOutside: Bool, options: Kante_V1_PlanOptions, keep: Journey?) async {
        let request = JourneyPlanning.request(from: from.coordinate, to: to.coordinate, toKanteID: to.kanteID, at: query.date,
                                              arriveBy: query.arriveBy, options: options)
        let kante = app.kante
        do {
            async let answer = Self.ask(kante, request)
            async let extra: Kante_V1_PlanResponse? = lessOutside ? ((try? await Self.ask(kante, JourneyPlanning.closerRequest(request))) ?? nil) : nil
            let (a, e) = try await (answer, extra)
            try Task.checkCancellation()
            guard let a, let result = JourneyPlanning.result(answer: a, extra: e, request: request, lessOutside: lessOutside, shelter: shelter) else {
                if isBackFromDetour(noRoute: true) { return }
                finish(nil, request: request, from: from, to: to, keep: nil)
                return
            }
            finish(result, request: request, from: from, to: to, keep: keep)
        } catch is CancellationError {
            return
        } catch {
            if Task.isCancelled { return }
            if isBackFromDetour(noRoute: false) { return }
            phase = .failed(Self.message(error))
        }
    }

    private func finish(_ result: PlanResult?, request: Kante_V1_PlanRequest, from: AppPlace, to: AppPlace, keep: Journey?) {
        plannedFrom = from
        plannedTo = to
        plannedArriveBy = request.arriveBy
        answers += 1
        self.request = request
        guard let result else {
            journeys = []
            walkOnly = nil
            bestID = nil
            selectedID = nil
            canEarlier = false
            canLater = false
            phase = .noRoute
            return
        }
        // the chosen journey stays, even where the engine has no such journey any more (it has left)
        let (all, kept) = JourneyPlanning.keeping(keep, in: result)
        aliases = JourneyPlanning.aliases(old: self.all, known: aliases, new: all + (result.walk.map { [$0] } ?? []))
        journeys = all
        walkOnly = result.walk
        bestID = result.best.id
        earlierToken = result.earlier
        laterToken = result.later
        canEarlier = result.earlier != nil
        canLater = result.later != nil
        selectedID = kept?.id ?? result.best.id
        phase = .loaded
    }

    /// The engine's answer; nil when it found no route (it says no: INVALID_ARGUMENT or NOT_FOUND). Throws when it is
    /// off or down, or has no timetable for the day asked about.
    private static func ask(_ kante: KanteClient, _ request: Kante_V1_PlanRequest) async throws -> Kante_V1_PlanResponse? {
        do {
            return try await kante.plan(request)
        } catch let e as KanteError where e.reason == .refused && e.code != KanteError.outOfRange {
            return nil
        }
    }

    static func message(_ error: Error) -> String {
        if let e = error as? KanteError, e.reason == .refused, e.code == KanteError.outOfRange {
            return "The timetable has no journeys for that day."
        }
        return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    // MARK: Earlier and later

    /// Adds the earlier or later journeys for the same trip (`more()`).
    func loadMore(earlier: Bool) async {
        guard !loadingMore, let request, let token = earlier ? earlierToken : laterToken else { return }
        loadingMore = true
        defer { loadingMore = false }
        let started = generation
        var page = request
        page.page = token
        do {
            let res = try await Self.ask(app.kante, page)
            // a new plan (or none) has come since: this page belongs to the trip before
            guard started == generation else { return }
            var fresh: [Journey] = []
            if let res {
                let seen = Set(journeys.map(\.id))
                fresh = JourneyPlanning.offers(res, arriveBy: request.arriveBy, time: request.hasTime ? request.time : nil).list
                    .filter { !seen.contains($0.id) }
                for i in fresh.indices { fresh[i].outside = OutsideModel.outside(of: fresh[i], shelter: shelter) }
            }
            let keepIDs = [bestID, selectedID].compactMap { $0 }
            // a journey the page makes again under a new id (its times moved): the new one takes its place
            let moved = JourneyPlanning.replacements(in: journeys, by: fresh)
            journeys = JourneyPlanning.merge(journeys, with: fresh, keep: keepIDs, lessOutside: app.settings.settings.lessOutside, shelter: shelter)
            bestID = bestID.map { moved[$0] ?? $0 }
            selectedID = selectedID.map { moved[$0] ?? $0 }
            for (old, new) in moved { aliases[old] = new }
            for (k, v) in aliases { if let new = moved[v] { aliases[k] = new } }
            if bestID.flatMap(journey(id:)) == nil, let key = fresh.first?.ridesKey, let j = journey(ridesKey: key) { bestID = j.id }
            let next = res.flatMap { earlier ? ($0.hasEarlier ? $0.earlier : nil) : ($0.hasLater ? $0.later : nil) }
            if earlier { earlierToken = next; canEarlier = next != nil } else { laterToken = next; canLater = next != nil }
        } catch {
            // the page stays asked for: tapping again tries again
        }
    }

    // MARK: Sharing

    /// The link to the selected journey: the engine keeps it whole and its /s/ page leads to the app.
    func shareURL(for journey: Journey) async throws -> URL {
        guard let from = plannedFrom ?? app.origin, let to = plannedTo ?? app.to else { throw KanteError(reason: .refused, message: "There is no trip to share.") }
        let record = ShareJourney.record(for: journey, from: from, to: to, arriveBy: plannedArriveBy,
                                         options: request?.options ?? app.settings.settings.planOptions)
        let saved = try await app.kante.saveShare(record)
        return ShareJourney.url(id: saved.id)
    }
}
