import CoreLocation
import Observation
import SwiftUI

/// "Already on board?" (src/app/sheet-content.ts, docs/journeys.md "Already on board"): for a traveller who is on a tram, bus or train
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

    @ObservationIgnored private let app: AppModel
    @ObservationIgnored private var generation = 0

    init(app: AppModel) { self.app = app }

    /// Whether the card is there: the trip starts where you are, now, and has an end; and you are not following one.
    var available: Bool {
        app.from == nil && app.to != nil && app.journeys.query.date == nil && app.location.isAuthorized
    }

    /// Forgets what was found ("I'm walking", or the trip changed).
    func reset() {
        generation += 1
        state = .idle
        app.journeys.showOnboard(nil)
    }

    // MARK: Which vehicle

    func find() async {
        if case .busy = state { return }
        generation += 1
        let id = generation
        let fixes = app.location.recentFixes.compactMap(LiveFix.init)
        let nowMs = AppClock.now.timeIntervalSince1970 * 1000
        guard let newest = fixes.last, nowMs - newest.time <= OnboardTuning.maxAgeMs, newest.accuracy <= OnboardTuning.maxAcc else {
            state = .fail(.gps, line: nil)
            return
        }
        state = .busy(planning: false)
        let win = RideDetect.recentFixes(fixes, now: nowMs)
        let speed = RideDetect.motion(win, now: nowMs)?.speed ?? 0
        let me = newest.coordinate
        var request = Kante_V1_VehiclesRequest()
        request.bbox = OnboardModel.box(around: me, half: OnboardModel.halfBox(speed: speed)).proto
        let kante = app.kante
        // (the engine's own guess at which vehicle is at your side, from where you are and the way you face: its trips join the list)
        var who = Kante_V1_IdentifyRequest()
        who.pos = Kante_V1_Coord(me)
        if let h = RideDetect.headingOf(win) { who.bearing = Float(h) }
        who.radius = Float(min(400, max(60, newest.accuracy * 2)))
        let ask = (who, request)
        async let identified = try? kante.identify(ask.0)
        async let vehiclesAnswer = try? kante.vehicles(ask.1)
        let (found, answerOrNil) = await (identified, vehiclesAnswer)
        guard let answer = answerOrNil, id == generation else {
            if id == generation { state = .fail(.down, line: nil) }
            return
        }
        // the nearest twelve, one trip once
        var seen = Set<String>()
        let near = answer.vehicles.sorted { a, b in distance(a, me) < distance(b, me) }.filter { seen.insert($0.tripKey).inserted }.prefix(12)
        let known = (found?.candidates ?? []).map { "\($0.tripID)|\($0.serviceDate)" }
        var keys: [String] = []
        for k in known + near.map(\.tripKey) where !keys.contains(k) { keys.append(k) }
        let got = await Self.trips(Array(keys.prefix(14)), kante)
        guard id == generation else { return }
        if got.isEmpty, !near.isEmpty { state = .fail(.down, line: nil); return }
        let at = AppClock.now.timeIntervalSince1970
        let byKey = Dictionary(got.map { ("\($0.tripID)|\($0.serviceDate)", $0) }, uniquingKeysWith: { a, _ in a })
        let cands = got.compactMap(OnboardModel.candidate)
        let ranking = RideDetect.rank(fixes, cands, now: nowMs, dest: app.to?.coordinate)
        let picks = ranking.ranked.compactMap { x -> Pick? in
            guard let trip = byKey[x.cand.key] else { return nil }
            return Pick(trip: trip, at: at, match: x.match, next: OnboardModel.nextStop(trip, x.match), distM: x.distM, track: x.track, turn: x.turn, toward: x.toward)
        }
        state = .pick(picks, walkFirst: OnboardModel.walkFirst(pace: ranking.pace, ranked: ranking.ranked))
    }

    private func distance(_ v: Kante_V1_Vehicle, _ me: CLLocationCoordinate2D) -> Double {
        LiveGeo.distM(me, (v.hasPoint && !v.point.isZero ? v.point : v.from).coordinate)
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
                    return try? await kante.trip(r)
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
            if let fresh = try? await app.kante.trip(r) {
                guard id == generation else { return }
                trip = fresh
                at = AppClock.now.timeIntervalSince1970
                if let c = OnboardModel.candidate(fresh), let s = RideDetect.snapshot(fixes, c, now: nowMs), s.match.lastSeq >= match.lastSeq { match = s.match }
            }
        }
        guard let to = app.to else { state = .fail(.noroute, line: trip.line); return }
        var request = JourneyPlanning.request(from: app.here, to: to.coordinate, toKanteID: to.kanteID, at: nil, arriveBy: false,
                                              options: app.settings.settings.planOptions)
        var ref = Kante_V1_OnboardRef()
        ref.tripID = trip.tripID
        ref.serviceDate = trip.serviceDate
        // the stop ahead, while the vehicle has still to get there
        if let n = match.nextSeq, let c = trip.calls.first(where: { Int($0.seq) == n }), let arr = c.liveArr, Double(arr) >= AppClock.now.timeIntervalSince1970 - 60 {
            ref.nextSeq = UInt32(n)
        }
        request.onboard = ref
        do {
            let res = try await app.kante.plan(request)
            guard id == generation else { return }
            let list = JourneyPlanning.offers(res, arriveBy: false, time: nil).list
                .filter { OnboardModel.isSound($0, trip: trip.tripID, date: trip.serviceDate, fromSeq: match.lastSeq) }
            guard let best = JourneyPlanning.best(list, arriveBy: false) else { state = .fail(.noroute, line: trip.line); return }
            var chosen = pick
            chosen.trip = trip
            chosen.at = at
            chosen.match = match
            state = .chosen(chosen)
            app.journeys.showOnboard(best)
            app.open(.journeyDetail(best.id))
        } catch is CancellationError {
            return
        } catch let e as KanteError where e.reason == .refused {
            if id == generation { state = .fail(.noroute, line: trip.line) }
        } catch {
            if id == generation { state = .fail(.down, line: trip.line) }
        }
    }

    /// "I'm on this" on a vehicle's card: where you are on it from the fixes, else it cannot be told.
    func choose(vehicle key: String) async {
        let parts = key.split(separator: "|", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return }
        generation += 1
        let id = generation
        state = .busy(planning: false)
        var r = Kante_V1_TripRequest()
        r.id = parts[0]
        r.date = parts[1]
        guard let trip = try? await app.kante.trip(r), id == generation else { if id == generation { state = .fail(.down, line: nil) }; return }
        let fixes = app.location.recentFixes.compactMap(LiveFix.init)
        let nowMs = AppClock.now.timeIntervalSince1970 * 1000
        guard let c = OnboardModel.candidate(trip), let n = RideDetect.nearby(fixes, c, now: nowMs, dest: app.to?.coordinate) else {
            state = .fail(.gps, line: trip.line)
            return
        }
        state = .idle
        await choose(Pick(trip: trip, at: AppClock.now.timeIntervalSince1970, match: n.match, next: OnboardModel.nextStop(trip, n.match),
                          distM: n.distM, track: false, turn: n.turn, toward: n.toward))
    }
}
