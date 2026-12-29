import CoreLocation
import Observation
import SwiftUI

/// "Already on board?" (apps/web/src/app/sheet-content.ts, docs/journeys.md "Already on board"): for a traveller who is on a tram, bus or train
/// already, whichever it is. First which vehicle (the vehicles around you ranked by `RideDetect.rank` on the last two minutes of
/// fixes), then the journey from on board it (`PlanRequest.onboard`), shown like any other. Nothing is asked until the card is tapped.
@Observable
final class OnboardStore {
    /// A vehicle you may be on, to pick.
    struct Pick: Identifiable {
        var trip: Kante_V1_Trip
        /// When the trip was asked for (unix s).
        var at: Double
        var match: RideMatch
        var next: String?
        var distM: Double?
        var track: Bool
        var turn: Double?
        var toward: Bool?
        var id: String { "\(trip.tripID)|\(trip.serviceDate)" }
    }

    enum Why: Equatable { case gps, down, noroute }

    enum State {
        case idle
        case busy(planning: Bool)
        /// `walkFirst`: GPS says you walk, and no vehicle moves with you: "I'm walking" heads the list.
        case pick([Pick], walkFirst: Bool)
        case fail(Why, line: Kante_V1_Line?)
        case chosen(Pick)
    }

    private(set) var state: State = .idle
    /// The vehicle whose card has asked ("I’m on this"): it says what comes of it.
    private(set) var asked: String?

    @ObservationIgnored private let app: AppModel
    @ObservationIgnored private let isTracking: () -> Bool
    @ObservationIgnored private var generation = 0

    /// - Parameter isTracking: whether a journey is followed
    init(app: AppModel, isTracking: @escaping () -> Bool = { false }) {
        (self.app, self.isTracking) = (app, isTracking)
    }

    /// Whether the card is there: the trip starts where you are, now, and has an end; and you are not following one.
    var available: Bool {
        !isTracking() && app.from == nil && app.to != nil && app.journeys.query.date == nil && app.location.isAuthorized
    }

    /// Forgets what was found ("I'm walking", or the trip changed).
    func reset() {
        generation += 1
        (state, asked) = (.idle, nil)
        app.journeys.showOnboard(nil)
    }
    /// Another journey is followed: the card is not there any more, and what it still looks for must not open over that one. (What was chosen stays: it
    /// is a journey like the others.)
    func end() {
        switch state {
        case .idle, .chosen: break
        default: reset()
        }
    }
    /// The same once another journey is opened.
    func opened(_ now: PagePaths<SheetRoute>, since old: PagePaths<SheetRoute>) {
        func journeys(_ p: PagePaths<SheetRoute>)
            -> Set<String>
        {
            Set(p.everywhere.compactMap { if case .journeyDetail(let id) = $0 { id } else { nil } })
        }
        if !journeys(now).subtracting(journeys(old)).isEmpty { end() }
    }
    /// The card of a vehicle is closed: what it has asked for is wanted no more, and what went wrong is not the journeys' to say.
    func leave(vehicle key: String) {
        guard asked == key else { return }
        asked = nil
        switch state {
        case .busy, .fail: (generation, state) = (generation + 1, .idle)
        default: break
        }
    }

    // MARK: Which vehicle

    func find() async {
        if case .busy = state { return }
        generation += 1
        asked = nil
        let id = generation
        let fixes = app.location.recentFixes.compactMap(LiveFix.init)
        let nowMs = AppClock.now.timeIntervalSince1970 * 1000
        // Require a usable phone location before looking up vehicles around it.
        guard let newest = fixes.last, nowMs - newest.time <= 30_000, newest.accuracy <= 100
        else {
            state = .fail(.gps, line: nil)
            return
        }
        state = .busy(planning: false)
        guard let window = RideDetect.detect(fixes, now: nowMs) else { state = .fail(.down, line: nil); return }
        let speed = window.motion?.speed ?? 0
        let me = newest.coordinate
        var request = Kante_V1_VehiclesRequest()
        request.bbox = OnboardModel.box(around: me, half: OnboardModel.halfBox(speed: speed)).proto
        let kante = app.kante
        guard let answer = try? await kante.cachedVehicles(request), id == generation else {
            if id == generation { state = .fail(.down, line: nil) }
            return
        }
        let keys = NearVehicles.pick(
            answer.vehicles,
            near: me,
            heading: window.heading,
            onboard: true,
            toward: app.to?.coordinate
        ).vehicles.map(\.tripKey)
        let got = await Self.trips(keys, kante)
        guard id == generation else { return }
        if got.isEmpty, !keys.isEmpty { state = .fail(.down, line: nil); return }
        let at = AppClock.now.timeIntervalSince1970
        let options = got.compactMap { trip in OnboardModel.candidate(trip).map { (trip: trip, cand: $0) } }
        guard let ranking = RideDetect.rank(fixes, options.map(\.cand), now: nowMs, dest: app.to?.coordinate)
        else { state = .fail(.down, line: nil); return }
        let picks = ranking.ranked.compactMap { x -> Pick? in
            guard options.indices.contains(x.index), options[x.index].cand.key == x.match.key else { return nil }
            let trip = options[x.index].trip
            return Pick(
                trip: trip,
                at: at,
                match: x.match,
                next: OnboardModel.nextStop(trip, x.match),
                distM: x.distM,
                track: x.track,
                turn: x.turn,
                toward: x.toward
            )
        }
        state = .pick(picks, walkFirst: OnboardModel.walkFirst(pace: ranking.pace, ranked: ranking.ranked))
    }

    private static func trips(_ keys: [String], _ kante: KanteClient) async -> [Kante_V1_Trip] {
        await withTaskGroup(of: Kante_V1_Trip?.self) { group in
            for key in keys {
                group.addTask {
                    let parts = key.split(separator: "|", maxSplits: 1).map(String.init)
                    guard parts.count == 2 else { return nil }
                    var r = Kante_V1_TripRequest()
                    r.id = parts[0]
                    r.date = parts[1]
                    return try? await kante.cachedTrip(r)
                }
            }
            var out: [Kante_V1_Trip] = []
            for await t in group { if let t { out.append(t) } }
            return out
        }
    }

    // MARK: The way on from it

    /// The vehicle picked: the journey from on board it, opened like one picked from the list.
    func choose(_ pick: Pick) async {
        if case .busy = state { return }
        generation += 1
        let id = generation
        state = .busy(planning: true)
        var trip = pick.trip, at = pick.at, match = pick.match
        let fixes = app.location.recentFixes.compactMap(LiveFix.init)
        let nowMs = AppClock.now.timeIntervalSince1970 * 1000
        // a pick that has waited: the vehicle has moved on since
        if AppClock.now.timeIntervalSince1970 - at > 20 {
            var r = Kante_V1_TripRequest()
            r.id = trip.tripID
            r.date = trip.serviceDate
            if let fresh = try? await app.kante.cachedTrip(r, liveOnly: true) {
                guard id == generation else { return }
                trip = fresh
                at = AppClock.now.timeIntervalSince1970
                if let c = OnboardModel.candidate(fresh), let s = RideDetect.snapshot(fixes, c, now: nowMs),
                   s.match.lastSeq >= match.lastSeq { match = s.match }
            }
        }
        let trips = app.journeys.tripNumber
        do {
            let offer = try await app.journeys.planOnboard(
                trip,
                at: Date(timeIntervalSince1970: at),
                lastSeq: match.lastSeq,
                nextSeq: match.nextSeq
            )
            guard id == generation else { return }
            // (another trip has been planned meanwhile)
            guard trips == app.journeys.tripNumber else { state = .idle; return }
            guard let offer else { state = .fail(.noroute, line: trip.line); return }
            var chosen = pick
            chosen.trip = trip
            chosen.at = at
            chosen.match = match
            state = .chosen(chosen)
            app.journeys.showOnboard(offer)
            app.open(.journeyDetail(offer.journey.id))
        } catch is CancellationError {
            return
        } catch let e as KanteError where e.reason == .refused {
            if id == generation { state = .fail(.noroute, line: trip.line) }
        } catch {
            if id == generation { state = .fail(.down, line: trip.line) }
        }
    }

    /// The button of a vehicle’s card for who is on it: where you are on it from the fixes, else it cannot be told.
    func choose(vehicle key: String) async {
        let parts = key.split(separator: "|", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return }
        generation += 1
        let id = generation
        (state, asked) = (.busy(planning: false), key)
        var r = Kante_V1_TripRequest()
        r.id = parts[0]
        r.date = parts[1]
        guard let trip = try? await app.kante.cachedTrip(r), id == generation else {
            if id == generation { state = .fail(.down, line: nil) }
            return
        }
        let fixes = app.location.recentFixes.compactMap(LiveFix.init)
        let nowMs = AppClock.now.timeIntervalSince1970 * 1000
        guard let c = OnboardModel.candidate(trip), let n = RideDetect.nearby(
            fixes,
            c,
            now: nowMs,
            dest: app.to?.coordinate
        ) else {
            state = .fail(.gps, line: trip.line)
            return
        }
        state = .idle
        await choose(Pick(
            trip: trip,
            at: AppClock.now.timeIntervalSince1970,
            match: n.match,
            next: OnboardModel.nextStop(trip, n.match),
            distM: n.distM,
            track: false,
            turn: n.turn,
            toward: n.toward
        ))
    }
}
