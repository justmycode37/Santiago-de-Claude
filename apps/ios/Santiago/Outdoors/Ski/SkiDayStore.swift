import Foundation
import Observation

/// "Ski day": which valley station of a ski area to go to, when to leave, which lifts are open and the last way home
/// (apps/web/src/extensions/ski/day-sheet.ts). One request for each station that is compared, one for the way home of the one on show; LiftRadar only
/// with "Lift busyness" on, or once it is asked for here.
@Observable
final class SkiDayStore {
    /// What it asks others for.
    struct Services {
        var area: (String) async -> SportArea?
        /// The stop nearest to a place of the area; nil: not known.
        var stops: (SportArea) async -> @Sendable (SportPoint) -> SkiDay.Stop?
        /// Where you are; nil: not known, or only where you were long ago (`SkiDay.start`).
        var here: () -> JourneyEnd?
        /// Until it is known where you are now, for as long as it is worth waiting.
        var awaitHere: () async -> Void
        var plan: (_ from: JourneyEnd, _ to: JourneyEnd, _ q: JourneyTimeQuery) async throws -> PlanResult?
        /// The last way home on the evening of a day ("2027-01-15").
        var home: (_ from: JourneyEnd, _ to: JourneyEnd, _ day: String) async throws -> LastConnection
        var maxWalkMin: () -> Int
        /// Why there is no answer, in words.
        var trouble: (any Error) -> String
    }

    /// A station, and the way there.
    struct Choice: Identifiable {
        var valley: SkiDay.Valley
        /// What it is compared by.
        var trip: SkiDay.Trip
        /// nil: on foot.
        var journey: JourneyTimeline?
        var home = Home.unasked
        var id: Int { valley.lift }

        /// As the journeys say it, with the walk to the platform.
        var leave: Date {
            journey.map { Date(timeIntervalSince1970: $0.start) } ?? Date(timeIntervalSince1970: trip.dep)
        }
        var there: Date { journey.map { Date(timeIntervalSince1970: $0.end) } ?? Date(timeIntervalSince1970: trip.arr) }
        /// The last way home, where one leaves after you are there.
        var wayHome: JourneyTimeline? { if case .known(let last?, _) = home,
                                           Double(last.journey.dep) > trip.arr { last } else { nil }
        }
    }
    enum Home {
        case unasked, asking, failed
        case known(last: JourneyTimeline?, canWalk: Bool)
    }

    enum Phase: Equatable {
        case comparing
        /// Neither where you are nor a start is known.
        case noStart
        /// Too late to be there in time. `canPlanNow`: it is for today.
        case tooLate(canPlanNow: Bool)
        /// `canRetry`: another time it may work.
        case failed(String, canRetry: Bool)
        case ready
    }

    let areaID: String
    private(set) var phase = Phase.comparing
    private(set) var area: SportArea?
    /// Where it starts; nil: where you are.
    private(set) var from: JourneyEnd?
    /// When to be at the lift.
    private(set) var at: Date
    private(set) var choices: [Choice] = []
    /// The one that was tapped; nil: the best.
    private(set) var picked: Int?
    /// A station got no answer.
    private(set) var isMissingSome = false

    /// What the choices were planned for.
    private struct Plan {
        var start: JourneyEnd, day: String, by: Date, asked: Date
        var comparison: SkiDay.Comparison
        var isSoonest: Bool { comparison.soonest }
    }
    private var plan: Plan?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var checking: Task<Void, Never>?
    @ObservationIgnored private var asking: Task<Void, Never>?
    @ObservationIgnored private var number = 0
    @ObservationIgnored private var lastRanking: (open: [Bool?], picks: [SkiDay.Pick])?
    private let lifts: LiftStates
    private let services: Services
    private let now: () -> Date

    init(
        _ areaID: String,
        from: JourneyEnd? = nil,
        lifts: LiftStates,
        services: Services,
        now: @escaping () -> Date = { AppClock.now }
    ) {
        self.areaID = areaID
        self.from = from
        self.lifts = lifts
        self.services = services
        self.now = now
        at = Self.usual(now())
    }

    private static func usual(_ now: Date) -> Date {
        let u = SkiDay.usual(now: now)
        return SwissTime.moment(date: u.day, time: u.by) ?? now
    }

    // MARK: What is asked

    /// Its page is there: compared once, and again where that could not be done.
    func open() {
        guard task == nil else { return returned() }
        compare()
    }

    /// Nobody looks at it any more: nothing more is asked for it.
    func close() {
        stop()
        task = nil
    }
    private func stop() {
        number += 1
        for t in [task, checking, asking] { t?.cancel() }
    }

    func start(from place: JourneyEnd?) {
        from = place
        compare()
    }

    /// Another day or time. (The wheels tell of each that goes by.)
    func be(at date: Date) {
        guard date != at else { return }
        at = date
        compare(after: .milliseconds(600))
    }

    /// Another day, at the usual time.
    func be(on day: Date) {
        if let moment = SwissTime
            .moment(date: SwissTime.date(day), time: SkiDay.usual(now: now()).by) { be(at: moment) }
    }

    /// Too late to be there in time: when you can be there at the earliest.
    func planFromNow() {
        compare(soonest: true)
    }

    /// There is a new position.
    func located() {
        if phase == .noStart, from == nil, services.here() != nil { compare() }
    }

    /// The page or the app is in front again: what got no answer is asked for once more, and the lifts of today.
    func returned() {
        if SwissTime.date(at) < SwissTime.date(now()) {
            at = Self.usual(now())
            return compare()
        }
        if case .failed(_, canRetry: true) = phase { return compare() }
        for i in choices.indices { if case .failed = choices[i].home { choices[i].home = .unasked } }
        lookUpHome()
        askLifts()
        checking?.cancel()
        checking = Task { [weak self] in await self?.check() }
    }

    /// Whether what is shown still says how you get there (`SkiDay.isOutdated`).
    private func check() async {
        let asked = number
        guard phase == .ready, let leaves = chosen?.leave, from == nil || leaves <= now() else { return }
        await services.awaitHere()
        guard asked == number, !Task.isCancelled, let plan, let leaves = chosen?.leave,
              let here = services.here() else { return }
        let isAtStart = LiveGeo.distM(here.coordinate, plan.start.coordinate) < StartPosition.nearM
        if SkiDay
            .isOutdated(leaves: leaves, isFromHere: from == nil, isAtStart: isAtStart, now: now())
        {
            compare(soonest: plan.isSoonest)
        }
    }

    func pick(_ id: Int) {
        guard choices.contains(where: { $0.id == id }) else { return }
        picked = id
        lookUpHome()
    }

    // MARK: Comparing

    private func compare(soonest: Bool = false, after delay: Duration = .zero) {
        stop()
        lastRanking = nil
        (phase, choices, picked, plan, isMissingSome) = (.comparing, [], nil, nil, false)
        let asked = number
        task = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            await self?.look(soonest: soonest, asked)
        }
    }

    /// The comparison is over (tests).
    func settled() async {
        await checking?.value
        await task?.value
    }

    private func look(soonest: Bool, _ asked: Int) async {
        let read = await services.area(areaID)
        if from == nil { await services.awaitHere() }
        guard asked == number else { return }
        guard let area = read else {
            phase = .failed(
                String(localized: "The ski area could not be loaded. Check your connection."),
                canRetry: true
            )
            return
        }
        self.area = area
        let known = from ?? services.here()
        let stations = await Self.valleys(
            area,
            start: known.map { SportPoint($0.coordinate) },
            await services.stops(area)
        )
        guard asked == number else { return }
        guard !stations.isEmpty else { phase = .failed(
            String(localized: "No valley station is known here."),
            canRetry: false
        ); return }
        guard let start = known ?? services.here() else { phase = .noStart; return }

        let now = now(), today = SwissTime.date(now), day = soonest ? today : SwissTime.date(at)
        let by = soonest ? Self.end(of: now) : at, morning = max(now, SwissTime.moment(date: day, time: "03:00") ?? now)
        let query = soonest ? JourneyTimeQuery(date: now) : JourneyTimeQuery(arriveBy: true, date: at)
        // (beside the plans, for as long as a way waits for them)
        let states = Task { [lifts] in await lifts.dayReady(area) }
        let asks = (by > now ? stations : []).map { v in
            Task { () -> Result<PlanResult?, any Error> in
                do { return .success(try await services.plan(start, Self.end(v), query)) }
                catch { return .failure(error) }
            }
        }
        var offers: [SkiDay.Offer] = [], journeys: [Int: [Journey]] = [:], errors: [any Error] = []
        await withTaskCancellationHandler {
            for (v, ask) in zip(stations, asks) {
                switch await ask.value {
                case .success(let result):
                    guard let result else { continue }
                    let going = result.list.filter { $0.canBeMade && !$0.isWalkOnly }
                    journeys[v.lift] = going
                    offers.append(SkiDay.Offer(
                        lift: v.lift,
                        km: v.km,
                        trips: going
                            .map { SkiDay.Trip(dep: Double($0.dep), arr: Double($0.arr), changes: $0.transfers) },
                        walk: result.walk?.durationS
                    ))
                case .failure(let e): errors.append(e)
                }
            }
            if !offers.isEmpty { await states.value }
        } onCancel: {
            asks.forEach { $0.cancel() }
        }
        guard asked == number else { return }

        let comparison = SkiDay.Comparison(
            lifts: area.lifts.map { SkiDay.Lift($0) },
            offers: offers,
            from: Int(morning.timeIntervalSince1970.rounded(.up)),
            by: Int(by.timeIntervalSince1970),
            longest: services.maxWalkMin() * 60,
            soonest: soonest
        )
        let list = comparison.ranked().compactMap { pick -> Choice? in
            guard let v = stations.first(where: { $0.lift == pick.lift }),
                  let going = journeys[v.lift] else { return nil }
            let journey = pick.index.map { JourneyTimeline(going[$0], destination: Self.name(v)) }
            return Choice(valley: v, trip: pick.trip, journey: journey)
        }
        guard !list.isEmpty else {
            phase = if errors.contains(where: { ($0 as? KanteError)?.isOutsideTimetable == true }) {
                .failed(String(localized: "There is no timetable for that day yet."), canRetry: false)
            } else if let e = errors.first {
                .failed(services.trouble(e), canRetry: true)
            } else if soonest {
                .failed(String(localized: "No way there by public transport today."), canRetry: false)
            } else {
                .tooLate(canPlanNow: day == today)
            }
            return
        }
        (choices, plan, isMissingSome) = (
            list,
            Plan(start: start, day: day, by: by, asked: now, comparison: comparison),
            !errors.isEmpty
        )
        phase = .ready
        lookUpHome()
    }

    @concurrent private nonisolated static func valleys(
        _ area: SportArea,
        start: SportPoint?,
        _ stop: @Sendable (SportPoint) -> SkiDay.Stop?
    ) async -> [SkiDay.Valley] {
        SkiDay.valleys(area, start: start, stop: stop)
    }

    private static func end(of now: Date) -> Date {
        let c = SwissTime.calendar
        return c.date(byAdding: .day, value: 1, to: c.startOfDay(for: now)) ?? now
    }

    // MARK: The answer

    /// A new lift report can reorder the same choices, including their answers about the way home.
    private var reported: [SkiDay.Pick]? {
        let now = now()
        guard let plan, plan.day == SwissTime.date(now), let s = lifts.dayStatus(areaID) else { return nil }
        let open = SkiDay.openToday(s, now: now)
        if lastRanking?.open != open { lastRanking = (open, plan.comparison.ranked(open: open)) }
        return lastRanking?.picks
    }

    var ranked: [Choice] {
        guard let reported else { return choices }
        return reported.compactMap { pick in choices.first { $0.id == pick.lift } }
    }
    /// The one on show.
    var chosen: Choice? { picked.flatMap { id in choices.first { $0.id == id } } ?? ranked.first }

    /// Its lift is known to be closed on the day that is planned: since when that is known.
    func closedAsOf(_ c: Choice) -> LiftRadar.Time? {
        guard let s = lifts.dayStatus(areaID), reported?.contains(where: { $0.lift == c.id && $0.shut }) == true
        else { return nil }
        return s.time(ofLift: c.valley.lift)
    }

    static func name(_ v: SkiDay.Valley) -> String {
        v.name ?? Sport.ski.liftName(v.kind)
    }
    private static func end(_ v: SkiDay.Valley) -> JourneyEnd {
        JourneyEnd(title: name(v), at: v.at.coordinate)
    }

    /// The very journey that is said here, to be opened; "" as its rides: on foot.
    func journey(_ c: Choice) -> SharedJourney? {
        plan.map { p in
            Self.shared(
                c.journey?.journey,
                from: p.start,
                to: Self.end(c.valley),
                arriveBy: !p.isSoonest,
                at: p.isSoonest ? p.asked : p.by
            )
        }
    }
    func journeyHome(_ c: Choice) -> SharedJourney? {
        guard let plan, let last = c.wayHome?.journey else { return nil }
        return Self.shared(last, from: Self.end(c.valley), to: plan.start, arriveBy: false, at: last.departure)
    }
    private static func shared(_ j: Journey?, from: JourneyEnd, to: JourneyEnd, arriveBy: Bool,
                               at: Date) -> SharedJourney
    {
        let core = j?.coreKey ?? ""
        return SharedJourney(
            from: from,
            to: to,
            arriveBy: arriveBy,
            at: Int(at.timeIntervalSince1970),
            rides: j?.ridesKey ?? "",
            core: core.isEmpty ? nil : core
        )
    }

    /// The last way home from the station on show, once for each. Another one is on show: that of the one before is not waited for any more.
    func lookUpHome() {
        guard let plan, let c = chosen else { return }
        for i in choices.indices where choices[i].id != c.id {
            guard case .asking = choices[i].home else { continue }
            asking?.cancel()
            choices[i].home = .unasked
        }
        guard case .unasked = c.home else { return }
        let asked = number
        keep(.asking, of: c.id)
        asking = Task {
            let home: Home
            do {
                let found = try await services.home(Self.end(c.valley), plan.start, plan.day)
                home = .known(
                    last: found.last.map { JourneyTimeline($0, destination: plan.start.title) },
                    canWalk: found.walk != nil
                )
            } catch { home = .failed }
            if asked == number, !Task.isCancelled { keep(home, of: c.id) }
        }
    }
    private func keep(_ home: Home, of id: Int) {
        if let i = choices.firstIndex(where: { $0.id == id }) { choices[i].home = home }
    }

    // MARK: Lifts

    /// What is known of the lifts; nil before the area is.
    var liftsNow: SkiDayLifts? {
        guard let area, let plan else { return nil }
        return .of(
            area,
            status: lifts.dayStatus(areaID),
            mayAsk: lifts.mayAsk(areaID),
            isAnswered: lifts.answered.contains(areaID),
            day: plan.day,
            now: now()
        )
    }

    /// "Check which lifts are open" was tapped: LiftRadar is asked about this area, and about no other.
    func checkLifts() {
        lifts.allow(areaID)
        askLifts()
    }
    private func askLifts() {
        guard let area, lifts.mayAsk(areaID) else { return }
        Task { await lifts.status(of: area) }
    }
}
