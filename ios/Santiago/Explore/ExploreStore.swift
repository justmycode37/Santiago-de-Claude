import Foundation
import Observation

/// "Good for today" at work: chooses (`ExploreQuestion`), asks how long it takes to what is shown, and chooses again where that
/// turns out too long. What has been shown stays for the day.
@Observable
final class ExploreStore {
    /// How long it takes to a suggestion from a point, leaving at a time (nil: now). Throws while nobody can say.
    typealias Ask = (_ to: Suggestion, _ from: SportPoint, _ leaving: Date?) async throws -> ExploreTravel

    /// What the choice depends on besides the time.
    struct Circumstances {
        var here: SportPoint
        /// The traveller's own position; else the middle of the map.
        var isPosition: Bool
        var kinds: Set<Suggestion.Kind>
        var isBarrierFree: Bool
        var events: [CommunityEvent]
        /// What journeys are planned with, in a word: other settings, other times.
        var options = 0
    }

    private(set) var data = ExploreData()
    private(set) var today: [Suggestion] = []
    /// Late in the day, when little is left of it.
    private(set) var tomorrow: [Suggestion] = []
    private(set) var isReady = false
    /// Nobody could be asked how long it takes.
    private(set) var isOffline = false
    /// "Near" is near the middle of the map.
    private(set) var isAroundMap = false

    /// Questions to the engine each time the page is looked at.
    static let mostAsks = 10
    /// How long an answer holds (s).
    static let holds = 3600.0
    /// Nearer than this (m) and sooner than that (s) one is still at the same place: no new questions on every step or in a train.
    static let sameM = 300.0, sameS = 300.0
    /// Further away than this (m) the day's choice is made anew.
    static let elsewhereM = 5000.0
    /// Fewer than this and later than that, tomorrow's are shown as well.
    static let few = 3, lateHour = 14

    private struct Answer { var travel: ExploreTravel?; var at: Date }
    private struct Lifts { var open: Int?; var at: Date }
    /// By day and suggestion.
    @ObservationIgnored private var answers: [String: Answer] = [:]
    @ObservationIgnored private var lifts: [String: Lifts] = [:]
    @ObservationIgnored private var kept: [String: [String]] = [:]
    @ObservationIgnored private var place: (at: SportPoint, since: Date, isPosition: Bool)?
    /// Where the day's choice was made.
    @ObservationIgnored private var home: SportPoint?
    @ObservationIgnored private var options = 0
    @ObservationIgnored private var hasData = false
    private let read: () async -> ExploreData

    init(read: @escaping () async -> ExploreData = { await ExploreData.bundled.value }) { self.read = read }

    /// The lists' data, without a suggestion.
    func load() async {
        guard !hasData else { return }
        let all = await read()
        guard !hasData else { return }
        (data, hasData) = (all, true)
    }

    /// Chooses for this moment. Cancelled with the task it runs in: what was known by then stays.
    /// - Parameter openLifts: how many lifts of a ski area are open, where somebody says so.
    func update(_ c: Circumstances, now: Date, openLifts: ((String) async -> Int?)? = nil, ask: @escaping Ask) async {
        await load()
        guard !Task.isCancelled else { return }
        settle(c, now)
        var left = Self.mostAsks
        // (before seven, as of seven)
        let start = max(now, Self.clock(7, now))
        let list = await fill(c, start, asked: now, leaving: start > now ? start : nil, count: ExploreQuestion.most, without: [], left: &left, openLifts, ask) { self.today = $0 }
        guard let list else { return }
        guard list.count < Self.few, now >= Self.clock(Self.lateHour, now), let next = SwissTime.calendar.date(byAdding: .day, value: 1, to: Self.clock(8, now)) else {
            tomorrow = []
            return
        }
        // (whether lifts are open is said for today only)
        _ = await fill(c, next, asked: now, leaving: next, count: ExploreQuestion.most - list.count, without: Set(list.map(\.id)), left: &left, nil, ask) { self.tomorrow = $0 }
    }

    private static func clock(_ hour: Int, _ day: Date) -> Date { SwissTime.calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day) ?? day }
    private static func key(_ day: Date) -> String { "\(OpeningHours.WallClock(day).dayNumber)" }

    /// Forgets what no longer holds: another place, other settings.
    private func settle(_ c: Circumstances, _ now: Date) {
        let here = SportPoint((c.here.lon * 1000).rounded() / 1000, (c.here.lat * 1000).rounded() / 1000) // (to about 100 m)
        if let p = place {
            let m = SportGeo.distM(p.at, here)
            if p.isPosition != c.isPosition || (m > Self.sameM && abs(now.timeIntervalSince(p.since)) > Self.sameS) || m > Self.elsewhereM {
                place = (here, now, c.isPosition)
                answers = [:]
            }
        } else {
            place = (here, now, c.isPosition)
        }
        if home.map({ SportGeo.distM($0, here) > Self.elsewhereM }) ?? true { (home, kept) = (here, [:]) }
        if options != c.options { (options, answers) = (c.options, [:]) }
        answers = answers.filter { abs(now.timeIntervalSince($0.value.at)) < Self.holds }
        lifts = lifts.filter { abs(now.timeIntervalSince($0.value.at)) < Self.holds }
        isAroundMap = !c.isPosition
    }

    /// The suggestions of a day; each choice is on show while the next one is worked out. nil: cancelled.
    private func fill(_ c: Circumstances, _ start: Date, asked: Date, leaving: Date?, count: Int, without: Set<String>, left: inout Int, _ openLifts: ((String) async -> Int?)?,
                      _ ask: @escaping Ask, show: ([Suggestion]) -> Void) async -> [Suggestion]? {
        let day = Self.key(start), here = place?.at ?? c.here
        while true {
            let known = answers.filter { $0.key.hasPrefix(day + "|") }.map { (String($0.key.dropFirst(day.count + 1)), $0.value.travel) }
            let q = ExploreQuestion(now: start, here: here, kinds: c.kinds, data: data, events: c.events, openLifts: openLifts == nil ? [:] : lifts.compactMapValues(\.open),
                                    isBarrierFree: c.isBarrierFree, travel: Dictionary(uniqueKeysWithValues: known.compactMap { id, t in t.map { (id, $0) } }),
                                    kept: kept[day] ?? [], without: without)
            let list = await Self.choose(q, count)
            guard !Task.isCancelled else { return nil }
            kept[day] = list.map(\.id)
            show(list)
            isReady = true

            let unknown = list.filter { answers["\(day)|\($0.id)"] == nil }.prefix(max(0, left))
            let areas = openLifts == nil ? [] : list.filter { $0.kind == .ski && lifts[$0.key] == nil }.map(\.key)
            guard !unknown.isEmpty || !areas.isEmpty else { return list }
            // (after a failure one question is enough to see whether there is a network again)
            let some = isOffline ? unknown.prefix(1) : unknown
            left -= some.count
            async let states = Self.states(areas, openLifts)
            let got = await Self.times(Array(some), here, leaving, ask)
            let open = await states
            guard !Task.isCancelled else { return nil }
            for (area, n) in open { lifts[area] = Lifts(open: n, at: asked) }
            var failed = false
            for (id, r) in got {
                switch r {
                case .success(let t): answers["\(day)|\(id)"] = Answer(travel: t, at: asked)
                // (the engine does not take this question: not again for a while)
                case .failure(let e as KanteError) where e.reason == .refused: answers["\(day)|\(id)"] = Answer(travel: nil, at: asked)
                case .failure: failed = true
                }
            }
            if !some.isEmpty { isOffline = failed }
            if failed && areas.isEmpty { return list }
            if failed { left = 0 }
        }
    }

    @concurrent
    private static func choose(_ q: ExploreQuestion, _ count: Int) async -> [Suggestion] { q.choose(count) }

    /// All asked at the same time.
    private static func times(_ list: [Suggestion], _ here: SportPoint, _ leaving: Date?, _ ask: @escaping Ask) async -> [(String, Result<ExploreTravel, any Error>)] {
        let asks = list.map { s in (s.id, Task { try await ask(s, here, leaving) }) }
        return await withTaskCancellationHandler {
            var out: [(String, Result<ExploreTravel, any Error>)] = []
            for (id, a) in asks { out.append((id, await a.result)) }
            return out
        } onCancel: { asks.forEach { $0.1.cancel() } }
    }

    private static func states(_ areas: [String], _ open: ((String) async -> Int?)?) async -> [(String, Int?)] {
        guard let open else { return [] }
        var out: [(String, Int?)] = []
        for a in areas where !Task.isCancelled { out.append((a, await open(a))) }
        return out
    }
}
