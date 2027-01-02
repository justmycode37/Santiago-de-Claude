import CoreLocation
import Foundation

// The followed journey and the shared rules (docs/shared-logic.md#following-live). They own what is known of the traveller, and the order of things:
// here is what they are told, and what of their answer the timeline shows.

nonisolated enum TrackTuning {
    static let usableAcc = Double(StartupPolicy.trackingAccuracyM)
    static let atStopKm = 0.05
    /// So good (m) and so new (ms) a fix has to be for metres to be said.
    static let metresAcc = 40.0, metresMs = 20000.0
    /// The trip is followed from this long before its start until this long after its end (s).
    static let liveS = 1800.0
}

/// The number under which the rules keep what they know. They forget it with the last follower that has it.
nonisolated final class FollowSession: Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var last: UInt32 = 0
    let id = lock.withLock { last &+= 1; return last }
    deinit { _ = FollowWire.stop(.init(id: id)) }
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
        fileprivate var words: String {
            "\(walkKmh) \(extraMin) \((try? plan.serializedData())?.base64EncodedString() ?? "")"
        }
    }
    /// What else of the app matters to the rules.
    struct Host: Sendable, Equatable {
        /// How far the trip's clock is ahead of the phone's (ms), which the fixes have.
        var offset = 0.0
        var isSeen = true
        /// It says where it is, or is about to.
        var isLocated = false
        /// The phone has a network; it saves its battery; it says only roughly where it is.
        var isOnline = true, isLowPower = false, isRough = false
        /// It went on by itself after the app was ended.
        var hasReturned = false
        /// Another vehicle than planned may be offered.
        var offers = false
        /// "Get off now" is wanted (nil: not known yet); and iOS says those that are booked.
        var alight: Bool? = false, rings = true
        /// The tracker of the vehicle they are in (`OwnTracker.number`).
        var own: UInt32?
    }

    /// The journey with its live times, and what is known of the traveller on it.
    var trip: JourneyTimeline
    var options: Options
    var host = Host()
    /// The pin of the destination.
    var destination: CLLocationCoordinate2D?
    /// The start was picked elsewhere: the trip leaves the traveller alone until they are on its way.
    var startsElsewhere = false

    private(set) var layout: TripLayout
    /// The parts of rerouted walks that are behind the traveller, by step.
    var walked: [Int: [WalkedPiece]] = [:]
    /// Counts the changes of the trip's lines.
    private(set) var version = 0
    /// By ride, the platforms of the stop it is boarded at.
    var otherEdges: [Int: [PlatformEdge]] = [:]
    /// The level a station had them on when it matched them to its way last.
    var matchedLevel: Double?

    // MARK: What the rules have said

    private let session = FollowSession()
    /// Counts the plans.
    private var journey = 0
    /// What they knew of it last, for after the app was ended.
    private(set) var kept: String?
    /// How it was when they were last told, and when that was.
    private(set) var view: FollowWire.Show?
    private var viewAt: Double?
    /// Every fix of the last two and a half minutes as it came, and the last that counted.
    private(set) var recent: [LiveFix] = []
    private(set) var taken: LiveFix?
    /// Those the rules have not heard: they refused what came with them.
    private var unheard: [LiveFix] = []
    private(set) var course = CourseTracker()
    /// The rides a position has shown them on.
    private(set) var riding: Set<Int> = []

    var track: FollowWire.On? { view?.track }
    var position: CLLocationCoordinate2D? { view?.fix.map { .init($0.ll) } }

    init(
        _ trip: JourneyTimeline,
        options: Options = Options(),
        destination: CLLocationCoordinate2D? = nil,
        startsElsewhere: Bool = false,
        kept: String? = nil
    ) {
        self.trip = trip
        self.options = options
        self.destination = destination
        self.startsElsewhere = startsElsewhere
        self.kept = kept
        layout = TripLayout(trip)
    }

    /// The same traveller, where they are, on another plan.
    /// - Parameter isAhead: from the same start, with other stops: one picked elsewhere is still elsewhere
    func on(_ trip: JourneyTimeline, isAhead: Bool = false) -> TripFollower {
        var f = self
        (f.trip, f.layout, f.walked, f.otherEdges, f.matchedLevel) = (trip, TripLayout(trip), [:], [:], nil)
        f.startsElsewhere = isAhead && startsElsewhere
        f.journey += 1
        (f.view, f.viewAt, f.riding) = (nil, nil, [])
        return f
    }

    /// The trip's lines have changed.
    mutating func relaid() {
        layout = TripLayout(trip, walked: walked)
        version += 1
        viewAt = nil
    }

    // MARK: Telling them

    /// Says how things stand now, with the fixes that have come and what came of what was asked for.
    @discardableResult
    mutating func tell(_ did: FollowWire.Did = .init(), fixes: [LiveFix] = [],
                       now: Double) -> FollowWire.Reply?
    {
        for fix in fixes { hear(fix) }
        unheard = (unheard + fixes).suffix(60)
        guard let reply = ask(now, did, unheard) else { return nil }
        unheard = []
        if let keep = reply.keep { kept = keep }
        if let show = reply.show { hear(show, now: now) }
        return reply
    }
    /// How it is at this time. Nothing comes of it.
    func trackingView(now: Double, fixes: [LiveFix] = []) -> FollowWire.Show? {
        viewAt == now && fixes.isEmpty ? view : ask(now, .init(), fixes, peek: true)?.show
    }
    private func ask(_ now: Double, _ did: FollowWire.Did = .init(), _ fixes: [LiveFix] = [],
                     peek: Bool = false) -> FollowWire.Reply?
    {
        var q = FollowWire.Now(
            alight: host.alight, destination: destination.map(FollowWire.point), did: did, end: trip.end * 1000,
            fixes: fixes.map(FollowWire.Fix.init), hidden: !host.isSeen, id: session.id, journey: journey, kept: kept,
            located: host.isLocated, lowPower: host.isLowPower, marginS: Double(options.extraMin * 60), now: now * 1000,
            offers: host.offers,
            offset: host.offset,
            online: host.isOnline, options: options.words, own: host.own, pace: options.paceMps, peek: peek,
            planned: Double(trip.journey.dep) * 1000, returned: host.hasReturned, rings: host.rings,
            rough: host.isRough, seen: host.isSeen,
            startsElsewhere: startsElsewhere, steps: trip.steps.indices.map { live($0, now: now) }, version: version
        )
        let reply = FollowWire.step(q)
        guard reply?.needsLayout == true else { return reply }
        q.layout = layout.lines(trip)
        return FollowWire.step(q)
    }
    private mutating func hear(_ fix: LiveFix) {
        if let last = recent.last, fix.time < last.time {
            guard fix.time < last.time - 5000 else { return }
            (recent, course) = ([], CourseTracker()) // (the phone's clock was put back)
        }
        recent = recent.filter { $0.time < fix.time && $0.time > fix.time - 150_000 } + [fix]
    }
    private mutating func hear(_ show: FollowWire.Show, now: Double) {
        (view, viewAt) = (show, now)
        let at = show.fix.map { $0.t - host.offset }
        if at == nil { taken = nil }
        if let at, let fix = recent.last(where: { abs($0.time - at) < 1 }), fix != taken {
            course.note(fix)
            taken = fix
        }
        riding = Set(show.riding.compactMap { trip.steps[$0].ride })
        trip.rolling.formUnion(show.rolling.compactMap { trip.steps[$0].ride })
        var isNews = false
        for (i, m) in show.marks.enumerated() {
            trip.steps[i].seen = m.seen.map { $0 / 1000 }
            trip.steps[i].got = m.got.flatMap { t in m.place.map { .init(at: t / 1000, coordinate: .init($0)) } }
            let st = trip.steps[i]
            guard st.isFoot, let eta = m.eta, let rate = m.rate, let walkS = m.walkS,
                  st.reroute?.eta != eta / 1000 || st.reroute?.sPerM != rate || st.walkS != walkS else { continue }
            isNews = true
            trip.steps[i].reroute = .init(eta: eta / 1000, sPerM: rate)
            (trip.steps[i].walkS, trip.steps[i].estimated) = (walkS, !st.routed)
            trip.steps[i].minutes = m.minutes.map(Int.init) ?? st.minutes
        }
        if isNews { trip.applyLiveTimes(at: track?.place, now: now) }
    }

    private func live(_ i: Int, now: Double) -> FollowWire.Live {
        let st = trip.steps[i]
        var row = FollowWire.Live()
        (row.t0, row.t1) = (st.t0.map { $0 * 1000 }, st.t1.map { $0 * 1000 })
        if let n = st.ride, st.kind == .ride { ride(n, i, into: &row, now: now) } else { walk(i, into: &row) }
        return row
    }
    private func walk(_ i: Int, into row: inout FollowWire.Live) {
        let st = trip.steps[i]
        row.walkMs = st.kind == .change ? Double(st.minutes) * 60000 : nil
        row.change = st.kind == .change
        row.routed = st.routed
        row.indoor = st.isStations
        row.finalWalk = st.kind == .walk && st.isFinal
        row.next = st.nextRide.flatMap { step(ofRide: $0) }
        row.via = trip.viaOnward(i).flatMap { step(ofRide: $0) }
        row.to = st.footEnd.map(FollowWire.point)
        row.locked = !st.isFoot || st.parts?.approximate != false
        if let p = st.parts {
            row.climbs = !p.floors.isEmpty || p.facts.stairsUp + p.facts.stairsDown + p.facts.escalators + p.facts
                .lifts > 0
        }
        guard st.isFoot, st.reroute != nil || walked[i] != nil else { return }
        row.pieces = [.init(km: LiveGeo.lengthKm(st.lines.flatMap { $0 }), metres: st.parts?.metres.map(Double.init),
                            seconds: st.routed ? st.parts?.walkS : nil, straight: !st.routed)]
    }
    private func ride(_ n: Int, _ i: Int, into row: inout FollowWire.Live, now: Double) {
        let r = trip.rides[n], st = trip.steps[i], edges = otherEdges[n] ?? [],
            own = PlatformPack.platformKey(r.from.quay.label), trouble = r.trouble(aboard: false)
        row.vehicleKm = vehicle(i, now: now)?.km
        row.measured = isGone(n, now: now)
        row.forecast = hasForecast(n, now: now)
        row.onboard = r.legs[0].onboard
        (row.cancelled, row.skipFrom, row.skipTo) = (trouble == .cancelled, trouble == .from, trouble == .to)
        row.key = "\(n)|\(r.from.stopName)|\(r.from.quay.label)"
        row.from = st.depAt.map { FollowWire.point($0.coordinate) }
        row.to = st.arrAt.map { FollowWire.point($0.coordinate) }
        row.others = edges.filter { $0.key != own }.map { FollowWire.point($0.coordinate) }
        if !own.isEmpty { row.own = edges.first { $0.key == own }.map { FollowWire.point($0.coordinate) } }
        if !r.from.quay.label.isEmpty { row.departureKey = "\(r.from.uic)|\(r.from.quay.label)" }
        if !r.to.quay.label.isEmpty { row.arrivalKey = "\(r.to.uic)|\(r.to.quay.label)" }
        // (as `line_key` of crates/client has it)
        row.line = { "\($0.mode.rawValue)|\($0.category)|\($0.name)" }(r.legs[0].line)
        row.live = r.live.contains { LiveText.isLive($0.trip?.liveInfo) }
        row.legs = r.legs.enumerated().map { k, leg in
            .init(cancelled: r.live[k].trip?.cancelled ?? leg.cancelled, end: trip.legEnd(r, k) * 1000,
                  heard: r.live[k].at.timeIntervalSince1970 * 1000, key: "\(leg.tripID)|\(leg.serviceDate)",
                  live: r.live[k].trip?.isLive == true, plannedLive: r.stops.contains(where: \.live),
                  stops: r.seqIndex[k].map { .init(call: $0.value, seq: Int($0.key)) }, to: Int(leg.to.seq))
        }
        row.calls = r.stops.map { c in
            .init(at: c.live(arrival: true).map { $0 * 1000 }, dep: c.live(arrival: false).map { $0 * 1000 },
                  skipped: c.skipped, station: c.quay.stationID)
        }
    }

    /// The journey as it is asked for when the rules want to `hear` of it.
    func question(_ due: [FollowWire.LegAt]) -> JourneyTimeline.LiveQuestion {
        .init(journey: trip.journey.asked(), asks: due.compactMap { at in
            trip.steps[at.step].ride.map { trip.ask($0, at.leg) }
        })
    }

    // MARK: The walk from where they are

    /// The question to the engine that `ask` stands for.
    func walkRequest(_ ask: FollowWire.WalkAsk) -> Kante_V1_WalkRequest? {
        guard var r = trip.walkRequest(ask.step, options: options.plan) else { return nil }
        r.from = .init()
        r.from.pos = Kante_V1_Coord(CLLocationCoordinate2D(ask.from))
        if let deg = taken.flatMap({ course.walkCourse(fixAt: $0.time) }) { r.from.heading = Float(deg.rounded()) }
        r.time = ask.time
        r.clearLimitS()
        if let limit = ask.limitS { r.limitS = Float(limit) }
        return r
    }
    /// What the engine says to it; `refused`: it found no way (else it could not be reached). Where they go by that walk, the trip's lines are others now
    /// (`version`).
    @discardableResult
    mutating func answered(_ ask: FollowWire.WalkAsk, walk w: Kante_V1_Walk?, refused: Bool = false,
                           now: Double) -> FollowWire.Reply?
    {
        let parts = w.flatMap { WalkParts($0) }, i = ask.step
        let reply = tell(.init(walk: .init(
            approximate: w?.approximate == true || parts?.approximate == true, id: ask.id,
            line: w == nil ? nil : (parts?.coordinates ?? []).map(FollowWire.point), refused: refused,
            start: parts?.approxTo.map(Double.init)
        )), now: now)
        guard let take = reply?.take, var w, let parts else { return reply }
        walked[i] = take.walked.map(WalkedPiece.init)
        if !w.to.hasQuay, let old = trip.steps[i].walks.last?.to, old.hasQuay { w.to = old }
        (trip.steps[i].lines, trip.steps[i].walks, trip.steps[i].parts, trip.steps[i].routed) = (
            [parts.coordinates],
            [w],
            parts,
            true
        )
        (trip.steps[i].isStations, trip.steps[i].notice, trip.steps[i].stationExit, trip.steps[i].stationFromKm) = (
            false,
            nil,
            nil,
            0
        )
        relaid()
        return tell(now: now)
    }
    func walkedKm(_ i: Int) -> Double {
        (walked[i] ?? []).reduce(0) { $0 + $1.lengthKm }
    }

    // MARK: The other walks

    /// A walk routed again because a platform moved (nil: no answer, its straight line).
    mutating func rewalked(_ answers: [(step: Int, walk: Kante_V1_Walk?)], watch: inout WalkWatch, now: Double) {
        let answers = answers.filter { trip.steps.indices.contains($0.step) && trip.steps[$0.step].kind != .ride }
        for a in answers { watch.answered(a.step, a.walk, in: &trip, speed: options.paceMps) }
        relaid()
        if answers.contains(where: { $0.walk != nil }) || hasRideAhead(now: now) {
            trip.applyLiveTimes(at: track?.place, now: now)
        }
    }
    /// What the 3D station's model is asked for walk `i`, as it is now; nil: none is, or the walk is one from where they are.
    func stationAsk(_ i: Int, prefs: (_ day: String?) -> StationRouter.Prefs) -> StationAsk? {
        JourneyStations(trip, startIsChosen: startsElsewhere, destination: destination).ask(
            forStep: i,
            options: options.plan,
            prefs: prefs
        )
    }
    /// The stations' own ways for walks of the trip (`refineStep` of apps/web/src/app/routing.ts): found only after the start, or anew for a platform
    /// that has moved. A walk that is another one since it was asked for keeps what it has. Returns those that took theirs.
    @discardableResult
    mutating func took(
        _ ways: [(step: Int, ask: StationAsk, way: StationWay)],
        prefs: (_ day: String?) -> StationRouter.Prefs,
        watch: inout WalkWatch,
        now: Double
    ) -> Set<Int> {
        let still = ways.filter { stationAsk($0.step, prefs: prefs) == $0.ask }
        guard !still.isEmpty else { return [] }
        for w in still { trip.takeStationWay(w.way, for: w.step, speed: options.paceMps) }
        relaid()
        trip.applyLiveTimes(at: track?.place, now: now)
        for w in still { watch.took(w.step, in: trip) }
        return Set(still.map(\.step))
    }
    /// Walk `i` is still the one it was in `before`: an answer asked for then is for it.
    func isSameWalk(_ i: Int, as before: TripFollower) -> Bool {
        guard trip.steps.indices.contains(i), before.trip.steps.indices.contains(i) else { return false }
        let a = trip.steps[i], b = before.trip.steps[i]
        return (a.reroute == nil) == (b.reroute == nil) && a.isStations == b.isStations
            && a.lines.elementsEqual(b.lines) { $0.count == $1.count && zip($0, $1).allSatisfy { $0.isSame(as: $1) } }
    }
    /// The requests for the walks that a moved platform or a change of the times makes different.
    func walkRequests(_ due: [Int], now: Double) -> [(step: Int, request: Kante_V1_WalkRequest)] {
        due.compactMap { i in
            guard var r = trip.walkRequest(i, options: options.plan) else { return nil }
            if trip.steps[i].reroute != nil {
                r.time = UInt32(max(0, now))
                r.clearLimitS()
                if let limit = trackingView(now: now)?.marks[i].limitS { r.limitS = Float(limit) }
            }
            return (i, r)
        }
    }

    // MARK: Where they are

    /// Milliseconds since the last position.
    func fixAge(now: Double) -> Double {
        view?.fix.map { max(0, now * 1000 - $0.t) } ?? .infinity
    }
    /// There is a position to go by.
    func hasPosition(now: Double) -> Bool {
        trackingView(now: now)?.usable == true
    }
    /// Where they are on the trip by GPS, unless off its way.
    func activeTrack(now: Double) -> FollowWire.On? {
        trackingView(now: now)?.gps == true ? track : nil
    }
    /// The live times matter, and so does the position: from half an hour before the earlier of its planned and present start.
    func isLive(now: Double) -> Bool {
        trackingView(now: now)?.live == true
    }
    var liveFrom: Double? { trip.steps.compactMap(\.t0).first.map { min($0, Double(trip.journey.dep)) - T.liveS } }
    func isBoarded(_ t: FollowWire.On, now: Double) -> Bool {
        trackingView(now: now)?.boarded == true && track?.i == t.i
    }
    func timeProgress(now: Double) -> FollowWire.Timed? {
        trackingView(now: now)?.clock
    }
    func progress(now: Double) -> StepPlace? {
        trackingView(now: now)?.progress.map(StepPlace.init)
    }
    func share(now: Double) -> Double {
        trackingView(now: now)?.share ?? 0
    }

    // MARK: Rides

    func ride(_ i: Int) -> JourneyRide {
        trip.rides[trip.steps[i].ride!]
    }
    func step(ofRide n: Int) -> Int? {
        trip.steps.firstIndex { $0.kind == .ride && $0.ride == n }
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

    /// What is wrong with a ride for them: that it leaves out the stop where they got on is nothing to who is in it.
    func trouble(ofRide n: Int) -> RideTrouble? {
        trip.rides[n].trouble(aboard: riding.contains(n))
    }

    // MARK: For the camera

    /// Which way the trip goes where they are, and whether they ride; nil off the way and after arriving.
    func heading(now: Double) -> (onRide: Bool, bearing: Double?)? {
        guard let t = activeTrack(now: now), !t.arrived else { return nil }
        let bearing = t.isGuess ? nil : FollowCam.lineBearing(layout.steps[t.i].line, atKm: t.kmIn)
        return (trip.steps[t.i].kind == .ride && t.missed == nil && t.kmIn > 0, bearing)
    }

    /// Where the camera finds them; nil: nobody knows, or a ride goes on where no fix comes, and the map stays as it is.
    func here(now: Double) -> FollowCam.Here? {
        // (all of it is said by one answer: the camera asks between the fixes too, some times a second)
        guard let show = trackingView(now: now) else { return nil }
        var f = self
        (f.view, f.viewAt) = (show, now)
        return f.seen(now: now)
    }
    private func seen(now: Double) -> FollowCam.Here? {
        guard let p = view?.dot.map({ CLLocationCoordinate2D($0) }), (taken?.accuracy ?? .infinity) < T.usableAcc
        else { return nil }
        var here = FollowCam.Here(position: p)
        (here.fixAt, here.speed, here.accuracy) = (view?.fix?.t, taken?.speed, taken?.accuracy)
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
        let at = timeProgress(now: now) ?? .init(ended: false, i: 0, kmIn: 0)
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
        return (StepPlace(place), position)
    }
    /// A via may be behind them (the first, or the one after the first `been`): they are asked before a new plan leaves it out.
    func isViaDone(_ been: Int = 0, asking: TimelineWire.Asking = .init(), now: Double) -> Bool {
        guard let all = trip.via?.all, all.indices.contains(been), hasPosition(now: now), track != nil
        else { return false }
        let g = surePlace(now: now)
        return trip.visit(all[been].number, place: g.place, here: position, asking: asking, now: now)?.ask ?? false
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
        viewAt = nil
        let moved = trip.requay() != nil
        if moved { relaid() }
        if answer != nil || hasRideAhead(now: now) { trip.applyLiveTimes(
            at: track?.place,
            now: now
        ) }
        return moved
    }
    /// The ride's times follow the vehicle they are in (`JourneyTimeline.correct`).
    mutating func correct(isSeen: Bool, now: Double, by times: (String) -> [OwnRide.Times]) {
        // (else the trip's end would go on with the clock, see `hasRideAhead`)
        guard trip.correct(isSeen: isSeen, by: times) else { return }
        viewAt = nil
        trip.applyLiveTimes(at: track?.place, now: now)
    }
    /// They are on `t` in place of the vehicle planned for ride `n`: the ride goes by its times from here on.
    mutating func ride(_ n: Int, with t: Kante_V1_Trip, at: Double, now: Double) {
        guard trip.ride(n, with: t, at: Date(timeIntervalSince1970: at)) else { return }
        _ = trip.requay()
        relaid()
        trip.applyLiveTimes(at: track?.place, now: now)
    }
    /// A ride is ahead, or was until a moment ago. After that where they are moves the trip's end only by what is heard: else it would go on with the clock for
    /// who stayed behind, and the trip never be over.
    func hasRideAhead(now: Double) -> Bool {
        trip.rides.contains { ($0.to.live(arrival: true) ?? 0) > now - 120 }
    }
}
nonisolated extension FollowWire {
    static func point(_ p: CLLocationCoordinate2D) -> [Double] {
        [p.latitude, p.longitude]
    }
}
nonisolated extension CLLocationCoordinate2D {
    init(_ p: [Double]) {
        self.init(latitude: p[0], longitude: p[1])
    }
}
nonisolated extension StepPlace {
    init(_ p: FollowWire.Position) {
        self.init(i: p.i, kmIn: p.kmIn)
    }
}
nonisolated extension FollowWire.On {
    var place: StepPlace { StepPlace(i: i, kmIn: kmIn) }
    /// On a stretch where no way is mapped: nobody knows how far along it they are, `walkedKmIn` is what is surely behind them.
    var isGuess: Bool { walkedKmIn != nil }
}
nonisolated extension FollowWire.Fix {
    init(_ f: LiveFix) {
        self.init(
            acc: f.accuracy,
            course: f.course?.isFinite == true ? f.course : nil,
            ll: FollowWire.point(f.coordinate),
            speed: f.speed?.isFinite == true ? f.speed : nil,
            t: f.time
        )
    }
}
