import CoreLocation
import Foundation

// The journey as steps (apps/web/src/app/journey-steps.ts): walks, changes, rides and the arrival, each with its times as the
// live data has them. Times are Unix seconds. Steps name a ride by its number among the journey's rides.

/// Where the traveller is on the trip: the step, and how many km into its line.
nonisolated struct StepPlace: Sendable, Equatable, Codable { var i: Int; var kmIn: Double }

nonisolated struct JourneyStep: Sendable {
    typealias Kind = TimelineWire.Kind
    typealias ViaWalk = TimelineWire.Side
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

    private var viaInputs: [TimelineWire.Via] {
        (via?.all ?? []).map { v in
            .init(point: .init(lat: v.place.coordinate.latitude, lon: v.place.coordinate.longitude),
                  station: v.place.kanteID ?? "", stayS: Double(v.stayS))
        }
    }

    private mutating func build() {
        let rideSteps = rides.indices.map(rideStep)
        let parts = journey.parts.enumerated().map { i, part in
            var walk = part.walk?.timelineFoot
            walk?.waitS = Double(journey.waits[i] ?? 0)
            return TimelineWire.Section(stops: part.ride?.stops.map(\.timelineStation) ?? [], walk: walk)
        }
        let layout = TimelineWire.layout(.init(parts: parts, vias: viaInputs)) ?? []
        steps = layout.map { row in
            var st = row.ride.map { rideSteps[$0] } ?? JourneyStep(kind: row.kind)
            (st.prevRide, st.nextRide, st.from, st.next) = (row.prevRide, row.nextRide, row.from, row.next)
            if via?.more.isEmpty == false {
                st.vias = row.vias.map { .init(n: $0.n, stop: $0.stop, walk: $0.walk) }
            }
            if st.kind == .ride { return st }
            let off = row.from.map { rideSteps[$0].arrAt! }, on = row.next.map { rideSteps[$0].depAt! }
            if st.kind == .arrive {
                (st.toName, st.time, st.end) = (destination, Double(journey.timetabledArrival), off?.coordinate)
                return st
            }
            (st.via, st.minutes, st.isFinal) = (row.via, row.minutes, row.finalWalk)
            (st.off, st.on) = (off?.coordinate, on?.coordinate)
            st.walks = row.walks.compactMap { journey.parts[$0].walk }
            st.waitS = Double(row.walks.first.flatMap { journey.waits[$0] } ?? 0)
            st.lines = st.walks.map { w in
                let a = row.prevRide
                    .flatMap { Self.sameStation(w.from, rides[$0].to) ? rideSteps[$0].arrAt?.coordinate : nil }
                let b = row.nextRide
                    .flatMap { Self.sameStation(w.to, rides[$0].from) ? rideSteps[$0].depAt?.coordinate : nil }
                return [a ?? w.from.pos.coordinate, b ?? w.to.pos.coordinate]
            }
            if st.kind == .walk {
                st.t0 = Double(st.walks.first?.dep ?? journey.dep)
                st.t1 = st.t0! + Double(st.walks.last?.durationS ?? 0)
                st.end = st.lines.last?.last
                if row.via == .to {
                    st.toName = vias(at: st).last?.place.title ?? st.walks.last?.to.name ?? String(localized: "Via")
                } else { st.toName = row.next.map { rides[$0].from.stopName } ?? destination }
            } else if st.lines.isEmpty, let off, let on,
                      GuidanceMath.distance(off.coordinate, on.coordinate) > 15 || off.level != on.level
            {
                st.lines = [[off.coordinate, on.coordinate]]
            }
            Self.setWalk(&st)
            return st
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

    private func frame(_ st: JourneyStep) -> TimelineWire.Frame {
        let ride = st.ride.map { rides[$0] }
        let from = st.from.map { rides[$0] }, next = st.next.map { rides[$0] }
        let said = journey.api.said
        var f = TimelineWire.Frame(kind: st.kind)
        f.anchors = st.vias?.map { .init(n: $0.n, stop: $0.stop, walk: $0.walk) }
        f.arrival = (ride ?? from)?.to.live(arrival: true)
        f.departure = (ride ?? next)?.from.live(arrival: false)
        f.eta = st.reroute?.eta
        f.finalWalk = st.isFinal
        f.freeAt = from?.said != nil && said.hasFreeAt ? Double(said.freeAt) : nil
        (f.got, f.moved, f.seen) = (st.got?.at, st.got != nil && gotAt(st) == nil, st.seen)
        (f.off, f.on) = (from?.to.timelineStation, next?.from.timelineStation)
        f.plannedEnd = st.walks.last.map { Double($0.arr) }
        f.previousShift = st.liveShift
        f.shift = next?.said == nil ? 0 : Double(said.leave) - Double(journey.api.dep)
        f.stations = st.walks.map(\.to.quay.stationID)
        f.stops = ride?.stops.map(\.timelineStation) ?? []
        (f.t0, f.t1, f.via) = (st.t0, st.t1 ?? st.time, st.via)
        (f.minutes, f.waitS, f.walkS) = (st.minutes, st.waitS, st.walkS)
        return f
    }

    private func times(_ place: StepPlace?, _ now: Double) -> [TimelineWire.Time] {
        TimelineWire.retime(.init(now: now, place: place?.i, steps: steps.map(frame), vias: viaInputs)) ?? []
    }

    mutating func applyLiveTimes(at place: StepPlace? = nil, now: Double = AppClock.now.timeIntervalSince1970) {
        for (i, time) in times(place, now).enumerated() {
            if steps[i].kind == .arrive { steps[i].time = time.t1 }
            else {
                steps[i].t0 = time.t0
                steps[i].t1 = time.t1
                steps[i].liveShift = time.shift
            }
        }
    }

    /// When a step is over: when the traveller was seen at its end; not before now while they are still on it.
    func endAt(_ i: Int, place: StepPlace? = nil, now: Double = AppClock.now.timeIntervalSince1970) -> Double? {
        let st = steps[i]
        return TimelineWire.observed(.init(got: st.got?.at, moved: st.got != nil && gotAt(st) == nil,
                                           now: now, place: place?.i, seen: st.seen, step: i, t1: st.t1))
    }
    /// When the traveller was seen at the step's end (the end it has now).
    func gotAt(_ st: JourneyStep) -> Double? {
        guard let g = st.got else { return nil }
        if st.kind == .ride { return g.at }
        return st.footEnd.map { GuidanceMath.distance(g.coordinate, $0) < 1 } == true ? g.at : nil
    }

    // MARK: Changes

    private func connection(_ i: Int, place: StepPlace? = nil,
                            now: Double = AppClock.now.timeIntervalSince1970) -> TimelineWire.Margin?
    {
        let st = steps[i]
        guard st.kind == .change, let next = st.next else { return nil }
        let said = journey.saidChange(to: next).map { c in
            TimelineWire.Assessment(level: c.level.rawValue,
                                    missedOverS: c.hasMissedOverS ? Double(c.missedOverS) : nil,
                                    spareS: c.hasSpareS ? Double(c.spareS) : nil,
                                    stationSpare: c.hasStationWalk ? Double(c.stationWalk.spareS) : nil,
                                    stationWalk: c.hasStationWalk ? Double(c.stationWalk.durationS) : nil,
                                    tightOverS: c.hasTightOverS ? Double(c.tightOverS) : nil)
        }
        return TimelineWire.connection(.init(
            end: endAt(i, place: place, now: now), engineS: journey.engineWalkS(before: next),
            extraS: Double(extraMin * 60), now: now,
            previousEnd: i > 0 ? endAt(i - 1, place: place, now: now) : nil,
            said: said, step: frame(st), vias: viaInputs
        ))
    }

    func changeRoomS(_ i: Int) -> Double? {
        connection(i)?.room
    }
    func viaStay(at i: Int) -> Int {
        Int(connection(i)?.stayS ?? 0)
    }

    func spare(at i: Int, place: StepPlace? = nil, now: Double = AppClock.now.timeIntervalSince1970) -> Spare? {
        guard let t = connection(i, place: place, now: now), let s = t.spare else { return nil }
        return Spare(s, estimated: steps[i].estimated || steps[i].awaitingPlatformWalk, extraMin: extraMin,
                     isAsPlanned: t.stands, level: Spare.Level(rawValue: t.level))
    }

    // MARK: The vias

    /// Where a via is: a walk to or from it, the change at its station, or a stop of a ride (`stop`: its place among the ride's stops).
    struct ViaSpot: Equatable, Sendable { var i: Int; var stop: Int?; var walk: JourneyStep.ViaWalk? }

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
    /// The stay before a walk on from a via, or after one there.
    func walkStay(_ st: JourneyStep) -> Double {
        Double(vias(at: st).first?.stayS ?? 0)
    }

    /// Where the first via is.
    var viaSpot: ViaSpot? { via.flatMap { spot($0.number) } }

    /// A via and where the journey goes through it, if it does.
    struct ViaVisit: Sendable { var via: JourneyVia; var spot: TimelineWire.Spot? }
    func viaVisits(origin: String? = nil, now: Double) -> [ViaVisit] {
        (via?.all ?? []).map { .init(via: $0, spot: visit($0.number, origin: origin, now: now)) }
    }

    /// `origin`: what the start is called, where it may be the via itself.
    func visit(_ n: Int, place: StepPlace? = nil, here: CLLocationCoordinate2D? = nil, origin: String? = nil,
               now: Double = AppClock.now.timeIntervalSince1970) -> TimelineWire.Spot?
    {
        guard let v = via?.numbered(n) else { return nil }
        var frames = steps.map(frame)
        for (i, st) in steps.enumerated() {
            guard let ride = st.ride.map({ rides[$0] }) else { continue }
            func end(_ c: Kante_V1_StopCall) -> TimelineWire.End? {
                c.quay.hasPos ? JourneyEnd(c).timelineEnd : .init(id: c.quay.stationID, title: c.stopName)
            }
            (frames[i].board, frames[i].alight) = (end(ride.from), end(ride.to))
        }
        var moving = false
        if let p = place, steps.indices.contains(p.i) {
            if steps[p.i].kind == .ride {
                frames[p.i].stopKm = stopKms(p.i)
                moving = movedOff(p.i, kmIn: p.kmIn)
            }
            for i in steps.indices {
                frames[i].point = steps[i].got.map { .init(lat: $0.coordinate.latitude, lon: $0.coordinate.longitude) }
            }
        }
        return TimelineWire.locate(.init(
            about: v.place.timelineEnd, destination: destination, here: here.map { .init(
                lat: $0.latitude,
                lon: $0.longitude
            ) },
            kmIn: place.map { $0.kmIn.isFinite ? $0.kmIn : Double.greatestFiniteMagnitude } ?? 0,
            movedOff: moving, n: n, now: now, origin: origin, place: place?.i, station: v.place.kanteID ?? "",
            stayS: Double(v.stayS), steps: frames, vias: viaInputs
        ))
    }

    func spot(_ n: Int) -> ViaSpot? {
        visit(n).map { .init(i: $0.i, stop: $0.stop, walk: $0.walk) }
    }

    struct ViaMark: Sendable { var via: JourneyVia; var i: Int; var seated: Bool; var after: Bool }
    var viaMarks: [ViaMark] {
        (via?.all ?? []).compactMap { v in
            visit(v.number).map { ViaMark(via: v, i: $0.i, seated: $0.seated, after: $0.after) }
        }
    }

    func viaArrival(_ n: Int? = nil, place: StepPlace? = nil,
                    now: Double = AppClock.now.timeIntervalSince1970) -> (i: Int, t: Double, ends: Bool)?
    {
        guard let n = n ?? via?.number, let v = visit(n, place: place, now: now), let at = v.arrival else { return nil }
        return (v.step, at, v.ends)
    }

    func viaOnward(_ i: Int) -> Int? {
        let times = times(nil, 0)
        guard times.indices.contains(i), let next = times[i].onward else { return nil }
        return steps[next].ride
    }

    func viaSpare(at i: Int, place: StepPlace? = nil, now: Double = AppClock.now.timeIntervalSince1970) -> Spare? {
        let times = times(place, now)
        guard times.indices.contains(i), let s = times[i].viaSpare else { return nil }
        return Spare(s, estimated: steps[i].estimated, extraMin: extraMin)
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
