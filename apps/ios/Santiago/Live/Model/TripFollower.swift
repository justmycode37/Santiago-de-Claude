import CoreLocation
import Foundation

// The Rust tracking rule owns the journey state. This adapter supplies local
// geometry and observations and applies its effects to the displayed timeline.

/// Where the last fix has the traveller on the trip.
nonisolated struct TrackState: Sendable, Equatable, Decodable {
    var snap: TripSnap
    /// The lines it was measured on (`TripFollower.version`).
    var version: Int
    /// Fixes in a row off the way, and when the first of them was taken (ms).
    var offCount = 0
    var offAt: Double?
    var off = false
    /// Off the way, fixes in a row near it again.
    var backCount = 0
    /// They have been on the way: a trip that starts elsewhere is not "off the route" before that.
    var onRoute = false
    /// The last place surely on the way.
    var lastOn: StepPlace?
    /// The step of the ride that left without them.
    var missed: Int?
    var arrived = false
    /// Metres along the platform they got off at to their walk (`onArrivalPlatform`).
    var aside = 0.0

    var i: Int { snap.i }
    var kmIn: Double { snap.kmIn }
    var km: Double { snap.km }
    var d: Double { snap.d }
}

nonisolated enum TrackTuning {
    static let usableAcc = Double(StartupPolicy.trackingAccuracyM)
    static let atStopKm = 0.05
    /// So good (m) and so new (ms) a fix has to be for metres to be said.
    static let metresAcc = 40.0, metresMs = 20000.0
    /// No fix for this long on board (a tunnel): the traveller goes on with the vehicle.
    static let rideStaleMs = 15_000.0
    /// The trip is followed from this long before its start until this long after its end (s).
    static let liveS = 1800.0
}

nonisolated struct TripFollower: Sendable {
    typealias T = TrackTuning

    /// The settings it goes by.
    struct Options: Sendable, Equatable {
        var walkKmh = 4.7
        var plan = Kante_V1_PlanOptions()
        var extraMin = 0
        /// The walking speed of the plan, m/s.
        var paceMps: Double { plan.walkSpeed > 0 ? Double(plan.walkSpeed) : walkKmh / 3.6 }
    }

    /// The journey with its live times, and what is known of the traveller on it.
    var trip: JourneyTimeline
    var options: Options
    /// The pin of the destination.
    var destination: CLLocationCoordinate2D?
    /// The start was picked elsewhere: the trip leaves the traveller alone until they are on its way.
    var startsElsewhere = false

    private(set) var layout: TripLayout
    /// The parts of rerouted walks that are behind the traveller, by step.
    var walked: [Int: [WalkedPiece]] = [:]
    /// Counts the changes of the trip's lines.
    private(set) var version = 0
    var track: TrackState?
    private(set) var arrivedForGood = false
    /// The rides a position has shown them on.
    private(set) var riding: Set<Int> = []
    var strayed: Bool { view?.onward.strayed != nil }

    // MARK: The position

    private var filter = GpsFilter()
    /// Every fix of the last two and a half minutes as it came.
    private(set) var recent: [LiveFix] = []
    /// The last fix that counted, as it came; where the filter has the traveller, how sure (m), as of when (ms).
    private(set) var taken: LiveFix?
    private(set) var position: CLLocationCoordinate2D?
    private(set) var accuracy = Double.infinity
    private(set) var fixAt = 0.0
    private(set) var course = CourseTracker()

    private var memory: String?
    private var layoutID: UInt64?
    private var view: View?
    private var viewAt: Double?
    private var anchor: StepPlace?
    private var restored: Restore?
    private var earlyObservation: (step: Int?, at: Double)?
    private var detected = false

    /// They have got off the ride of this step (`gotOff`): what is rough or late does not put them back.
    private(set) var gotOff: (step: Int, off: OwnTracker.GotOff)?
    /// The step of the last ride they got off where they were to: known after a restart too, when the vehicle's own tracker no longer is.
    private(set) var passed: Int?
    /// …and no fix has followed yet: they are where the next step begins, until one does or the clock has them further.
    private(set) var isOffUnseen = false
    /// The step of the ride that left without them, as the last fix that could tell had it.
    private var leftWithout: Int?
    /// The step of the ride whose vehicle goes, by its own tracker (`OwnVehicle`): who is in it is on no walk any more, wherever a fix has them.
    var underWay: Int?
    /// The step of the ride whose vehicle they are in, going or not, until it stands where they get off; and the tracker looks for it, and has them in none.
    var carriedOn: Int?, isWatched = false
    /// The step of the ride they got off at a stop before theirs (`OwnTracker.gotOffEarly`): off the route, until they ride again or are further on their way.
    private(set) var leftEarly: Int?
    /// Where a good fix has had them last, and when (s): it still counts when there is no other one for long.
    var lastSeen: (i: Int, km: Double, at: Double)?

    var reroute = WalkReroute()
    /// Where the station has them (StationProgress.swift).
    var stationMatch: StationMatch?
    /// Whether they stand where their next ride is boarded (BoardingPlace.swift); by ride, the platforms of the stop it is boarded at.
    var boarding = BoardingPlace()
    var otherEdges: [Int: [PlatformEdge]] = [:]

    init(
        _ trip: JourneyTimeline,
        options: Options = Options(),
        destination: CLLocationCoordinate2D? = nil,
        startsElsewhere: Bool = false
    ) {
        self.trip = trip
        self.options = options
        self.destination = destination
        self.startsElsewhere = startsElsewhere
        layout = TripLayout(trip)
    }

    /// The same traveller, where they are, on another plan.
    /// - Parameter isAhead: from the same start, with other stops: one picked elsewhere is still elsewhere
    func on(_ trip: JourneyTimeline, isAhead: Bool = false) -> TripFollower {
        var f = TripFollower(
            trip,
            options: options,
            destination: destination,
            startsElsewhere: isAhead && startsElsewhere
        )
        (f.filter, f.recent, f.taken, f.position, f.accuracy, f.fixAt, f.course) = (
            filter,
            recent,
            taken,
            position,
            accuracy,
            fixAt,
            course
        )
        return f
    }

    /// The trip's lines have changed.
    mutating func relaid() {
        layout = TripLayout(trip, walked: walked)
        version += 1
        layoutID = nil
        viewAt = nil
    }

    /// Milliseconds since the last position.
    func fixAge(now: Double) -> Double {
        taken == nil ? .infinity : max(0, now * 1000 - fixAt)
    }
    /// There is a position to go by.
    func hasPosition(now: Double) -> Bool {
        trackingView(now: now)?.usable == true
    }
    /// Where they are on the trip by GPS, unless off its way.
    func activeTrack(now: Double) -> TrackState? {
        trackingView(now: now)?.gps == true ? track : nil
    }

    /// The live times matter, and so does the position: from half an hour before the earlier of its planned and present start.
    func isLive(now: Double) -> Bool {
        trackingView(now: now)?.live == true
    }
    var liveFrom: Double? { trip.steps.compactMap(\.t0).first.map { min($0, Double(trip.journey.dep)) - T.liveS } }

    // MARK: Rides

    func ride(_ i: Int) -> JourneyRide {
        trip.rides[trip.steps[i].ride!]
    }
    func step(ofRide n: Int) -> Int? {
        trip.steps.firstIndex { $0.kind == .ride && $0.ride == n }
    }
    /// How far along ride step `i` a position has to be for the vehicle to have moved off with them.
    func boardedKm(_ i: Int) -> Double {
        (view ?? trackingView(now: trip.steps[i].t0 ?? 0))?.thresholds[i] ?? .infinity
    }
    /// It was measured leaving where it is boarded, or at a later stop.
    func isGone(_ n: Int, now: Double) -> Bool {
        guard let trip = trip.rides[n].live[0].fresh(now: Date(timeIntervalSince1970: now)), trip.hasLiveInfo,
              trip.liveInfo.hasObservedSeq else { return false }
        let seq = self.trip.rides[n].legs[0].from.seq
        return trip.liveInfo.observedSeq > seq || LiveText.depMeasured(trip.liveInfo, seq: seq)
    }
    func hasForecast(_ n: Int, now: Double) -> Bool {
        let r = trip.rides[n]
        return r.from.hasForecast(arrival: false) && r.liveTrip(0, now: Date(timeIntervalSince1970: now)) != nil
    }
    func vehicle(_ i: Int, now: Double) -> VehiclePlace? {
        TripVehicle.place(ride(i), kms: layout.steps[i].stops, now: now)
    }

    // MARK: A fix

    /// Takes a fix in. The walk to ask the engine for, where they have left theirs for another way.
    mutating func note(_ fix: LiveFix, now: Double) -> WalkAsk? {
        if let last = recent.last, fix.time < last.time { return nil }
        recent = recent.filter { $0.time < fix.time && $0.time > fix.time - 150_000 } + [fix]
        let est = filter.update(fix)
        guard est.taken else { return follow(now: now) }
        course.note(fix)
        (position, accuracy, fixAt, taken) = (est.coordinate, est.accuracy, fix.time, fix)
        return follow(now: now)
    }

    /// The vehicle's own tracker knows that they are out of the ride of step `i` at its last stop: below ground the fixes say so late or never. They are on what comes after it.
    mutating func gotOff(_ i: Int, _ off: OwnTracker.GotOff, now: Double) {
        gotOff = (i, off)
        follow(now: now)
    }
    /// The step of the ride that this vehicle ends at that stop.
    func step(leaving id: String, at seq: Int) -> Int? {
        trip.steps.indices.first { i in
            trip.steps[i].kind == .ride && ride(i).to.seq == seq && ride(i).legs.last
                .map { "\($0.tripID)|\($0.serviceDate)" == id } == true
        }
    }
    /// The step of the ride that is in this vehicle, `id` as its tracker has it.
    func step(riding id: String) -> Int? {
        trip.steps.indices.first { i in
            trip.steps[i].kind == .ride && ride(i).legs.contains { "\($0.tripID)|\($0.serviceDate)" == id }
        }
    }

    /// What the vehicle's own tracker knows, before each look at where they are.
    mutating func hear(_ own: OwnTracker, now: Double) {
        let step = own.ride.flatMap { self.step(riding: $0.id) }
        underWay = own.isUnderWay(at: now) ? step : nil
        carriedOn = own.isAboard(at: now) ? step : nil
        isWatched = own.ride == nil && own.plan != nil
        detected = own.ride != nil
        earlyObservation = own.gotOffEarly.map { (self.step(riding: $0.id), $0.t) }
        viewAt = nil
    }

    private struct Reading: Encodable {
        var point: [Double], acc: Double, raw: SensorFix
    }
    private struct Vehicle: Encodable {
        var carriedOn: Int?, underWay: Int?, watched: Bool, detected: Bool
        var standing: Int?, gotOff: Int?, offAt: Double?, offPlace: [Double]?, early: Int?, earlyAt: Double?
    }
    private struct StationAdvance: Encodable {
        var metres: Double, fromKm: Double, previous: Double?
    }
    private struct Station: Encodable {
        var step: Int, at: Double, goal: String?, there: Bool, elsewhere: Bool, walkedAt: Double
        var advance: StationAdvance?
    }
    private struct Restore: Encodable, Sendable {
        var gone: Int?, early: Int?, passed: Int?, riding: [Int], arrived = false
    }
    private struct Call: Encodable {
        var at: Double?, dep: Double?, skipped: Bool
    }
    private struct Step: Encodable {
        var t0: Double?, t1: Double?, walkMs: Double?, vehicleKm: Double?
        var measured = false, forecast = false, onboard = false
        var cancelled = false, skipFrom = false, skipTo = false
        var change = false, routed = false, finalWalk = false, indoor = false, climbs = false, locked = false
        var next: Int?, via: Int?, key: String?
        var from: [Double]?, to: [Double]?, own: [Double]?, others: [[Double]] = []
        var arrivalKey: String?, departureKey: String?
        var got = false, seen: Double?, rate: Double?, eta: Double?
        var calls: [Call] = [], sequences: [[[Int]]] = []
    }
    private struct WalkState: Encodable { var state: String?, marginS: Int }
    private struct Input: Encodable {
        var id: UInt64?, layout: [TripLayout.Geometry]?, state: String?
        var now: Double, version: Int, steps: [Step], planned: Double, end: Double
        var destination: [Double]?, startsElsewhere: Bool, pace: Double
        var fix: Reading?, recent: [SensorFix], vehicle: Vehicle, station: Station?, restore: Restore?
        var anchor: StepPlace?, reroute: WalkState
    }
    struct Timed: Decodable, Sendable { var i: Int, kmIn: Double, ended: Bool }
    struct Exit: Decodable, Sendable {
        var i: Int, arrives: Double, departure: Double?, comesAt: Double?
        var isAhead: Bool, wasOn: Bool, isThere: Bool, isFar: Bool, near: Bool, before: Bool
        var measured: Bool, close: Bool?, left: Bool, behind: Bool, soon: Bool
    }
    struct Onward: Decodable, Sendable {
        struct Ride: Decodable, Sendable {
            var step: Int, leg: Int, stop: Int, lastSeq: Int, nextSeq: Int, runs: Bool
        }
        struct Location: Decodable, Sendable {
            var ll: [Double]
            var coordinate: CLLocationCoordinate2D { .init(latitude: ll[0], longitude: ll[1]) }
        }
        /// Where another way begins: on the vehicle they are on, where they are, at the stop they got off at, or where a good position last had them.
        enum Start: String, Decodable, Sendable { case vehicle, position, stop, restart }
        var start: Start?, aboard: Ride?, last: [Int?]?, restart: Location?, strayed: Location?, sure: StepPlace?
    }
    struct View: Decodable, Sendable {
        struct StationFix: Decodable, Sendable { var point: [Double], accuracy: Double, speed: Double? }
        var station: Int?, stationFix: StationFix?, live: Bool, watch: Bool
        var onward: Onward
        var exits: [Exit], gps: Bool
        var progress: StepPlace?, clock: Timed?, share: Double, dot: [Double]?
        var waiting: Int?, boarded: Bool, usable: Bool, below: Bool, keptMissed: Int?
        var thresholds: [Double], ahead: [[Int]]
    }
    private struct Effects: Decodable {
        var stationWalk: [Double]?
        var seenFrom: Int?, reached: [[Double]], lastSeen: [Double]?
        var unseen: Bool, walk: WalkReroute.Decision?, eta: Eta?
        struct Eta: Decodable { var step: Int, at: Double }
    }
    private struct Output: Decodable {
        var id: UInt64, state: String, track: TrackState?, permanent: Bool, passed: Int?
        var riding: [Int], rolling: [Int], early: Int?, gone: Int?
        var boarding: BoardingPlace, effects: Effects, view: View
    }

    private static func point(_ p: CLLocationCoordinate2D) -> [Double] {
        [p.latitude, p.longitude]
    }
    private func liveStep(_ i: Int, now: Double) -> Step {
        let st = trip.steps[i]
        var row = Step(t0: st.t0.map { $0 * 1000 }, t1: st.t1.map { $0 * 1000 })
        row.got = trip.gotAt(st) != nil
        row.seen = st.seen.map { $0 * 1000 }
        if st.kind == .ride, let n = st.ride {
            let r = trip.rides[n], edges = otherEdges[n] ?? []
            row.vehicleKm = vehicle(i, now: now)?.km
            row.measured = isGone(n, now: now)
            row.forecast = hasForecast(n, now: now)
            row.onboard = r.legs[0].onboard
            let trouble = r.trouble(aboard: false)
            row.cancelled = trouble == .cancelled
            row.skipFrom = trouble == .from
            row.skipTo = trouble == .to
            row.key = boardingKey(i)
            row.from = st.depAt.map { Self.point($0.coordinate) }
            row.to = st.arrAt.map { Self.point($0.coordinate) }
            let own = PlatformPack.platformKey(r.from.quay.label)
            row.others = edges.filter { $0.key != own }.map { Self.point($0.coordinate) }
            if !own.isEmpty { row.own = edges.first { $0.key == own }.map { Self.point($0.coordinate) } }
            if !r.from.quay.label.isEmpty { row.departureKey = "\(r.from.uic)|\(r.from.quay.label)" }
            if !r.to.quay.label.isEmpty { row.arrivalKey = "\(r.to.uic)|\(r.to.quay.label)" }
            row.sequences = r.seqIndex.map { map in map.map { [Int($0.key), $0.value] } }
            row.calls = r.stops.map { c in
                Call(at: c.live(arrival: true).map { $0 * 1000 },
                     dep: c.live(arrival: false).map { $0 * 1000 }, skipped: c.skipped)
            }
        } else {
            row.walkMs = st.kind == .change ? Double(st.minutes) * 60_000 : nil
            row.change = st.kind == .change
            row.routed = st.routed
            row.indoor = st.isStations
            row.finalWalk = st.kind == .walk && st.isFinal
            row.next = st.nextRide.flatMap { step(ofRide: $0) }
            row.via = trip.viaOnward(i).flatMap { step(ofRide: $0) }
            row.to = st.footEnd.map(Self.point)
            row.rate = st.reroute?.sPerM
            row.eta = st.reroute.map { $0.eta * 1000 }
            row.locked = !st.isFoot || st.parts?.approximate != false
            if let p = st.parts {
                row.climbs = !p.floors.isEmpty || p.facts.stairsUp + p.facts.stairsDown + p.facts.escalators + p.facts
                    .lifts > 0
            }
        }
        return row
    }
    private func transition(now: Double, standing: Int? = nil, update: Station? = nil) -> Output? {
        guard !trip.steps.isEmpty else { return nil }
        let station = update ?? stationMatch.map {
            Station(step: $0.step, at: $0.at * 1000, goal: $0.goal, there: $0.isThere,
                    elsewhere: $0.isElsewhere, walkedAt: $0.walked.at * 1000)
        }
        let v = Vehicle(carriedOn: carriedOn, underWay: underWay, watched: isWatched, detected: detected,
                        standing: standing, gotOff: gotOff?.step, offAt: gotOff.map { $0.off.t * 1000 },
                        offPlace: gotOff?.off.place.map(Self.point),
                        early: earlyObservation?.step, earlyAt: earlyObservation.map { $0.at * 1000 })
        let fix = taken.flatMap { raw in position.map { Reading(
            point: Self.point($0),
            acc: accuracy,
            raw: SensorFix(raw)
        ) } }
        var q = Input(id: layoutID, state: memory, now: now * 1000, version: version,
                      steps: trip.steps.indices.map { liveStep($0, now: now) },
                      planned: Double(trip.journey.dep) * 1000, end: trip.end * 1000,
                      destination: destination.map(Self.point), startsElsewhere: startsElsewhere,
                      pace: options.paceMps,
                      fix: fix, recent: recent.map(SensorFix.init), vehicle: v, station: station,
                      restore: restored, anchor: anchor, reroute: WalkState(
                          state: reroute.state,
                          marginS: Int(options.extraMin * 60)
                      ))
        if layoutID != nil, let out = Rules.ask(.tracking, ["follow": q], as: Output.self) { return out }
        q.layout = layout.geometry(trip)
        return Rules.ask(.tracking, ["follow": q])
    }

    /// Clock-only reads can ask for a different instant without consuming a sensor observation.
    func trackingView(now: Double) -> View? {
        if viewAt == now, let view { return view }
        return transition(now: now)?.view
    }

    func exits(now: Double, standing: Int? = nil) -> [Exit]? {
        if let standing { return transition(now: now, standing: standing)?.view.exits }
        return trackingView(now: now)?.exits
    }

    func exit(_ i: Int, now: Double) -> Exit? {
        exits(now: now)?.first { $0.i == i }
    }

    func comesAt(_ i: Int) -> Double? {
        view?.exits.first { $0.i == i }?.comesAt.map { $0 / 1000 }
    }

    mutating func reanchor() {
        anchor = track?.snap.place
        viewAt = nil
    }

    /// Install the station observation only when the shared follower accepts this walk.
    mutating func stationAlong(
        _ metres: Double, step i: Int, now: Double, isThere: Bool = false,
        isElsewhere: Bool = false, level: Double? = nil, newLine: Bool = false
    ) {
        let was = stationMatch.flatMap { $0.step == i && !newLine ? $0.walked : nil }
        let from = walkedKm(i) + trip.steps[i].stationFromKm
        let update = Station(step: i, at: now * 1000, goal: boardingKey(i + 1), there: isThere,
                             elsewhere: isElsewhere, walkedAt: (was?.at ?? now) * 1000,
                             advance: StationAdvance(metres: metres, fromKm: from, previous: was?.metres))
        guard let out = transition(now: now, update: update),
              let walked = out.effects.stationWalk, let t = out.track else { return }
        (memory, layoutID, view, viewAt) = (out.state, out.id, out.view, now)
        anchor = nil
        track = t
        reroute.state = out.effects.walk?.state
        lastSeen = (i, t.kmIn, now)
        stationMatch = .init(step: i, at: now, goal: update.goal, isThere: isThere,
                             isElsewhere: isElsewhere, level: level, walked: (walked[0], walked[1] / 1000))
        if let eta = out.effects.eta { trip.steps[i].reroute?.eta = eta.at / 1000 }
        trip.applyLiveTimes(at: t.snap.place, now: now)
    }

    @discardableResult
    mutating func follow(now: Double) -> WalkAsk? {
        guard let out = transition(now: now) else { return nil }
        (memory, layoutID, view, viewAt) = (out.state, out.id, out.view, now)
        restored = nil
        anchor = nil
        track = out.track
        arrivedForGood = out.permanent
        passed = out.passed
        if passed != gotOff?.step { gotOff = nil }
        leftEarly = out.early
        leftWithout = out.gone
        let e = out.effects
        isOffUnseen = e.unseen
        func rideNumber(_ i: Int) -> Int? {
            trip.steps[i].ride
        }
        riding = Set(out.riding.compactMap(rideNumber))
        let rolling = out.rolling.compactMap(rideNumber)
        trip.rolling.formUnion(rolling)
        boarding = BoardingPlace(ride: out.boarding.ride.flatMap(rideNumber),
                                 fits: out.boarding.fits.flatMap(rideNumber),
                                 other: out.boarding.other.flatMap(rideNumber))
        if let last = e.lastSeen { lastSeen = (Int(last[0]), last[1], last[2] / 1000) }
        for item in e.reached {
            let i = Int(item[0]), st = trip.steps[i]
            if let end = st.kind == .ride ? st.arrAt?.coordinate : st.footEnd {
                trip.steps[i].got = .init(at: item[1] / 1000, coordinate: end)
            }
        }
        if let i = e.seenFrom {
            for k in trip.steps.indices[i...] where trip.gotAt(trip.steps[k]) == nil { trip.steps[k].seen = now }
        }
        if let eta = e.eta {
            trip.steps[eta.step].reroute?.eta = eta.at / 1000
            trip.applyLiveTimes(at: track?.snap.place, now: now)
        }
        return walkRequest(e.walk, step: track?.i, now: now)
    }

    func waitsToBoard(_ i: Int, kmIn: Double, now: Double) -> Bool {
        trackingView(now: now)?.waiting == i
    }
    func isBelow(_ t: TrackState) -> Bool {
        view?.below == true && track?.i == t.i
    }

    /// The ride of step `i` has, as far as anybody could tell last.
    func hasLeftWithout(_ i: Int) -> Bool {
        if let restored { return restored.gone == i || restored.early == i }
        return view?.exits.first { $0.i == i }?.left == true
    }
    /// The one that has surely left without them, while no position says anything.
    func keptMissed(now: Double) -> Int? {
        trackingView(now: now)?.keptMissed
    }
    /// What is wrong with a ride for them: that it leaves out the stop where they got on is nothing to who is in it.
    func trouble(ofRide n: Int) -> RideTrouble? {
        trip.rides[n].trouble(aboard: hasBoarded(n))
    }
    /// They are, or have been, on ride `n`.
    func hasBoarded(_ n: Int) -> Bool {
        riding.contains(n) || carriedOn.map { trip.steps[$0].ride == n } == true
    }
    /// What was known of the same journey before the app was ended.
    mutating func restore(_ o: TripOutcome) {
        func step(_ key: String?) -> Int? {
            key.flatMap { k in trip.rides.firstIndex { $0.legs[0].vehicle == k } }.flatMap { self.step(ofRide: $0) }
        }
        leftEarly = step(o.early)
        leftWithout = step(o.gone)
        passed = step(o.passed)
        riding = Set(trip.rides.indices.filter { o.riding.contains(trip.rides[$0].legs[0].vehicle) })
        restored = Restore(gone: leftWithout, early: leftEarly, passed: passed,
                           riding: riding.compactMap { self.step(ofRide: $0) })
        viewAt = nil
    }
    /// The clock was put right by `s` seconds: the moments kept move with it, and the fixes are judged afresh. What is known of the rides stays.
    mutating func clockMoved(by s: Double) {
        restored = Restore(gone: leftWithout, early: leftEarly, passed: passed,
                           riding: riding.compactMap { step(ofRide: $0) }, arrived: arrivedForGood)
        (memory, anchor, viewAt, view) = (nil, nil, nil, nil)
        (filter, recent, course, stationMatch, earlyObservation) = (GpsFilter(), [], CourseTracker(), nil, nil)
        taken?.time += s * 1000
        fixAt += s * 1000
        lastSeen?.at += s
        for i in trip.steps.indices {
            trip.steps[i].got?.at += s
            if let seen = trip.steps[i].seen { trip.steps[i].seen = seen + s }
            trip.steps[i].reroute?.eta += s
        }
        reroute.reset()
    }
    /// The step of the ride that has surely left without them.
    var goneRide: Int? { leftWithout }
    func isBoarded(_ t: TrackState, now: Double) -> Bool {
        trackingView(now: now)?.boarded == true && track?.i == t.i
    }
    func timeProgress(now: Double) -> (i: Int, kmIn: Double, ended: Bool)? {
        trackingView(now: now)?.clock.map { ($0.i, $0.kmIn, $0.ended) }
    }
    func progress(now: Double) -> StepPlace? {
        trackingView(now: now)?.progress
    }
    func share(now: Double) -> Double {
        trackingView(now: now)?.share ?? 0
    }
    func shownPosition(now: Double) -> CLLocationCoordinate2D? {
        guard let dot = trackingView(now: now)?.dot else { return nil }
        return CLLocationCoordinate2D(latitude: dot[0], longitude: dot[1])
    }

    /// Which way the trip goes where they are, and whether they ride; nil off the way and after arriving.
    func heading(now: Double) -> (onRide: Bool, bearing: Double?)? {
        guard let t = activeTrack(now: now), !t.arrived else { return nil }
        let bearing = t.snap.guess ? nil : FollowCam.lineBearing(layout.steps[t.i].line, atKm: t.kmIn)
        return (trip.steps[t.i].kind == .ride && t.missed == nil && t.kmIn > 0, bearing)
    }

    /// Where the camera finds them; nil: nobody knows, or a ride goes on where no fix comes, and the map stays as it is.
    func here(now: Double) -> FollowCam.Here? {
        guard let p = shownPosition(now: now), (taken?.accuracy ?? accuracy) < T.usableAcc else { return nil }
        var here = FollowCam.Here(position: p)
        (here.fixAt, here.speed, here.accuracy) = (taken?.time, taken?.speed, taken?.accuracy)
        let clock = timeProgress(now: now)
        guard hasPosition(now: now) else {
            // (a phone that lies still tells no new place, nor one underground; whether they ride says the clock: `track` is forgotten by now)
            if let clock, trip.steps[clock.i].kind == .ride { return nil }
            here.isOld = true
            if clock == nil { here.bearing = wayFrom(p)?.bearing }
            return here
        }
        // (before it begins they are at most on its first walk: who lives beside its line does not ride yet, nor go where its last walk goes)
        let hasJoined = track.map { $0.onRoute && (clock != nil || ($0.i == 0 && trip.steps[0].isFoot)) } ?? false
        guard hasJoined, let t = track, let h = heading(now: now) else {
            // (long before the trip too: Start goes to where they are)
            if clock == nil, !hasJoined, let way = wayFrom(p) { (here.bearing, here.bend) = way }
            return here
        }
        (here.onRide, here.bearing) = (h.onRide, h.bearing)
        if h.onRide {
            (here.span, here.mode) = (span(t.i), trip.rides[trip.steps[t.i].ride!].mode)
            if h.bearing != nil { here.bearing = FollowCam.lineBearing(
                layout.steps[t.i].line,
                atKm: t.kmIn,
                ahead: FollowCam.ahead(speed: here.speed)
            ) ?? h.bearing }
        } else if trip.steps[t.i].isFoot { here.bend = FollowCam.bend(layout.steps[t.i].line, fromKm: t.kmIn) }
        return here
    }

    /// Where the trip begins, or by the clock has come to, and which way it goes there: for the camera while nobody knows where they are.
    func hereByClock(now: Double) -> FollowCam.Here? {
        let at = timeProgress(now: now) ?? (i: 0, kmIn: 0, ended: false)
        guard layout.steps.indices.contains(at.i), case let line = layout.steps[at.i].line,
              let p = line.point(atKm: at.kmIn) else { return nil }
        var here = FollowCam.Here(position: p, bearing: FollowCam.lineBearing(line, atKm: at.kmIn))
        if trip.steps[at.i].kind == .ride { if at.kmIn > 0 { (here.onRide, here.span) = (true, span(at.i)) } }
        else if trip.steps[at.i].isFoot { here.bend = FollowCam.bend(
            line,
            fromKm: at.kmIn
        ) }
        return here
    }

    private func span(_ i: Int) -> (metres: Double, stops: Int)? {
        let st = trip.steps[i]
        guard let a = st.depAt?.coordinate, let b = st.arrAt?.coordinate else { return nil }
        return (LiveGeo.distM(a, b), st.stopAt.count)
    }

    /// Which way the trip goes for somebody at `p` who is not on it yet: along it where they stand at its first walk, or where its first ride begins, else towards it.
    private func wayFrom(_ p: CLLocationCoordinate2D) -> (bearing: Double?, bend: Double?)? {
        guard let first = trip.steps.indices.first else { return nil }
        let line = layout.steps[first].line
        guard let on = line.project(p) else { return nil }
        let walks = trip.steps[first].isFoot
        guard on.d > Self.atWayM || (!walks && on.km * 1000 > Self.atWayM) else {
            return (FollowCam.lineBearing(line, atKm: on.km), walks ? FollowCam.bend(line, fromKm: on.km) : nil)
        }
        return line.point(atKm: 0).map { (LiveGeo.bearing(p, $0), nil) }
    }
    private static let atWayM = 60.0

    // MARK: The vias

    /// Where GPS last had them surely on the way.
    func surePlace(now: Double) -> (place: StepPlace?, here: CLLocationCoordinate2D?) {
        guard let place = trackingView(now: now)?.onward.sure else { return (nil, nil) }
        return (place, position)
    }
    /// A via may be behind them (the first, or the one after the first `been`): they are asked before a new plan leaves it out. `onBoard`:
    /// planning on from a vehicle, a place that is no stop counts as soon as they got there.
    func isViaDone(_ been: Int = 0, onBoard: Bool = false, now: Double) -> Bool {
        guard let all = trip.via?.all, all.indices.contains(been) else { return false }
        let via = all[been]
        let g = surePlace(now: now)
        guard hasPosition(now: now), track != nil else { return false }
        guard let s = trip.viaNow(via.number, place: g.place, here: g.here, now: now) else { return false }
        return s.behind || (onBoard && via.place.station == nil && s.since != nil)
    }
    private static let atViaM = 30.0
    /// They are at one of several vias, a place that is no stop: the engine plans nothing through it from so near. `amongOthers`: there will be
    /// others beside it.
    func isAtVia(_ been: Int, amongOthers: Bool = false, now: Double) -> Bool {
        guard let all = trip.via?.all, all.count > 1 || amongOthers, all.indices.contains(been),
              all[been].place.station == nil, hasPosition(now: now), let position else { return false }
        return GuidanceMath.distance(position, all[been].place.coordinate) < Self.atViaM
    }

    // MARK: Live times

    /// Writes the engine's answer to `q` in (nil: none came); true when the trip's lines moved. The walks to route again follow from
    /// `WalkWatch`.
    mutating func took(
        _ answer: Kante_V1_RefreshResponse?,
        to q: JourneyTimeline.LiveQuestion,
        at asked: Double? = nil,
        now: Double
    ) -> Bool {
        trip.write(answer, to: q, at: Date(timeIntervalSince1970: asked ?? now))
        let moved = trip.requay() != nil
        if moved { relaid() }
        if answer != nil || hasRideAhead(now: now) { trip.applyLiveTimes(
            at: track.map(\.snap.place),
            now: now
        ) }
        return moved
    }
    /// The ride's times follow the vehicle they are in (`JourneyTimeline.correct`).
    mutating func correct(isSeen: Bool, now: Double, by times: (String) -> [OwnRide.Times]) {
        // (else the trip's end would go on with the clock, see `hasRideAhead`)
        guard trip.correct(isSeen: isSeen, by: times) else { return }
        trip.applyLiveTimes(at: track.map(\.snap.place), now: now)
    }
    /// They are on `t` in place of the vehicle planned for ride `n`: the ride goes by its times from here on.
    mutating func ride(_ n: Int, with t: Kante_V1_Trip, at: Double, now: Double) {
        guard trip.ride(n, with: t, at: Date(timeIntervalSince1970: at)) else { return }
        _ = trip.requay()
        relaid()
        trip.applyLiveTimes(at: track.map(\.snap.place), now: now)
    }
    /// A ride is ahead, or was until a moment ago. After that where they are moves the trip's end only by what is heard: else it would go on with the clock for
    /// who stayed behind, and the trip never be over.
    func hasRideAhead(now: Double) -> Bool {
        trip.rides.contains { ($0.to.live(arrival: true) ?? 0) > now - 120 }
    }
}

/// How it stands with the rides of a followed journey, by vehicle and day: kept on the device with it (`KeptTrip`), so what was known is known after a restart. No place is in it.
nonisolated struct TripOutcome: Codable, Sendable, Equatable {
    /// The one that left without them; the one they got off too early; the last they got off where they were to; those they have been on.
    var gone: String?, early: String?, passed: String?, riding: [String] = []
}

nonisolated extension TripFollower {
    var outcome: TripOutcome {
        func key(_ i: Int?) -> String? {
            i.flatMap { trip.steps.indices.contains($0) ? trip.steps[$0].ride : nil }
                .map { trip.rides[$0].legs[0].vehicle }
        }
        return .init(
            gone: key(goneRide),
            early: key(leftEarly),
            passed: key(passed),
            riding: riding.sorted().map { trip.rides[$0].legs[0].vehicle }
        )
    }
}
