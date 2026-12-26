import CoreLocation
import Foundation

/// A day on skis: which valley station to go to, and which journey there (src/extensions/ski/day.ts).
nonisolated enum SkiDay {
    /// A lift's valley station worth going to.
    struct Valley: Hashable, Sendable, Identifiable {
        /// Its index in the area.
        var lift: Int
        var name: String?
        var kind: String
        var at: SportPoint
        /// The runs you get to from there on skis and lifts.
        var km: Double
        var id: Int { lift }
    }

    /// The nearest stop of a bus, train, tram or boat.
    struct Stop: Hashable, Sendable { var metres: Double, hasTrain: Bool }

    /// When you leave and are there (seconds since 1970).
    struct Trip: Hashable, Sendable { var dep: Double, arr: Double, changes: Int }

    /// How many stations are planned to: one request each.
    static let maxPlans = 5
    /// How near a station a stop must be.
    static let stopM = 800.0
    /// How near your start one is on foot.
    static let nearM = 1500.0
    /// More runs than this without a lift: the station is not at the bottom.
    private static let downKm = 1.5
    /// How much later you must be able to leave for a station that reaches less, or takes more changes, to win.
    private static let closeS = 600.0

    /// Where a day may start: a position of the last quarter of an hour, as on the web. Without "Precise Location" iOS tells one only about
    /// every 20 minutes, a few kilometres wide: there one of the last hour does.
    static func start(at fix: CLLocation?, isPrecise: Bool, now: Date = Date()) -> CLLocation? {
        fix.flatMap { now.timeIntervalSince($0.timestamp) <= (isPrecise ? 900 : 3600) ? $0 : nil }
    }

    /// Whether what was planned no longer says how you get there. Before it leaves: it goes from where you are (`isFromHere`), and you are
    /// somewhere else now. Later, on the same day: you are still where it starts, so it left without you. (Elsewhere you are on your way, or
    /// there: it stays, and with it the last way home to where you came from.)
    static func isOutdated(leaves: Date, isFromHere: Bool, isAtStart: Bool, now: Date) -> Bool {
        now < leaves ? isFromHere && !isAtStart : isAtStart && SwissTime.date(leaves) == SwissTime.date(now)
    }

    private static let surface: Set = ["rope_tow", "magic_carpet"], drag: Set = ["drag_lift", "t-bar", "j-bar", "platter"]
    /// Gondolas before chairs before drag lifts.
    private static func rank(_ kind: String) -> Int { SportLift.ridesDown.contains(kind) ? 0 : drag.contains(kind) ? 2 : 1 }

    /// The stations to plan to: a lift's foot with a stop near it (none has one, as in Braunwald, up a funicular: all) that reaches at least a
    /// quarter of the runs the best one does (a small part on its own is left out), and from which no run leads on down (unless none is left).
    /// Gondolas come first, then those by a railway station, then the longest; the last gives way to the first one on foot from `start` when
    /// none is. A lift out of service is none.
    /// - Parameter stop: the one nearest to a place; nil: not known
    static func valleys(_ area: SportArea, max count: Int = maxPlans, from start: SportPoint? = nil, stop: (SportPoint) -> Stop?) -> [Valley] {
        struct Foot { var i: Int, lift: SportLift, stop: Stop?, length: Double }
        let all = area.lifts.enumerated().filter { !$0.element.goesOn && !surface.contains($0.element.kind) && !$0.element.isOutOfService }
            .map { Foot(i: $0.offset, lift: $0.element, stop: stop($0.element.bottom), length: SportGeo.lengthM($0.element.path)) }
        let near = all.filter { $0.stop.map { $0.metres <= stopM } ?? true }, feet = near.isEmpty ? all : near
        let reach = SkiRouter.reach(area, from: feet.map(\.lift.bottom)), most = reach.map(\.km).max() ?? 0
        let main = zip(feet, reach).filter { $0.1.km > 0 && $0.1.km >= most / 4 }, low = main.filter { $0.1.downKm <= downKm }
        func order(_ f: Foot) -> (Int, Int, Double, Int) { (rank(f.lift.kind), f.stop?.hasTrain == true ? 0 : 1, -f.length, f.i) }
        var out: [Valley] = []
        for (f, r) in (low.isEmpty ? main : low).sorted(by: { order($0.0) < order($1.0) }) where !out.contains(where: { SportGeo.distM($0.at, f.lift.bottom) < SportGeo.reachM }) {
            out.append(Valley(lift: f.i, name: f.lift.name, kind: f.lift.kind, at: f.lift.bottom, km: r.km))
        }
        if let start, let walkable = out.firstIndex(where: { SportGeo.distM(start, $0.at) <= nearM }), walkable >= count { out[count - 1] = out[walkable] }
        return Array(out.prefix(count))
    }

    /// Best first: leaving latest (`soonest`: there first); of those within ten minutes of it the one that reaches clearly more, then the one
    /// with fewer changes.
    static func ranked<T>(_ list: [T], soonest: Bool = false, _ of: (T) -> (valley: Valley, trip: Trip)) -> [T] {
        func late(_ t: Trip) -> Double { soonest ? t.arr : -t.dep }
        let all = list.enumerated().map { (i: $0.offset, item: $0.element, valley: of($0.element).valley, trip: of($0.element).trip) }
            .sorted { (late($0.trip), $0.trip.arr, $0.i) < (late($1.trip), $1.trip.arr, $1.i) }
        guard let first = all.first else { return [] }
        let close = all.enumerated().filter { late($0.element.trip) - late(first.trip) <= closeS }, most = close.map(\.element.valley.km).max() ?? 0
        func order(_ x: (offset: Int, element: (i: Int, item: T, valley: Valley, trip: Trip))) -> (Int, Int, Int) {
            (x.element.valley.km < most * 0.9 ? 1 : 0, x.element.trip.changes, x.offset)
        }
        guard let best = close.min(by: { order($0) < order($1) }) else { return all.map(\.item) }
        return [best.element.item] + all.filter { $0.i != best.element.i }.map(\.item)
    }

    /// No lift known to go up from there: its own is closed, and none as big within reach (Le Châble has two gondolas) is open.
    static func isShut(_ area: SportArea, _ v: Valley, open: [Bool?]) -> Bool {
        func state(_ i: Int) -> Bool? { open.indices.contains(i) ? open[i] : nil }
        return state(v.lift) == false && !area.lifts.enumerated().contains { i, l in
            state(i) == true && !l.goesOn && rank(l.kind) <= rank(v.kind) && SportGeo.distM(l.bottom, v.at) <= SportGeo.reachM
        }
    }

    /// The one to take: leaving last to be there by `by`, but not before `from` (the morning, or now). `soonest`: there first (`by`: the day's
    /// end). `index` is nil for walking all the way.
    static func pick(_ list: [Trip], walkS: Double?, from: Double, by: Double, soonest: Bool = false) -> (index: Int?, trip: Trip)? {
        var all = list.enumerated().map { (index: Int?.some($0.offset), trip: $0.element) }
        if let walkS { all.append((nil, soonest ? Trip(dep: from, arr: from + walkS, changes: 0) : Trip(dep: by - walkS, arr: by, changes: 0))) }
        func order(_ t: Trip) -> (Double, Double) { soonest ? (t.arr, -t.dep) : (-t.dep, t.arr) }
        return all.filter { $0.trip.dep >= from && $0.trip.arr <= by }.min { order($0.trip) < order($1.trip) }
    }

    /// The day and the time it opens with: today until eight in the morning, else tomorrow; at the lift by nine.
    static func usual(now: Date) -> (day: String, by: String) {
        let c = SwissTime.calendar, today = c.component(.hour, from: now) < 8
        return (SwissTime.date(today ? now : c.date(byAdding: .day, value: 1, to: now) ?? now), "09:00")
    }

    /// What each lift's report says of today: only one from while lifts run counts (before that all are closed).
    static func openToday(_ s: LiftRadar.Status, now: Date) -> [Bool?] {
        zip(s.open, s.at).map { open, told in told.flatMap { SportTrip.areLiftHours($0.at) && SwissTime.date($0.at) == SwissTime.date(now) ? open : nil } }
    }

    // MARK: Which area

    /// A stop's name (`plain`), and where its platforms are.
    struct NamedStop: Sendable { var name: String, at: [SportPoint] }
    static func named(_ pack: PlatformPack) -> [NamedStop] {
        (0..<pack.count).map { s in
            NamedStop(name: plain(pack.name(at: s)), at: pack.edges(at: s).map { SportPoint(Double(pack.x[$0]) / 1e5, Double(pack.y[$0]) / 1e5) })
        }
    }

    /// "St. Moritz" and "st moritz", "Hoch-Ybrig" and "Hochybrig" are the same.
    static func plain(_ s: String) -> String { Folding.fold(s).filter { $0.isASCII && ($0.isLetter || $0.isNumber) } }

    /// What no stop in an area is named after, by the area's id: a valley, and a village a little way off.
    private static let engadin = "Engadin Engadine Engadina"
    private static let also = ["corviglia-corvatsch-furtschellas": engadin, "diavolezza-lagalb": engadin + " Pontresina", "scuol-motta-naluns": engadin, "st-moritz-zuoz": engadin]

    /// The areas to choose from, with how far they are (km), the nearest first: the larger ones; or those with what is typed in their name, then
    /// those with a stop whose name starts with it (Davos: Parsenn, Jakobshorn…).
    static func areas(_ all: [SportAreaInfo], named text: String, near p: SportPoint, stops: [NamedStop] = []) -> [(area: SportAreaInfo, km: Double)] {
        func km(_ a: SportPoint, _ b: SportPoint) -> Double { LiveGeo.distKm(a.coordinate, b.coordinate) }
        let q = plain(text), sorted = all.map { a in (area: a, km: km(p, SportPoint((a.box.west + a.box.east) / 2, (a.box.south + a.box.north) / 2))) }.sorted { $0.km < $1.km }
        guard !q.isEmpty else {
            return Array(sorted.filter { km(SportPoint($0.area.box.west, $0.area.box.south), SportPoint($0.area.box.east, $0.area.box.north)) > 4 }.prefix(10))
        }
        func isNamed(_ a: SportAreaInfo) -> Bool { plain(a.name + (also[a.id] ?? "")).contains(q) }
        let there: [SportPoint] = q.count < 3 ? [] : stops.filter { $0.name.hasPrefix(q) }.flatMap(\.at)
        let named = sorted.filter { isNamed($0.area) }, others = sorted.filter { a in !isNamed(a.area) && there.contains { a.area.box.contains($0, margin: 0.01) } }
        return Array((named + others).prefix(20))
    }
}
