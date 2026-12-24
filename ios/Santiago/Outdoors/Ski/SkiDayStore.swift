import Foundation
import Observation

/// "Ski day" (src/extensions/ski/day-sheet.ts): from where you start, which valley station of an area to go to, when to leave, which lifts are
/// open, and the last way home.
@Observable
final class SkiDayStore {
    // MARK: What is asked

    /// The area looked at; nil: the list of them.
    private(set) var area: SportAreaInfo?
    /// What is typed in the list's search field.
    var query = ""
    /// Where from; nil: where you are.
    private(set) var start: SportTripPlace?
    /// A start is being typed: no new position changes the plan meanwhile.
    var isTypingStart = false
    /// At the lift by.
    private(set) var by: Date

    // MARK: The answer

    enum Phase: Equatable {
        case idle, comparing
        /// Why there is no plan; `canLeaveNow`: "Plan from now" may find one.
        case said(String, canLeaveNow: Bool = false)
        case planned
    }
    private(set) var phase = Phase.idle

    struct Plan {
        var area: SportArea
        var from: SportTripPlace
        var by: Date
        /// Planned from now, to be there first.
        var soonest: Bool
        var choices: [SkiDay.Choice]
        /// "Not every station could be compared."
        var isPartial: Bool
    }
    private(set) var plan: Plan?
    /// Another station than the best one, tapped.
    private var picked: Int?

    /// The last way home, by the lift of the station it starts from.
    enum Home {
        case looking, failed
        /// It leaves after you are at the lift.
        case last(Journey)
        /// "You can walk home."
        case walk
        /// "None found that evening."
        case noneFound
    }
    private var homes: [Int: Home] = [:]

    /// What is known of the area's lifts.
    enum Lifts: Equatable {
        /// "Check which lifts are open": nothing is asked before that is tapped.
        case ask
        case looking, unknown
        /// Those that ran before today say nothing of today.
        case notYet(source: String)
        case known(open: [String], closed: [String], isThatDay: Bool, source: String)
    }

    /// The last connection home on the evening of a day, and the way on foot, where that is near enough.
    typealias LastHome = (last: Journey?, walk: Journey?)

    private let store: SportStore
    let liftStates: LiftStates
    private let you: () -> SportPoint?
    private let locate: () async -> Void
    private let stops: () async -> (@Sendable (SportPoint) -> SkiDay.Stop?)
    private let journeys: (_ from: SportTripPlace, _ to: SportTripPlace, _ q: JourneyTimeQuery) async throws -> SportPlans?
    private let lastHome: (_ from: SportTripPlace, _ to: SportTripPlace, _ day: Date) async throws -> LastHome
    private let maxWalkMin: () -> Int
    private let isOnline: () -> Bool
    private let now: () -> Date
    @ObservationIgnored private var comparing: Task<Void, Never>?
    /// There was no position to start from: the next one is taken.
    @ObservationIgnored private var isLost = false

    /// - Parameters:
    ///   - you: where you are, or were not long ago
    ///   - locate: returns once your position is known, or none is coming
    ///   - stops: the nearest stop of a place, by the stops of the timetable; its answer is nil where those are not known
    ///   - journeys: nil: none is found; throws what the engine's failure was
    init(store: SportStore, lifts: LiftStates, you: @escaping () -> SportPoint?, locate: @escaping () async -> Void, stops: @escaping () async -> (@Sendable (SportPoint) -> SkiDay.Stop?),
         journeys: @escaping (SportTripPlace, SportTripPlace, JourneyTimeQuery) async throws -> SportPlans?, lastHome: @escaping (SportTripPlace, SportTripPlace, Date) async throws -> LastHome,
         maxWalkMin: @escaping () -> Int, isOnline: @escaping () -> Bool = { true }, now: @escaping () -> Date = { AppClock.now }) {
        (self.store, liftStates, self.you, self.locate, self.stops, self.journeys, self.lastHome) = (store, lifts, you, locate, stops, journeys, lastHome)
        (self.maxWalkMin, self.isOnline, self.now) = (maxWalkMin, isOnline, now)
        by = SkiDay.usualTime(now: now())
    }

    // MARK: Asking

    /// The areas to choose from, the nearest to the start, to you or to the middle of the map first.
    func areas(mapCentre: SportPoint) -> [(area: SportAreaInfo, km: Double)] { SkiDay.areas(store.areas, named: query, near: start?.point ?? you() ?? mapCentre) }

    /// Opened from the search: the start picked there is the one here.
    func open(from: SportTripPlace?) {
        close()
        (start, query) = (from, "")
    }

    /// Back to the list.
    func close() {
        comparing?.cancel()
        (area, plan, phase, isLost, isTypingStart) = (nil, nil, .idle, false, false)
    }

    func show(_ a: SportAreaInfo) {
        area = a
        // (a day that is over by now)
        if SwissTime.date(by) < SwissTime.date(now()) { by = SkiDay.usualTime(now: now()) }
        compare()
    }

    func setStart(_ p: SportTripPlace?) {
        (start, isTypingStart) = (p, false)
        compare()
    }

    func setBy(_ t: Date) {
        by = SportTrip.downMinute(t)
        compare()
    }

    /// A fix came: the plan that had no start is made.
    func located() {
        if isLost, start == nil, !isTypingStart, area != nil, you() != nil { compare() }
    }

    /// The app is back in front: what could not be looked up is asked for again, and yesterday's lifts go.
    func returned() {
        guard let plan else { return }
        homes = homes.filter { if case .failed = $0.value { false } else { true } }
        lookUpHome()
        Task { await liftStates.status(of: plan.area) }
    }

    /// Compares the valley stations. `soonest`: from now, whenever that gets there ("Plan from now").
    func compare(soonest: Bool = false) {
        comparing?.cancel()
        guard let area else { return }
        (plan, picked, homes, phase, isLost) = (nil, nil, [:], .comparing, false)
        comparing = Task { [weak self] in await self?.compare(area, soonest: soonest) }
    }

    private func compare(_ info: SportAreaInfo, soonest: Bool) async {
        async let loading = store.load(info.id)
        async let near = stops()
        if start == nil { await locate() }
        let (area, stopAt) = await (loading, near)
        if Task.isCancelled { return }
        guard let area else { return phase = .said(String(localized: "The ski area could not be loaded. Check your connection.")) }
        let stations = await Self.valleys(area, stopAt)
        if Task.isCancelled { return }
        if stations.isEmpty { return phase = .said(String(localized: "No valley station is known here.")) }
        guard let from = start ?? you().map({ SportTripPlace(title: JourneyEnd.yourLocation, point: $0) }) else {
            isLost = true
            return phase = .said(String(localized: "Enter where you start from."))
        }
        let now = now(), by = soonest ? SkiDay.dayAfter(now) : by, isToday = SwissTime.date(by) == SwissTime.date(now)
        let asking = Task { [liftStates] in await liftStates.ready([area]) }
        let answers = by > now ? await ask(stations, area, from: from, by: by, soonest: soonest, now: now) : []
        await asking.value
        if Task.isCancelled { return }
        let found = answers.compactMap { try? $0.get() }, errors = answers.compactMap { if case .failure(let e) = $0 { e } else { nil } }
        let handy = found.filter { !$0.isFar }, choices = handy.isEmpty ? found : handy
        guard !choices.isEmpty else { return phase = said(errors, soonest: soonest, isToday: isToday) }
        plan = Plan(area: area, from: from, by: by, soonest: soonest, choices: choices, isPartial: !errors.isEmpty)
        phase = .planned
    }

    @concurrent
    private static func valleys(_ area: SportArea, _ stopAt: @Sendable (SportPoint) -> SkiDay.Stop?) async -> [SkiDay.Valley] { SkiDay.valleys(area, stopAt: stopAt) }

    /// The journeys to all stations at once, in the stations' order.
    private func ask(_ stations: [SkiDay.Valley], _ area: SportArea, from: SportTripPlace, by: Date, soonest: Bool, now: Date) async -> [Result<SkiDay.Choice?, any Error>] {
        let q = soonest ? JourneyTimeQuery.picked(arriveBy: false, now) : JourneyTimeQuery(arriveBy: true, date: by)
        let earliest = max(now, SkiDay.morning(of: soonest ? now : by)).timeIntervalSince1970, asks = stations.map { v in
            Task { [journeys, maxWalkMin] () throws -> SkiDay.Choice? in
                guard let o = try await journeys(from, Self.place(v, area), q) else { return nil }
                let longest = Double(maxWalkMin() * 60)
                let walkS = o.walk.map { Double($0.durationS) }.flatMap { o.journeys.isEmpty || $0 <= longest ? $0 : nil }
                let trip = SkiDay.pick(o.journeys.filter { !$0.cancelled && !$0.missedConnection }, walkS: walkS, from: earliest, by: by.timeIntervalSince1970, soonest: soonest)
                return trip.map { SkiDay.Choice(valley: v, trip: $0, isFar: $0.journey == nil && $0.arr - $0.dep > longest) }
            }
        }
        return await withTaskCancellationHandler {
            var out: [Result<SkiDay.Choice?, any Error>] = []
            for a in asks { out.append(await a.result) }
            return out
        } onCancel: { asks.forEach { $0.cancel() } }
    }

    private func said(_ errors: [any Error], soonest: Bool, isToday: Bool) -> Phase {
        let failures = errors.compactMap { $0 as? KanteError }
        if failures.contains(where: \.isOutsideTimetable) { return .said(String(localized: "There is no timetable for that day yet.")) }
        switch failures.first?.reason {
        case .down: return .said(isOnline() ? JourneyTrip.Message.unavailable : JourneyTrip.Message.offline)
        case .off: return .said(JourneyTrip.Message.unavailable)
        case .refused, nil: break
        }
        return soonest ? .said(String(localized: "No way there by public transport today.")) : .said(String(localized: "You cannot be there by then. Try a later time."), canLeaveNow: isToday)
    }

    // MARK: Which station

    /// Best first, those whose lift is closed last.
    var ranked: [SkiDay.Choice] {
        guard let plan else { return [] }
        return [false, true].flatMap { shut in SkiDay.ranked(plan.choices.filter { (closedSince($0) != nil) == shut }, soonest: plan.soonest) }
    }
    /// The one on the card.
    var shown: SkiDay.Choice? { ranked.first { $0.id == picked } ?? ranked.first }

    func pick(_ c: SkiDay.Choice) { picked = c.id }

    /// "Closed as of 09:10.": its lift is closed today, and none beside it is known to be open.
    func closedSince(_ c: SkiDay.Choice) -> Date? {
        guard let plan, SwissTime.date(plan.by) == SwissTime.date(now()), let s = status, SkiDay.isShut(plan.area, c.valley, open: SkiDay.openToday(s, now: now())) else { return nil }
        return s.at[c.valley.lift]
    }

    static func place(_ v: SkiDay.Valley, _ area: SportArea) -> SportTripPlace {
        SportTripPlace(title: v.name.isEmpty ? Sport.ski.liftName(area.lifts[v.lift].kind) : v.name, point: v.at)
    }

    /// When a journey leaves and arrives as the journeys say it (s since 1970), with the walks at both ends.
    func times(_ c: SkiDay.Choice) -> (leave: Double, arrive: Double) { c.trip.journey.map(Self.times) ?? (c.trip.dep, c.trip.arr) }
    static func times(_ j: Journey) -> (leave: Double, arrive: Double) {
        let t = JourneyTimeline(j, destination: "")
        return (t.start, t.end)
    }

    // MARK: Which lifts

    private var status: LiftRadar.Status? { plan.flatMap { liftStates.isAllowed($0.area.id) ? liftStates.known[$0.area.id] : nil } }

    var lifts: Lifts {
        guard let plan else { return .unknown }
        let id = plan.area.id, now = now()
        guard liftStates.isAllowed(id) else { return .ask }
        guard liftStates.answered.contains(id) else { return .looking }
        guard let s = status, s.open.contains(where: { $0 != nil }) else { return .unknown }
        let open = SkiDay.openToday(s, now: now), used = zip(open, s.at).compactMap { $0 == nil ? nil : $1 }
        func source(_ t: Date) -> String { "infosnow via LiftRadar · \(SwissTime.clock(t))" }
        guard let oldest = used.min() else { return .notYet(source: source(s.updated)) }
        func names(_ isOpen: Bool) -> [String] { zip(plan.area.lifts, open).compactMap { l, o in o == isOpen && !l.goesOn ? l.name : nil } }
        return .known(open: names(true), closed: names(false), isThatDay: SwissTime.date(plan.by) == SwissTime.date(now), source: source(oldest))
    }

    /// "Check which lifts are open".
    func checkLifts() {
        guard let plan else { return }
        liftStates.want(plan.area.id)
        Task { await liftStates.status(of: plan.area) }
    }

    // MARK: The way home

    var home: Home { shown.flatMap { homes[$0.id] } ?? .looking }

    /// Looks up the last way home from the station on the card, once each. The card asks for it whenever its station is another one: tapped, or
    /// the best one's lift turned out to be closed.
    func lookUpHome() {
        guard let plan, let c = shown, homes[c.id] == nil else { return }
        homes[c.id] = .looking
        Task { [weak self, lastHome] in
            let home: Home
            do {
                let h = try await lastHome(Self.place(c.valley, plan.area), plan.from, plan.by)
                home = h.last.flatMap { Double($0.dep) > c.trip.arr ? .last($0) : nil } ?? (h.walk != nil ? .walk : .noneFound)
            } catch { home = .failed }
            // (not for a plan made since)
            if let self, let now = self.plan, now.area === plan.area, now.from == plan.from, now.by == plan.by { homes[c.id] = home }
        }
    }

    // MARK: Opening a journey

    /// The very journey on the card, to open as a saved one.
    var journeyThere: SharedJourney? {
        guard let plan, let c = shown else { return nil }
        return Self.shared(c.trip.journey, from: plan.from, to: Self.place(c.valley, plan.area), arriveBy: !plan.soonest, at: plan.soonest ? now() : plan.by)
    }
    /// The last way home.
    var journeyHome: SharedJourney? {
        guard let plan, let c = shown, case .last(let j) = home else { return nil }
        return Self.shared(j, from: Self.place(c.valley, plan.area), to: plan.from, arriveBy: false, at: j.departure)
    }

    private static func shared(_ j: Journey?, from: SportTripPlace, to: SportTripPlace, arriveBy: Bool, at: Date) -> SharedJourney {
        var s = SharedJourney(from: JourneyEnd(from), to: JourneyEnd(to), arriveBy: arriveBy, at: Int(at.timeIntervalSince1970), rides: j?.ridesKey ?? "")
        s.core = j?.coreKey
        return s
    }
}
