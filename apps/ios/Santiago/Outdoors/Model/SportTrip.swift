import CoreLocation
import Foundation

// A journey with a way on skis or by bike before or after it: "Ski down to Zermatt, Furi", "Ski there from Blauherd"
// (apps/web/src/extensions/sport-core.ts and sport-area.ts). Pure logic; `SportTripPlanner` asks for the plans and holds the state.

/// An end of a trip, or a stop on the way.
nonisolated struct SportTripPlace: Hashable, Sendable {
    var title: String
    var point: SportPoint
    /// The engine's id ("st:…"), when it has one.
    var id: String?

    var isStation: Bool { id?.hasPrefix("st:") == true }

    /// Stations by their ids; other places by theirs, or when they are within 25 m.
    func isSame(as o: SportTripPlace) -> Bool {
        if isStation, o.isStation { return id == o.id }
        return (id != nil && id == o.id) || SportGeo.distM(point, o.point) < 25
    }
}

/// A stop the journeys go through, and how long they stay there (s).
nonisolated struct SportVia: Hashable, Sendable {
    var place: SportTripPlace
    var stayS: Double
}

/// The journeys planned for a trip.
nonisolated struct SportPlans: Sendable {
    var journeys: [Journey]
    var walk: Journey?
    var best: Journey
}

nonisolated enum SportTrip {
    private static func buffered(_ seconds: Double, ski: Bool, down: Bool) -> Double {
        struct Buffer: Encodable { let seconds: Double; let ski, down: Bool }
        let request = Buffer(seconds: seconds, ski: ski, down: down)
        return Rules.ask(.trails, ["buffer": request])!
    }

    /// A way is offered only where the walk at the end is longer than this (s), and where it is this much quicker (s).
    static let longWalkS = 300, worthS = 60.0

    /// The time of the way down, with getting ready, in whole minutes (s).
    static func downS(_ seconds: Double, _ sport: Sport) -> Double {
        buffered(seconds, ski: sport == .ski, down: true)
    }
    static func thereS(_ seconds: Double) -> Double {
        buffered(seconds, ski: false, down: false)
    }

    // MARK: Times

    static func upMinute(_ t: Date)
        -> Date
    {
        Date(timeIntervalSince1970: (t.timeIntervalSince1970 / 60).rounded(.up) * 60)
    }
    static func downMinute(_ t: Date)
        -> Date
    {
        Date(timeIntervalSince1970: (t.timeIntervalSince1970 / 60).rounded(.down) * 60)
    }

    /// The time asked for, or now when that is past.
    static func askedAt(_ q: JourneyTimeQuery, now: Date) -> Date {
        max(now, q.date ?? now)
    }
    /// When you are down in the valley: the time asked for, and the way there.
    static func downAt(_ q: JourneyTimeQuery, now: Date,
                       seconds: Double) -> Date
    {
        upMinute(askedAt(q, now: now) + seconds)
    }

    /// December to April.
    static func isSkiSeason(_ t: Date) -> Bool {
        Rules.ask(.trails, ["season": SwissTime.calendar.component(.month, from: t)])!
    }

    /// Whether ski lifts usually run at this time (08:30 to 16:30): their runs are open then too.
    static func areLiftHours(_ t: Date) -> Bool {
        let c = SwissTime.calendar.dateComponents([.hour, .minute], from: t), m = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        return Rules.ask(.trails, ["liftHours": m])!
    }

    /// Whether an add-on offers its ways at that time: not for "arrive by", and with both add-ons on, skis in the ski season and
    /// the bike out of it.
    static func isOffered(_ sport: Sport, _ q: JourneyTimeQuery, now: Date, otherIsOn: Bool) -> Bool {
        !q.arriveBy && !(otherIsOn && isSkiSeason(askedAt(q, now: now)) != (sport == .ski))
    }

    // MARK: Journeys

    /// The first journey (the best one first) that starts with lifts, and the last of them, before any other vehicle.
    private struct Cable: Decodable { let index, end: Int; let via: Bool }

    private static func firstCable(_ plans: SportPlans, via: SportVia? = nil) -> Cable? {
        struct Part: Encodable { let cable: Bool?; let via: Bool; let stops: [Bool] }
        let trips = ([plans.best] + plans.journeys).map { journey in
            journey.parts.map { part -> Part in
                var stops: [Bool] = []
                if let id = via?.place.id, let ride = part.ride { stops = ride.stops.map { $0.quay.stationID == id } }
                return Part(cable: part.ride.map { $0.line.mode == .cable },
                            via: part.walk?.kind == .toVia, stops: stops)
            }
        }
        return Rules.ask(.trails, ["cable": trips])
    }

    static func valleyStop(_ o: SportPlans) -> Kante_V1_StopCall? {
        guard let choice = firstCable(o) else { return nil }
        return ([o.best] + o.journeys)[choice.index].parts[choice.end].ride?.to
    }

    static func isOnLifts(_ via: SportVia?, _ o: SportPlans) -> Bool {
        via != nil && firstCable(o, via: via)?.via == true
    }

    /// The (last) stop on the way for a plan to the top of a lift: none where it is that top, and its stay is added after.
    static func viaToTop(_ via: SportVia?, _ top: SportPoint) -> (via: SportVia?, stayS: Double) {
        guard let via, via.place.isSame(as: SportTripPlace(title: "", point: top)) else { return (via, 0) }
        return (nil, via.stayS)
    }

    /// Whether a plan without the stop on the way (it was the top) has to be made again through it: it ends somewhere else.
    static func goesPast(_ via: SportVia?, dropped: Bool, stop: SportPoint) -> Bool {
        dropped && via.map { !$0.place.isSame(as: SportTripPlace(title: "", point: stop)) } == true
    }

    /// The journey that arrives first, of those leaving at `at` or later (a walk leaves whenever you do).
    static func first(_ o: SportPlans, at: Date, where ok: (Journey) -> Bool = { _ in
        true
    }) -> (journey: Journey, arrival: Date)? {
        struct Row: Encodable {
            let departure, arrival: Double
            let walk: Double?
            let eligible: Bool
        }
        struct First: Encodable { let at: Double; let journeys: [Row] }
        struct Choice: Decodable { let index: Int; let arrival: Double }
        let rows = o.journeys + (o.walk.map { [$0] } ?? [])
        let request = First(at: at.timeIntervalSince1970 * 1000, journeys: rows.enumerated().map { i, j in
            Row(departure: j.departure.timeIntervalSince1970 * 1000, arrival: j.arrival.timeIntervalSince1970 * 1000,
                walk: i == o.journeys.count ? Double(j.durationS) * 1000 : nil, eligible: j.canBeMade && ok(j))
        })
        guard let choice: Choice = Rules.ask(.trails, ["first": request]) else { return nil }
        return (rows[choice.index], Date(timeIntervalSince1970: choice.arrival / 1000))
    }

    /// The stop of its last ride.
    static func lastStop(_ j: Journey) -> Kante_V1_StopCall? {
        j.rides.last?.to
    }

    /// When a journey is at its last stop, a stay there included: the way on skis starts there, not at the end of its walk.
    static func rideEnd(_ j: Journey) -> Date {
        let tail = j.parts[((j.parts.lastIndex { $0.ride != nil }) ?? -1).advanced(by: 1)...].compactMap(\.walk)
        guard let arrives = lastStop(j)?.expectedArr,
              !tail.contains(where: { $0.kind == .toVia }) else { return j.arrival }
        var was = arrives, stay = 0.0
        for w in tail {
            if w.dep > was { stay += Double(w.dep - was) }
            was = w.arr
        }
        return Date(kante: arrives) + stay
    }

    // MARK: Bikes

    private static func bikes(_ j: Journey) -> [Kante_V1_Bikes] {
        j.rides.flatMap(\.legs).map(\.bikes)
    }
    static func takesBikes(_ j: Journey) -> Bool {
        !bikes(j).contains(.none)
    }
    static func needsBikeReservation(_ j: Journey) -> Bool {
        bikes(j).contains(.reservation)
    }

    /// "PE 30: bike reservation needed · B 12: takes no bikes".
    static func bikeNotes(_ j: Journey) -> String? {
        var notes: [String] = []
        for l in j.rides.flatMap(\.legs) where l.bikes == .none || l.bikes == .reservation {
            let note = "\(ShownLine(l.line, to: l.headsign).label): \(l.bikes == .none ? String(localized: "takes no bikes") : String(localized: "bike reservation needed"))"
            if !notes.contains(note) { notes.append(note) }
        }
        return notes.isEmpty ? nil : notes.joined(separator: " · ")
    }

    static func suits(_ j: Journey, _ sport: Sport) -> Bool {
        sport == .ski || takesBikes(j)
    }
}

// MARK: Ways through an area

/// How ways are found, as a value to hand to another thread: the speed, and the waits at the lifts of each area.
nonisolated struct SportRouting: Hashable, Sendable {
    var sport: Sport
    var pace: SportPace
    /// By area, where the lifts' states count; an area without: two minutes at each lift.
    var waits: [String: [Double]] = [:]

    /// `down`: the way starts a journey, on skis or by bike all the way (no lift down).
    func options(_ area: SportArea, from: SportPoint, to: SportPoint, down: Bool = false) -> [SportRoute] {
        sport == .ski ? SkiRouter.options(
            area,
            from: from,
            to: to,
            kmh: pace.kmh,
            waits: waits[area.id],
            skisDown: down
        )
            : BikeRouter.options(area, from: from, to: to, kmh: pace.kmh, climb: pace.climb, noLiftDown: down)
    }

    /// The time of the quickest way (s); nil without one, or without a run or trail on it.
    func seconds(_ area: SportArea, from: SportPoint, to: SportPoint) -> Double? {
        options(area, from: from, to: to).last.flatMap { $0.usesWays ? $0.seconds : nil }
    }

    /// A stop to go to by public transport, and how long the way from there takes.
    struct Top: Hashable, Sendable { var point: SportPoint, area: String, seconds: Double }

    /// The lift stations from which a place is reached the quickest, at most three.
    func tops(_ areas: [SportArea], to: SportPoint) -> [Top] {
        var tops: [Top] = []
        if sport == .ski {
            guard let area = areas.first, area.isOnWays(to, .ski) else { return [] }
            for s in SkiRouter.stations(
                area,
                to: to,
                SkiPrefs(kmh: pace.kmh, max: .freeride, waits: waits[area.id]),
                max: 6
            ) where tops.count < 3 {
                if Task.isCancelled { return [] }
                if let t = seconds(area, from: s.point, to: to) { tops.append(Top(
                    point: s.point,
                    area: area.id,
                    seconds: t
                )) }
            }
        } else {
            for area in areas where area.isOnWays(to, .mtb) {
                for p in BikeRouter.stations(area) {
                    if Task.isCancelled { return [] }
                    if let t = seconds(area, from: p, to: to) { tops.append(Top(point: p, area: area.id, seconds: t)) }
                }
            }
        }
        let indices: [Int] = Rules.ask(.trails, ["tops": tops.map(\.seconds)])!
        return indices.map { tops[$0] }
    }
}

nonisolated extension SportArea {
    /// Metres to the nearest named or rated trail within reach; nil: none.
    func trailDistance(_ p: SportPoint) -> Double? {
        BikeRouter.nearest(
            SportArea(id: id, name: name, box: box, lifts: lifts,
                      ways: ways.filter { $0.grade != nil || $0.ref != nil }),
            p
        )?.metres
    }

    /// Whether a place is on the slopes (300 m from a point of a run or the end of a lift), or near a trail.
    func isOnWays(_ p: SportPoint, _ sport: Sport) -> Bool {
        guard sport == .ski else { return trailDistance(p) != nil }
        return lifts
            .contains { SportGeo.distM($0.bottom, p) <= SportGeo.reachM || SportGeo.distM($0.top, p) <= SportGeo.reachM
            }
            || ways.contains { $0.path.contains { SportGeo.distM($0, p) <= SportGeo.reachM } }
    }
}
