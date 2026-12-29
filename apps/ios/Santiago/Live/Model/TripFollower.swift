import CoreLocation
import Foundation

// Following a journey by GPS (apps/web/src/app/tracking.ts): each fix is put on the trip's lines, going forward and not boarding
// before the vehicle has left, and says whether the traveller is on the way, off it, has missed a ride or has arrived. How
// far they can have got since the last fix is limited by how fast the step they were on can go. All pure: `TrackingStore`
// brings the fixes, the clock and the engine's answers.

/// Where the last fix has the traveller on the trip.
nonisolated struct TrackState: Sendable, Equatable {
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
    /// A position older than this (ms) says nothing any more; nor does one coarser than this (m).
    static let freshMs = 90_000.0, usableAcc = 400.0
    /// GPS coarser than this (m) needs more fixes, over at least this long (ms), before "Off the route"; one coarser than `offAcc` says nothing of
    /// being on a vehicle.
    static let poorAcc = 50.0, offPoorMs = 8000.0, offAcc = 150.0
    /// When a ride has gone without you: measured leaving; else, not at its stop, after so long with and without a forecast (s).
    static let missedMeasured = 90.0, missedForecast = 180.0, missedTimetable = 480.0
    /// With a forecast, where the vehicle's own tracker sees that they are in none (s): then it counts at the stop as well. A forecast may be wrong, and they may sit in the standing train: only after clearly longer.
    static let missedWatched = 240.0
    /// …and where a good fix has them on the way to it, further from the stop than any tram or bus reaches (s): they sit in none that stands there.
    static let missedAway = 120.0
    /// One that has left without them leaves so much later now (s): it may not have gone after all.
    static let putOffS = 60.0
    /// A fix as good (m) and as new (ms) as this shows that they have not left with a vehicle, and how fast one goes on foot (m/s); faster than that they ride.
    static let watchAcc = 30.0, watchMs = 10000.0, onFoot = 0.5 ... 2.3, rides = 3.5
    static let atStopKm = 0.05
    /// So good (m) and so new (ms) a fix has to be for metres to be said.
    static let metresAcc = 40.0, metresMs = 20000.0
    /// Below ground a walk goes on for so long without a fix (ms); as good a one (m) is had only outside.
    static let belowMs = 900_000.0, outsideAcc = 12.0
    /// Not so good ones (m) too, where so many in a row over so long (ms) go one way, as fast as one walks (m/s), for so far (m).
    static let walkOutAcc = 25.0, walkOutMs = 8000.0, walkOutM = 20.0, walkOutMps = 0.5 ... 3.0
    /// Well along a ride: on board.
    static let boardedKm = 0.3
    /// How late they may be at a stop they walk to, and still get on (s): nobody walks to the second.
    static let catchS = 60.0
    /// No fix for this long on board (a tunnel): the traveller goes on with the vehicle.
    static let rideStaleMs = 15_000.0
    /// A ride rolls with you: this fast (m/s) for this long (ms) of the last `windowMs`, by fixes this good (coarser ones where the
    /// phone measures the speed too), and not all in one jump.
    static let rollMs = 8000.0, rollWindowMs = 20_000.0, rollSpeed = 6.0, rollAcc = 30.0, rollAccMoving = 60.0,
               rollJump = 0.7
    /// The trip is followed from this long before its start until this long after its end (s).
    static let liveS = 1800.0
}

nonisolated struct TripFollower: Sendable {
    typealias T = TrackTuning

    /// The settings it goes by.
    struct Options: Sendable {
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
    /// The last position good enough to tell, where it had them off the way or where their ride has left without them (`mayRide`). Only here, never kept
    /// on the device.
    private(set) var strayed: LiveFix?
    /// And the last such one on the way.
    private(set) var lastOnWay: LiveFix?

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

    /// By the step of a ride: when they were last on it, and whether they have left its platform by their walk (ArrivalPlatform.swift).
    var rodeAt: [Int: Double] = [:], leftPlatform: Set<Int> = []

    /// They have got off the ride of this step (`gotOff`): what is rough or late does not put them back.
    private(set) var gotOff: (step: Int, off: OwnTracker.GotOff)?
    /// …and no fix has followed yet: they are where the next step begins, until one does or the clock has them further.
    private(set) var isOffUnseen = false
    /// The step of the ride that left without them, as the last fix that could tell had it.
    private var leftWithout: Int?
    /// When that was to leave, as it was gone.
    private var leftAt: Double?
    /// …and the one that was said to be missed, which may be no more than likely: the notices stay for that.
    private var saidMissed: Int?
    /// The vehicle's own tracker has them in the vehicle of one of the rides.
    private(set) var isTracked = false

    /// The fix last followed: the same one again gets nobody further.
    private var followedAt = 0.0
    /// Good fixes in a row since they were below ground, and when that began (ms).
    private var outside = 0, belowSince: Double?
    /// The step of the ride whose vehicle goes, by its own tracker (`OwnVehicle`): who is in it is on no walk any more, wherever a fix has them.
    var underWay: Int?
    /// The step of the ride whose vehicle they are in, going or not, until it stands where they get off; and the tracker looks for it, and has them in none.
    var carriedOn: Int?, isWatched = false
    /// The step of the ride they got off at a stop before theirs (`OwnTracker.gotOffEarly`): off the route, until they ride again or are further on their way.
    private(set) var leftEarly: Int?
    private var leftEarlyAt: Double?
    /// The ride they wait for: some metres more or less at the edge of its stop do not have them walk again (`Guidance.waits`).
    private(set) var waitsFor: String?
    private var jump: (km: Double, at: Double, n: Int)?
    /// How far the vehicle was taken along without fixes.
    private var rodeTo: (fixAt: Double, i: Int, kmIn: Double)?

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
    }

    /// Milliseconds since the last position.
    func fixAge(now: Double) -> Double {
        taken == nil ? .infinity : max(0, now * 1000 - fixAt)
    }
    /// There is a position to go by.
    func hasPosition(now: Double) -> Bool {
        position != nil && (fixAge(now: now) < T
            .freshMs && (taken?.accuracy ?? accuracy) < T.usableAcc || isBelow(now: now))
    }
    /// Where they are on the trip by GPS, unless off its way.
    func activeTrack(now: Double) -> TrackState? {
        track.flatMap { !$0.off && (hasPosition(now: now) || isOffUnseen) ? $0 : nil }
    }

    /// The live times matter, and so does the position: from half an hour before the earlier of its planned and present start.
    func isLive(now: Double) -> Bool {
        liveFrom.map { now >= $0 && now <= trip.end + T.liveS } ?? false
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
        let kms = layout.steps[i].stops, n = trip.steps[i].ride!
        return trip.rolling.contains(n) || trip.rides[n].legs[0].onboard ? (kms.first ?? 0) + T.atStopKm : trip
            .platformKm(
                i,
                kms: kms
            )
    }
    func movedOff(_ i: Int, kmIn: Double) -> Bool {
        kmIn > boardedKm(i)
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
        TripVehicle.place(ride(i), kms: layout.steps[i].stops, now: now)?.place
    }

    private static func topSpeed(_ st: JourneyStep, _ rides: [JourneyRide]) -> Double {
        guard st.kind == .ride else { return 7 }
        return rides[st.ride!].line.mode == .train ? 70 : 28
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
        guard trip.steps.indices.contains(i), trip.steps[i].kind == .ride, gotOff?.step != i, !arrivedForGood,
              track.map({ $0.i <= i }) ?? true else { return }
        gotOff = (i, off)
        if let seen = lastSeen, seen.i <= i, i + 1 < trip.steps.count { lastSeen = (i + 1, 0, now) }
        // (nothing comes after it: that was the journey, unless a fix of this moment has them elsewhere)
        let isElsewhere = fixAge(now: now) <= 20000 && taken.flatMap { f in
            f.accuracy > T.poorAcc ? nil : layout.end.map { LiveGeo.distM(f.coordinate, $0) > 300 + f.accuracy }
        } == true
        if !isElsewhere, !trip.steps[i...].dropFirst().contains(where: { $0.kind == .ride }),
           i + 1 == trip.steps.count || layout.total - layout.km0[i + 1] < 0.025
        {
            arrivedForGood = true
            track = arrival(cost: 0, d: 0)
        }
        follow(now: now)
    }
    private func arrival(cost: Double, d: Double) -> TrackState {
        TrackState(
            snap: TripSnap(cost: cost, d: d, i: trip.steps.count - 1, kmIn: 0, km: layout.total),
            version: version,
            onRoute: true,
            arrived: true
        )
    }
    /// Without a fix to go by.
    private func offUnseen(now: Double) -> TrackState? {
        guard let i = gotOff.map({ $0.step + 1 }), trip.steps.indices.contains(i), trip.steps[i].kind != .ride,
              isLive(now: now), timeProgress(now: now).map({ $0.i <= i && !$0.ended }) ?? true else { return nil }
        return TrackState(
            snap: TripSnap(cost: 0, d: 0, i: i, kmIn: 0, km: layout.km0[i]),
            version: version,
            onRoute: true
        )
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
        isTracked = step != nil
        underWay = own.isUnderWay(at: now) ? step : nil
        carriedOn = own.isAboard(at: now) ? step : nil
        isWatched = own.ride == nil && own.plan != nil
        // (each time is told once: what the fixes have said since then counts)
        if own.ride != nil { leftEarly = nil } else if let off = own.gotOffEarly, off.t != leftEarlyAt {
            (leftEarly, leftEarlyAt) = (self.step(riding: off.id), off.t)
        }
    }
    /// A good fix of this moment has them on foot or standing, and the tracker in no vehicle: whatever has left has left without them.
    private func isSeenStaying(now: Double) -> Bool {
        guard isWatched, carriedOn == nil, let taken else { return false }
        return fixAge(now: now) <= T.watchMs && taken.accuracy <= T.watchAcc && (taken.speed ?? 0) < T.rides
    }
    /// Still to get on: the vehicle has not moved off with them.
    func waitsToBoard(_ i: Int, kmIn: Double, now: Double) -> Bool {
        carriedOn != i && !movedOff(i, kmIn: kmIn) &&
            (now < trip.steps[i].t0 ?? 0 || !isGone(trip.steps[i].ride!, now: now) || isSeenStaying(now: now))
    }

    // MARK: From the walk into the vehicle

    /// The ride they are carried by, though the fixes may not have them on its line yet: its own tracker says that it goes, or they are as fast as nobody walks, from its time on.
    private func carrier(_ prev: TripSnap?, _ fix: LiveFix, now: Double) -> Int? {
        guard let prev else { return nil }
        // (one fix had them on the walk after it, as it was held before the stop: it goes on, and they are in it)
        if let on = carriedOn, on < prev.i, gotOff.map({ $0.step < on }) ?? true { return on }
        let r = trip.steps[prev.i].kind == .ride ? prev.i : prev.i + 1
        guard trip.steps.indices.contains(r), trip.steps[r].kind == .ride, gotOff.map({ $0.step < r }) ?? true
        else { return nil }
        if underWay == r || carriedOn == r { return r }
        guard let v = fix.speed, v >= T.rollSpeed, fix.accuracy <= T.rollAccMoving, fixAge(now: now) <= T.rideStaleMs,
              let t0 = trip.steps[r].t0, now >= t0 - 60 else { return nil }
        return r
    }
    /// Where on it: as far as the fix says, and as it can have got.
    private func place(on r: Int, _ here: CLLocationCoordinate2D, _ fix: LiveFix, now: Double) -> TripSnap? {
        guard let q = layout.steps[r].line.project(here),
              underWay == r || q.d <= max(T.poorAcc, fix.accuracy) + 30 else { return nil }
        let most = Self.topSpeed(trip.steps[r], trip.rides) * max(0, now - (trip.steps[r].t0 ?? now) + 60) / 1000
        let km = min(q.km, most, layout.lens[r]), d = underWay == r ? 0 : q.d
        return TripSnap(cost: d, d: d, i: r, kmIn: km, km: layout.km0[r] + km)
    }
    /// They have got off the ride after walk `i` already, or a fix has them well along it from its time on.
    private func hasLetGo(_ i: Int, _ s: TripSnap, _ acc: Double, now: Double) -> Bool {
        if let gotOff, gotOff.step >= i { return true }
        guard s.i == i + 1, trip.steps[s.i].kind == .ride, movedOff(s.i, kmIn: s.kmIn), s.d <= max(acc, 30),
              let t0 = trip.steps[s.i].t0 else { return false }
        return now >= t0 - 60
    }
    /// The ride this walk goes to has left, as far as anybody can tell: below ground nothing holds them on the walk from then on.
    private func hasDeparted(_ i: Int, now: Double) -> Bool {
        let r = i + 1
        guard trip.steps.indices.contains(r), trip.steps[r].kind == .ride, let n = trip.steps[r].ride,
              let t0 = trip.steps[r].t0 else { return false }
        return now > t0 + T.catchS || now >= t0 && isGone(n, now: now)
    }
    private func offTheRide(_ s: TripSnap, _ fix: LiveFix) -> TripSnap {
        guard let i = gotOff?.step, s.i <= i, trip.steps.indices.contains(i + 1), trip.steps[i + 1].kind != .ride,
              // (in it after all: nobody else goes so fast. What a fix said before they got off is over)
              fix.accuracy > T.poorAcc || (fix.speed ?? 0) < T.rollSpeed || fix.time / 1000 < gotOff!.off.t
        else { return s }
        return TripSnap(cost: 0, d: 0, i: i + 1, kmIn: 0, km: layout.km0[i + 1])
    }

    /// Looks again at where they are: after a fix, and as time goes by.
    @discardableResult
    mutating func follow(now: Double) -> WalkAsk? {
        var ask: WalkAsk?
        followOnce(now: now, ask: &ask)
        waitsFor = track.flatMap { ridesFrom($0, now: now) }.flatMap { step(ofRide: $0) }.flatMap(boardingKey)
        // (with the vehicle and without fixes: never back again)
        if let t = track, trip.steps[t.i].kind == .ride { rodeTo = (fixAt, t.i, ridingPlace(t, now: now).kmIn) }
        if let t = track, !t.off, fixAge(now: now) <= T.rideStaleMs, (taken?.accuracy ?? .infinity) <= T.poorAcc,
           !t.snap.guess || trip.steps[t.i].isFoot
        { lastSeen = (
            t.i,
            t.kmIn,
            fixAt / 1000
        ) }
        if let t = track, !t.off, fixAge(now: now) <= 20_000 {
            if t.onRoute, let taken, taken.accuracy <= T.offAcc { lastOnWay = taken }
            for (i, st) in trip.steps.enumerated()
                where st.kind == .ride && now >= st.t0 ?? 0 && (t.i > i || (t.i == i && movedOff(
                    i,
                    kmIn: t.kmIn
                ))) { riding.insert(st.ride!) }
        }
        return ask
    }

    private mutating func followOnce(now: Double, ask: inout WalkAsk?) {
        guard let here = position, let seen = taken, hasPosition(now: now),
              isLive(now: now)
        else {
            if arrivedForGood, track?.arrived == true, isLive(now: now) { return }
            track = offUnseen(now: now)
            isOffUnseen = track != nil
            return
        }
        isOffUnseen = false
        let steps = trip.steps, clock = timeProgress(now: now), fresh = fixAt > followedAt
        let prev = track.flatMap { !$0.off && $0.version == version ? $0 : nil }
        let ref = prev?.km ?? clock.map { layout.km0[$0.i] + $0.kmIn } ?? 0
        let acc = min(max(accuracy, 10), 150), before = followedAt
        func span(_ v: Double, _ ms: Double) -> Double {
            (v * max(0, ms) / 1000 + 2 * acc + 100) / 1000
        }
        let vmax = prev
            .map { p in steps[p.i ..< min(steps.count, p.i + 3)].map { Self.topSpeed($0, trip.rides) }.max() ?? 7 } ?? 0
        let reach = prev.map { TripLayout.Reach(hi: $0.km + (fresh ? span(vmax, fixAt - before) : 0)) }
        if reach == nil { jump = nil }
        let rawAcc = seen.accuracy, poor = rawAcc > T.poorAcc
        // (coarse GPS: going on along the trip weighs more than which line is nearest)
        let weight = prev == nil ? 1 : min(1, max(0.3, 30 / max(1, accuracy)))
        let both = layout.snap(here, ref: ref, now: now, times: steps, reach: reach, weight: weight)
        guard var s = both.best else { track = nil; return }
        // much nearer elsewhere on the trip: believed once three fixes in a row agree
        if reach != nil, let free = both.free, abs(free.km - s.km) > 0.2, free.d + max(25, acc / 2) < s.d {
            let n = jump.map { j in fixAt == j.at ? j.n : abs(free.km - j.km) <= span(
                Self.topSpeed(steps[free.i], trip.rides),
                fixAt - j.at
            ) ? j.n + 1 : 1 } ?? 1
            jump = n >= 3 ? nil : (free.km, fixAt, n)
            if n >= 3 { s = free }
        } else { jump = nil }
        followedAt = fixAt
        s = offTheRide(s, seen)
        if arrivedForGood { track = arrival(cost: s.cost, d: s.d); return }
        // (off the last ride too early, and there all the same: on foot)
        if let i = leftEarly, rawAcc <= T.watchAcc, (seen.speed ?? 0) < T.rides,
           !steps[(i + 1)...].contains(where: { $0.kind == .ride }),
           [destination, layout.end].compactMap(\.self).contains(where: {
               LiveGeo.distM(seen.coordinate, $0) < max(25, rawAcc)
           })
        {
            (leftEarly, arrivedForGood) = (nil, true)
            track = arrival(cost: 0, d: 0)
            return
        }
        let carrier = carrier(prev?.snap, seen, now: now)
        // (in front of it they are past the stop's point while it still rolls in: where they are is where it is)
        if let r = carrier, s.i < r || s.i > r && carriedOn == r, let on = place(on: r, here, seen, now: now) { s = on }
        // (off it at a stop before theirs: one clear word, until they ride again or have come to what follows it)
        if let i = leftEarly, s.i > i && s.d <= T.atStopKm * 1000 || (seen.speed ?? 0) >= T.rides &&
            rawAcc <= T.watchAcc { leftEarly = nil }
        // (on their way with the ride, or off it: nothing of the walk before it holds them)
        let isTaken = carrier.map { s.i >= $0 } ?? false,
            isLetGo = isTaken || prev.map { hasLetGo($0.i, s, rawAcc, now: now) } == true
        let tolAcc = min(max(accuracy, rawAcc), 150), arrival = isTaken ? nil : onArrivalPlatform(
            s,
            here,
            within: max(25, tolAcc) + 20,
            now: now
        )
        if let on = arrival?.snap { s = on }
        // (inside a station its own graph knows better: a fix there lies as well on the way back a level below)
        // (but from the platform the ride takes them away: only GPS sees that. While the station has them on the way there, a place along the ride's line
        // is no sign of it, as the line lies above the passages: only its speed, its own tracker, or that they have got off)
        if let prev, !isTaken, gotOff.map({ $0.step < prev.i }) ?? true, isStationMatched(prev.i, now: now),
           !(stationMatch!.isThere && s.i > prev.i && steps[s.i].kind == .ride && s.kmIn > T.atStopKm) { s = prev.snap }
        // (on that platform already: the walk to it is over, wherever along it they stand)
        // (too coarse a fix has nobody leave a platform; from one of that kind far from it, the ride gone, they have)
        let isFarOff = poor && prev.map { p in
            hasDeparted(p.i, now: now) && layout.steps[p.i + 1].line.points.first.map {
                LiveGeo.distM(here, $0) > T.platformOnKm * 1000 + rawAcc
            } == true
        } == true
        if isTaken || isFarOff { boarding.reset() } else { noteBoarding(s, seen, fresh: fresh, now: now) }
        let isWaiting = isAtBoarding(s.i)
        if isWaiting, steps[s.i].kind != .ride { s = walkEnd(s.i, here) }
        // (below ground a fix comes through the roof, and says nothing of where on the way they are)
        let wasBelow = prev.map(isBelow) == true
        if !wasBelow { (outside, belowSince) = (0, nil) } else if belowSince == nil { belowSince = fixAt }
        let staysBelow = wasBelow && !isLetGo && (!hasDeparted(prev!.i, now: now) || walksInside(prev!.i, now: now)) &&
            !comesOut(here, seen, prev!, fresh: fresh)
        if staysBelow, !isWaiting { s = prev!.snap }
        // (the ride's line passes by before the stairs to its platform: until they are up there they walk)
        if !isWaiting, !staysBelow, !isLetGo, let prev, s.i == prev.i + 1, steps[s.i].kind == .ride,
           !movedOff(s.i, kmIn: s.kmIn), !hasDeparted(prev.i, now: now),
           let q = layout.steps[prev.i].line.project(here, from: prev.kmIn), q.d <= max(25, tolAcc) + 20,
           steps[prev.i].changesLevel(from: q.km - walkedKm(prev.i)) == true
        { s = TripSnap(cost: q.d, d: q.d, i: prev.i, kmIn: q.km, km: layout.km0[prev.i] + q.km) }
        let st = steps[s.i]
        let tol = st.isFoot && st.routed && !s.guess ? max(25, tolAcc) + 20 : max(35, tolAcc) + 30
        let platform = s.d > 30 ? toPlatform(s, here) : .infinity,
            isBoarding = platform <= tol || arrival?.isSame == true || isWaiting,
            onPlatform = isBoarding || arrival != nil
        let near = isWaiting || staysBelow ? 0 : min(s.d, both.free?.d ?? .infinity, platform, arrival?.d ?? .infinity),
            onRoute = track?.onRoute == true || near <= tol
        if startsElsewhere, !onRoute { track = nil; return }
        let was = track, wasOff = was?.off == true, inc = fresh ? 1 : 0,
            back = wasOff && near <= tol ? was!.backCount + inc : 0
        let offCount = near > tol ? (was?.offCount ?? 0) + inc : wasOff && back < (poor ? 2 : 1) ? was!.offCount : 0
        let offAt = near > tol ? (was.flatMap { $0.offCount > 0 ? $0.offAt : nil } ?? fixAt) : nil
        var hold = false
        // (from the platform they got off at the engine is asked for the way from where they stand)
        if onRoute, !isBoarding, !staysBelow, leftEarly == nil { hold = noteWalk(
            s,
            fresh: fresh,
            tol: tol,
            now: now,
            ask: &ask
        ) }
        let off = leftEarly != nil ||
            ((poor ? offCount >= 3 && fixAt - (offAt ?? fixAt) >= T.offPoorMs : offCount >= 2) ||
                (wasOff && offCount > 0)) && !hold
        let lastOn = s.d <= tol || onPlatform ? s.place : was?.lastOn
        // (nothing to walk back where the next train leaves from this platform too)
        let aside = isWaiting || arrival?.snap == nil || s.d <= 30 || (isBoarding && arrival?.isFlat == true) ? 0 : s.d
        track = TrackState(
            snap: s,
            version: version,
            offCount: offCount,
            offAt: offAt ?? (wasOff ? was!.offAt : nil),
            off: off,
            backCount: back,
            onRoute: onRoute,
            lastOn: lastOn,
            aside: aside
        )
        if off {
            if fresh, rawAcc <= T.offAcc { strayed = seen }
            if fresh { self.seen(from: lastOn?.i ?? 0, now: now) }
            // (away from their way as well a ride that they were to get on can leave without them)
            if fixAge(now: now) <= 20000, rawAcc <= T.offAcc, let r = goneWithout(from: lastOn?.i ?? 0, now: now) {
                (saidMissed, track!.missed) = (r, r)
                hasGone(r)
            }
            return
        }
        if fresh {
            if st.kind == .ride { noteRolling(s.i, kmIn: s.kmIn) }
            if s.d <= tol, arrival == nil { noteArrival(s, now: now) }
            gotAndSeen(s, here, now: now, onIt: s.d <= tol || onPlatform)
        }
        let pastRides = steps[s.i...].allSatisfy { $0.kind != .ride }, radius = min(0.04, max(0.02, rawAcc / 1000)),
            end = layout.end
        let there = destination.map { LiveGeo.distKm(seen.coordinate, $0) < radius } == true || end
            .map { LiveGeo.distKm(
                seen.coordinate,
                $0
            ) < max(0.025, radius) } == true
        let last = steps.lastIndex { $0.kind == .ride }
        let ridden = pastRides || last
            .flatMap { l in
                steps[l].t1.map { now >= $0 || (now >= $0 - 60 && !(s.i == l && layout.lens[l] - s.kmIn < 0.025)) }
            } ==
            true
        // (the vehicle still rolls into their stop: they are there once it stands, or they are out of it)
        let rolls = steps[s.i].kind == .ride && (seen.speed ?? 0) > 1.5
        if !rolls, ((pastRides || !steps.contains { $0.kind == .walk && $0.isFinal }) && layout.total - s
            .km + aside / 1000 < 0.025) || (there && ridden)
        {
            var a = self.arrival(cost: s.cost, d: s.d)
            (a.offCount, a.onRoute, a.lastOn) = (offCount, onRoute, lastOn)
            track = a
            if there { arrivedForGood = true }
        }
        track!.missed = track!.arrived ? nil : missedRide(track!, now: now)
        // (once the fixes are old nobody can tell any more: it is still gone)
        if track!.arrived || fixAge(now: now) <= 20000 && rawAcc <= T.offAcc {
            saidMissed = track!.missed
            if let r = saidMissed,
               isSurelyGone(r, now: now) { hasGone(r) } else if !isStillGone(saidMissed) { hasGone(nil) }
        }
        if rawAcc <= T.offAcc { if track!.missed != nil { strayed = seen } else if fresh { strayed = nil } }
    }

    /// On a station's own way, at a place of it below the street.
    func isBelow(_ t: TrackState) -> Bool {
        let st = trip.steps[t.i]
        guard st.isStations, !t.off, !t.arrived, st.lines.count == 1, let l = st.parts?.levels,
              let line = st.lines.first,
              l.count == line.count, l.count > 1 else { return false }
        let k = LiveGeo.segAt(LiveGeo.cumKm(line), max(0, t.kmIn - walkedKm(t.i)))
        return min(l[max(0, k - 1)] ?? 0, l[min(k, l.count - 1)] ?? 0) < 0
    }
    /// There no fix may come for minutes: they are still on that way. (A quarter of an hour, and nobody knows; and once the ride has left, or they are out of it, the clock does.)
    private func isBelow(now: Double) -> Bool {
        track.map { t in
            (isBelow(t) && !hasDeparted(t.i, now: now) || walksInside(t.i, now: now)) && underWay != t.i + 1 && gotOff
                .map { $0.step >= t.i } != true
        } == true && fixAge(now: now) < T.belowMs
    }
    /// A fix as good as none is below the roof has them out in the street: on the part of their way that is there, or, three times in a row, somewhere else.
    private mutating func comesOut(_ here: CLLocationCoordinate2D, _ fix: LiveFix, _ t: TrackState,
                                   fresh: Bool) -> Bool
    {
        guard fix.accuracy > 0, fix.accuracy <= T.outsideAcc else {
            if fresh { outside = 0 }
            return walksOut(t)
        }
        if fresh { outside += 1 }
        guard outside >= 2 else { return false }
        if outside >= 3 { return true }
        return away(here, t).street < 25
    }
    /// Metres from the parts of a station's way that are on the street, and from those below it.
    private func away(_ p: CLLocationCoordinate2D, _ t: TrackState) -> (street: Double, below: Double) {
        let st = trip.steps[t.i], line = st.lines[0], l = st.parts?.levels ?? []
        var out = (street: Double.infinity, below: Double.infinity)
        for i in line.indices.dropFirst() where l.indices.contains(i) {
            let d = LiveGeo.project(p, onSegment: line[i - 1], line[i]).d
            if min(l[i - 1] ?? 0, l[i] ?? 0) < 0 { out.below = min(out.below, d) } else { out.street = min(
                out.street,
                d
            ) }
        }
        return out
    }
    /// Between high houses no fix is as good as `outsideAcc`. But through the roof they hop among a few places, and out in the street they go on steadily: along the way's part there, or away from all of it that is below.
    private func walksOut(_ t: TrackState) -> Bool {
        guard let since = belowSince, let last = recent.last else { return false }
        let some = Array(recent.reversed().prefix {
            $0.time >= since && last.time - $0.time <= 20000 && $0.accuracy > 0 && $0.accuracy <= T.walkOutAcc
        }.reversed())
        guard some.count >= 5, let first = some.first, last.time - first.time >= T.walkOutMs else { return false }
        let hops = zip(some, some.dropFirst()).map { LiveGeo.distM($0.coordinate, $1.coordinate) },
            net = LiveGeo.distM(first.coordinate, last.coordinate)
        guard net >= T.walkOutM, net >= 0.7 * hops.reduce(0, +), (hops.max() ?? 0) <= net / 2,
              T.walkOutMps.contains(net * 1000 / (last.time - first.time)) else { return false }
        let from = away(first.coordinate, t), to = away(last.coordinate, t)
        return to.street < 25 && to.street < to.below || to.below > 25 && to.below > from.below
    }

    /// The end of walk `i`, for who is there.
    private func walkEnd(_ i: Int, _ here: CLLocationCoordinate2D) -> TripSnap {
        let km = layout.lens[i], d = layout.steps[i].line.points.last.map { LiveGeo.distM(here, $0) } ?? 0
        return TripSnap(cost: d, d: d, i: i, kmIn: km, km: layout.km0[i] + km)
    }

    /// Metres to the platform of the ride ahead, from the end of the walk to it: waiting further along it is not off the route.
    private func toPlatform(_ s: TripSnap, _ here: CLLocationCoordinate2D) -> Double {
        let r = s.i + 1
        guard trip.steps[s.i].kind != .ride, trip.steps.indices.contains(r), trip.steps[r].kind == .ride,
              layout.lens[s.i] - s.kmIn <= T.atStopKm else { return .infinity }
        let far = trip.platformKm(r, kms: layout.steps[r].stops), line = layout.steps[r].line
        let end = line.cum.firstIndex { $0 >= far }.map { $0 + 1 } ?? line.points.count
        guard let q = LiveGeo.project(here, onto: Array(line.points[..<end]), Array(line.cum[..<end])),
              q.km <= far else { return .infinity }
        return q.d
    }

    /// Notes the ride as rolling: since a minute before its time the fixes went along its line faster than anyone runs. Indoors a
    /// position drifts as fast: only good fixes count, or coarser ones where the phone measures that speed too; none when it
    /// measures the traveller standing.
    private mutating func noteRolling(_ i: Int, kmIn: Double) {
        guard kmIn > T.atStopKm, !movedOff(i, kmIn: kmIn), let last = recent.last else { return }
        if let v = last.speed, v < T.rollSpeed / 2 { return }
        let maxAcc = last.speed.map { $0 >= T.rollSpeed } == true ? T.rollAccMoving : T.rollAcc,
            from = ((trip.steps[i].t0 ?? 0) - 60) * 1000, line = layout.steps[i].line
        let on = recent.compactMap { f -> (t: Double, acc: Double, m: Double)? in
            guard f.time > last.time - T.rollWindowMs, f.accuracy <= maxAcc, f.time >= from,
                  let q = line.project(f.coordinate), q.d <= max(
                      30,
                      f.accuracy
                  ) + 10 else { return nil }
            return (f.time, f.accuracy, q.km * 1000)
        }
        guard let z = on.last, z.t == last.time, let k = on.lastIndex(where: { z.t - $0.t >= T.rollMs }) else { return }
        let a = on[k], gone = z.m - a.m, hop = zip(on[k...], on[(k + 1)...]).map { $1.m - $0.m }.max() ?? 0
        if gone >= T.rollSpeed * (z.t - a.t) / 1000, gone >= max(a.acc, z.acc) + 20,
           hop <= T.rollJump * gone { trip.rolling.insert(trip.steps[i].ride!) }
    }

    private mutating func seen(from i: Int, now: Double) {
        for k in trip.steps.indices[i...] where trip.gotAt(trip.steps[k]) == nil { trip.steps[k].seen = now }
    }
    /// When they were at the end of the step they are on or come from.
    private mutating func gotAndSeen(_ s: TripSnap, _ here: CLLocationCoordinate2D, now: Double, onIt: Bool) {
        let k = trip.steps[s.i].kind == .ride ? s.i : s.i - 1
        if k >= 0 {
            let st = trip.steps[k], at = min(now, max(st.t1 ?? now, st.seen ?? -.infinity))
            if st.kind == .ride {
                let r = st.t1.map { now < $0 - 60 } ?? true ? 0.03 : trip.rides[st.ride!].line
                    .mode == .train ? 0.2 : 0.05
                if st.got == nil, let end = st.arrAt?.coordinate, (k == s.i ? layout.lens[k] - s.kmIn : s.kmIn) < r,
                   LiveGeo.distKm(
                       here,
                       end
                   ) < r
                {
                    trip.steps[k].got = .init(at: at, coordinate: end)
                }
            } else if onIt, k < s.i, trip.gotAt(st) == nil, let end = st.footEnd { trip.steps[k].got = .init(
                at: at,
                coordinate: end
            ) }
        }
        seen(from: s.i, now: now)
    }

    // MARK: A ride that left without them

    /// The ride of step `i` has, as far as anybody could tell last.
    func hasLeftWithout(_ i: Int) -> Bool {
        leftWithout == i || isOut(of: i)
    }
    /// It was measured leaving, or its time is so long past that it is not just late: no notice is taken back for less.
    private func isSurelyGone(_ i: Int, now: Double) -> Bool {
        isGone(trip.steps[i].ride!, now: now) || now >= (trip.steps[i].t0 ?? .infinity) + T.missedTimetable
    }
    private mutating func hasGone(_ i: Int?) {
        (leftWithout, leftAt) = (i, i.flatMap { trip.steps[$0].t0 })
    }
    /// It was gone, and it still leaves when it did: that the news of it are old by now does not bring it back.
    private func isStillGone(_ i: Int?) -> Bool {
        guard let i, leftWithout == i, let was = leftAt, let t0 = trip.steps[i].t0 else { return false }
        return t0 <= was + T.putOffS
    }
    /// It has most likely gone, by the forecast alone, and they were seen a moment ago where they are not in it: they may still get into it, but nobody is to get off it now.
    func isBehind(_ i: Int, now: Double) -> Bool {
        saidMissed == i && !hasLeftWithout(i) && carriedOn != i && fixAge(now: now) <= T.freshMs &&
            (taken?.accuracy ?? .infinity) <= T.poorAcc
    }
    /// The one that has surely left without them, while no position says anything.
    func keptMissed(now: Double) -> Int? {
        leftWithout.flatMap { i in
            trip.steps.indices.contains(i) && carriedOn != i && now >= (trip.steps[i].t0 ?? .infinity) + T
                .missedMeasured ? i : nil
        }
    }
    /// What is wrong with a ride for them: that it leaves out the stop where they got on is nothing to who is in it.
    func trouble(ofRide n: Int) -> RideTrouble? {
        trip.rides[n].trouble(aboard: riding.contains(n) || carriedOn.map { trip.steps[$0].ride == n } == true)
    }
    /// What was known of the same journey before the app was ended.
    mutating func restore(_ o: TripOutcome) {
        func step(_ key: String?) -> Int? {
            key.flatMap { k in trip.rides.firstIndex { $0.legs[0].vehicle == k } }.flatMap { self.step(ofRide: $0) }
        }
        leftEarly = step(o.early)
        hasGone(step(o.gone))
        saidMissed = leftWithout
        riding = Set(trip.rides.indices.filter { o.riding.contains(trip.rides[$0].legs[0].vehicle) })
    }
    /// The step of the ride that has surely left without them.
    var goneRide: Int? { leftWithout }
    /// They have been on that ride, and are on foot away from it now.
    private func isOut(of i: Int) -> Bool {
        if leftEarly == i { return true }
        guard track?.off == true, carriedOn == nil, trip.steps[i].ride.map(riding.contains) == true, let taken,
              let v = taken.speed else { return false }
        return taken.accuracy <= T.watchAcc && T.onFoot.contains(v)
    }
    /// The next ride they have not been on, if it was seen leaving and they are not in it.
    private func goneWithout(from i: Int, now: Double) -> Int? {
        guard let r = trip.steps.indices.dropFirst(i).first(where: { k in
            trip.steps[k].ride.map { trip.steps[k].kind == .ride && !riding.contains($0) } == true
        }), carriedOn != r, let n = trip.steps[r].ride, let t0 = trip.steps[r].t0 else { return nil }
        return now >= t0 + T.missedMeasured && isGone(n, now: now) ? r : nil
    }
    /// The step of the ride that has left where they should have boarded it. Not as soon as its time is past: once it was measured
    /// leaving, or, still on the way there, after so long that it is not just late.
    private func missedRide(_ t: TrackState, now: Double) -> Int? {
        if fixAge(now: now) > 20_000 { return keptMissed(now: now) }
        let st = trip.steps[t.i], atStop = st.kind == .ride ? st.ride : st.nextRide ?? trip.viaOnward(t.i)
        let onward = atStop ?? (trip.steps.indices.contains(t.i + 1) ? trip.viaOnward(t.i + 1) : nil)
        guard let n = onward, let r = step(ofRide: n), let t0 = trip.steps[r].t0, now >= t0 + T.missedMeasured,
              carriedOn != r, !(t.i == r && movedOff(
                  r,
                  kmIn: t.kmIn
              )) else { return nil }
        if isGone(n, now: now) || isStillGone(r) { return r }
        // (what has been said stays said while they stand or walk: one late fix does not bring it back)
        if saidMissed == r, hasForecast(n, now: now), now >= t0 + T.missedAway,
           (taken?.speed ?? 0) < T.rides { return r }
        // (by what is said of it now it is well on its way, and they are seen where they are: at the stop they see that too)
        let isAway = t.i < r && layout.lens[t.i] - t.kmIn > T.atStopKm && trip.rides[n].mode != .rail
        if isSeenStaying(now: now), hasForecast(n, now: now), now >= t0 + (isAway ? T.missedAway : T.missedWatched),
           (vehicle(r, now: now)?.km ?? .infinity) > 0.4 { return r }
        if t
            .i == r || (atStop != nil && layout.lens[t.i] - t.kmIn <= T.atStopKm) ||
            (vehicle(r, now: now)?.km ?? .infinity) <= 0.4 { return nil }
        return now >= t0 + (hasForecast(n, now: now) ? T.missedForecast : T.missedTimetable) ? r : nil
    }

    // MARK: Where they are shown

    /// On board for sure: well along a ride that has left.
    func isBoarded(_ t: TrackState, now: Double) -> Bool {
        let st = trip.steps[t.i]
        return st.kind == .ride && !t.off && t.missed == nil && !t.arrived && t.kmIn >= T.boardedKm && st.t0
            .map { now >= $0 } == true
    }

    /// Where they are on the trip: on board and without fixes for a while, with the vehicle (never past the ride's end). Only
    /// shown, never taken as where GPS has them.
    func ridingPlace(_ t: TrackState, now: Double) -> StepPlace {
        guard fixAge(now: now) > T.rideStaleMs, isBoarded(t, now: now) else { return t.snap.place }
        let len = layout.lens[t.i], past = trip.steps[t.i].t1.map { now >= $0 } == true ? len : t.kmIn
        let before = rodeTo.flatMap { $0.fixAt == fixAt && $0.i == t.i ? $0.kmIn : nil } ?? 0
        let km = max(before, min(max(vehicle(t.i, now: now)?.km ?? past, past), len))
        return StepPlace(i: t.i, kmIn: max(km, t.kmIn))
    }

    /// Where the clock has them on the trip; `ended`: past its last step. nil before it starts.
    func timeProgress(now: Double) -> (i: Int, kmIn: Double, ended: Bool)? {
        var last: (i: Int, kmIn: Double, ended: Bool)?
        for (i, st) in trip.steps.enumerated() {
            guard let t0 = st.t0, let t1 = st.t1 else { continue }
            if now < t0 { return last }
            let len = layout.lens[i]
            guard now < t1 else { last = (i, len, false); continue }
            let k = st.kind == .ride ? vehicle(i, now: now)?.km : st.kind == .change && st.minutes > 0 ? min(
                1,
                (now - t0) / Double(st.minutes * 60)
            ) * len : nil
            return (i, k ?? (now - t0) / max(1, t1 - t0) * len, false)
        }
        return last.map { ($0.i, $0.kmIn, true) }
    }

    /// Where the trip shows them: by GPS, else by the clock.
    func progress(now: Double) -> StepPlace? {
        if let t = activeTrack(now: now) { return ridingPlace(t, now: now) }
        // (off their way the clock knows nothing of the detours they have made: those are behind them all the same)
        return timeProgress(now: now).map { StepPlace(
            i: $0.i,
            kmIn: min(max($0.kmIn, walkedKm($0.i)), layout.lens[$0.i])
        ) }
    }

    /// How far along the whole trip they are, 0…1, for the bar.
    func share(now: Double) -> Double {
        if track?.arrived == true { return 1 }
        guard let p = progress(now: now) else { return now > trip.end ? 1 : 0 }
        let start = trip.start, end = trip.end, st = trip.steps[p.i], len = layout.lens[p.i]
        guard end > start else { return 0 }
        guard activeTrack(now: now) != nil, let t0 = st.t0, let t1 = st.t1 else { return min(
            1,
            max(0, (now - start) / (end - start))
        ) }
        return min(1, max(0, (t0 + (t1 - t0) * (len > 0 ? min(1, p.kmIn / len) : 1) - start) / (end - start)))
    }

    /// The blue dot: on the way they surely follow, else where GPS says.
    func shownPosition(now: Double) -> CLLocationCoordinate2D? {
        guard let here = position else { return nil }
        // (off the vehicle below ground, and no fix since: where they got off, and not back where the last one was)
        let left = gotOff.flatMap { step, off in
            fixAt / 1000 < off.t && fixAge(now: now) > T.rideStaleMs ?
                off.place ?? trip.steps[step].arrAt?.coordinate : nil
        }
        if let left, let gotOff, !hasWalkedOn(gotOff.step + 1, now: now) { return left }
        guard let t = track, !t.off, !t.arrived else { return left ?? here }
        let st = trip.steps[t.i]
        if st.isFoot, st.routed, !t.snap.guess, left != nil || t.d <= max(12, min(accuracy, 50)) {
            return layout.steps[t.i].line.point(atKm: t.kmIn) ?? left ?? here
        }
        if let left { return left }
        if isBoarded(t, now: now), t.d <= max(30, min(1.5 * accuracy, 120)) {
            let p = ridingPlace(t, now: now)
            return layout.steps[p.i].line.point(atKm: p.kmIn) ?? here
        }
        return here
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
        guard hasPosition(now: now), let t = track else { return (nil, nil) }
        return (t.off || t.offCount > 0 ? t.lastOn ?? StepPlace(i: 0, kmIn: 0) : t.snap.place, position)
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
    /// The one that left without them; the one they got off too early; those they have been on.
    var gone: String?, early: String?, riding: [String] = []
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
            riding: riding.sorted().map { trip.rides[$0].legs[0].vehicle }
        )
    }
}
