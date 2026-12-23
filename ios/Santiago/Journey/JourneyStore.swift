import Accessibility
import CoreLocation
import Foundation
import Observation
import UIKit

/// The journey planner's state: the journeys the engine offers from `app.origin` to `app.to`, the one the traveller
/// has chosen, and the time they asked for. Other features read `journeys`, `selected` and `journey(id:)`, and call
/// `plan()` after changing the trip's ends (`startJourney` of src/app/pill.ts, src/app/journey-nav.ts, live-engine.ts).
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

    /// Something to say for a moment.
    struct Notice: Equatable, Identifiable { var id: Int; var text: String }

    /// Getting onto a friend's trains (docs/journeys.md, src/join-trip.ts).
    struct Join {
        var friend: Journey
        /// What to go back to.
        var back: SharedJourney
        /// `back` is the link that was opened.
        var wasShared: Bool
        /// Where both are on the same vehicle, by journey.
        var meetings: [String: Meeting] = [:]
        /// "More ways to meet" is open.
        var all = false
        /// No start is known yet: the traveller picks one.
        var needsStart = false
    }

    // MARK: State

    /// Every journey by public transport, in order of departure.
    var journeys: [Journey] { result?.list ?? [] }
    /// On foot all the way, when that is near enough (up to about 3.5 km and 50 minutes).
    var walkOnly: Journey? { result?.walk }
    /// The one the engine and the traveller's settings put first.
    var bestID: String? { result?.best.id }
    private(set) var selectedID: String?
    /// The journey from on board the vehicle the traveller is on ("Already on board?", Live/OnboardStore.swift): offered beside
    /// the planned ones until the trip changes.
    private(set) var onboardJourney: Journey?
    private(set) var phase: Phase = .idle
    var query = TimeQuery()
    /// A stop on the way, with the time to spend there; `plan()` after changing it.
    var via: JourneyVia?
    /// A part of the chosen journey the traveller is looking at (its index in `Journey.parts`); the map keeps its
    /// colour and fades the rest. nil: the whole journey.
    var focusedPart: Int?
    /// More journeys before and after these can be asked for.
    var canEarlier: Bool { result?.earlier != nil }
    var canLater: Bool { result?.later != nil }
    private(set) var loadingMore = false

    /// The ends the journeys were planned for (the pins of the map, what a share says).
    private(set) var plannedFrom: AppPlace?
    private(set) var plannedTo: AppPlace?
    /// Whether the plan was "arrive by" (what a share records).
    private(set) var plannedArriveBy = false

    /// The journey of the link that was opened, while its trip is the one on show.
    private(set) var shared: SharedJourney?
    /// The link's journey is not offered: its own trip's others are, behind "See available routes".
    private(set) var isSharedMissing = false
    /// Only these, the sender's settings, find the shared journey: walks may be shorter than the reader's.
    private(set) var sharedBySender: Kante_V1_PlanOptions?
    private(set) var join: Join?
    private(set) var notice: Notice?
    /// The journeys kept on the device.
    let saved: SavedJourneyStore
    /// The journey as it was when the app was last left, while its trip cannot be planned.
    private(set) var copy: JourneyCopy?
    /// The standard fare by `Journey.ridesKey`.
    private(set) var fares: [String: FareQuote] = [:]

    /// The journeys as steps, with the times, platforms and walks as they are now, by journey id.
    private(set) var timelines: [String: JourneyTimeline] = [:]
    /// Trips are being asked for right now.
    private(set) var asking = false

    /// The journey the traveller looks at: the chosen one, else the first.
    var selected: Journey? {
        selectedID.flatMap(journey(id:)) ?? bestID.flatMap(journey(id:))
    }
    /// It as steps.
    var timeline: JourneyTimeline? { selected.flatMap { timelines[$0.id] } }

    /// Every journey offered, the walk included, in the order the screen lists them.
    var all: [Journey] { journeys + (walkOnly.map { [$0] } ?? []) }

    func journey(id: String) -> Journey? {
        let id = aliases[id] ?? id
        return journeys.first { $0.id == id } ?? (walkOnly?.id == id ? walkOnly : nil) ?? (onboardJourney?.id == id ? onboardJourney : nil)
    }

    /// Offers the journey from on board a vehicle and chooses it; nil forgets it.
    func showOnboard(_ journey: Journey?) {
        onboardJourney = journey
        guard let journey else { return }
        timelines[journey.id] = JourneyTimeline(journey, destination: app.to?.name ?? "", via: via, extraMin: app.settings.settings.extraChangeMin)
        selectedID = journey.id
        focusedPart = nil
        startLive()
    }

    /// The journey by the rides it makes (an id changes when live times move).
    func journey(ridesKey key: String) -> Journey? {
        key.isEmpty ? nil : journeys.first { $0.ridesKey == key }
    }

    // MARK: Plumbing

    unowned let app: AppModel
    private var result: PlanResult?
    @ObservationIgnored private var task: Task<Void, Never>?
    /// What the last plan was for (the ends and the time): a screen that appears again does not plan again.
    @ObservationIgnored private var planKey: String?
    /// A journey's id changes when its live times move: where a new plan has the same rides, the old id leads to it.
    private var aliases: [String: String] = [:]
    /// Counts the trips planned (a refresh of the times is not a new one): the map fits a new trip.
    private(set) var tripNumber = 0
    /// Counts the plans (and clears): an answer for an earlier one is not for the journeys now on screen.
    @ObservationIgnored private var generation = 0
    /// A saved journey being opened: found again, it is opened; else its trip is shown.
    @ObservationIgnored private var restoring: SharedJourney?
    /// The trip `shared` and `join` belong to.
    @ObservationIgnored private var linkKey: String?
    @ObservationIgnored private var liveTask: Task<Void, Never>?
    @ObservationIgnored private var liveID: String?
    @ObservationIgnored private var news: LiveNews?
    @ObservationIgnored private var walks: WalkWatch?
    @ObservationIgnored private var links: [SharedJourney: (url: URL, until: Date)] = [:]
    @ObservationIgnored private let shelter: Shelter
    @ObservationIgnored private let engine: JourneyEngine
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let fetch: @Sendable (URLRequest) async throws -> Data?

    init(app: AppModel, shelter: Shelter = .bundled, engine: JourneyEngine? = nil, defaults: UserDefaults = .standard, now: @escaping () -> Date = { Date() },
         fetch: @escaping @Sendable (URLRequest) async throws -> Data? = JourneyStore.fetch) {
        self.app = app
        self.shelter = shelter
        self.engine = engine ?? JourneyEngine(app.kante)
        self.defaults = defaults
        self.now = now
        self.fetch = fetch
        saved = SavedJourneyStore(defaults: defaults)
    }

    private func say(_ text: String) { notice = Notice(id: (notice?.id ?? 0) + 1, text: text) }
    func noticeShown() { notice = nil }

    // MARK: Choosing

    func select(_ journey: Journey) {
        if selectedID != journey.id { focusedPart = nil }
        selectedID = journey.id
        startLive()
    }
    func select(id: String) { if let j = journey(id: id) { selectedID = j.id; startLive() } }

    // MARK: Planning

    /// The trip: its two ends as chosen, the via and the time.
    private var tripKey: String {
        "\(app.from?.id ?? "here")|\(app.to?.id ?? "")|\(app.origin != nil)|\(query.arriveBy)|\(query.date?.kanteSeconds ?? 0)|\(via.map { "\($0.place.title),\($0.place.latitude),\($0.place.longitude),\($0.stayS)" } ?? "")"
    }
    /// What decides that the journeys are planned again.
    private var wantedKey: String { "\(tripKey)|\(app.settings.settings.lessOutside)" }

    /// Plans where the trip, the time or Less outside have changed since the last plan, or the last one failed.
    func planIfNeeded() {
        if planKey == wantedKey, phase != .idle, !isFailed { return }
        plan()
    }

    private var isFailed: Bool { if case .failed = phase { return true } else { return false } }

    /// Plans from `app.origin` to `app.to` with the traveller's settings and `query`. The journeys of the last plan
    /// stay on screen until the new answer is in. `keepSelection`: the chosen journey stays chosen, and on screen
    /// where the new answer no longer has it (it has left, say): a plan to refresh the times, not a new trip.
    func plan(keepSelection: Bool = false) {
        task?.cancel()
        generation += 1
        if !keepSelection { tripNumber += 1; onboardJourney = nil }
        // (another trip than the link's, or the friend's)
        if linkKey != tripKey, linkKey != nil { forgetLink() }
        if let j = join, j.needsStart {
            if app.to?.id != j.back.to.place.id { forgetLink() } else if app.from == nil {
                // (joining waits for the start the traveller picks, wherever they are)
                show(nil)
                phase = .idle
                return
            } else { linkKey = tripKey }
        }
        guard let from = app.origin, let to = app.to else {
            clear()
            return
        }
        let settings = app.settings.settings, start = JourneyEnd(from), end = JourneyEnd(to)
        planKey = wantedKey
        if app.from != nil, start.isSame(as: end) {
            show(nil)
            phase = .failed(JourneyTrip.Message.sameEnds)
            return
        }
        join?.needsStart = false
        let keep = keepSelection ? selected : nil
        if result == nil || plannedTo?.name != to.name { copy = JourneyCopy(data: defaults.data(forKey: JourneyCopy.key), to: to.name, now: now()) }
        let trip = JourneyTrip(from: start, to: end, query: query, via: join == nil ? via : nil, options: settings.planOptions, lessOutside: settings.lessOutside,
                               wanted: restoring ?? shared, friend: join?.friend)
        phase = .loading
        task = Task { [weak self] in await self?.run(trip, from: from, to: to, keep: keep, extraMin: settings.extraChangeMin) }
    }

    /// Plans again and waits for the answer (pull to refresh).
    func refresh() async {
        plan(keepSelection: true)
        await task?.value
    }
    /// Waits for the plan under way.
    func settled() async { await task?.value }

    private func forgetLink() {
        (shared, sharedBySender, isSharedMissing, join, restoring, linkKey) = (nil, nil, false, nil, nil, nil)
    }

    /// Forgets the journeys (the trip has no end).
    func clear() {
        task?.cancel()
        generation += 1
        tripNumber += 1
        onboardJourney = nil
        show(nil)
        planKey = nil
        aliases = [:]
        plannedFrom = nil
        plannedTo = nil
        copy = nil
        forgetLink()
        phase = .idle
    }

    private func run(_ trip: JourneyTrip, from: AppPlace, to: AppPlace, keep: Journey?, extraMin: Int) async {
        let started = generation
        do {
            let out = try await trip.plan(engine, shelter: shelter, now: now())
            try Task.checkCancellation()
            let known = out.result.map { $0.list + ($0.walk.map { [$0] } ?? []) } ?? []
            let (list, kept) = out.result.map { JourneyPlanning.keeping(keep, in: $0) } ?? ([], nil)
            let shown = list + known.filter { j in !list.contains { $0.id == j.id } }
            let lines = await Self.timelines(shown, to: to.name, via: trip.friend == nil && !out.noVia ? trip.via : nil, extraMin: extraMin)
            guard started == generation, !Task.isCancelled else { return }
            (plannedFrom, plannedTo) = (from, to)
            guard var r = out.result else {
                show(nil)
                let meta = await engine.ready()
                guard started == generation else { return }
                let asked = query.date ?? now(), day = SwissTime.date(asked)
                let outside = meta.map { (!$0.validTo.isEmpty && day > $0.validTo) || (!$0.validFrom.isEmpty && day < $0.validFrom) } ?? false
                phase = outside ? .failed(JourneyListModel.notCovered(asked: asked, validFrom: meta!.validFrom, validTo: meta!.validTo, now: now())) : .noRoute
                if restoring != nil { forgetLink() }
                return
            }
            // the chosen journey stays, even where the engine has no such journey any more (it has left)
            r.list = list
            aliases = JourneyPlanning.aliases(old: all, known: aliases, new: shown)
            if let q = out.query, q != query { query = q }
            planKey = wantedKey
            if linkKey != nil { linkKey = tripKey }
            plannedArriveBy = r.request.arriveBy
            join?.meetings = out.meetings
            sharedBySender = out.bySender ? trip.wanted?.options : nil
            isSharedMissing = shared != nil && r.shared == nil
            copy = nil
            show(r, timelines: lines, selected: kept?.id ?? r.best.id)
            phase = .loaded
            opened(r, trip: trip, viaDropped: out.noVia, isRefresh: keep != nil)
        } catch is CancellationError {
            return
        } catch {
            if Task.isCancelled || started != generation { return }
            let text = await failure(error)
            if started == generation { phase = .failed(text) }
        }
    }

    /// What a new answer says, and where it leads: the journey of a link or a saved one is opened.
    private func opened(_ r: PlanResult, trip: JourneyTrip, viaDropped: Bool, isRefresh: Bool) {
        if viaDropped { say(JourneyTrip.Message.noVia) } else if r.viaLeftOut, let via = trip.via { say(JourneyTrip.Message.viaLeftOut(via.place.title)) }
        if trip.friend != nil, join?.meetings.isEmpty == true { say(SharedJourney.Message.noMeeting) }
        let saved = restoring != nil
        restoring = nil
        guard !isRefresh, trip.wanted != nil else { return }
        if let found = r.shared { app.path = [.journeys, .journeyDetail(found.id)] } else if saved { say(SharedJourney.Message.gone) }
    }

    private func show(_ r: PlanResult?, timelines: [String: JourneyTimeline] = [:], selected: String? = nil) {
        result = r
        self.timelines = timelines
        if let o = onboardJourney, r != nil { self.timelines[o.id] = JourneyTimeline(o, destination: plannedTo?.name ?? "", via: via, extraMin: app.settings.settings.extraChangeMin) }
        selectedID = selected
        r == nil ? stopLive() : startLive()
    }

    private nonisolated static func timelines(_ js: [Journey], to: String, via: JourneyVia?, extraMin: Int) async -> [String: JourneyTimeline] {
        Dictionary(js.map { ($0.id, JourneyTimeline($0, destination: to, via: $0.viaLeftOut ? nil : via, extraMin: extraMin)) }, uniquingKeysWith: { a, _ in a })
    }

    private func failure(_ error: Error) async -> String {
        guard let e = error as? KanteError else { return JourneyTrip.Message.wrong }
        guard e.isOutsideTimetable else { return e.errorDescription ?? JourneyTrip.Message.wrong }
        let meta = await engine.ready()
        return JourneyListModel.notCovered(asked: query.date ?? now(), validFrom: meta?.validFrom ?? "", validTo: meta?.validTo ?? "", now: now())
    }

    /// "Leave now" planned again when the app comes back and every departure on the list has left meanwhile.
    func returned() async {
        guard isListGone else { return }
        // (where the traveller was when it was locked is not where they leave from now: without a new position the list stays)
        if app.from == nil {
            for _ in 0..<20 where !isHereNow { try? await Task.sleep(for: .milliseconds(500)) }
            guard isHereNow, isListGone else { return }
        }
        plan()
    }
    private var isHereNow: Bool { app.location.location.map { now().timeIntervalSince($0.timestamp) < 90 } ?? false }
    private var isListGone: Bool {
        let detail = app.path.contains { route in switch route { case .journeyDetail, .tracking: return true; default: return false } }
        return phase == .loaded && query.isNow && shared == nil && sharedBySender == nil && join == nil && onboardJourney == nil && !detail
            && selected?.isWalkOnly != true && JourneyListModel.isGone(journeys.compactMap { timelines[$0.id] }, now: now())
    }

    // MARK: Earlier and later

    /// Adds the earlier or later journeys for the same trip (`more()`).
    func loadMore(earlier: Bool) async {
        guard !loadingMore, let old = result, earlier ? canEarlier : canLater else { return }
        loadingMore = true
        defer { loadingMore = false }
        let started = generation, settings = app.settings.settings
        do {
            let planner = JourneyPlanner(plan: engine.plan, shelter: shelter)
            guard let (r, moved) = try await planner.more(old, earlier: earlier, chosen: selected, lessOutside: settings.lessOutside) else { return }
            let lines = await Self.timelines(r.list.filter { timelines[$0.id] == nil }, to: plannedTo?.name ?? "", via: via, extraMin: settings.extraChangeMin)
            // a new plan (or none) has come since: this page belongs to the trip before
            guard started == generation else { return }
            result = r
            timelines.merge(lines) { a, _ in a }
            selectedID = selectedID.map { moved[$0] ?? $0 }
            for (old, new) in moved { aliases[old] = new }
            for (k, v) in aliases { if let new = moved[v] { aliases[k] = new } }
            if shared != nil, isSharedMissing, let found = r.shared { isSharedMissing = false; selectedID = found.id }
            startLive()
        } catch {
            // the page stays asked for: tapping again tries again
            if started == generation { say(JourneyTrip.Message.pageFailed(earlier: earlier)) }
        }
    }

    /// "No later journeys: the timetable ends on …", where that is why there are none.
    var timetableEnd: String? {
        guard !canLater, join == nil, let last = journeys.last, let meta = engine.known() else { return nil }
        return JourneyListModel.timetableEnd(last: last.departure, validTo: meta.validTo, now: now())
    }

    // MARK: Live times

    /// Set where the live times on show are old.
    func stale(offline: Bool) -> String? { timeline?.stale(now: now(), offline: offline, asking: asking) }

    /// Asks for the trips of the journey on show every half a minute while the sheet shows journeys.
    private func startLive() {
        guard let j = selected, let t = timelines[j.id] else { return stopLive() }
        if liveID == j.id, liveTask != nil { return }
        stopLive()
        liveID = j.id
        news = LiveNews(t.rides)
        walks = WalkWatch(t)
        liveTask = Task { [weak self] in
            while !Task.isCancelled {
                if self?.isOnShow == true { await self?.poll() }
                try? await Task.sleep(for: .seconds(JourneyTimeline.pollS))
            }
        }
    }
    private func stopLive() {
        liveTask?.cancel()
        (liveTask, liveID, news, walks, asking) = (nil, nil, nil, nil, false)
    }
    private var isOnShow: Bool {
        UIApplication.shared.applicationState == .active && app.path.contains { route in
            switch route { case .journeys, .journeyDetail, .tracking: return true; default: return false }
        }
    }

    /// Asks once for the trips of the journey on show, puts them on it, and routes the walks again that they move.
    func poll() async {
        guard !asking, let id = liveID, let t = timelines[id] else { return }
        let asks = t.toAsk(now: now().timeIntervalSince1970)
        guard !asks.isEmpty else { return }
        asking = true
        let engine = engine
        let answers = await withTaskGroup(of: (JourneyTimeline.LiveAsk, Kante_V1_Trip?).self) { group in
            for a in asks { group.addTask { (a, try? await engine.trip(.with { $0.id = a.trip; $0.date = a.date })) } }
            var out: [(JourneyTimeline.LiveAsk, Kante_V1_Trip?)] = []
            for await x in group { out.append(x) }
            return out
        }
        // (another journey is on show by now, and has its own round)
        guard id == liveID, var t = timelines[id] else { return }
        asking = false
        let at = now()
        for (a, trip) in answers {
            if let trip { t.apply(trip, ride: a.ride, leg: a.leg, at: at) } else { t.noteFailure(ride: a.ride, leg: a.leg) }
        }
        _ = t.requay()
        t.applyLiveTimes(now: at.timeIntervalSince1970)
        timelines[id] = t
        if let said = news?.changes(t.rides, now: at), !said.isEmpty { AccessibilityNotification.Announcement(said.joined(separator: " ")).post() }
        await reroute(id)
        if let t = timelines[id], id == liveID { saved.extend(t.toKeep(shown(t), bySender: sharedBySender != nil), now: now()) }
    }

    /// Routes the walks again whose platforms or time have changed.
    private func reroute(_ id: String) async {
        guard let t = timelines[id], let due = walks?.due(t), !due.isEmpty else { return }
        let options = result?.request.options ?? app.settings.settings.planOptions, engine = engine
        let answers = await withTaskGroup(of: (Int, Kante_V1_Walk?).self) { group in
            for i in due { if let r = t.walkRequest(i, options: options) { group.addTask { (i, try? await engine.walk(r)) } } }
            var out: [(Int, Kante_V1_Walk?)] = []
            for await x in group { out.append(x) }
            return out
        }
        guard id == liveID, var t = timelines[id] else { return }
        for (i, w) in answers { walks?.answered(i, w, in: &t, speed: Double(options.walkSpeed)) }
        t.applyLiveTimes(now: now().timeIntervalSince1970)
        timelines[id] = t
    }

    /// Keeps the journey on show for when there is no signal on coming back; called as the app goes away.
    func keepCopy() {
        guard phase == .loaded, let t = timeline, let data = JourneyCopy(t, now: now())?.data else { return }
        defaults.set(data, forKey: JourneyCopy.key)
    }

    // MARK: Links and saved journeys

    /// Opens a link to a shared journey; false where it is none.
    @discardableResult
    func open(link url: URL) async -> Bool {
        guard SharedJourney.isLink(url) else { return false }
        guard let id = SharedJourney.shareID(url) else {
            if let s = SharedJourney(link: url) { open(shared: s) } else { say(SharedJourney.Message.unreadable) }
            return true
        }
        clear()
        let started = generation
        app.path = [.journeys]
        phase = .loading
        do {
            let record = try await engine.share(.with { $0.id = id })
            guard started == generation else { return true }
            if let s = SharedJourney(record: record) { open(shared: s) } else { phase = .idle; say(SharedJourney.Message.unreadable) }
        } catch {
            if started == generation { phase = .idle; say(SharedJourney.Message.loading(error)) }
        }
        return true
    }

    private func open(shared s: SharedJourney) {
        let s = s.namedForAll()
        forgetLink()
        trip(s)
        shared = s
        linkKey = tripKey
        app.path = [.journeys]
        plan()
    }

    /// Opens a saved journey: its exact rides, or the others of its trip where they are not offered any more.
    func open(saved e: SavedJourney) {
        forgetLink()
        trip(e.j)
        restoring = e.j
        // (exactly its rides: no other bus to the same train)
        restoring?.core = nil
        restoring?.rides = SharedJourney.ridesKey(e.j.rides)
        linkKey = tripKey
        app.path = [.journeys]
        plan()
    }

    private func trip(_ s: SharedJourney) {
        (app.from, app.to, via, query) = (s.from.place, s.to.place, s.via, s.query())
    }

    /// The journey on show, to be found again.
    private func shown(_ t: JourneyTimeline) -> SharedJourney {
        t.shown(from: plannedFrom.map(JourneyEnd.init) ?? JourneyEnd(title: JourneyEnd.mapCentre, at: app.here), to: plannedTo.map(JourneyEnd.init) ?? JourneyEnd(title: t.destination, at: app.here),
                arriveBy: plannedArriveBy, options: sharedBySender ?? result?.request.options ?? app.settings.settings.planOptions)
    }

    /// The journey on show as it is saved; nil on foot, and once it is long over.
    var draft: SavedJourneyDraft? {
        guard phase == .loaded, let t = timeline, !t.rides.isEmpty else { return nil }
        let d = t.toKeep(shown(t), bySender: sharedBySender != nil)
        return SavedJourneyLog.isOver(arr: d.arr, now: now()) ? nil : d
    }
    var isSaved: Bool { draft.map { saved.find($0, now: now()) != nil } ?? false }
    /// Saves the journey on show, or removes it.
    func toggleSaved() { if let d = draft, let text = saved.toggle(d, now: now()) { say(text) } }

    // MARK: Joining a friend's trip

    /// A friend's journey can be joined while it is under way or to come, and does not go by a via.
    var canJoin: Bool {
        guard phase == .loaded, join == nil, via == nil, let t = timeline, !t.rides.isEmpty else { return false }
        return now().timeIntervalSince1970 < t.end
    }

    /// Plans again from where the traveller is (or a start they pick) onto the rides of the journey on show.
    func joinTrip() {
        guard canJoin, let t = timeline else { return }
        let back = shared ?? shown(t), wasShared = shared != nil
        let here = app.location.location.map { OutsideModel.distanceM($0.coordinate, back.from.coordinate) > 500 } ?? false
        forgetLink()
        join = Join(friend: t.journey, back: back, wasShared: wasShared, needsStart: !here)
        (app.from, app.to, query) = (nil, back.to.place, JourneyTrip.joinQuery(t.journey))
        app.path = [.journeys]
        if here { linkKey = tripKey }
        plan()
    }

    /// Back to the journey that was to be joined.
    func leaveJoin() {
        guard let j = join else { return }
        if j.wasShared { return open(shared: j.back) }
        forgetLink()
        trip(j.back)
        if j.back.from.isSenders { app.from = nil }
        restoring = j.back
        linkKey = tripKey
        app.path = [.journeys]
        plan()
    }
    func showAllMeetings() { join?.all = true }

    // MARK: Sharing and the fare

    /// The link to a journey and the text that goes with it: from the stop it boards at where it starts where the traveller is. Kept by the engine and
    /// short, else the link that holds the whole journey.
    func share(_ journey: Journey) async -> (url: URL, text: String)? {
        guard let t = timelines[journey.id] else { return nil }
        let s = t.forAll(shown(t)), text = s.shareText(now: now())
        if let kept = links[s], kept.until > now() { return (kept.url, text) }
        guard let link = await s.shareLink(save: engine.saveShare, engine: KanteClient.defaultURL) else { return nil }
        // (a long link is tried again for a short one soon)
        links[s] = (link.url, link.short ? .distantFuture : now().addingTimeInterval(60))
        return (link.url, text)
    }

    /// Asks for the standard fare of a journey, once: `fares` has it where it is certain.
    func loadFare(_ journey: Journey) async {
        let key = journey.ridesKey
        guard !key.isEmpty, fares[key] == nil, let fare = await FareQuote.ask(journey, fetch: fetch) else { return }
        fares[key] = fare
    }

    nonisolated static let fetch: @Sendable (URLRequest) async throws -> Data? = { request in
        let (data, response) = try await URLSession.shared.data(for: request)
        return (response as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } == true ? data : nil
    }
}

extension JourneyEngine {
    init(_ kante: KanteClient) {
        self.init(known: { kante.knownMeta }, ready: { await kante.ready() }, plan: { try await kante.plan($0) }, walk: { try await kante.planWalk($0) },
                  trip: { try await kante.trip($0) }, saveShare: { try await kante.saveShare($0) }, share: { try await kante.share($0) })
    }
}
