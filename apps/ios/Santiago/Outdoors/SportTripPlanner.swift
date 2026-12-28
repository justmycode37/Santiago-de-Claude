import CoreLocation
import Foundation
import Observation

/// "Ski down to Furi" and "Ski there from Blauherd", and the same by bike: looks for them each time journeys are planned, offers
/// them above the journeys, and while one is taken adds its way to them (apps/web/src/extensions/sport-area.ts `planDown`, `planThere`,
/// `tripEnds`). The way itself is the store's.
@Observable
final class SportTripPlanner: TripAddon {
    /// Plans journeys on the side; nil: none, or no answer.
    typealias Plan = (_ from: SportTripPlace, _ to: SportTripPlace, _ q: JourneyTimeQuery, _ vias: [SportVia]) async
        -> SportPlans?

    /// The trip on screen, with its journeys.
    struct Trip {
        var from: AppPlace
        var to: AppPlace
        var query: JourneyTimeQuery
        var plans: SportPlans
        var vias: [SportVia] = []

        func isSame(as o: Trip) -> Bool {
            from == o.from && to == o.to && query == o.query && vias == o.vias
        }
    }

    private struct Down {
        var valley: SportTripPlace
        var area: String
        /// The way down (s), and with getting ready.
        var ride: Double, seconds: Double
        var plans: SportPlans
    }

    /// A stop to go to, and the way from there.
    private struct There {
        var stop: SportTripPlace
        var area: String
        var ride: Double, seconds: Double
        var plans: SportPlans
        /// The journeys end at several stops: only those to this one count (`plans` of a place, not of the stop).
        var only: SportPoint?
        /// A stay at the top, which the plan left out (s).
        var stayS: Double
    }

    private struct Taken {
        var side: TripSide
        var detour: TripDetour
        var from: String
        /// Down: when you leave, and the time counted for the way.
        var leaving = Date.distantPast, seconds = 0.0
        var query: JourneyTimeQuery
    }

    let store: SportStore
    private var trip: Trip?
    private var down: Down?
    private var there: [There] = []
    private var taken: Taken?
    private var otherIsOn = false
    @ObservationIgnored private var task: Task<Void, Never>?
    private let plan: Plan
    private let take: (TripDetour?) -> Void
    /// When a journey leaves and arrives as things are now; nil for one not planned for the detour: from before it, or from on board.
    private let onDetour: (Journey) -> (start: Date, end: Date)?
    private let now: () -> Date

    init(
        store: SportStore,
        now: @escaping () -> Date = { AppClock.now },
        plan: @escaping Plan,
        onDetour: @escaping (Journey) -> (start: Date, end: Date)?,
        take: @escaping (TripDetour?) -> Void
    ) {
        self.store = store
        self.now = now
        self.plan = plan
        self.onDetour = onDetour
        self.take = take
    }

    private var sport: Sport { store.sport }

    // MARK: Following the trip

    /// The journeys are new, or the trip is another one or gone.
    func update(_ new: Trip?, detour: TripDetour?, otherIsOn: Bool) {
        self.otherIsOn = otherIsOn
        if let taken, taken.detour != detour {
            self.taken = nil
            if store.way?.trip != nil { store.close() }
        }
        task?.cancel()
        // (the same trip planned again keeps its offers until the new ones are known)
        if new == nil || detour != nil || !store.isOn || trip.map({ !new!.isSame(as: $0) }) != false { (down, there) = (
            nil,
            []
        ) }
        trip = new
        guard let new, detour == nil, store.isOn,
              SportTrip.isOffered(sport, new.query, now: now(), otherIsOn: otherIsOn) else { return }
        task = Task { [weak self] in
            guard let self else { return }
            let open = sport == .mtb || SportTrip.areLiftHours(SportTrip.askedAt(new.query, now: now()))
            let d = open ? await findDown(new) : nil
            if Task.isCancelled { return }
            down = d
            if downOffer(new, now: now()) != nil { there = []; return }
            let t = await findThere(new)
            if !Task.isCancelled { there = t }
        }
    }

    /// The search for offers is over (tests).
    func settled() async {
        await task?.value
    }

    /// The way shown is another one: closed, it is no longer part of the journey; slower or quicker, the journeys down in the
    /// valley start at another time.
    func follow() {
        guard var t = taken else { return }
        guard let way = store.way, way.trip == t.side else {
            taken = nil
            return take(nil)
        }
        guard t.side == .start, let route = way.route,
              SportTrip.downS(route.seconds, sport) != t.seconds else { return }
        t.seconds = SportTrip.downS(route.seconds, sport)
        t.detour.wayS = t.query.date == nil ? t.seconds : nil
        t.detour.leaving = way.start != nil ? SportTrip.upMinute(t.leaving + t.seconds) : SportTrip.downAt(
            t.query,
            now: now(),
            seconds: t.seconds
        )
        taken = t
        take(t.detour)
    }

    // MARK: Down

    private func findDown(_ trip: Trip) async -> Down? {
        await store.ready()
        let from = SportPoint(trip.from.coordinate), to = SportTripPlace(trip.to), near = store.areas(at: from)
        guard !near.isEmpty, !near.contains(where: { $0.box.contains(to.point, margin: SportGeo.margin) }),
              !trip.vias.contains(where: { SportTrip.isOnLifts(
                  $0,
                  trip.plans
              ) }),
              let stop = SportTrip.valleyStop(trip.plans), let valley = SportTripPlace(stop) else { return nil }
        let loaded = await store.load(near)
        // (nearest first, now that their runs are known)
        let areas = store.areas(at: from).compactMap { a in loaded.first { $0.id == a.id } }
        guard loaded.count == near.count, !Task.isCancelled, let hit = await Self.wayDown(
            areas,
            from,
            valley.point,
            store.routing
        ), !valley.isSame(as: to) else { return nil }
        let seconds = SportTrip.downS(hit.seconds, sport)
        let leaving = JourneyTimeQuery(date: SportTrip.downAt(trip.query, now: now(), seconds: seconds))
        var place = valley
        place.id = nil // (from the stop's own spot, not from anywhere in its station)
        guard !Task.isCancelled, let plans = await plan(place, to, leaving, trip.vias) else { return nil }
        return Down(valley: valley, area: hit.area, ride: hit.seconds, seconds: seconds, plans: plans)
    }

    /// The first area with a way down that ends on a run or trail, not on a lift.
    @concurrent
    private static func wayDown(_ areas: [SportArea], _ from: SportPoint, _ to: SportPoint,
                                _ routing: SportRouting) async -> (area: String, seconds: Double)?
    {
        for a in areas {
            if let r = routing.options(a, from: from, to: to, down: true).last,
               r.legs.last(where: { $0.kind != .walk })?.kind == .way
            { return (
                a.id,
                r.seconds
            ) }
        }
        return nil
    }

    private func downOffer(_ trip: Trip, now: Date) -> TripOffer? {
        guard let down, sport == .mtb || SportTrip.areLiftHours(SportTrip.askedAt(trip.query, now: now)),
              let first = SportTrip.first(
                  down.plans,
                  at: SportTrip.downAt(trip.query, now: now, seconds: down.seconds),
                  where: { SportTrip.suits($0, sport) }
              ) else { return nil }
        return TripOffer(id: "\(sport.rawValue)-down", title: sport.downTo(down.valley.title), symbol: sport.symbol,
                         before: sport.aboutThen(SportText.minutes(down.ride)), lines: first.journey.rides.map(\.line),
                         after: arrival(first.arrival, first.journey)) { [weak self] in self?.takeDown(down, trip) }
    }

    private func arrival(_ t: Date, _ j: Journey) -> String {
        String(localized: " · arrive \(SwissTime.clock(SportTrip.upMinute(t)))") +
            (sport == .mtb && SportTrip
                .needsBikeReservation(j) ? " · " + String(localized: "bike reservation needed") : "")
    }

    private func takeDown(_ d: Down, _ trip: Trip) {
        let at = SportTrip.downAt(trip.query, now: now(), seconds: d.seconds)
        let detour = TripDetour(
            from: AppPlace(id: "\(sport.rawValue)-valley", name: d.valley.title, coordinate: d.valley.point.coordinate,
                           kind: .stop),
            leaving: at,
            wayS: trip.query.date == nil ? d.seconds : nil
        )
        taken = Taken(
            side: .start,
            detour: detour,
            from: trip.from.name,
            leaving: at - d.seconds,
            seconds: d.seconds,
            query: trip.query
        )
        // From the place picked, or from where you are as you go.
        let start: SportStart? = trip.from.kind != .currentLocation || !store.isPositionKnown ? .place(
            trip.from.name,
            SportPoint(trip.from.coordinate)
        ) : nil
        store.show(.start, to: SportStore.End(title: d.valley.title, point: d.valley.point, area: d.area), from: start)
        take(detour)
    }

    // MARK: There

    private func findThere(_ trip: Trip) async -> [There] {
        await store.ready()
        let from = SportTripPlace(trip.from), to = SportTripPlace(trip.to), near = store.areas(at: to.point),
            sport = sport
        let suits = { (j: Journey) in SportTrip.suits(j, sport) }
        guard !near.isEmpty, !near.contains(where: { $0.box.contains(from.point, margin: SportGeo.margin) }),
              !to.isStation else { return [] }
        if let direct = SportTrip.first(trip.plans, at: earliest(trip.query, now()), where: suits),
           Int(direct.journey.parts.last?.walk?.durationS ?? 0) <= SportTrip.longWalkS { return [] }
        let loaded = await store.load(near)
        guard loaded.count == near.count, !Task.isCancelled else { return [] }
        // (nearest first, now that their runs are known)
        let areas = store.areas(at: to.point).compactMap { a in loaded.first { $0.id == a.id } },
            routing = store.routing
        let tops = await Self.tops(areas, to.point, routing)
        // Asked for at the same time.
        let asks = tops.map { top in Task { await stops(top, trip, from, areas.first { $0.id == top.area }, routing) } }
        return await withTaskCancellationHandler {
            var out: [There] = []
            for a in asks { out += await a.value }
            return out
        } onCancel: { asks.forEach { $0.cancel() } }
    }

    @concurrent
    private static func tops(_ areas: [SportArea], _ to: SportPoint,
                             _ routing: SportRouting) async -> [SportRouting.Top]
    {
        routing.tops(
            areas,
            to: to
        )
    }
    @concurrent
    private static func seconds(_ area: SportArea, _ from: SportPoint, _ to: SportPoint,
                                _ routing: SportRouting) async -> Double?
    {
        routing.seconds(
            area,
            from: from,
            to: to
        )
    }

    /// The stops near a top that journeys go to, with the way from each.
    private func stops(
        _ top: SportRouting.Top,
        _ trip: Trip,
        _ from: SportTripPlace,
        _ area: SportArea?,
        _ routing: SportRouting
    ) async -> [There] {
        let last = trip.vias.last, via = SportTrip.viaToTop(last, top.point), dropped = last != nil && via.via == nil,
            to = SportPoint(trip.to.coordinate)
        // (the engine leaves a stop on the way out where it is the top itself, but not one of several)
        guard !dropped || trip.vias.count == 1, let area, let plans = await plan(
            from,
            SportTripPlace(title: "", point: top.point),
            trip.query,
            dropped ? [] : trip.vias
        ) else { return [] }
        var out: [There] = [], seen: Set<SportPoint> = []
        for j in plans.journeys + (plans.walk.map { [$0] } ?? []) {
            guard let stop = SportTrip.lastStop(j).flatMap(SportTripPlace.init),
                  SportGeo.distM(stop.point, top.point) <= SportGeo.reachM,
                  seen.insert(stop.point).inserted else { continue }
            var through: SportPlans?
            if SportTrip.goesPast(last, dropped: dropped, stop: stop.point) {
                through = await plan(from, SportTripPlace(title: "", point: stop.point), trip.query, trip.vias)
                if through == nil { continue }
            }
            guard !Task.isCancelled else { return [] }
            guard let s = await Self.seconds(area, stop.point, to, routing) else { continue }
            out.append(There(stop: stop, area: area.id, ride: s, seconds: SportTrip.thereS(s), plans: through ?? plans,
                             only: through == nil ? stop.point : nil, stayS: through == nil ? via.stayS : 0))
        }
        return out
    }

    /// Journeys leaving this minute still count.
    private func earliest(_ q: JourneyTimeQuery, _ now: Date) -> Date {
        SportTrip.downAt(
            q,
            now: now - 59.999,
            seconds: 0
        )
    }

    private func thereOffer(_ trip: Trip, now: Date) -> TripOffer? {
        let at = earliest(trip.query, now), sport = sport
        var best: (there: There, journey: Journey, arrival: Date)?
        for t in there {
            let got = SportTrip.first(t.plans, at: at) { j in
                SportTrip
                    .suits(j, sport) &&
                    (t.only == nil || SportTrip.lastStop(j).flatMap(SportTripPlace.init)?.point == t.only)
            }
            guard let got else { continue }
            let atStop = t.only == nil ? got.arrival : SportTrip.rideEnd(got.journey) + t.stayS
            guard sport == .mtb || SportTrip.areLiftHours(atStop) else { continue }
            if best.map({ atStop + t.seconds < $0.arrival }) ?? true { best = (t, got.journey, atStop + t.seconds) }
        }
        guard let best else { return nil }
        if let direct = SportTrip.first(trip.plans, at: at, where: { SportTrip.suits($0, sport) }),
           direct.arrival.timeIntervalSince(best.arrival) < SportTrip.worthS { return nil }
        return TripOffer(
            id: "\(sport.rawValue)-there",
            title: sport.thereFrom(best.there.stop.title),
            symbol: sport.symbol,
            before: "",
            lines: best.journey.rides.map(\.line),
            after: sport.thenAbout(SportText.minutes(best.there.ride)) + arrival(best.arrival, best.journey)
        ) { [weak self] in
            self?.takeThere(best.there, trip)
        }
    }

    private func takeThere(_ t: There, _ trip: Trip) {
        let detour = TripDetour(to: AppPlace(
            id: "\(sport.rawValue)-top",
            name: t.stop.title,
            coordinate: t.stop.point.coordinate,
            kind: .stop
        ))
        taken = Taken(side: .end, detour: detour, from: trip.from.name, query: trip.query)
        store.show(
            .end,
            to: SportStore.End(title: trip.to.name, point: SportPoint(trip.to.coordinate), area: t.area),
            from: .place(t.stop.title, t.stop.point)
        )
        take(detour)
    }

    // MARK: TripAddon

    func offers(now: Date) -> [TripOffer] {
        guard let trip, taken == nil, store.isOn,
              SportTrip.isOffered(sport, trip.query, now: now, otherIsOn: otherIsOn) else { return [] }
        return (downOffer(trip, now: now) ?? thereOffer(trip, now: now)).map { [$0] } ?? []
    }

    func time(_ side: TripSide, of journey: Journey) -> Date? {
        guard let taken, taken.side == side, let route = store.way?.route,
              let at = onDetour(journey) else { return nil }
        return side == .start ? SportTrip.downMinute(at.start - SportTrip.downS(route.seconds, sport)) : SportTrip
            .upMinute(at.end + SportTrip.thereS(route.seconds))
    }

    func part(_ side: TripSide, of journey: Journey) -> TripPart? {
        guard let taken, taken.side == side, let way = store.way, way.trip == side,
              onDetour(journey) != nil else { return nil }
        let id = "\(sport.rawValue)-\(side)", open = { [store] in store.isShown = true }
        guard let route = way.route, let time = time(side, of: journey) else {
            return way.message.map { TripPart(
                id: id,
                symbol: sport.symbol,
                title: sport.noWayNow,
                detail: $0,
                open: open
            ) }
        }
        return TripPart(
            id: id,
            symbol: sport.symbol,
            title: side == .start ? sport.downTo(way.to.title) : sport.to(way.to.title),
            detail: SportText.label(route, sport),
            duration: SportText.minutes(route.seconds),
            note: sport == .mtb ? SportTrip.bikeNotes(journey) : nil,
            steps: SportText.steps(route, sport),
            place: (time, side == .start ? taken.from : way.to.title),
            open: open
        )
    }
}

extension SportTripPlace {
    init(_ p: AppPlace) {
        self.init(title: p.name, point: SportPoint(p.coordinate), id: p.kanteID)
    }
}

nonisolated extension SportTripPlace {
    /// The stop of a ride; nil without a position.
    init?(_ c: Kante_V1_StopCall) {
        guard c.quay.hasPos else { return nil }
        self.init(title: c.stopName, point: SportPoint(c.quay.pos.coordinate), id: c.quay.stationID)
    }
}
