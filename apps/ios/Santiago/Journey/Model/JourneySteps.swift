import CoreLocation
import Foundation

// The journey as steps (apps/web/src/app/journey-steps.ts): walks, changes, rides and the arrival, each with its times as the
// live data has them. Times are Unix seconds. Steps name a ride by its number among the journey's rides.

/// Where the traveller is on the trip: the step, and how many km into its line.
nonisolated struct StepPlace: Sendable, Equatable, Codable { var i: Int; var kmIn: Double }

nonisolated struct JourneyStep: Sendable {
    enum Kind: Sendable { case walk, change, ride, arrive }
    enum ViaWalk: Sendable { case to, from }
    /// A via this step is at: which (`JourneyVia.number`), and its place among the ride's stops, or the walk to or from it.
    struct ViaAt: Sendable, Equatable { var n: Int; var stop: Int?; var walk: ViaWalk? }
    struct Got: Sendable { var at: Double; var coordinate: CLLocationCoordinate2D }
    struct Reroute: Sendable { var eta: Double; var sPerM: Double }

    var kind: Kind
    var t0: Double?
    var t1: Double?
    /// The ride it is, or (a change, a walk) the one before it and the one it leads to.
    var ride: Int?
    var from: Int?
    var next: Int?
    /// The rides before and after it on the trip, none across the via's stay.
    var prevRide: Int?
    var nextRide: Int?

    /// The vias it is at, in a journey planned through several; nil with one, which is looked for (`spot`).
    var vias: [ViaAt]?

    // A walk or a change:
    var via: ViaWalk?
    /// Whole minutes as planned.
    var minutes = 0
    /// The walk's own time in seconds, and whether it is only estimated (a straight line).
    var walkS: Double?
    var estimated = false
    /// The duration is still the previous transfer's until the new walk has been measured.
    var awaitingPlatformWalk = false
    var toName = ""
    var isFinal = false
    var lines: [[CLLocationCoordinate2D]] = []
    /// The routed way, where there is one; `routed`: it is the engine's, not a line drawn for want of one.
    var parts: WalkParts?
    var routed = false
    /// Its way is not known: its line is a straight one. Nobody is guided along it, and nothing is said of floors or stairs on it.
    var isWayUnknown: Bool {
        isFoot && !routed && !isStations && (awaitingPlatformWalk || estimated || walks.contains(where: \.approximate))
    }
    /// Its time is not known either, but estimated by the distance. (That of a change is the timetable's, until one of its platforms moves.)
    var isGuess: Bool { isWayUnknown && (kind != .change || estimated && parts == nil) }
    /// Its way is the 3D station's own (StationWay.swift), and what is to be said about that: closed stairs, none without steps.
    var isStations = false
    /// The engine's walk on from the station's edge, and how far into the line the station begins (km): the way inside may become another one on the way.
    var stationExit: Kante_V1_Walk?, stationFromKm = 0.0
    var notice: String?
    /// The engine's walks it is made of, and the wait before the first.
    var walks: [Kante_V1_Walk] = []
    var waitS = 0.0
    /// Where a change gets off and on; where a walk's ride is boarded or left; where a walk ends.
    var off: CLLocationCoordinate2D?
    var on: CLLocationCoordinate2D?
    var end: CLLocationCoordinate2D?
    /// Walked from where the traveller is now (off the planned way).
    var reroute: Reroute?
    /// When and where the traveller was seen at its end; the last time seen on the way.
    var got: Got?
    var seen: Double?
    fileprivate var liveShift = 0.0

    // A ride:
    var path: [CLLocationCoordinate2D] = []
    /// The place of each stop in `path`.
    var stopAt: [Int] = []
    /// The path is the vehicle's way, not straight from stop to stop.
    var hasWay = false
    var depAt: PlatformPoint?
    var arrAt: PlatformPoint?

    // The arrival:
    var time: Double?

    var isFoot: Bool { kind == .walk || kind == .change }
    var footS: Double { walkS ?? Double(minutes * 60) }
    var footEnd: CLLocationCoordinate2D? { lines.last?.last }

    init(kind: Kind) {
        self.kind = kind
    }
}

/// The time to spare before a departure, and how it is said.
nonisolated struct Spare: Sendable, Equatable {
    enum Level: String, Decodable, Sendable {
        case ok, tight, missed
        init(_ l: Kante_V1_ChangeLevel) {
            self = l == .missed ? .missed : l == .tight ? .tight : .ok
        }
    }
    var seconds: Double
    var level: Level
    /// Less than the extra change time of Settings (minutes).
    var short: Bool
    var extraMin: Int
    var estimated: Bool
    var text: String
    var easy: Bool { level == .ok && !short && !estimated }

    private struct Limits: Encodable {
        var spareS: Int32?, tightOverS: Int32?, missedOverS: Int32?
        init(_ c: Kante_V1_SaidChange) {
            spareS = c.hasSpareS ? c.spareS : nil
            tightOverS = c.hasTightOverS ? c.tightOverS : nil
            missedOverS = c.hasMissedOverS ? c.missedOverS : nil
        }
    }
    private struct Measurement: Encodable {
        var roomS: Double, walkS: Double, stayS: Double, laterS: Double, seen: Bool, said: Limits?
    }
    struct Timing: Decodable { var spare: Double, level: Level, stands: Bool }
    static func measured(room: Double, walk: Double = 0, stay: Double = 0, later: Double = 0,
                         seen: Bool = true, said: Kante_V1_SaidChange? = nil) -> Timing
    {
        let measurement = Measurement(
            roomS: room,
            walkS: walk,
            stayS: stay,
            laterS: later,
            seen: seen,
            said: said.map(Limits.init)
        )
        return Rules.ask(.ways, ["change": measurement]) ?? Timing(spare: room - walk,
                                                                   level: said.map { Level($0.level) } ?? .tight,
                                                                   stands: said?.level != .missed)
    }

    /// - Parameters:
    ///   - isAsPlanned: the engine says that it can be made: with too little time by our own walk it is tight, not missed
    ///   - level: as the engine says it, where the walk is its own; nil: by the seconds
    init(_ s: Double, estimated: Bool, extraMin: Int, isAsPlanned: Bool = false, level: Level? = nil) {
        seconds = s
        // A negative spare alone says how much longer the walk takes, not that the ride has left.
        self.level = level ?? Self.measured(room: max(0, s), walk: max(0, -s), seen: !isAsPlanned).level
        self.extraMin = extraMin
        short = extraMin > 0 && s < Double(extraMin * 60)
        self.estimated = estimated
        text = s < 0 && isAsPlanned ? String(localized: "Tight connection")
            : !estimated ? String(localized: "\(SwissTime.exactDuration(Int(s.rounded()))) to spare")
            : s < 60 ? String(localized: "Less than a minute to spare") :
            String(localized: "About \(SwissTime.shortDuration(Int(s / 60) * 60)) to spare")
    }
}

/// A journey laid out as steps, kept up to date with the live times.
nonisolated struct JourneyTimeline: Sendable {
    private(set) var journey: Journey
    private(set) var rides: [JourneyRide]
    var steps: [JourneyStep] = []
    /// The first via, with those after it.
    var via: JourneyVia?
    /// The extra change time of Settings, minutes.
    var extraMin: Int
    var destination: String
    /// The rides seen rolling with the traveller on board, though still beside the platform (set while a trip is followed).
    var rolling: Set<Int> = []

    init(_ journey: Journey, destination: String, via: JourneyVia? = nil, extraMin: Int = 0) {
        self.journey = journey
        self.rides = journey.rides
        self.destination = destination
        // (left out this time: the trip does not go through it)
        self.via = journey.viaLeftOut ? nil : via
        self.extraMin = extraMin
        build()
        applyLiveTimes()
    }

    mutating func keepPrivate() {
        journey.fromPublicPlan = false
    }

    /// When to set out, or without a walk when the first ride leaves, as things are now.
    var start: Double {
        (steps.first?.kind == .walk ? steps[0].t0 : rides.first?.from.live(arrival: false)) ?? Double(journey.dep)
    }
    var end: Double { steps.last?.time ?? Double(journey.timetabledArrival) }

    // MARK: Building

    private struct Pending {
        var minutes = 0, start: Double?, walks: [Kante_V1_Walk] = [], lines: [[CLLocationCoordinate2D]] = [],
            from = false, waitS = 0.0
    }

    private func rideStep(_ n: Int) -> JourneyStep {
        var st = JourneyStep(kind: .ride)
        st.ride = n
        place(&st, rides[n])
        return st
    }

    private func place(_ st: inout JourneyStep, _ r: JourneyRide) {
        let stops = r.stops.map(\.quay.pos.coordinate)
        st.depAt = r.platform(at: 0)
        st.arrAt = r.platform(at: r.stops.count - 1)
        if let way = r.way() {
            st.path = [stops[0]] + way.path + [stops[stops.count - 1]]
            st.stopAt = way.stopAt.map { $0 + 1 }
            st.hasWay = true
        } else { (st.path, st.stopAt, st.hasWay) = (stops, Array(stops.indices), false) }
    }

    private static func sameStation(_ p: Kante_V1_WalkPoint,
                                    _ c: Kante_V1_StopCall) -> Bool
    {
        p.hasQuay && p.quay.stationID == c.quay.stationID
    }

    private mutating func build() {
        let rideSteps = rides.indices.map(rideStep), t0 = Double(journey.dep)
        var pending = Pending(), last: Int?, atVia = false, n = -1
        steps = []

        func walkStep(_ w: Pending, t0: Double) -> JourneyStep {
            var st = JourneyStep(kind: .walk)
            (st.minutes, st.lines, st.walks, st.waitS, st.t0, st.t1) = (
                w.minutes,
                w.lines,
                w.walks,
                w.waitS,
                t0,
                t0 + Double(w.minutes * 60)
            )
            st.via = w.from ? .from : nil
            st.end = w.lines.last?.last
            Self.setWalk(&st)
            if let leg = w.walks.last { st.t1 = t0 + Double(leg.durationS) }
            return st
        }
        func toVia() {
            var st = walkStep(
                pending,
                t0: pending.start ?? last.map { rides[$0].to.planned(arrival: true) ?? t0 } ?? t0
            )
            st.via = .to
            // (of several: named once it is known which)
            st.toName = (via?.more.isEmpty == false ? nil : via?.place.title) ?? pending.walks.last?.to
                .name ?? String(localized: "Via")
            st.from = last
            st.off = last.map { rideSteps[$0].arrAt!.coordinate }
            steps.append(st)
            pending = Pending()
            atVia = true
        }

        for (i, part) in journey.parts.enumerated() {
            if case .walk(let w) = part {
                if w.kind == .fromVia {
                    if !pending.walks.isEmpty { toVia() }
                    pending.from = true
                }
                if pending.walks.isEmpty { pending.waitS = Double(journey.waits[i] ?? 0) }
                pending.minutes += Int((Double(Journey.shownSeconds(w)) / 60).rounded())
                pending.start = pending.start ?? Double(w.dep)
                pending.walks.append(w)
                let a = last.flatMap { Self.sameStation(w.from, rides[$0].to) ? rideSteps[$0].arrAt!.coordinate : nil }
                let b = rides.indices.contains(n + 1) && Self.sameStation(w.to, rides[n + 1].from) ? rideSteps[n + 1]
                    .depAt!.coordinate : nil
                pending.lines.append([a ?? w.from.pos.coordinate, b ?? w.to.pos.coordinate])
                if w.kind == .toVia { toVia() }
                continue
            }
            n += 1
            let w = pending, here = rideSteps[n], ride = rides[n]
            pending = Pending()
            if last == nil || atVia || w.from {
                if w.minutes > 0 || w.from {
                    var st = walkStep(w, t0: w.start ?? t0)
                    (st.toName, st.next, st.on) = (ride.from.stopName, n, here.depAt!.coordinate)
                    steps.append(st)
                }
            } else if let p = last {
                let prev = rideSteps[p], off = prev.arrAt!, on = here.depAt!, there = rides[p].to.planned(arrival: true)
                var st = JourneyStep(kind: .change)
                (st.from, st.next, st.off, st.on, st.minutes, st.walks) = (
                    p,
                    n,
                    off.coordinate,
                    on.coordinate,
                    w.minutes,
                    w.walks
                )
                st.t0 = there
                st.t1 = w.minutes > 0 ? there.map { $0 + Double(w.minutes * 60) } : ride.from.planned(arrival: false)
                let differs = GuidanceMath.distance(off.coordinate, on.coordinate) > 15 || off.level != on.level
                st.lines = !w.lines.isEmpty ? w.lines : differs ? [[off.coordinate, on.coordinate]] : []
                Self.setWalk(&st)
                steps.append(st)
            }
            steps.append(here)
            (last, atVia) = (n, false)
        }
        let w = pending
        if w.minutes > 0 || last == nil || w.walks.last?.hasDoor == true || w.from || w.waitS > 0 {
            var st = walkStep(w, t0: w.start ?? last.flatMap { rides[$0].to.planned(arrival: true) } ?? t0)
            (st.toName, st.isFinal) = (destination, true)
            if !w.from { (st.from, st.off) = (last, last.map { rideSteps[$0].arrAt!.coordinate }) }
            steps.append(st)
        }
        var arrive = JourneyStep(kind: .arrive)
        (arrive.toName, arrive.time, arrive.from, arrive.end) = (
            destination,
            Double(journey.timetabledArrival),
            last,
            last.map { rideSteps[$0].arrAt!.coordinate }
        )
        steps.append(arrive)
        for i in steps.indices {
            steps[i].prevRide = steps[i].via == .from ? nil : steps[..<i].last { $0.kind == .ride }?.ride
            steps[i].nextRide = steps[i].via == .to ? nil : steps[(i + 1)...].first { $0.kind == .ride }?.ride
        }
        if let via, !via.more.isEmpty { place(via.all) }
    }

    /// Finds several vias one after the other: a place by its walks, a station by them or where the journey stops there.
    private mutating func place(_ vias: [JourneyVia]) {
        for i in steps.indices { steps[i].vias = [] }
        var from = 0, past = -1
        /// Whether step `i` is a walk to or from via `j`: none of them is nearer to that end.
        func isWalk(_ i: Int, _ j: Int) -> Bool {
            guard steps.indices.contains(i), let walk = steps[i].via,
                  let p = walk == .to ? steps[i].walks.last?.to : steps[i].walks.first?.from,
                  p.hasPos else { return false }
            let far = vias.map { GuidanceMath.distance(p.pos.coordinate, $0.place.coordinate) }
            return far.allSatisfy { far[j] <= $0 }
        }
        func stopOf(_ v: JourneyVia) -> (i: Int, stop: Int?)? {
            guard let id = v.place.station else { return nil }
            for i in steps.indices where i >= from {
                let st = steps[i]
                if st.kind == .change,
                   rides[st.from!].to.quay.stationID == id || rides[st.next!].from.quay.stationID == id
                   || st.walks.contains(where: { $0.to.hasQuay && $0.to.quay.stationID == id }) { return (i, nil) }
                guard st.kind == .ride else { continue }
                let stops = rides[st.ride!].stops
                guard let k = stops.indices.first(where: { (i > from || $0 > past) && stops[$0].quay.stationID == id })
                else { continue }
                // (only ridden past, with a stay to come; or the change after this ride has it)
                let isLast = k == stops.count - 1
                if v.stayS > 0 && k > 0 && !isLast || isLast && steps.indices.contains(i + 1) && steps[i + 1]
                    .kind == .change { continue }
                return (i, k)
            }
            return nil
        }
        for (j, v) in vias.enumerated() {
            let walk = steps.indices.first { $0 >= from && isWalk($0, j) }, stop = stopOf(v)
            // (a stop well before those walks: they are a later visit's)
            if let w = walk, stop.map({ $0.i >= w - 1 }) ?? true {
                steps[w].vias!.append(.init(n: v.number, walk: steps[w].via))
                (from, past) = (w + 1, -1)
                guard steps[w].via == .to else { continue }
                steps[w].toName = v.place.title
                guard steps.indices.contains(w + 1), steps[w + 1].via == .from, isWalk(w + 1, j) else { continue }
                steps[w + 1].vias!.append(.init(n: v.number, walk: .from))
                from = w + 2
            } else if let stop {
                steps[stop.i].vias!.append(.init(n: v.number, stop: stop.stop))
                (from, past) = (stop.i, stop.stop ?? -1)
            }
        }
    }

    /// The walk's time and way, as the engine has them for its last leg.
    private static func setWalk(_ st: inout JourneyStep) {
        guard let leg = st.walks.last else { return }
        st.walkS = Double(leg.durationS)
        let parts = WalkParts(leg)
        st.routed = !leg.approximate && parts != nil
        if st.routed, let parts { (st.lines, st.parts) = ([parts.coordinates], parts) }
        else if leg.approximate, st.lines.count == 1, var parts { parts.coordinates = st.lines[0]; st.parts = parts }
    }

    // MARK: Live times

    /// Writes a ride's trip into it (leg `n` of ride `ride`), asked for at `at`; `requay` and `applyLiveTimes` follow.
    mutating func apply(_ trip: Kante_V1_Trip, ride: Int, leg n: Int, at: Date) {
        guard rides.indices.contains(ride), rides[ride].live.indices.contains(n) else { return }
        rides[ride].live[n] = RideLive(trip: trip, at: at)
        for k in rides[ride].apply(trip, leg: n) { shiftVias(ride: ride, from: k) }
        sync(ride)
    }
    /// They are on `trip` in place of the vehicle planned for ride `n` (`JourneyRide.on`), asked for at `at`: the ride is that one's from here on, with its times
    /// and platforms, and it is asked for in place of the other. False where it is none for this ride. `requay` and `applyLiveTimes` follow.
    mutating func ride(_ n: Int, with trip: Kante_V1_Trip, at: Date) -> Bool {
        guard rides.indices.contains(n), let new = rides[n].on(trip), case let was = rides[n].legs[0],
              let k = journey.api.legs
                  .firstIndex(where: {
                      $0.rideLeg?.tripID == was.tripID && $0.rideLeg?.serviceDate == was.serviceDate && $0.rideLeg?.from
                          .seq == was.from.seq
                  }) else { return false }
        keepPrivate()
        rides[n] = new
        journey.api.legs[k].ride = new.legs[0]
        journey.unsay(leg: new.leg)
        apply(trip, ride: n, leg: 0, at: at)
        return true
    }
    /// A stop has come in at place `k` of a ride: the vias found at a stop after it (`place`) are one further on.
    private mutating func shiftVias(ride: Int, from k: Int) {
        for i in steps.indices where steps[i].kind == .ride && steps[i].ride == ride {
            for v in (steps[i].vias ?? [])
                .indices { if let s = steps[i].vias![v].stop, s >= k { steps[i].vias![v].stop = s + 1 } }
        }
    }
    mutating func noteFailure(ride: Int, leg n: Int) {
        guard rides.indices.contains(ride), rides[ride].live.indices.contains(n) else { return }
        rides[ride].live[n].fails += 1
        sync(ride)
    }
    /// Their trip is over, and there is nothing more to hear of it.
    mutating func noteOver(ride: Int, leg n: Int, at: Date) {
        rides[ride].live[n].at = at
        sync(ride)
    }
    /// What the engine says of the journey now.
    mutating func hear(_ said: Kante_V1_JourneySaid) {
        journey.hear(said)
        for (n, r) in journey.rides.enumerated() { rides[n].said = r.said }
    }
    /// The rides whose vehicle they are in go by its place: that knows better when it is where than what the engine heard last. Its own answers stay beside it
    /// (`RideLive.engine`). `applyLiveTimes` follows.
    /// - Parameter times: those of the trip `tripID|serviceDate`; none: what is known of it stays as it is
    /// - Returns: whether there were any
    @discardableResult
    mutating func correct(isSeen: Bool, by times: (String) -> [OwnRide.Times]) -> Bool {
        var own: [Kante_V1_Trip] = [], isCorrected = false
        for (i, r) in rides.enumerated() {
            for (n, l) in r.live.enumerated() {
                guard let told = l.told else { continue }
                let times = times("\(r.legs[n].tripID)|\(r.legs[n].serviceDate)")
                if !times.isEmpty {
                    isCorrected = true
                    apply(OwnPlan.corrected(told, by: times, isSeen: isSeen), ride: i, leg: n, at: l.at)
                    (rides[i].live[n].engine, rides[i].live[n].fails) = (told, l.fails)
                    sync(i)
                }
                if rides[i].live[n].engine != nil, let trip = rides[i].live[n].trip { own.append(trip) }
            }
        }
        guard !own.isEmpty, let said = Rules.said(journey.asked(), by: own) else { return isCorrected }
        journey.hearOwn(said)
        for (n, r) in journey.rides.enumerated() { rides[n].said = r.said }
        return isCorrected
    }
    /// A walk of the plan is another one (a station's own way, `takeStationWay`).
    mutating func setWalk(_ w: Kante_V1_Walk, part p: Int) {
        journey.setWalk(w, part: p)
    }
    private mutating func sync(_ n: Int) {
        let r = rides[n]; journey.updateRide(n) { $0 = r }
    }

    /// The steps' times by the rides' live ones.
    mutating func applyLiveTimes(at place: StepPlace? = nil, now: Double = AppClock.now.timeIntervalSince1970) {
        var end: Double?, there: Double?
        func minute(_ t: Double) -> Double {
            (t / 60).rounded() * 60
        }
        for i in steps.indices {
            var st = steps[i]
            // when a walk that starts at a ride's end can start
            func off(_ n: Int) -> Double? {
                let t = i > 0 && steps[i - 1].kind == .ride && steps[i - 1].ride == n ? there ?? rides[n].to
                    .live(arrival: true) : rides[n].to.live(arrival: true)
                // (or where a stay at the ride's last stop comes before the walk to the next via)
                let stay = st.waitS == 0 && st.via == .to && i > 0 && steps[i - 1].kind == .ride ? stayAtStop(
                    i - 1,
                    last: true
                ) : 0
                return t.map { $0 + st.waitS + stay }
            }
            switch st.kind {
            case .ride:
                st.t0 = rides[st.ride!].from.live(arrival: false)
                st.t1 = rides[st.ride!].to.live(arrival: true)
                end = st.t1
            case .change:
                st.t0 = rides[st.from!].to.live(arrival: true)
                st.t1 = st.reroute?
                    .eta ??
                    (st.minutes > 0 ? st.t0.map { $0 + Double(st.minutes * 60) } : rides[st.next!].from
                        .live(arrival: false))
            case .walk:
                if let r = st.reroute {
                    if st.isFinal || st.via == .to, let n = st.from { st.t0 = off(n) }
                    st.t1 = r.eta
                } else if st.via == .from, let there {
                    let free = there + walkStay(st)
                    if st.isFinal { (st.t0, st.t1) = (free, minute(free + st.footS)) } else {
                        let t1 = max(st.walks.last.map { Double($0.arr) } ?? st.t1 ?? 0, free + st.footS)
                        (st.t0, st.t1) = (t1 - st.footS, t1)
                    }
                } else if st.isFinal || st.via == .to, let n = st.from {
                    // (there later than the ride's times say, as the phone has seen it: that counts)
                    let isSeen = i > 0 && steps[i - 1].ride == n && there != rides[n].to.live(arrival: true),
                        said = journey.api.said
                    st.t0 = st.isFinal && !isSeen && rides[n].said != nil && said.hasFreeAt ? Double(said.freeAt) :
                        off(n)
                    st.t1 = st.t0.map { st.isFinal ? minute($0 + st.footS) : $0 + st.footS }
                } else if !st.isFinal, st.via == nil, let n = st.next, let t0 = st.t0, let t1 = st.t1 {
                    // moves as the engine says when to leave now (a delay known at the plan was planned for)
                    let shift = rides[n].said == nil ? 0 : Double(journey.api.said.leave) - Double(journey.api.dep),
                        by = shift - st.liveShift
                    (st.t0, st.t1, st.liveShift) = (t0 + by, t1 + by, shift)
                }
                if st.isFinal { end = st.t1 }
            case .arrive:
                if let end { st.time = end }
            }
            steps[i] = st
            there = endAt(i, place: place, now: now)
        }
    }

    /// When a step is over: when the traveller was seen at its end; not before now while they are still on it.
    func endAt(_ i: Int, place: StepPlace? = nil, now: Double = AppClock.now.timeIntervalSince1970) -> Double? {
        let st = steps[i]
        if let got = gotAt(st) { return got }
        guard let t1 = st.t1 else { return nil }
        let still = st.got != nil || (place.map { $0.i <= i } ?? false) ? now : st.seen
        return still.map { max(t1, $0) } ?? t1
    }
    /// When the traveller was seen at the step's end (the end it has now).
    func gotAt(_ st: JourneyStep) -> Double? {
        guard let g = st.got else { return nil }
        if st.kind == .ride { return g.at }
        return st.footEnd.map { GuidanceMath.distance(g.coordinate, $0) < 1 } == true ? g.at : nil
    }

    // MARK: Changes

    /// The seconds a change leaves for the walk between its rides (less the via's stay and the extra change time).
    func changeRoomS(_ i: Int) -> Double? {
        let st = steps[i]
        guard st.kind == .change, let dep = rides[st.next!].from.live(arrival: false),
              let arr = rides[st.from!].to.live(arrival: true) else { return nil }
        return max(0, dep - arr - Double(viaStay(at: i)) - Double(extraMin * 60))
    }

    /// The time to spare at a change, by the live times.
    func spare(at i: Int, place: StepPlace? = nil, now: Double = AppClock.now.timeIntervalSince1970) -> Spare? {
        let st = steps[i]
        guard st.kind == .change, let dep = rides[st.next!].from.live(arrival: false),
              let live = rides[st.from!].to.live(arrival: true) else { return nil }
        let stay = Double(viaStay(at: i))
        let before = stay > 0 ? steps[..<i].lastIndex { $0.kind == .ride && $0.ride == st.prevRide } : nil
        let arr = before.flatMap { endAt($0, place: place, now: now) } ?? live
        // (the stay is after the walk where the via is the stop you change to)
        let after = stay > 0 && !isOnGettingOff(st, vias(at: st).last),
            end = after ? endAt(i, place: place, now: now) : nil
        let there = end.map { walkedTo(st, off: arr, end: min($0, st.got?.at ?? .infinity)) }
        let s: Double, isByTimes = st.reroute == nil && (!after || (end == st.t1 && there == end))
        let said = journey.saidChange(to: st.next!), laterS = arr - live
        // (the walk is the engine's own: so is all there is to say)
        let planned = isByTimes && st.walkS == journey.engineWalkS(before: st.next!)
        if let said, said.hasSpareS, planned, laterS == 0 {
            let seconds = said.hasStationWalk ? said.stationWalk.spareS : said.spareS
            return Spare(Double(seconds), estimated: st.estimated || st.awaitingPlatformWalk, extraMin: extraMin,
                         isAsPlanned: said.level != .missed, level: .init(said.level))
        }
        if isByTimes { s = dep - arr - stay - st.footS }
        else if after, let there, let end { s = dep - max(there + stay - stayBefore(st), end) }
        else if let r = st.reroute { s = dep - r.eta - max(0, arr + stay - now) } else { return nil }
        // (from where the traveller is, on another way or late at the via or on the way to it, too little time is too little)
        let isLate = end.flatMap { e in st.t1.map { e > $0 } } ?? false,
            isSeen = st.reroute != nil || (!isByTimes && (st.got != nil || isLate))
        let room = dep - arr - stay
        let walk: Double
        if planned, let said, said.hasStationWalk { walk = Double(said.stationWalk.durationS) }
        else { walk = isByTimes ? st.footS : room - s }
        let timing = Spare.measured(room: room, walk: walk,
                                    stay: stay, later: laterS, seen: isSeen, said: said)
        return Spare(
            timing.spare,
            estimated: st.estimated || st.awaitingPlatformWalk,
            extraMin: extraMin,
            isAsPlanned: timing.stands,
            level: timing.level
        )
    }

    // MARK: The vias

    /// Where a via is: a walk to or from it, the change at its station, or a stop of a ride (`stop`: its place among the ride's stops).
    struct ViaSpot: Equatable, Sendable { var i: Int; var stop: Int?; var walk: JourneyStep.ViaWalk? }

    private static func isAt(_ c: Kante_V1_StopCall,
                             _ station: String) -> Bool
    {
        c.quay.stationID == station && !c.skipped
    }
    private func isChange(_ st: JourneyStep, at station: String) -> Bool {
        st.kind == .change && (Self.isAt(rides[st.from!].to, station) || Self.isAt(rides[st.next!].from, station)
            || st.walks.contains { $0.to.hasQuay && $0.to.quay.stationID == station })
    }
    /// The vias at a step; with one via: that one, wherever it is.
    func vias(at st: JourneyStep) -> [JourneyVia] {
        guard let via else { return [] }
        return st.vias?.compactMap { via.numbered($0.n) } ?? [via]
    }
    /// The vias, and the walks to them, with every name through `named`.
    mutating func nameVias(_ named: (JourneyEnd) -> JourneyEnd) {
        guard let new = via?.renamed(named), new != via else { return }
        via = new
        for i in steps.indices
            where steps[i].via == .to { if let v = vias(at: steps[i]).last { steps[i].toName = v.place.title } }
    }
    /// The stay is where you get off, before the walk of the change.
    func isOnGettingOff(_ st: JourneyStep,
                        _ via: JourneyVia?) -> Bool
    {
        rides[st.from!].to.quay.stationID == via?.place.kanteID || st.minutes == 0
    }

    /// The seconds the vias' stays take of a change (0 at any other).
    func viaStay(at i: Int) -> Int {
        vias(at: steps[i]).reduce(0) { sum, v in
            guard let id = v.place.kanteID, !id.isEmpty, isChange(steps[i], at: id) else { return sum }
            return sum + v.stayS
        }
    }
    /// The part of it where you get off, before the walk to another via at this change.
    private func stayBefore(_ st: JourneyStep) -> Double {
        guard st.vias != nil else { return 0 }
        return vias(at: st)
            .reduce(0) { $0 + ($1.place.kanteID?.isEmpty == false && isOnGettingOff(st, $1) ? Double($1.stayS) : 0) }
    }
    /// When they are at the via this change walks to: at its `end`, but not before the stay where they got off (at `off`) and the walk.
    private func walkedTo(_ st: JourneyStep, off: Double, end: Double) -> Double {
        let stay = stayBefore(st)
        return stay > 0 && st.got == nil ? max(end, off + stay + st.footS) : end
    }
    /// The stay at the first or the last stop of ride step `i`, in a journey through several vias.
    private func stayAtStop(_ i: Int, last: Bool) -> Double {
        guard let at = steps[i].vias, let via else { return 0 }
        let k = last ? rides[steps[i].ride!].stops.count - 1 : 0
        return at.reduce(0) { $0 + ($1.stop == k ? Double(via.numbered($1.n)?.stayS ?? 0) : 0) }
    }
    /// The stay before a walk on from a via, or after one there.
    func walkStay(_ st: JourneyStep) -> Double {
        Double(vias(at: st).first?.stayS ?? 0)
    }

    /// Where the first via is.
    var viaSpot: ViaSpot? { via.flatMap { spot($0.number) } }

    /// Where the via of number `n` is; nil where the journey does not go through it (any more).
    func spot(_ n: Int) -> ViaSpot? {
        guard let via = via?.numbered(n) else { return nil }
        if steps.first?.vias != nil {
            for (i, st) in steps.enumerated() {
                guard let at = st.vias?.first(where: { $0.n == n }) else { continue }
                // (left out by the live data)
                if at.walk == nil, let id = via.place.kanteID,
                   !(st.kind == .change ? isChange(st, at: id) : at.stop
                       .map { rides[st.ride!].stops.indices.contains($0) && Self.isAt(
                           rides[st.ride!].stops[$0],
                           id
                       ) } ?? false) { return nil }
                return ViaSpot(i: i, stop: at.stop, walk: at.walk)
            }
            return nil
        }
        if let i = steps.firstIndex(where: { $0.via == .to }) { return ViaSpot(i: i, walk: .to) }
        if let i = steps.firstIndex(where: { $0.via == .from }) { return ViaSpot(i: i, walk: .from) }
        guard let station = via.place.station else { return nil }
        if let i = steps.firstIndex(where: { isChange($0, at: station) }) { return ViaSpot(i: i) }
        for (i, st) in steps.enumerated() where st.kind == .ride {
            if let k = rides[st.ride!].stops.firstIndex(where: { Self.isAt($0, station) }) { return ViaSpot(
                i: i,
                stop: k
            ) }
        }
        return nil
    }

    /// Where a via stands among the lines: after or before step `i`; `seated`: the ride goes through it, and you stay on.
    struct ViaMark: Sendable { var via: JourneyVia; var i: Int; var seated: Bool; var after: Bool }
    var viaMarks: [ViaMark] {
        (via?.all ?? []).compactMap { via in
            guard let v = spot(via.number) else { return nil }
            let ride = steps[v.i].ride.map { rides[$0] },
                seated = ride != nil && v.stop! > 0 && v.stop! < ride!.stops.count - 1
            return ViaMark(
                via: via,
                i: v.i,
                seated: seated,
                after: seated || v.walk == .to || (ride != nil && v.stop != 0)
            )
        }
    }

    /// When the traveller gets to a via (the first, or the one of number `n`), and the step that brings them there (`ends`: with its end).
    func viaArrival(_ n: Int? = nil, place: StepPlace? = nil,
                    now: Double = AppClock.now.timeIntervalSince1970) -> (i: Int, t: Double, ends: Bool)?
    {
        guard let via = via.flatMap({ $0.numbered(n ?? $0.number) }), let v = spot(via.number) else { return nil }
        let st = steps[v.i], stay = Double(via.stayS), prev = v.i > 0 ? v.i - 1 : nil
        func end(_ i: Int) -> Double? {
            steps[i].got?.at ?? endAt(i, place: place, now: now)
        }
        func out(_ i: Int, _ t: Double?,
                 _ ends: Bool = true) -> (i: Int, t: Double, ends: Bool)?
        {
            t.map { (i, $0, ends) }
        }
        switch (v.walk, st.kind) {
        case (.to, _): return out(v.i, end(v.i))
        case (.from, _): return prev.map { out($0, end($0)) } ?? out(v.i, st.t0.map { $0 - stay }, false)
        case (nil, .change):
            let off = prev.flatMap(end) ?? st.t0
            if isOnGettingOff(st, via) { return out(v.i, off, false) }
            return out(v.i, end(v.i).map { on in off.map { walkedTo(st, off: $0, end: on) } ?? on })
        case (nil, .ride):
            if v.stop == rides[st.ride!].stops.count - 1 { return out(v.i, end(v.i)) }
            if v.stop != 0 { return nil }
            if let prev, steps[prev].kind == .walk { return out(prev, end(prev)) }
            return v.i == 0 ? out(v.i, st.t0.map { $0 - stay }, false) : nil
        default: return nil
        }
    }

    /// The ride caught after the via, from its walk `i`.
    func viaOnward(_ i: Int) -> Int? {
        let st = steps[i]
        guard st.kind == .walk else { return nil }
        if st.via == .from { return st.nextRide }
        return st.via == .to && steps.indices.contains(i + 1) && steps[i + 1].kind == .ride ? steps[i + 1].ride : nil
    }

    /// The time to spare for the ride after the via's stay.
    func viaSpare(at i: Int, place: StepPlace? = nil, now: Double = AppClock.now.timeIntervalSince1970) -> Spare? {
        guard let r = viaOnward(i), let dep = rides[r].from.live(arrival: false) else { return nil }
        let st = steps[i], stay = walkStay(st), more = steps.firstIndex { $0.ride == r }.map { stayAtStop(
            $0,
            last: false
        ) } ?? 0
        guard let ref = st
            .via == .to ? endAt(i, place: place, now: now) : i > 0 ? endAt(i - 1, place: place, now: now) : nil
        else { return nil }
        let at = st.via == .to ? ref + stay : st.reroute.map { $0.eta + max(0, ref + stay - now) } ?? ref + stay + st
            .footS
        // (with a stay at the stop walked to, where that is the next via)
        return Spare(dep - at - more, estimated: st.estimated, extraMin: extraMin)
    }

    // MARK: A moved platform

    /// Puts the steps to where the rides now stop: a ride whose platform moved has new ends, and the walk to or from it
    /// is a straight line until it is routed again. Returns the walks to route again; nil when nothing moved.
    mutating func requay() -> [Int]? {
        var rewalk: [Int: (CLLocationCoordinate2D, CLLocationCoordinate2D)] = [:], moved = false
        var renamed = Set<Int>()
        func samePoint(_ i: Int) {
            guard steps.indices.contains(i), steps[i].kind == .change, steps[i].reroute == nil, rewalk[i] == nil,
                  let a = steps[i].off, let b = steps[i].on else { return }
            rewalk[i] = (a, b)
        }
        for i in steps.indices where steps[i].kind == .ride {
            let n = steps[i].ride!, r = rides[n], wasDep = steps[i].depAt!, wasArr = steps[i].arrAt!,
                old = steps[i].path, stops = steps[i].stopAt.count
            let d = r.platform(at: 0), a = r.platform(at: r.stops.count - 1)
            let sameD = d.coordinate.isSame(as: wasDep.coordinate), sameA = a.coordinate.isSame(as: wasArr.coordinate)
            place(&steps[i], r)
            if stops != steps[i].stopAt.count || old.count != steps[i].path.count || zip(old, steps[i].path)
                .contains(where: { !$0.isSame(as: $1) }) { moved = true }
            let departure = d.endpoint.revision(from: wasDep.endpoint)
            let arrival = a.endpoint.revision(from: wasArr.endpoint)
            if sameD, sameA, departure == .same, arrival == .same { continue }
            if departure == .platform { renamed.insert(i - 1) }
            if arrival == .platform { renamed.insert(i + 1) }
            moved = true
            if sameD, departure != .same { samePoint(i - 1) }
            if sameA, arrival != .same { samePoint(i + 1) }
            if !sameD, i > 0, steps[i - 1].isFoot {
                let from = steps[i - 1].kind == .change && steps[i - 1].reroute == nil ? steps[i - 1].off : steps[i - 1]
                    .lines.first?.first
                steps[i - 1].on = d.coordinate
                if let from { rewalk[i - 1] = (rewalk[i - 1]?.0 ?? from, d.coordinate) }
            }
            if !sameA {
                let last = steps.count - 1
                if steps[last].from == n { steps[last].end = a.coordinate }
                if i + 1 < steps.count, steps[i + 1].isFoot {
                    let to = steps[i + 1].kind == .change ? steps[i + 1].on : steps[i + 1].end ?? steps[i + 1].footEnd
                    steps[i + 1].off = a.coordinate
                    if let to, steps[i + 1].reroute == nil { rewalk[i + 1] = (a.coordinate, rewalk[i + 1]?.1 ?? to) }
                }
            }
        }
        for (i, (a, b)) in rewalk {
            let before = i > 0 ? steps[i - 1].arrAt?.level ?? 0 : 0,
                after = i + 1 < steps.count ? steps[i + 1].depAt?.level ?? 0 : 0
            let none = a.isSame(as: b) && before == after
            steps[i].lines = none ? [] : [[a, b]]
            steps[i].parts = nil
            steps[i].stationExit = nil
            steps[i].stationFromKm = 0
            steps[i].awaitingPlatformWalk = !none && steps[i].kind == .change &&
                (renamed.contains(i) || steps[i].awaitingPlatformWalk)
            (steps[i].routed, steps[i].isStations, steps[i].notice) = (false, false, nil)
            if none { (steps[i].walkS, steps[i].estimated, steps[i].minutes) = (0, false, 0) }
        }
        return moved ? rewalk.keys.filter { !steps[$0].lines.isEmpty }.sorted() : nil
    }

    /// A way is a third longer than its straight line.
    private static let straightFactor = 1.35
    /// Where the engine had no way either it takes so much longer than that, and to or from a stop so many seconds more (its GUESSED and ACCESS_BUFFER_S).
    private static let carefulFactor = 1.25, stopS = 30.0

    /// How far a walk is whose way is not known, by what its time was estimated from: the engine's distance, or since its platform moved its straight line's.
    func estimatedMetres(_ i: Int) -> Int? {
        let st = steps[i]
        guard st.isWayUnknown else { return nil }
        if st.awaitingPlatformWalk && !st.estimated { return nil }
        if !st.estimated { return st.walks.reduce(0) { $0 + Int($1.distanceM) } }
        guard let a = st.lines.first?.first, let b = st.lines.last?.last else { return nil }
        return Int((GuidanceMath.distance(a, b) * Self.straightFactor).rounded())
    }

    /// A walk routed again (`leg`), or where there is no way its straight line, timed at `speed` m/s.
    mutating func rewalked(_ i: Int, _ leg: Kante_V1_Walk?, speed: Double) {
        guard steps.indices.contains(i), steps[i].isFoot, let line = steps[i].lines.first, let a = line.first,
              let b = steps[i].lines.last?.last else { return }
        (steps[i].isStations, steps[i].notice, steps[i].stationExit, steps[i].stationFromKm) = (false, nil, nil, 0)
        if let leg, let parts = WalkParts(leg) {
            (steps[i].lines, steps[i].parts, steps[i].routed, steps[i].estimated) = (
                [parts.coordinates],
                parts,
                !leg.approximate,
                leg.approximate
            )
            if !leg.approximate { steps[i].awaitingPlatformWalk = false }
            steps[i].walkS = Double(leg.durationS)
            steps[i].minutes = Int((Double(Journey.shownSeconds(leg)) / 60).rounded())
        } else {
            (steps[i].parts, steps[i].routed, steps[i].estimated) = (nil, false, true)
            let metres = GuidanceMath.distance(a, b) * Self.straightFactor,
                isCareful = steps[i].walks.contains(where: \.approximate),
                atStop = isCareful && steps[i].kind == .walk && (steps[i].prevRide != nil || steps[i].nextRide != nil),
                s = metres * (isCareful ? Self.carefulFactor : 1) / max(0.1, speed) + (atStop ? Self.stopS : 0)
            (steps[i].walkS, steps[i].minutes) = (s, Int(((metres >= 10 ? max(30, s) : s) / 60).rounded()))
        }
        // (you still have to be there when you had to: a longer walk starts earlier)
        if steps[i].kind == .walk, !steps[i].isFinal, let t1 = steps[i].t1 { steps[i].t0 = t1 - steps[i].footS }
    }
}

nonisolated extension Kante_V1_StopCall {
    /// The time as timetabled (else expected), and as it is now.
    func planned(arrival: Bool) -> Double? {
        (arrival ? timetabledArr ?? expectedArr : timetabledDep ?? expectedDep)
            .map(Double.init)
    }
    func live(arrival: Bool) -> Double? {
        (arrival ? expectedArr : expectedDep).map(Double.init)
    }
    /// Whether the live data has a time for it beside the timetable's.
    func hasForecast(arrival: Bool) -> Bool {
        live && (arrival ? hasArr && hasAimedArr : hasDep && hasAimedDep)
    }
}
