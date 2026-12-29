import Foundation

/// How long it takes to get somewhere from here, as the engine planned it.
nonisolated enum ExploreTravel: Hashable, Sendable {
    /// `by`: what one rides the longest; nil: on foot all the way. `leave`: when to go for it; nil: now, on foot, else not known.
    case takes(minutes: Int, arrival: Date, by: LineMode?, leave: Date? = nil)
    /// No way there by public transport today.
    case none

    /// - Parameter query: what was asked; a walk is told to begin in time for it.
    init(_ j: Journey, for query: JourneyTimeQuery, now: Date) {
        func seconds(_ r: JourneyRide) -> Double {
            (r.to.planned(arrival: true) ?? 0) -
                (r.from.planned(arrival: false) ?? 0)
        }
        self = .takes(
            minutes: Int((Double(j.durationS) / 60).rounded()),
            arrival: j.arrival,
            by: j.rides.max { seconds($0) < seconds($1) }.map { LineMode($0.mode) },
            leave: j.isWalkOnly ? Self.walk(Double(j.durationS), query, now: now) : j.departure
        )
    }

    /// When to set out on foot; nil: now.
    static func walk(_ seconds: Double, _ query: JourneyTimeQuery, now: Date = .distantPast) -> Date? {
        query.date.map { query.arriveBy ? $0 - seconds : $0 }.flatMap { $0 < now ? nil : $0 }
    }

    /// The way the engine plans, where one can still go it. One that is cancelled or misses a change is none. To be there in time one may have
    /// had to leave already: then the next one counts.
    static func ask(_ query: JourneyTimeQuery, now: Date,
                    plan: (JourneyTimeQuery) async throws -> Journey?) async throws -> ExploreTravel
    {
        func hasLeft(_ j: Journey) -> Bool {
            !j.isWalkOnly && j.departure < now - grace
        }
        var query = query, best = try await plan(query)
        if query.arriveBy, best.map(hasLeft) == true {
            query = JourneyTimeQuery()
            best = try await plan(query)
        }
        guard let best, best.canBeMade, !hasLeft(best) else { return .none }
        return ExploreTravel(best, for: query, now: now)
    }

    /// So long (s) after its time one may still catch it.
    private static let grace = 60.0

    /// When to leave for it has gone by: how long it takes still holds, the time does not.
    func isGone(_ now: Date) -> Bool {
        if case .takes(_, _, _, let leave?) = self { leave < now - Self.grace }
        else { false }
    }
    /// One leaves now or within half an hour: where one is and how late things run counts.
    func isSoon(_ now: Date) -> Bool {
        guard case .takes(_, _, let mode, let leave) = self else { return false }
        return leave.map { $0 < now + 1800 } ?? (mode == nil)
    }
    var withoutTime: ExploreTravel { if case .takes(let m, let arrival, let mode, _) = self { .takes(
        minutes: m,
        arrival: arrival,
        by: mode
    ) } else { self } }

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
        /// Whether it is open cannot be said: its page has the hours as they are written.
        case check(kind: String)
        /// In the open, by day.
        case sight(kind: String)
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
    /// nil: nobody has said yet.
    var travel: ExploreTravel?
    /// Whether it stays is being asked: grey until then, so that nothing one reads or taps goes away.
    var isAsked = false
    /// Not where its hours have to be looked up first.
    var isSure: Bool { if case .check = why { false } else { true } }
    /// The morning it is for, where that was another day as it was chosen. (Over midnight tomorrow's becomes today's: ask `otherDay`.)
    var day: Date?
    var target: Date?
    var arriveBy = false
    /// The day it is for, as long as that is not today.
    func otherDay(_ now: Date) -> Date? {
        day.flatMap { SwissTime.calendar.isDate($0, inSameDayAs: now) ? nil : $0 }
    }

    /// What "Directions" asks: the very journey that was promised, or once that has left, from now on; else what the promise was asked with.
    func directions(now: Date) -> JourneyTimeQuery {
        if case .takes(_, _, let mode, let leave)? = travel {
            if let leave { return travel?.isGone(now) == true ? JourneyTimeQuery() : JourneyTimeQuery(date: leave) }
            // (a ride without its time is one that has left: `withoutTime`)
            if mode != nil { return JourneyTimeQuery() }
        }
        return query(leaving: day.flatMap { $0 > now ? $0 : nil }, now: now)
    }

    /// What to ask the engine: to be there as it begins or opens, else to leave at `start` (nil: now).
    func query(leaving start: Date?, now: Date) -> JourneyTimeQuery {
        let from = start ?? now
        switch why {
        case .event(let begins, _, _) where begins > from: return JourneyTimeQuery(arriveBy: true, date: begins)
        case .visit(_, let opens?, _):
            let c = opens.split(separator: ":").compactMap { Int($0) }
            if c.count == 2, let at = SwissTime.calendar.date(bySettingHour: c[0], minute: c[1], second: 0, of: from),
               at > from
            { return JourneyTimeQuery(
                arriveBy: true,
                date: at
            ) }
        case .check, .sight:
            if let target, target > from { return JourneyTimeQuery(arriveBy: arriveBy, date: target) }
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
    /// No day trip beside one of these: they are suggested already.
    var beside: [SportPoint] = []
    /// These kinds after the others: they were suggested for the day before.
    var last: Set<Suggestion.Kind> = []
    /// The day trips that have a photo (everything else has at least an example); nil: that does not matter. Only those, or with `isPlain` only the others.
    var pictured: Set<String>?
    var isPlain = false
    /// What has a photo of its very own: it comes before what has none or only an example. nil: that does not matter.
    var own: Set<String>?
    /// A day trip may be somewhat further away: it is worth it for its photo.
    var isFar = false

    static let most = 4

    struct Season: Decodable, Sendable {
        let winter: Bool
        let snow: Int
    }

    // Looking up a photo for each place should not repeat the same question.
    private static let seasons: [Season?] = (1 ... 12).map { Rules.ask("explore", ["season": $0]) }

    static func season(_ date: Date) -> Season? {
        seasons[SwissTime.calendar.component(.month, from: date) - 1]
    }

    static func categories(_ trips: [ExploreData.Trip]) -> [String: String] {
        let names = Array(Set(trips.map(\.kind)))
        let sorts: [String] = Rules.ask("explore", ["categories": names]) ?? []
        return Dictionary(uniqueKeysWithValues: zip(names, sorts))
    }

    private struct Day: Encodable {
        let date, month, offset, now, count: Int
        let hours: [String: [[Int]]]
        let photos: Set<String>?
        let kept, last: [String]
        let beside: [[Double]]
        let far: Bool
    }

    private struct Row: Encodable {
        var id: String, kind: String
        var lon, lat, km: Double
        var travel: [Int]?
        var lifts, length: Int?
        var category: String?
        var outside, air, accessible, stops: Bool?
        var top, minutes, level: Int?
        var ends: String?
        var date, start, end: Int?
        var title: String?
        var tags: [String]?
        var preferred: Bool?
    }

    private struct Request: Encodable {
        let days: [Day], rows: [Row], stepFree: Bool
    }

    private struct Idea: Decodable {
        let id: String
        let at: Int
        let arrive, check, sight: Bool
        let closes, sunset: Int?

        static func clock(_ minute: Int) -> String {
            String(format: "%02d:%02d", minute / 60 % 24, minute % 60)
        }
    }

    /// Give the local rules distances and catalogue entries. The origin stays here.
    func choose(_ count: Int = most) -> [Suggestion] {
        guard count > 0, let noon = SwissTime.calendar.date(bySettingHour: 12, minute: 0, second: 0, of: now)
        else { return [] }
        let wall = OpeningHours.WallClock(now)
        func minute(_ date: Date) -> Int {
            let time = OpeningHours.WallClock(date)
            return (time.dayNumber - wall.dayNumber) * 1440 + time.minutes
        }

        var rows: [Row] = [], cards: [String: (Idea) -> Suggestion?] = [:], values: [String: String] = [:]
        func add(_ kind: Suggestion.Kind, _ key: String, _ at: SportPoint, _ name: String,
                 facts: (inout Row) -> Void, why: @escaping (Idea) -> Suggestion.Why?)
        {
            let id = "\(kind.rawValue):\(key)", km = SportGeo.distM(here, at) / 1000
            guard !without.contains(id) else { return }
            let way = travel[id]
            var row = Row(id: id, kind: kind == .bike ? "mtb" : kind.rawValue, lon: at.lon, lat: at.lat, km: km)
            switch way {
            case .none?: return
            case .takes(let minutes, let arrival, _, _)?: row.travel = [minutes, minute(arrival)]
            case nil: break
            }
            facts(&row)
            rows.append(row)
            cards[id] = { idea in
                guard let reason = why(idea) else { return nil }
                var card = Suggestion(id: id, kind: kind, name: name, why: reason, at: at, km: km, travel: way)
                if (idea.check || idea.sight), idea.at > wall.minutes {
                    card.target = SwissTime.calendar.date(
                        bySettingHour: idea.at / 60,
                        minute: idea.at % 60,
                        second: 0,
                        of: noon
                    )
                    card.arriveBy = idea.arrive
                }
                return card
            }
        }

        if !isPlain && kinds.contains(.ski) {
            for a in data.ski {
                let open = openLifts[a.id]
                guard let door = a.door, open != 0 else { continue }
                add(.ski, a.id, door, a.name) { $0.lifts = a.lifts }
                    why: { _ in .lifts(open: open, all: a.lifts) }
            }
        }
        if !isPlain && kinds.contains(.bike) {
            for a in data.mtb {
                guard let door = a.door else { continue }
                add(.bike, a.id, door, a.name) {
                    $0.lifts = a.lifts
                    $0.length = a.km
                } why: { _ in .trails(km: a.km, lifts: a.lifts) }
            }
        }
        if !isPlain && kinds.contains(.hike) {
            for h in data.hikes {
                add(.hike, h.id, h.start, h.invitation) {
                    $0.minutes = h.minutes
                    $0.top = h.top
                    $0.level = h.level
                    $0.accessible = h.isBarrierFree
                    $0.stops = h.hasStops
                    $0.ends = [h.from, h.to].sorted().joined(separator: "|")
                } why: { idea in
                    guard let sunset = idea.sunset else { return nil }
                    return .hike(minutes: h.minutes, light: noon + Double(sunset - 720) * 60)
                }
            }
        }
        if !isPlain && kinds.contains(.event) {
            for e in events {
                guard let start = e.start, e.areaOnly != true, SwissTime.calendar.isDate(start, inSameDayAs: now)
                else { continue }
                let end = EventDates.finish(e.when)
                add(.event, e.id, SportPoint(e.lon, e.lat), e.title) {
                    $0.date = wall.dayNumber
                    $0.start = minute(start)
                    $0.end = end.map(minute)
                    $0.title = Folding.fold(e.title)
                    $0.tags = e.tags
                    $0.preferred = !tags.isDisjoint(with: e.tags)
                } why: { _ in .event(
                    start: start,
                    end: end,
                    venue: e.venue.components(separatedBy: ", ").first ?? e.venue
                ) }
            }
        }
        if kinds.contains(.trip) {
            for t in data.trips {
                if let pictured, pictured.contains("trip:" + t.id) == isPlain { continue }
                add(.trip, t.id, t.at, t.name) {
                    $0.category = t.kind
                    $0.outside = t.isOutside
                    $0.air = t.isOpenAir
                    $0.top = t.top
                    $0.accessible = t.wheelchair == "yes"
                    if !t.isOutside { values[$0.id] = t.hours.isEmpty ? "24/7" : t.hours }
                } why: { idea in
                    if idea.check { return .check(kind: t.kind) }
                    if idea.sight { return .sight(kind: t.kind) }
                    return .visit(kind: t.kind, from: idea.arrive ? Idea.clock(idea.at) : nil,
                                  until: idea.closes.map(Idea.clock))
                }
            }
        }
        let weeks = SeasonalHours.weeks(values, on: wall)
        let hours = weeks.compactMapValues { SeasonalHours.intervals($0, on: wall) }
        let day = Day(date: wall.dayNumber, month: wall.month, offset: SwissTime.zone.secondsFromGMT(for: noon) / 60,
                      now: wall.minutes, count: count, hours: hours,
                      photos: own, kept: kept, last: last.map { $0 == .bike ? "mtb" : $0.rawValue },
                      beside: beside.map { [$0.lon, $0.lat] }, far: isFar)
        let request = Request(days: [day], rows: rows, stepFree: isBarrierFree)
        let ideas: [Idea] = Rules.ask("explore", request) ?? []
        return ideas.compactMap { cards[$0.id]?($0) }
    }
}
