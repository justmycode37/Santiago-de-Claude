import Observation
import SwiftUI

/// "Already on board?" (docs/journeys.md "Already on board"): for a traveller who is on a tram, bus or train already, whichever it is. First which vehicle, as
/// the engine on the phone finds by the fixes, then the journey from on board it (`PlanRequest.onboard`), shown like any other. Nothing is asked until the card
/// is tapped.
@Observable
final class OnboardStore {
    /// A vehicle you may be on, to pick.
    typealias Pick = Kante_V1_AboardPick

    enum Why: Equatable { case gps, down, noroute }

    enum State {
        case idle
        case busy(planning: Bool)
        /// `walkFirst`: "I'm walking" heads the list.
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
        let id = generation
        (state, asked) = (.busy(planning: false), nil)
        let found = await ask()
        guard id == generation else { return }
        state = if let found { found.unplaced ? .fail(.gps, line: nil) : .pick(found.picks, walkFirst: found.walks) }
        else { .fail(.down, line: nil) }
    }
    /// The button of a vehicle’s card for who is on it.
    func choose(vehicle key: String) async {
        guard let trip = Kante_V1_TripRequest(key: key) else { return }
        generation += 1
        let id = generation
        (state, asked) = (.busy(planning: false), key)
        let found = await ask { ($0.tripID, $0.serviceDate) = (trip.id, trip.date) }
        guard id == generation else { return }
        guard let found, let pick = found.picks.first else { state = .fail(.down, line: nil); return }
        guard !found.unplaced else { state = .fail(.gps, line: pick.trip.line); return }
        await plan(from: pick)
    }
    /// The vehicle picked: the journey from on board it, opened like one picked from the list.
    func choose(_ pick: Pick) async {
        if case .busy = state { return }
        generation += 1
        let id = generation
        state = .busy(planning: true)
        // (it has gone on since it was listed)
        let now = await ask {
            ($0.tripID, $0.serviceDate, $0.afterSeq) = (pick.trip.tripID, pick.trip.serviceDate, pick.lastSeq)
        }
        guard id == generation else { return }
        await plan(from: now?.picks.first ?? pick)
    }
    private func ask(_ about: (inout Kante_V1_AboardRequest) -> Void = { _ in }) async -> Kante_V1_AboardResponse? {
        let now = AppClock.now.timeIntervalSince1970 * 1000
        var r = Kante_V1_AboardRequest()
        r.fixes = app.location.recentFixes.compactMap(LiveFix.init).map { f in .with {
            $0.pos = .init(f.coordinate)
            $0.ageMs = UInt32(clamping: Int(now - f.time))
            $0.accuracyM = UInt32(clamping: Int(f.accuracy.rounded()))
            if let speed = f.speed { $0.speed = Float(speed) }
            if let course = f.course { $0.course = Float(course) }
        } }
        if let to = app.to?.coordinate { r.to = .init(to) }
        about(&r)
        return try? await app.kante.aboard(r)
    }

    // MARK: The way on from it

    private func plan(from pick: Pick) async {
        let id = generation, trips = app.journeys.tripNumber, trip = pick.trip
        state = .busy(planning: true)
        do {
            let offer = try await app.journeys.planOnboard(
                trip,
                at: AppClock.now,
                lastSeq: Int(pick.lastSeq),
                nextSeq: pick.hasNextSeq ? Int(pick.nextSeq) : nil
            )
            guard id == generation else { return }
            // (another trip has been planned meanwhile)
            guard trips == app.journeys.tripNumber else { state = .idle; return }
            guard let offer else { state = .fail(.noroute, line: trip.line); return }
            state = .chosen(pick)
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
}
