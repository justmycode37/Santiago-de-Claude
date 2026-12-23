import Foundation

/// How long it takes to get somewhere from here, as the engine planned it.
nonisolated enum ExploreTravel: Hashable, Sendable {
    /// `by`: what one rides the longest; nil: on foot all the way. `leave`: when to go for it; nil: now, on foot, else not known.
    case takes(minutes: Int, arrival: Date, by: LineMode?, leave: Date? = nil)
    /// No way there by public transport today.
    case none

    /// - Parameter query: what was asked; a walk is told to begin in time for it.
    init(_ j: Journey, for query: JourneyTimeQuery, now: Date) {
        func seconds(_ r: JourneyRide) -> Double { (r.to.planned(arrival: true) ?? 0) - (r.from.planned(arrival: false) ?? 0) }
        self = .takes(minutes: Int((Double(j.durationS) / 60).rounded()), arrival: j.arrival, by: j.rides.max { seconds($0) < seconds($1) }.map { LineMode($0.mode) },
                      leave: j.isWalkOnly ? Self.walk(Double(j.durationS), query, now: now) : j.departure)
    }

    /// When to set out on foot; nil: now.
    static func walk(_ seconds: Double, _ query: JourneyTimeQuery, now: Date = .distantPast) -> Date? {
        query.date.map { query.arriveBy ? $0 - seconds : $0 }.flatMap { $0 < now ? nil : $0 }
    }

    /// The way the engine plans, where one can still go it. One that is cancelled or misses a change is none. To be there in time one may have
    /// had to leave already: then the next one counts.
    static func ask(_ query: JourneyTimeQuery, now: Date, plan: (JourneyTimeQuery) async throws -> Journey?) async throws -> ExploreTravel {
        func hasLeft(_ j: Journey) -> Bool { !j.isWalkOnly && j.departure < now - grace }
        var query = query, best = try await plan(query)
        if query.arriveBy, best.map(hasLeft) == true {
            query = JourneyTimeQuery()
            best = try await plan(query)
        }
        guard let best, !best.cancelled, !best.missedConnection, !hasLeft(best) else { return .none }
        return ExploreTravel(best, for: query, now: now)
    }

    /// So long (s) after its time one may still catch it.
    private static let grace = 60.0

    /// When to leave for it has gone by: how long it takes still holds, the time does not.
    func isGone(_ now: Date) -> Bool { if case .takes(_, _, _, let leave?) = self { leave < now - Self.grace } else { false } }
    /// One leaves now or within half an hour: where one is and how late things run counts.
    func isSoon(_ now: Date) -> Bool {
        guard case .takes(_, _, let mode, let leave) = self else { return false }
        return leave.map { $0 < now + 1800 } ?? (mode == nil)
    }
    var withoutTime: ExploreTravel { if case .takes(let m, let arrival, let mode, _) = self { .takes(minutes: m, arrival: arrival, by: mode) } else { self } }

    var minutes: Int? { if case .takes(let m, _, _, _) = self { m } else { nil } }
}

/// One line of "Good for today": what, and why today.
nonisolated struct Suggestion: Identifiable, Hashable, Sendable {
    enum Kind: String, CaseIterable, Sendable { case event, ski, bike, hike, trip }

    /// What makes it good for today; its grey line says it.
    enum Why: Hashable, Sendable {
        /// Starts at, or is on until (`start` is past).
        case event(start: Date, end: Date?, venue: String)
        /// `open`: as LiftRadar says; nil: not known, and the usual hours count.
        case lifts(open: Int?, all: Int)
        case trails(km: Int, lifts: Int)
        case hike(minutes: Int, light: Date)
        /// Open from (nil: when you get there) and until (nil: all day), "10:00".
        case visit(kind: String, from: String?, until: String?)
    }

    /// "ski:adelboden-lenk"
    var id: String
    /// "adelboden-lenk"
    var key: String { String(id.dropFirst(kind.rawValue.count + 1)) }
    var kind: Kind
    var name: String
    var why: Why
    var at: SportPoint
    /// As the crow flies.
    var km: Double
    var travel: ExploreTravel?
    /// The day it is for, where that is not today.
    var day: Date?

    /// What to ask the engine: to be there as it begins or opens, else to leave at `start` (nil: now).
    func query(leaving start: Date?, now: Date) -> JourneyTimeQuery {
        let from = start ?? now
        switch why {
        case .event(let begins, _, _) where begins > from: return JourneyTimeQuery(arriveBy: true, date: begins)
        case .visit(_, let opens?, _):
            let c = opens.split(separator: ":").compactMap { Int($0) }
            if c.count == 2, let at = SwissTime.calendar.date(bySettingHour: c[0], minute: c[1], second: 0, of: from), at > from { return JourneyTimeQuery(arriveBy: true, date: at) }
        default: break
        }
        return JourneyTimeQuery(date: start)
    }
}

/// What "Good for today" is chosen by. `choose` is the whole choice: the same question has the same answer.
nonisolated struct ExploreQuestion: Sendable {
    var now: Date
    var here: SportPoint
    /// Those whose add-on is on.
    var kinds: Set<Suggestion.Kind> = Set(Suggestion.Kind.allCases)
    var data = ExploreData()
    /// Those of "Events for you".
    var events: [CommunityEvent] = []
    /// The kinds of them that the traveller chose there.
    var tags: Set<String> = []
    /// How many lifts are open, by ski area, where that is known.
    var openLifts: [String: Int] = [:]
    /// Without stairs or in a wheelchair: only ways and places signed as free of barriers.
    var isBarrierFree = false
    /// What the engine said, by suggestion.
    var travel: [String: ExploreTravel] = [:]
    /// Those shown already today: they stay as long as they are true.
    var kept: [String] = []
    /// Not these.
    var without: Set<String> = []
    /// These kinds after the others: they were suggested for the day before.
    var last: Set<Suggestion.Kind> = []

    /// At most so many, and so many of one kind (where there is no other kind, more).
    static let most = 4, mostOfAKind = 2, mostOfOneKind = 4
    /// Of so many near ones the day picks (another day, others).
    static let pool = 8

    // MARK: The choice

    /// What the season is best for comes first.
    private var order: [Suggestion.Kind] {
        let kinds: [Suggestion.Kind] = SportTrip.isSkiSeason(now) ? [.ski, .event, .hike, .trip] : [.hike, .event, .trip, .bike]
        return kinds.filter { !last.contains($0) } + kinds.filter(last.contains)
    }

    /// The best of each kind; second ones only where the other kinds have nothing.
    func choose(_ count: Int = most) -> [Suggestion] {
        let byKind = order.filter(kinds.contains).map(candidates).filter { !$0.isEmpty }
        var chosen: [Suggestion] = []
        for turn in 0..<(byKind.count > 1 ? Self.mostOfAKind : Self.mostOfOneKind) {
            for list in byKind where chosen.count < count && list.indices.contains(turn) { chosen.append(list[turn]) }
        }
        return chosen
    }

    /// Those of a kind to suggest, the best first.
    private func candidates(_ kind: Suggestion.Kind) -> [Suggestion] {
        switch kind {
        case .event: eventsToday
        case .ski: isBarrierFree ? [] : skiing
        case .bike: isBarrierFree ? [] : biking
        case .hike: hiking
        case .trip: visits
        }
    }

    // MARK: Getting there

    /// A guess at how long it takes, door to door: on foot as far as that is quicker, else what trains and buses usually need.
    static func guess(km: Double) -> Int { Int(min(km * 1.3 / 4.5 * 60, 12 + km * 1.4).rounded()) }

    private func km(_ p: SportPoint) -> Double { SportGeo.distM(here, p) / 1000 }

    /// How long it takes, as far as known, and when that is; nil: there is no way there.
    private func reach(_ id: String, _ km: Double) -> (minutes: Int, at: Date)? {
        switch travel[id] {
        case .none?: return nil
        case .takes(let minutes, let arrival, _, _)?: return (minutes, max(arrival, now + Double(minutes) * 60))
        case nil: return (Self.guess(km: km), now + Double(Self.guess(km: km)) * 60)
        }
    }

    private struct Found { var s: Suggestion; var minutes: Int; var score: Double }

    /// A suggestion that is reached in `limit` minutes at most, where `why` finds a reason for the time one gets there.
    private func found(_ kind: Suggestion.Kind, _ key: String, _ name: String, _ at: SportPoint, limit: Int, why: (Date) -> Suggestion.Why?) -> Found? {
        let id = "\(kind.rawValue):\(key)", km = km(at)
        guard !without.contains(id), let there = reach(id, km), there.minutes <= limit, let why = why(there.at) else { return nil }
        return Found(s: Suggestion(id: id, kind: kind, name: name, why: why, at: at, km: km, travel: travel[id]), minutes: there.minutes, score: Double(there.minutes))
    }

    /// Those kept from earlier today first, then by `score`.
    private func ranked(_ list: [Found]) -> [Suggestion] {
        list.sorted { a, b in
            let x = kept.firstIndex(of: a.s.id) ?? .max, y = kept.firstIndex(of: b.s.id) ?? .max
            return (x, a.score, a.s.id) < (y, b.score, b.s.id)
        }.map(\.s)
    }

    /// The nearest few that hold, in an order that is the day's: every day another one of them comes first, all day the same one.
    private func ofTheDay<T>(_ all: [T], at place: (T) -> SportPoint, _ make: (T) -> Found?) -> [Suggestion] {
        let near = all.map { (item: $0, km: km(place($0))) }.sorted { $0.km < $1.km }
        var pool: [Found] = [], rest: [Found] = []
        for x in near where pool.count < Self.pool || !kept.isEmpty {
            // (further than any limit)
            if x.km > Self.farKm { break }
            guard var f = make(x.item) else { continue }
            if pool.count < Self.pool {
                f.score = Double(Self.lot(f.s.id, day: day))
                pool.append(f)
            } else if kept.contains(f.s.id) {
                rest.append(f)
            }
        }
        return ranked(pool + rest)
    }
    private static let farKm = 80.0

    private var day: Int { OpeningHours.WallClock(now).dayNumber }

    /// A number drawn for a name and a day, the same on every phone (FNV-1a, stirred once more so that a day apart is far apart).
    static func lot(_ name: String, day: Int) -> UInt32 {
        var h: UInt32 = "\(day)|\(name)".utf8.reduce(2_166_136_261) { ($0 ^ UInt32($1)) &* 16_777_619 }
        h = (h ^ (h >> 16)) &* 0x85eb_ca6b
        h = (h ^ (h >> 13)) &* 0xc2b2_ae35
        return h ^ (h >> 16)
    }

    // MARK: Events

    /// What many go to, by the name of the event in the languages they are in.
    private static let forMany = ["markt", "market", "marché", "mercat", "konzert", "concert", "festival", "ausstellung", "exposition", "exhibition", "mostra", "openair", "umzug"]
    /// For somebody in particular.
    private static let forSome: Set<String> = ["newcomers", "language", "employment", "advice", "health", "women", "lgbtq", "deaf", "blind-low-vision", "adaptive-sport"]

    /// 0: many would go, 1: anybody could, 2: for somebody in particular, who has not chosen it in "Events for you".
    func rank(_ e: CommunityEvent) -> Int {
        if !Set(e.tags).isDisjoint(with: tags) { return 0 }
        if !Self.forSome.isDisjoint(with: e.tags) { return 2 }
        return Self.forMany.contains { e.title.localizedStandardContains($0) } ? 0 : 1
    }

    /// Today's, still to come or on for a good while yet; a series and a venue once.
    private var eventsToday: [Suggestion] {
        let calendar = SwissTime.calendar
        var titles = Set<String>(), pins = Set<String>()
        let list = events.compactMap { e -> Found? in
            // (one on certain weekdays only says so in words, holidays and all: it is in the list, not here)
            guard let start = e.start, e.areaOnly != true, calendar.isDate(start, inSameDayAs: now) else { return nil }
            // (as its text says: `end` is often only the end of the day)
            let end = EventDates.finish(e.when)
            var f = found(.event, e.id, e.title, SportPoint(e.lon, e.lat), limit: 45) { arrival in
                guard arrival <= start || (end.map { arrival + 45 * 60 <= $0 } ?? false) else { return nil }
                return .event(start: start, end: end, venue: e.venue.components(separatedBy: ", ").first ?? e.venue)
            }
            // (an hour to wait counts as much as six minutes' way)
            f?.score += max(0, start.timeIntervalSince(now)) / 600 + 1000 * Double(rank(e))
            return f
        }
        let byID = Dictionary(events.map { ("event:\($0.id)", $0) }, uniquingKeysWith: { a, _ in a })
        return ranked(list).filter { s in
            guard let e = byID[s.id], !titles.contains(e.title), !pins.contains(e.pinKey) else { return false }
            titles.insert(e.title)
            pins.insert(e.pinKey)
            return true
        }
    }

    // MARK: Snow and trails

    /// In the season, while the lifts run for two hours yet; a large area is worth a longer way.
    private var skiing: [Suggestion] {
        guard SportTrip.isSkiSeason(now) else { return [] }
        return ranked(data.ski.compactMap { a in
            // (one drag lift is a village's own)
            guard a.lifts >= 2, let door = a.door, openLifts[a.id] != 0 else { return nil }
            var f = found(.ski, a.id, a.name, door, limit: a.lifts >= 12 ? 150 : a.lifts >= 5 ? 90 : 45) { arrival in
                SportTrip.areLiftHours(arrival + 2 * 3600) || arrival < clock(8, 30) ? .lifts(open: openLifts[a.id], all: a.lifts) : nil
            }
            f?.score -= 3 * Double(min(a.lifts, 20))
            return f
        })
    }

    /// Out of the ski season, with two hours of light.
    private var biking: [Suggestion] {
        guard !SportTrip.isSkiSeason(now), SwissTime.calendar.component(.month, from: now) != 11 else { return [] }
        return ranked(data.mtb.compactMap { a in
            guard a.km >= 10, let door = a.door else { return nil }
            var f = found(.bike, a.id, a.name, door, limit: a.lifts > 0 && a.km >= 40 ? 120 : 60) { arrival in
                isLight(from: arrival, for: 120, at: door) == nil ? nil : .trails(km: a.km, lifts: a.lifts)
            }
            f?.score -= Double(min(a.km, 80)) / 2 + (a.lifts > 0 ? 20 : 0)
            return f
        })
    }

    // MARK: Hikes

    /// How high up the ways are usually free of snow, by month (m). A rule of thumb; no snow report says so.
    static func snowFree(_ date: Date) -> Int {
        [1000, 1000, 1000, 1300, 1700, 2200, 3000, 3000, 2800, 2200, 1400, 1100][SwissTime.calendar.component(.month, from: date) - 1]
    }

    /// Back at a stop half an hour before sunset, not longer to reach than to walk, nothing difficult; two of one long route count as one, and two
    /// between the same places (either way round).
    private var hiking: [Suggestion] {
        let highest = Self.snowFree(now)
        let fit = data.hikes.filter { h in
            h.hasStops && h.top <= highest && h.isBarrierFree == isBarrierFree && h.level < 2 && (isBarrierFree ? 30...300 : 60...300).contains(h.minutes)
        }
        var seen = Set<String>()
        let ends = Dictionary(fit.map { ("hike:" + $0.id, [$0.from, $0.to].sorted().joined(separator: "|")) }, uniquingKeysWith: { a, _ in a })
        return ofTheDay(fit, at: \.start) { h in
            found(.hike, h.id, h.title, h.start, limit: min(90, max(30, h.minutes))) { arrival in
                isLight(from: arrival, for: h.minutes + 30, at: h.start).map { .hike(minutes: h.minutes, light: $0.set) }
            }
        }.filter { s in
            let marks = [String(s.id.prefix { $0 != "." }), ends[s.id] ?? s.id]
            defer { seen.formUnion(marks) }
            return seen.isDisjoint(with: marks)
        }
    }

    /// The day's light, where it lasts from `from` for so many minutes.
    private func isLight(from: Date, for minutes: Int, at p: SportPoint) -> Daylight? {
        guard let light = Daylight(on: now, at: p), from >= light.rise - 1800, from + Double(minutes) * 60 <= light.set else { return nil }
        return light
    }

    private func clock(_ hour: Int, _ minute: Int) -> Date { SwissTime.calendar.date(bySettingHour: hour, minute: minute, second: 0, of: now) ?? now }

    // MARK: Museums, castles, zoos

    /// A trip is one from here on (km).
    static let tripKm = 8.0

    /// Open for an hour once one is there, by its own hours; one that does not say so for today is left out.
    private var visits: [Suggestion] {
        let far = data.trips.filter { km($0.at) >= Self.tripKm && (!isBarrierFree || $0.wheelchair == "yes") }
        var seen = Set<String>(), more: [Suggestion] = []
        let list = ofTheDay(far, at: \.at) { t in
            found(.trip, t.id, t.name, t.at, limit: 90) { arrival in
                Visit(t.hours, from: arrival).map { .visit(kind: t.kind, from: $0.from, until: $0.until) }
            }
        }
        // a museum, a castle and a zoo before three museums
        return list.filter { s in
            guard case .visit(let kind, _, _) = s.why, !seen.insert(kind).inserted, !kept.contains(s.id) else { return true }
            more.append(s)
            return false
        } + more
    }
}

/// When a place can be visited on a day, by OpenStreetMap's opening hours.
nonisolated struct Visit: Hashable, Sendable {
    /// "10:00": it opens later that day; nil: open when one gets there.
    var from: String?
    /// "17:00"; nil: all day.
    var until: String?

    /// nil: closed, shut within the hour, or its hours do not say.
    init?(_ hours: String, from arrival: Date) {
        var at = OpeningHours.WallClock(arrival)
        guard var state = OpeningHours.openState(hours, now: at), Self.isSaid(hours, on: at) else { return nil }
        if state.open == false {
            guard let opens = Self.time(state.text, after: "Opens ") else { return nil }
            from = opens.text
            (at.hour, at.minute) = (opens.minutes / 60, opens.minutes % 60)
            // (not hours of standing at the door)
            guard opens.minutes - OpeningHours.WallClock(arrival).minutes <= 180, let then = OpeningHours.openState(hours, now: at) else { return nil }
            state = then
        }
        guard state.open == true else { return nil }
        guard state.text != "Open 24 hours" else { return }
        guard let closes = Self.time(state.text, after: "Closes ") else { return nil }
        // (after midnight)
        guard (closes.minutes < at.minutes ? closes.minutes + 1440 : closes.minutes) - at.minutes >= 60 else { return nil }
        until = closes.text
    }

    /// Not on a day that is a holiday in some cantons (26 December), where the hours say nothing of holidays: many places are shut then.
    private static func isSaid(_ hours: String, on day: OpeningHours.WallClock) -> Bool {
        guard OpeningHours.publicHoliday(day) == .some, let h = OpeningHours.hours(hours) else { return true }
        return h.holiday != nil || h.week.allSatisfy { $0 == [OpeningHours.Span(a: 0, b: 1440)] }
    }

    /// The time in "Open · Closes 17:00"; nil where another day is named before it.
    private static func time(_ text: String, after word: String) -> (text: String, minutes: Int)? {
        guard let r = text.range(of: word), let m = text[r.upperBound...].wholeMatch(of: #/(\d\d):(\d\d)/#), let h = Int(m.1), let min = Int(m.2) else { return nil }
        return (String(m.0), h * 60 + min)
    }
}
