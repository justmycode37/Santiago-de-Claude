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
    /// Getting your skis or bike ready before a way down, and at the start of a way there (s).
    static func readyS(_ sport: Sport) -> Double {
        sport == .ski ? 300 : 120
    }
    static let readyThereS = 120.0
    /// A way is offered only where the walk at the end is longer than this (s), and where it is this much quicker (s).
    static let longWalkS = 300, worthS = 60.0

    /// The time of the way down, with getting ready, in whole minutes (s).
    static func downS(_ seconds: Double, _ sport: Sport) -> Double {
        ((seconds + readyS(sport)) / 60).rounded(.up) * 60
    }
    static func thereS(_ seconds: Double) -> Double {
        ((seconds + readyThereS) / 60).rounded(.up) * 60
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
        [12, 1, 2, 3, 4]
            .contains(SwissTime.calendar.component(.month, from: t))
    }

    /// Whether ski lifts usually run at this time (08:30 to 16:30): their runs are open then too.
    static func areLiftHours(_ t: Date) -> Bool {
        let c = SwissTime.calendar.dateComponents([.hour, .minute], from: t), m = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        return (510 ... 990).contains(m)
    }

    /// Whether an add-on offers its ways at that time: not for "arrive by", and with both add-ons on, skis in the ski season and
    /// the bike out of it.
    static func isOffered(_ sport: Sport, _ q: JourneyTimeQuery, now: Date, otherIsOn: Bool) -> Bool {
        !q.arriveBy && !(otherIsOn && isSkiSeason(askedAt(q, now: now)) != (sport == .ski))
    }

    // MARK: Journeys

    /// The first journey (the best one first) that starts with lifts, and the last of them, before any other vehicle.
    private static func firstCable(_ o: SportPlans) -> (parts: [JourneyPart], end: Int)? {
        for j in [o.best] + o.journeys {
            var end: Int?
            for (i, p) in j.parts.enumerated() {
                guard let r = p.ride else { continue }
                if r.line.mode != .cable { break }
                end = i
            }
            if let end { return (j.parts, end) }
        }
        return nil
    }

    /// Where the lifts end that a journey starts with: the stop to ski or ride down to.
    static func valleyStop(_ o: SportPlans) -> Kante_V1_StopCall? {
        firstCable(o).flatMap { $0.parts[$0.end].ride?.to }
    }

    /// Whether the stop on the way is up there, on those lifts: skiing down would pass it by.
    static func isOnLifts(_ via: SportVia?, _ o: SportPlans) -> Bool {
        guard let via, let c = firstCable(o) else { return false }
        return c.parts[...c.end].enumerated().contains { i, p in
            if let w = p.walk { return w.kind == .toVia }
            guard let id = via.place.id, let stops = p.ride?.stops else { return false }
            return (i == c.end ? stops.dropLast() : stops[...]).contains { $0.quay.stationID == id }
        }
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

    /// It runs, and its changes work with the current times.
    private static func isSound(_ j: Journey) -> Bool {
        !j.cancelled && !j.missedConnection && !j.alerts.contains { $0.kind == .cancelled } && !JourneyNotes
            .changeSpares(j).contains { $0.level == .missed }
    }

    /// The journey that arrives first, of those leaving at `at` or later (a walk leaves whenever you do).
    static func first(_ o: SportPlans, at: Date, where ok: (Journey) -> Bool = { _ in
        true
    }) -> (journey: Journey, arrival: Date)? {
        let rides = o.journeys.filter { $0.departure >= at }.map { ($0, $0.arrival) }
        let walk = o.walk.map { [($0, at + Double($0.durationS))] } ?? []
        var best: (journey: Journey, arrival: Date)?
        for (j, arrival) in rides + walk
            where isSound(j) && ok(j) && (best.map { arrival < $0.arrival } ?? true)
        { best = (
            j,
            arrival
        ) }
        return best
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
        return Array(tops.enumerated().sorted { ($0.element.seconds, $0.offset) < ($1.element.seconds, $1.offset) }
            .map(\.element).prefix(3))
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
