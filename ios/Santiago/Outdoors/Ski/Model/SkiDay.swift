import Foundation

/// A day on skis (src/extensions/ski/day.ts): which of an area's valley stations to go to, and which journey there.
nonisolated enum SkiDay {
    /// A lift's valley station worth going to.
    struct Valley: Hashable, Sendable {
        /// Its lift, of the area's.
        var lift: Int
        /// The lift's; "" without one.
        var name: String
        var at: SportPoint
        /// How much of the area's runs it reaches on skis (km).
        var km: Double
    }

    /// The way to one: a journey, or on foot (nil). Times in seconds since 1970.
    struct Trip: Sendable {
        var journey: Journey?
        var dep: Double, arr: Double
        var changes = 0
    }

    struct Choice: Identifiable, Sendable {
        var valley: Valley
        var trip: Trip
        /// On foot, longer than you want to walk.
        var isFar = false
        var id: Int { valley.lift }
    }

    /// The nearest bus or train stop of a lift, and whether a train stops near.
    struct Stop: Hashable, Sendable { var metres: Double, isTrain: Bool }

    /// This many stations are planned to (one request each).
    static let maxPlans = 5
    /// A stop is near a lift within this (m).
    static let stopM = 800.0
    /// Where more runs than this lead on down (km), the valley is further down.
    static let downKm = 1.5
    /// This much later you must be able to leave for a station that reaches less, or takes more changes, to win (s).
    static let closeS = 600.0

    private static let surface: Set<String> = ["rope_tow", "magic_carpet"], drag: Set<String> = ["drag_lift", "t-bar", "j-bar", "platter"]
    private static func rank(_ l: SportLift) -> Int { l.ridesDown ? 0 : drag.contains(l.kind) ? 2 : 1 }

    // MARK: Which station

    /// The stop of a lift's foot, from all there are; none within `stopM`: infinitely far. (A lift's own stop does not count.)
    static func stop(near p: SportPoint, in pack: PlatformPack) -> Stop {
        let near = pack.stops(near: p.coordinate, within: stopM).filter { $0.stop.mode != .cable }
        return Stop(metres: near.first?.distance ?? .infinity, isTrain: near.contains { $0.stop.mode == .train })
    }

    /// The stations to plan to: a lift's foot with a bus or train stop near (`stopAt`; nil: not known; where none has one, as in Braunwald, up
    /// a funicular: all), that reaches at least a quarter of the runs the best one does (a small part on its own is left out), and from which
    /// no run leads on down (unless none is left): gondolas before chairs before drag lifts, those by a train station first, then the longest.
    static func valleys(_ area: SportArea, max count: Int = maxPlans, stopAt: (SportPoint) -> Stop?) -> [Valley] {
        let all = area.lifts.enumerated().filter { !$0.element.goesOn && !surface.contains($0.element.kind) }.map { (lift: $0.offset, l: $0.element, stop: stopAt($0.element.bottom)) }
        let near = all.filter { $0.stop.map { $0.metres <= stopM } ?? true }, feet = near.isEmpty ? all : near
        let reach = SkiRouter.reach(area, from: feet.map(\.l.bottom)), most = reach.map(\.km).max() ?? 0
        let main = zip(feet, reach).filter { $1.km > 0 && $1.km >= most / 4 }, low = main.filter { $1.downKm <= downKm }
        let ordered = (low.isEmpty ? main : low).map { x, r in
            (key: (rank(x.l), x.stop?.isTrain == true ? 0 : 1, -SportGeo.lengthM(x.l.path), x.lift), valley: Valley(lift: x.lift, name: x.l.name ?? "", at: x.l.bottom, km: r.km))
        }.sorted { $0.key < $1.key }
        var out: [Valley] = []
        for (_, v) in ordered where out.count < count && !out.contains(where: { SportGeo.distM($0.at, v.at) < SportGeo.reachM }) { out.append(v) }
        return out
    }

    // MARK: Which journey

    /// The way to take: leaving last to be there by `by`, but not before `from` (the morning, or now); `soonest`: there first (`by`: the day's
    /// end). `walkS`: walking all the way.
    static func pick(_ journeys: [Journey], walkS: Double?, from: Double, by: Double, soonest: Bool = false) -> Trip? {
        var all = journeys.map { Trip(journey: $0, dep: Double($0.dep), arr: Double($0.arr), changes: $0.transfers) }
        if let walkS { all.append(soonest ? Trip(dep: from, arr: from + walkS) : Trip(dep: by - walkS, arr: by)) }
        // (of equal ones the first)
        return all.filter { $0.dep >= from && $0.arr <= by }.min { soonest ? ($0.arr, -$0.dep) < ($1.arr, -$1.dep) : (-$0.dep, $0.arr) < (-$1.dep, $1.arr) }
    }

    /// Best first: leaving latest (`soonest`: there first); of those within ten minutes of it, the one that reaches clearly more, then with
    /// fewer changes.
    static func ranked(_ list: [Choice], soonest: Bool = false) -> [Choice] {
        func late(_ c: Choice) -> Double { soonest ? c.trip.arr : -c.trip.dep }
        let byTime = list.enumerated().sorted { (late($0.element), $0.element.trip.arr, $0.offset) < (late($1.element), $1.element.trip.arr, $1.offset) }.map(\.element)
        guard let first = byTime.first else { return [] }
        let close = byTime.filter { late($0) - late(first) <= closeS }, most = close.map(\.valley.km).max() ?? 0
        func key(_ c: Choice) -> (Int, Int) { (c.valley.km < most * 0.9 ? 1 : 0, c.trip.changes) }
        let best = close.min { key($0) < key($1) } ?? first
        return [best] + byTime.filter { $0.id != best.id }
    }

    // MARK: Which lifts

    /// What each lift's state of today says: only one from while lifts run (before, all are closed).
    static func openToday(_ s: LiftRadar.Status, now: Date) -> [Bool?] {
        zip(s.open, s.at).map { open, at in at.map { SportTrip.areLiftHours($0) && SwissTime.date($0) == SwissTime.date(now) } == true ? open : nil }
    }

    /// No lift known to go up from there: its own is closed, and none as big within reach (Le Châble has two gondolas) is open.
    static func isShut(_ area: SportArea, _ v: Valley, open: [Bool?]) -> Bool {
        guard open.indices.contains(v.lift), open[v.lift] == false else { return false }
        return !zip(area.lifts, open).contains { l, open in open == true && !l.goesOn && rank(l) <= rank(area.lifts[v.lift]) && SportGeo.distM(l.bottom, v.at) <= SportGeo.reachM }
    }

    // MARK: Which area

    /// The areas to choose from, with how far they are (km), the nearest first: the larger ones, or those whose name has what is typed.
    static func areas(_ all: [SportAreaInfo], named text: String, near p: SportPoint) -> [(area: SportAreaInfo, km: Double)] {
        let q = Folding.fold(text)
        func km(_ a: SportPoint, _ b: SportPoint) -> Double { LiveGeo.distKm(a.coordinate, b.coordinate) }
        let found = all.filter { a in q.isEmpty ? km(SportPoint(a.box.west, a.box.south), SportPoint(a.box.east, a.box.north)) > 4 : Folding.fold(a.name).contains(q) }
        return Array(found.map { a in (area: a, km: km(p, SportPoint((a.box.west + a.box.east) / 2, (a.box.south + a.box.north) / 2))) }.sorted { $0.km < $1.km }.prefix(q.isEmpty ? 10 : 20))
    }

    // MARK: When

    /// By nine: today until eight in the morning, then tomorrow.
    static func usualTime(now: Date) -> Date {
        let day = SwissTime.calendar.component(.hour, from: now) < 8 ? now : dayAfter(now)
        return SwissTime.moment(date: SwissTime.date(day), time: "09:00") ?? now
    }
    /// Nobody leaves before this in the morning.
    static func morning(of day: Date) -> Date { SwissTime.moment(date: SwissTime.date(day), time: "03:00") ?? day }
    static func dayAfter(_ day: Date) -> Date { SwissTime.calendar.startOfDay(for: SwissTime.calendar.date(byAdding: .day, value: 1, to: day) ?? day) }
}
