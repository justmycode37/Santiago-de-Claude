import CoreLocation
import Foundation
import SwiftProtobuf

// The journey as steps: walks, changes, rides and the arrival, as the shared rules lay them out by what is known now
// (docs/shared-logic.md#following-live). Times are Unix seconds. Steps name a ride by its number among the journey's rides.

/// Where the traveller is on the trip: the step, and how many km into its line.
nonisolated struct StepPlace: Sendable, Equatable, Codable { var i: Int; var kmIn: Double }

@dynamicMemberLookup
nonisolated struct JourneyStep: Sendable {
    typealias ViaWalk = FollowWire.Side

    /// All that the rules say of it. What follows are the same things as the app shows them.
    fileprivate(set) var laid: FollowWire.Stage
    subscript<V>(dynamicMember of: KeyPath<FollowWire.Stage, V>) -> V {
        laid[keyPath: of]
    }

    /// All of its line, and how many points of that are behind the traveller, from before they went on by another way.
    fileprivate(set) var line: [CLLocationCoordinate2D] = []
    fileprivate(set) var behind = 0

    // A walk or a change:
    fileprivate(set) var toName = ""
    /// Its ways, without what is behind them, and what the engine or the station says of the last one.
    fileprivate(set) var lines: [[CLLocationCoordinate2D]] = []
    fileprivate(set) var parts: WalkParts?
    /// The engine's walks it is made of.
    fileprivate(set) var walks: [Kante_V1_Walk] = []
    /// It goes on from where the traveller was, off the planned way: what is behind them of it.
    fileprivate(set) var walked: [WalkedPiece]?
    /// Where a change gets off and on, and a walk's ride is boarded or left; where it ends.
    fileprivate(set) var off: CLLocationCoordinate2D?
    fileprivate(set) var on: CLLocationCoordinate2D?
    fileprivate(set) var end: CLLocationCoordinate2D?
    /// By the station's own model: the engine's walk on from its edge, how far into the line the station begins (km), and what is to be said of the way.
    fileprivate(set) var stationExit: Kante_V1_Walk?, stationFromKm = 0.0
    fileprivate(set) var notice: String?

    // A ride:
    /// The place of each stop in `line`.
    fileprivate(set) var stopAt: [Int] = []
    fileprivate(set) var depAt: PlatformPoint?
    fileprivate(set) var arrAt: PlatformPoint?

    fileprivate init(_ laid: FollowWire.Stage) {
        self.laid = laid
    }

    var isFoot: Bool { laid.kind == .walk || laid.kind == .change }
    var isFinal: Bool { laid.finalWalk }
    /// Its way is the 3D station's own (StationWay.swift).
    var isStations: Bool { laid.indoor }
    /// Its way is not known: its line is a straight one. Nobody is guided along it, and nothing is said of floors or stairs on it.
    var isWayUnknown: Bool { laid.unknown }
    /// Its time is not known either, but estimated by the distance. (That of a change is the timetable's, until one of its platforms moves.)
    var isGuess: Bool { isWayUnknown && (laid.kind != .change || laid.estimated && parts == nil) }
    /// When it is over: when they were seen at its end, and not before now while they are on it.
    var over: Double? { laid.end }
    var footS: Double { laid.walkS ?? Double(laid.minutes * 60) }
}

/// A way of a walk that was asked for after the plan was made: as the rules are told of it, and with what else the app shows of it.
nonisolated struct StepWay: Sendable {
    var told: FollowWire.WayTold
    /// nil: nobody had a way.
    private(set) var walk: Kante_V1_Walk?
    private(set) var exit: Kante_V1_Walk?, fromKm = 0.0, notice: String?

    /// - Parameters:
    ///   - ends: where the step led as it was asked for (`JourneyStep.ends`)
    ///   - walked: it begins where the traveller was, with this of it behind them
    init(_ walk: Kante_V1_Walk?, step: Int, ends: String, walked: [FollowWire.WalkedPiece]? = nil) {
        told = .init(ends: ends, step: step, walk: walk?.words, walked: walked)
        self.walk = walk
    }
    /// Through a station, by its own model.
    init(
        station walk: Kante_V1_Walk,
        _ way: StationWay,
        step: Int,
        ends: String,
        walked: [FollowWire.WalkedPiece]? = nil
    ) {
        self.init(walk, step: step, ends: ends, walked: walked)
        told.station = true
        (exit, notice) = (way.after, way.inside.notice)
        fromKm = way.before.map { LiveGeo.lengthKm(Polyline.decode($0.geometry)) } ?? 0
    }

    /// It as it is kept on the device.
    struct Kept: Codable, Hashable, Sendable { var told: Data, exit: Data?, fromKm: Double, notice: String? }
    var kept: Kept? {
        (try? JSONEncoder().encode(told))
            .map { Kept(told: $0, exit: try? exit?.serializedData(), fromKm: fromKm, notice: notice) }
    }
    init?(_ kept: Kept) {
        guard let told = try? JSONDecoder().decode(FollowWire.WayTold.self, from: kept.told),
              let walk = told.walk.flatMap({ Data(base64Encoded: $0) }) else { return nil }
        (self.told, self.walk) = (told, try? Kante_V1_Walk(serializedBytes: walk))
        (exit, fromKm, notice) = (
            kept.exit.flatMap { try? Kante_V1_Walk(serializedBytes: $0) },
            kept.fromKm,
            kept.notice
        )
    }
}

nonisolated extension SwiftProtobuf.Message {
    /// It as the rules are told of it.
    var words: String { (try? serializedData())?.base64EncodedString() ?? "" }
}

/// The time to spare before a departure, and how it is said.
nonisolated struct Spare: Sendable, Equatable {
    enum Level: String, Decodable, Sendable {
        case ok, tight, missed
        init(_ l: Kante_V1_ChangeLevel) {
            self = l == .missed ? .missed : l == .tight ? .tight : .ok
        }
        init(_ t: FollowWire.Margin) {
            self = .init(rawValue: t.level) ?? .ok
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

    /// - Parameters:
    ///   - isAsPlanned: the engine says that it can be made: with too little time by our own walk it is tight, not missed
    init(_ s: Double, level: Level, estimated: Bool, extraMin: Int, isAsPlanned: Bool = false) {
        (seconds, self.level) = (s, level)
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
    private(set) var steps: [JourneyStep] = []
    /// When to set out, or without a walk when the first ride leaves, and when it is over, as things are now.
    private(set) var start: Double
    private(set) var end: Double
    /// Where the vias are, from the first; nil: the journey does not go through that one, or not any more.
    private var spots: [FollowWire.Spot?] = []
    private var drawn: [String] = []

    // What the rules are told beside the journey (`told`). `lay` follows, where nobody follows the journey.
    /// The ways asked for since it was planned.
    private(set) var ways: [StepWay] = []
    /// The first via, with those after it.
    private(set) var via: JourneyVia?
    /// The extra change time of Settings, minutes.
    private(set) var extraMin: Int
    /// What the start and the destination are called.
    var origin: String? { didSet { if origin != oldValue { version += 1 } } }
    var destination: String { didSet { if destination != oldValue { version += 1 } } }
    /// How fast they walk, m/s.
    var pace = 1.3 { didSet { if pace != oldValue { version += 1 } } }
    /// By ride, the platforms of the stop it is boarded at.
    var edges: [Int: [PlatformEdge]] = [:] { didSet { version += 1 } }
    /// Counts what they have been told.
    private(set) var version = 0

    init(
        _ journey: Journey, destination: String, origin: String? = nil, via: JourneyVia? = nil, extraMin: Int = 0,
        pace: Double = 1.3
    ) {
        self.journey = journey
        self.rides = journey.rides
        (self.destination, self.origin) = (destination, origin)
        // (left out this time: the trip does not go through it)
        self.via = journey.viaLeftOut ? nil : via
        (self.extraMin, self.pace) = (extraMin, pace)
        (start, end) = (Double(journey.dep), Double(journey.timetabledArrival))
        lay()
    }

    // MARK: Laid out by the rules

    /// The journey as the engine planned it, and what only the phone knows of it.
    var told: FollowWire.Told {
        let plan = Kante_V1_Journey.with { ($0.dep, $0.arr, $0.legs) = (
            journey.api.dep,
            journey.api.arr,
            journey.api.legs
        ) }
        return .init(
            destination: destination,
            edges: edges.map { n, all in
                let own = PlatformPack.platformKey(rides[n].from.quay.label)
                return .init(
                    others: all.filter { $0.key != own }.map { FollowWire.point($0.coordinate) },
                    own: own.isEmpty ? nil : all.first { $0.key == own }.map { FollowWire.point($0.coordinate) },
                    ride: n
                )
            },
            heard: rides.flatMap { r in zip(r.legs, r.live).compactMap { leg, live in live.told(of: leg) } },
            journey: plan.words, marginS: Double(extraMin * 60), origin: origin, pace: pace,
            said: journey.api.hasSaid ? journey.api.said.words : nil,
            vias: (via?.all ?? []).map { .init(place: .init($0.place), stayS: Double($0.stayS)) },
            ways: ways.map(\.told)
        )
    }
    /// Has it laid out by what is known now. (The one that is followed is by each answer to where they are, `TripFollower`.)
    mutating func lay(now: Double = AppClock.now.timeIntervalSince1970) {
        if let laid = FollowWire.lay(.init(now: now, trip: told)) { take(laid) }
    }
    /// Shows the steps as they are laid out now. True: one of them lies elsewhere than before.
    @discardableResult
    mutating func take(_ laid: FollowWire.Laid) -> Bool {
        (start, end, spots) = (laid.start, laid.end, laid.vias)
        guard let lines = laid.lines else {
            for (i, stage) in laid.steps.enumerated() where steps.indices.contains(i) { steps[i].laid = stage }
            return false
        }
        steps = laid.steps.indices.map { step($0, laid.steps[$0], lines[$0]) }
        for i in steps.indices { steps[i].toName = name(of: steps[i]); drawWalk(i) }
        let now = lines.map { "\($0.walked) \($0.path)" }
        defer { drawn = now }
        return now != drawn
    }
    private func step(_ i: Int, _ stage: FollowWire.Stage, _ shape: FollowWire.Shape) -> JourneyStep {
        var st = JourneyStep(stage)
        (st.line, st.behind, st.stopAt) = (Polyline.decode(shape.path), shape.walked, shape.stopAt)
        if let r = stage.ride.map({ rides[$0] }) {
            (st.depAt, st.arrAt) = (r.platform(at: 0), r.platform(at: r.stops.count - 1))
            return st
        }
        st.off = stage.from.map { rides[$0].platform(at: rides[$0].stops.count - 1).coordinate }
        st.on = stage.next.map { rides[$0].platform(at: 0).coordinate }
        guard st.isFoot else { st.end = st.off; return st }
        let way = stage.way.map { ways[$0] }, planned = stage.legs.compactMap { journey.api.legs[$0].walkLeg }
        (st.stationExit, st.stationFromKm, st.notice) = (way?.exit, way?.fromKm ?? 0, way?.notice)
        // (one to another platform by now begins where the last way for it did)
        st.walked = (stage.lost ? self.way(i) : way)?.told.walked?.map(WalkedPiece.init)
        st.walks = st.walked == nil ? planned : way?.walk.map { [$0] } ?? planned
        st.end = stage.goal.map { .init($0) }
        st.lines = zip(shape.breaks, shape.breaks.dropFirst() + [st.line.count]).map { Array(st.line[$0 ..< $1]) }
        if !stage.lost { st.parts = (way?.walk ?? planned.last).flatMap(WalkParts.init) }
        if st.lines.count == 1 { st.parts?.coordinates = st.lines[0] }
        return st
    }
    /// Where a step on foot leads.
    private func name(of st: JourneyStep) -> String {
        switch st.kind {
        case .arrive: destination
        case .walk where st.via == .to:
            vias(at: st).last?.place.title ?? st.walks.last?.to.name ?? String(localized: "Via")
        case .walk: st.next.map { rides[$0].from.stopName } ?? destination
        case .ride, .change: ""
        }
    }

    // MARK: What is heard of it

    /// What came of asking for the way of a walk once more: in place of the one it had, or that there is none.
    mutating func add(_ way: StepWay) {
        let isNone = way.walk == nil
        ways.removeAll { $0.told.step == way.told.step && (!isNone || $0.walk == nil) }
        ways.append(way)
        version += 1
    }
    /// The way that step `i` was given last.
    private func way(_ i: Int) -> StepWay? {
        ways.last { $0.told.step == i && $0.walk != nil }
    }
    /// It is still the one it had in `before`: what was asked for then is for it.
    func hasSameWay(_ i: Int, as before: Self) -> Bool {
        let (a, b) = (way(i)?.told, before.way(i)?.told)
        return a?.walk == b?.walk && a?.station == b?.station
    }
    /// What the engine has answered for walk `i` as it was in `before`; nil: nothing. One that goes another way since then keeps that. (A guess that was asked
    /// for once more stays one without an answer.)
    mutating func answer(_ i: Int, _ walk: Kante_V1_Walk?, asked before: Self) {
        guard steps.indices.contains(i), before.steps.indices.contains(i), let ends = before.steps[i].ends,
              hasSameWay(i, as: before), walk != nil || before.steps[i].due else { return }
        var walk = walk
        if let old = planned(i).last ?? bareWalk(i) {
            walk?.kind = old.kind
            if walk?.hasFrom == false { walk?.from = old.from }
            if walk?.hasTo == false { walk?.to = old.to }
            walk?.takeTimes(of: old)
        }
        add(StepWay(walk, step: i, ends: ends, walked: way(i)?.told.walked))
    }
    /// The engine's own walks of step `i`.
    func planned(_ i: Int) -> [Kante_V1_Walk] {
        steps[i].legs.compactMap { journey.api.legs[$0].walkLeg }
    }

    /// The map draws the journey's own walks: where one goes another way by now, that.
    private mutating func drawWalk(_ i: Int) {
        let st = steps[i]
        guard st.isFoot, !st.lost, st.walked == nil, st.walks.count == 1, st.parts != nil,
              let p = JourneyStations.part(ofStep: i, in: self) else { return }
        journey.setWalk(st.way.flatMap { ways[$0].walk } ?? st.walks[0], part: p)
    }

    /// Writes a ride's trip into it (leg `n` of ride `ride`), asked for at `at`; `lay` follows.
    mutating func apply(_ trip: Kante_V1_Trip, ride: Int, leg n: Int, at: Date) {
        guard rides.indices.contains(ride), rides[ride].live.indices.contains(n) else { return }
        rides[ride].live[n] = RideLive(trip: trip, at: at)
        rides[ride].apply(trip, leg: n)
        sync(ride)
    }
    /// They are on `trip` in place of the vehicle planned for ride `n` (`JourneyRide.on`), asked for at `at`: the ride is that one's from here on, with its times
    /// and platforms, and it is asked for in place of the other. False where it is none for this ride. `lay` follows.
    mutating func ride(_ n: Int, with trip: Kante_V1_Trip, at: Date) -> Bool {
        guard rides.indices.contains(n), let new = rides[n].on(trip), case let was = rides[n].legs[0],
              let k = journey.api.legs
                  .firstIndex(where: {
                      $0.rideLeg?.tripID == was.tripID && $0.rideLeg?.serviceDate == was.serviceDate && $0.rideLeg?.from
                          .seq == was.from.seq
                  }) else { return false }
        rides[n] = new
        journey.api.legs[k].ride = new.legs[0]
        journey.unsay(leg: new.leg)
        apply(trip, ride: n, leg: 0, at: at)
        return true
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
        tellRides()
    }
    private mutating func tellRides() {
        for (n, r) in journey.rides.enumerated() { rides[n].said = r.said }
        version += 1
    }
    /// The rides whose vehicle they are in go by its place: that knows better when it is where than what the engine heard last. Its own answers stay beside it
    /// (`RideLive.engine`). `lay` follows.
    /// - Parameter times: those of the trip `tripID|serviceDate`; none: the engine's own hold, again where the place of a vehicle made others before
    /// - Returns: whether anything is by a place now, or is not any more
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
                } else if l.engine != nil {
                    isCorrected = true
                    apply(told, ride: i, leg: n, at: l.at)
                    rides[i].live[n].fails = l.fails
                    sync(i)
                }
                if rides[i].live[n].engine != nil, let trip = rides[i].live[n].trip { own.append(trip) }
            }
        }
        if own.isEmpty, let said = journey.engineSaid { hear(said) }
        guard !own.isEmpty, let said = Rules.said(journey.asked(), by: own) else { return isCorrected }
        journey.hearOwn(said)
        tellRides()
        return isCorrected
    }
    private mutating func sync(_ n: Int) {
        let r = rides[n]; journey.updateRide(n) { $0 = r }
        version += 1
    }

    // MARK: Changes

    /// What is left of change `i`.
    func spare(at i: Int) -> Spare? {
        let st = steps[i]
        guard st.kind == .change, let t = st.spare, let s = t.spare else { return nil }
        return Spare(
            s,
            level: .init(t),
            estimated: st.estimated || st.newWay,
            extraMin: extraMin,
            isAsPlanned: t.stands
        )
    }
    /// What is left at the ride that walk `i` to or from a via leads to, and which that is.
    func viaSpare(at i: Int) -> Spare? {
        let st = steps[i]
        guard st.kind == .walk, let t = st.spare, let s = t.spare else { return nil }
        return Spare(s, level: .init(t), estimated: st.estimated, extraMin: extraMin)
    }
    func viaOnward(_ i: Int) -> Int? {
        steps[i].onward.flatMap { steps[$0].ride }
    }

    // MARK: The vias

    /// The vias at a step; with one via: that one, wherever it is.
    func vias(at st: JourneyStep) -> [JourneyVia] {
        guard let via else { return [] }
        return via.more.isEmpty ? [via] : st.vias.compactMap { via.numbered($0.n) }
    }
    /// The vias, and the walks to them, with every name through `named`.
    mutating func nameVias(_ named: (JourneyEnd) -> JourneyEnd) {
        guard let new = via?.renamed(named), new != via else { return }
        (via, version) = (new, version + 1)
        for i in steps.indices { steps[i].toName = name(of: steps[i]) }
    }

    /// A via and where the journey goes through it, if it does.
    struct ViaVisit: Sendable { var via: JourneyVia; var spot: FollowWire.Spot? }
    var viaVisits: [ViaVisit] {
        zip(via?.all ?? [], spots).map { .init(via: $0, spot: $1) }
    }
    func visit(_ n: Int) -> FollowWire.Spot? {
        viaVisits.first { $0.via.number == n }?.spot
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
