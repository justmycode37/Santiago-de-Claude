import CoreLocation
import Foundation

// A journey as the app keeps it (`Journey` of apps/web/src/engine-journey.ts): the engine's journey with its legs laid out as
// the trip is shown. Rides you stay seated on while the vehicle goes on as another trip are one ride; a change at the
// very same boarding point has no walk. Times are Unix seconds, as the engine sends them.

nonisolated extension Kante_V1_Leg {
    var rideLeg: Kante_V1_RideLeg? { if case .ride(let r)? = kind { return r } else { return nil } }
    var walkLeg: Kante_V1_Walk? { if case .walk(let w)? = kind { return w } else { return nil } }
}

nonisolated extension Kante_V1_RideLeg {
    /// Every call of the leg, boarding and getting off included.
    var calls: [Kante_V1_StopCall] { [from] + intermediate + [to] }

    /// How a ride is named wherever it is kept or shared (docs/shared-trips.md), also after a new timetable: "station|planned departure|station|line".
    var key: String {
        let name = (line.name.isEmpty ? line.category : line.name).filter { !$0.isWhitespace && $0 != "|" }
        return "\(from.quay.stationID)|\(from.aimedDep)|\(to.quay.stationID)|\(name)"
    }

    /// The very vehicle, wherever one gets on: only for while it runs, the next timetable numbers it anew.
    var vehicle: String { "\(tripID)@\(serviceDate)" }
}

nonisolated extension Kante_V1_StopCall {
    /// The expected arrival / departure, nil where the call has none.
    var expectedArr: UInt32? { hasArr ? arr : nil }
    var expectedDep: UInt32? { hasDep ? dep : nil }
    var timetabledArr: UInt32? { hasAimedArr ? aimedArr : nil }
    var timetabledDep: UInt32? { hasAimedDep ? aimedDep : nil }

    /// The station's name.
    var stopName: String { quay.stationName }

    /// The station's UIC number ("8507000") as SBB and the 3D models know it; else the engine's own id.
    var uic: String { Station.uic(of: quay) ?? quay.stationID }

    /// Minutes late, as the two times are shown (the planned one and these make the expected one; 0 without a forecast beside the timetable's): an extra journey's live time with no timetable
    /// time to be late against is not one.
    func lateMinutes(arrival: Bool) -> Int {
        let expected = arrival ? expectedArr : expectedDep, aimed = arrival ? timetabledArr : timetabledDep
        guard live, let expected, let aimed else { return 0 }
        return OutsideClock.delay(expected, aimed)
    }

    /// The platform or stop edge, as the engine names it: "7", "H"; nil where it only knows the stop.
    var edgeLabel: String? { hasExactEdge && !quay.label.isEmpty ? quay.label : nil }
    var hasExactEdge: Bool { quay.precision == .edge || (quay.precision == .edgeAtStation && !quay.label.isEmpty) }

    var timelineCall: TimelineWire.Call {
        .init(aimedArr: timetabledArr, aimedDep: timetabledDep, arr: expectedArr, dep: expectedDep,
              seq: seq, skipped: skipped)
    }
    var timelineStation: TimelineWire.Station { .init(id: quay.stationID, skipped: skipped) }

    func timed(_ row: TimelineWire.Stop) -> Self {
        var call = self
        if let t = row.arr { call.arr = t } else { call.clearArr() }
        if let t = row.dep { call.dep = t } else { call.clearDep() }
        if let t = row.aimedArr { call.aimedArr = t } else { call.clearAimedArr() }
        if let t = row.aimedDep { call.aimedDep = t } else { call.clearAimedDep() }
        return call
    }
}

nonisolated extension Kante_V1_Walk {
    var timelineFoot: TimelineWire.Foot {
        func point(_ p: Kante_V1_WalkPoint) -> TimelineWire.Point? {
            guard p.hasPos else { return nil }
            return .init(lat: p.pos.coordinate.latitude, lon: p.pos.coordinate.longitude)
        }
        return .init(arr: Double(arr), dep: Double(dep), directions: !steps.isEmpty,
                     distanceM: Double(distanceM), door: hasDoor, durationS: Double(durationS),
                     from: point(from), kind: kind.rawValue, station: to.quay.stationID, to: point(to))
    }
}

nonisolated extension Kante_V1_RideLeg {
    var timelineLeg: TimelineWire.Leg {
        .init(calls: calls.map(\.timelineCall), cancelled: cancelled, through: stayOnBoard)
    }
}

/// One ride: the engine's legs you ride (more than one where you stay seated while the vehicle goes on as another
/// trip; it is shown under the line you board), and every stop it stops at.
nonisolated struct JourneyRide: Sendable {
    var legs: [Kante_V1_RideLeg]
    var line: ShownLine
    var headsign: String
    /// The calls at every stop it stops at, where you board and get off included (stops it skips today are left
    /// out). Where the trip changes there is one, with the arrival of the trip before and the departure of the next.
    var stops: [Kante_V1_StopCall]
    /// Per leg, where each of its calls (by `seq`) is in `stops`.
    private(set) var seqIndex: [[UInt32: Int]] = []
    /// Per leg, its trip as last asked for while the journey is on show.
    var live: [RideLive]
    /// The place of its first leg among the journey's, and what the engine says of it (`Journey.hear`); nil: nothing yet.
    var leg = 0
    var said: Kante_V1_SaidRide?

    var from: Kante_V1_StopCall { stops[0] }
    var to: Kante_V1_StopCall { stops[stops.count - 1] }
    var intermediate: ArraySlice<Kante_V1_StopCall> { stops.dropFirst().dropLast() }
    /// By what was heard last, however long ago: a cancellation stays until a newer answer says otherwise, also the one it was planned with.
    var cancelled: Bool { said?.cancelled ?? false }
    var headwayS: UInt32? { legs.compactMap { $0.hasHeadwayS && $0.headwayS > 0 ? $0.headwayS : nil }.first }
    var mode: Kante_V1_Mode { legs[0].line.mode }

    init(legs: [Kante_V1_RideLeg], part: TimelineWire.Part? = nil) {
        self.legs = legs
        self.line = ShownLine(legs[0].line, to: legs[0].headsign)
        self.headsign = legs[0].headsign
        live = legs.map { _ in RideLive() }
        let calls = legs.map(\.calls)
        let group = part ?? TimelineWire.assemble(.init(legs: legs.enumerated().map { n, l in
            var row = l.timelineLeg
            row.through = n > 0
            return row
        }))?.parts.first
        stops = group?.stops.map { calls[$0.leg][$0.call].timed($0) } ?? [legs[0].from, legs[legs.count - 1].to]
        leg = group?.first ?? 0
        index(group?.indices ?? [])
    }

    private mutating func index(_ indices: [TimelineWire.Index]) {
        seqIndex = legs.map { _ in [:] }
        for x in indices { seqIndex[x.leg][x.seq] = x.stop }
    }

    @discardableResult
    mutating func apply(_ trip: Kante_V1_Trip, leg n: Int) -> [Int] {
        guard legs.indices.contains(n) else { return [] }
        let indices = seqIndex.enumerated().flatMap { leg, stops in
            stops.map { TimelineWire.Index(leg: leg, seq: $0.key, stop: $0.value) }
        }
        guard let result = TimelineWire.update(.init(
            calls: trip.calls.map(\.timelineCall), count: legs.count, first: legs[n].from.seq,
            indices: indices, last: legs[n].to.seq, leg: n, stops: stops.map(\.timelineCall)
        )) else { return [] }
        stops = result.stops.map { row in (row.old.map { stops[$0] } ?? trip.calls[row.call]).timed(row) }
        index(result.indices)
        return result.inserted
    }

    /// The ride as `trip` makes it, another vehicle of its line that stops at the same stops from where they board to where they get off: with that
    /// one's calls, times and way. nil: it is none (or the same one, or they stay seated while it goes on as another trip).
    func on(_ trip: Kante_V1_Trip) -> JourneyRide? {
        guard let span = TimelineWire.swap(.init(
            calls: trip.calls.map(\.timelineStation), cancelled: trip.cancelled, legs: legs.count,
            stops: stops.map(\.timelineStation),
            trip: Self.vehicle(trip.tripID, trip.serviceDate, trip.line),
            was: Self.vehicle(legs[0].tripID, legs[0].serviceDate, legs[0].line)
        )) else { return nil }
        var leg = legs[0]
        (leg.tripID, leg.serviceDate, leg.line, leg.headsign, leg.cancelled, leg.live) = (
            trip.tripID,
            trip.serviceDate,
            trip.line,
            trip.headsign,
            false,
            trip.live
        )
        if trip.hasNumber { leg.number = trip.number } else { leg.clearNumber() }
        // (they are of the vehicle they are not on)
        leg.clearTowards()
        (leg.otherWays, leg.changeStops) = ([], [])
        // (no call of the trip has this number: all of the leg is cut out of the trip)
        (leg.from.seq, leg.to.seq) = (.max, trip.calls[span.last].seq)
        var new = JourneyRide(legs: [JourneyPlanning.ride(leg, of: trip, from: trip.calls[span.first].seq)])
        new.leg = self.leg
        return new
    }
    private static func vehicle(_ trip: String, _ date: String, _ line: Kante_V1_Line) -> TimelineWire.Vehicle {
        .init(category: line.category, date: date, mode: line.mode.rawValue, name: line.name, trip: trip)
    }

    /// The way of leg `n` with the place of its calls in it (by `seq`): the live trip's where it has one, else the plan's.
    private func way(ofLeg n: Int) -> (path: [CLLocationCoordinate2D], at: [UInt32: Int])? {
        let leg = legs[n]
        func part(_ calls: [Kante_V1_StopCall], _ way: String,
                  _ pathAt: [UInt32]) -> (path: [CLLocationCoordinate2D], at: [UInt32: Int])?
        {
            let path = Polyline.decode(way)
            guard let cut = TimelineWire.cut(.init(
                calls: calls.map(\.seq), from: leg.from.seq, pathAt: pathAt, points: path.count,
                stops: Array(seqIndex[n].keys), to: leg.to.seq
            )), let track = cut.track else { return nil }
            let at = Dictionary(zip(calls[cut.first ... cut.last].map(\.seq), track.pathAt)) { a, _ in a }
            return (Array(path[track.first ... track.last]), at)
        }
        return live[n].trip.flatMap { part($0.calls, $0.path, $0.pathAt) } ?? part(leg.calls, leg.path, leg.pathAt)
    }

    /// The way the vehicle takes, from boarding to getting off, with the place of each stop in it; nil where a leg has none.
    func way() -> (path: [CLLocationCoordinate2D], stopAt: [Int])? {
        var path: [CLLocationCoordinate2D] = [], at = [Int?](repeating: nil, count: stops.count)
        for n in legs.indices {
            guard let w = way(ofLeg: n) else { return nil }
            let skip = path.last.map { $0.isSame(as: w.path[0]) } == true ? 1 : 0, base = path.count - skip
            path += w.path.dropFirst(skip)
            for (seq, i) in seqIndex[n] where at[i] == nil { at[i] = w.at[seq].map { base + $0 } }
        }
        let known = at.compactMap { $0 }
        return known.count == stops.count ? (path, known) : nil
    }

    /// Where the ride stops at its stop `k`: the point, and the platform edge where it is known.
    func platform(at k: Int) -> PlatformPoint {
        let q = stops[k].quay
        return PlatformPoint(coordinate: q.pos.coordinate, quay: q.id, edge: stops[k].hasExactEdge
            ? .init(ref: q.label, level: q.hasLevel ? Double(q.level) : nil, side: q.hasSide ? q.side.text : "") : nil,
            travel: k == 0 && legs[0].hasBearing ? Double(legs[0].bearing) : nil,
            endpoint: WalkEndpoint(q))
    }

    /// The legs where the vehicle goes on as another line or to another place while you stay on board.
    var turns: [Int] {
        TimelineWire.turns(.init(legs: legs.map {
            .init(headsign: $0.headsign, label: ShownLine($0.line, to: $0.headsign).label)
        })) ?? []
    }
}

/// A ride's trip as it was last asked for.
nonisolated struct RideLive: Sendable {
    var trip: Kante_V1_Trip?
    /// As the engine told it, where `trip` has the times that the place of the vehicle they are in makes. Those are this phone's alone: what is asked of the
    /// engine, and what is kept, goes by `told`.
    var engine: Kante_V1_Trip?
    var told: Kante_V1_Trip? { engine ?? trip }
    /// When it came.
    var at: Date = .distantPast
    var fails = 0
    /// How long an answer counts as today's truth, seconds.
    static let freshS = 100.0

    func fresh(now: Date) -> Kante_V1_Trip? {
        now.timeIntervalSince(at) <= Self.freshS ? trip : nil
    }
}

/// The point a ride is boarded or left at, and its platform edge where the engine knows it.
nonisolated struct PlatformPoint: Sendable {
    struct Edge: Hashable, Sendable { var ref: String; var level: Double?; var side: String }
    var coordinate: CLLocationCoordinate2D
    var quay: String
    var edge: Edge?
    /// The direction the vehicle leaves in, degrees.
    var travel: Double?
    var level: Double { edge?.level ?? 0 }

    var endpoint: WalkEndpoint
}

/// A copy of the facts the Rust station rules compare when a live call replaces a planned one.
nonisolated struct WalkEndpoint: Encodable, Hashable, Sendable {
    enum Revision: String, Decodable { case same, refresh, platform }
    var id: String, stationId: String, sloid: String, label: String, sectors: String
    var level: Float?, pos: [Double]?
    init(_ q: Kante_V1_Quay) {
        id = q.id; stationId = q.stationID; sloid = q.sloid; label = q.label; sectors = q.sectors
        level = q.hasLevel ? q.level : nil
        pos = q.hasPos && q.precision == .edge ? [Double(q.pos.latE7) / 1e7, Double(q.pos.lonE7) / 1e7] : nil
    }

    func revision(from was: Self) -> Revision {
        if self == was { return .same }
        return Rules.ask(.ways, ["revision": ["was": was, "now": self]]) ?? .refresh
    }
}

nonisolated extension WalkEndpoint {
    var platform: TimelineWire.Platform {
        .init(id: id, label: label, level: level.map(Double.init), pos: pos.map { .init(lat: $0[0], lon: $0[1]) },
              sectors: sectors, sloid: sloid, stationId: stationId)
    }
}

nonisolated extension CLLocationCoordinate2D {
    var timelinePoint: TimelineWire.Point { .init(lat: latitude, lon: longitude) }
    func isSame(as o: CLLocationCoordinate2D) -> Bool {
        latitude == o.latitude && longitude == o.longitude
    }
}

nonisolated enum JourneyPart: Sendable {
    case ride(JourneyRide)
    case walk(Kante_V1_Walk)

    var ride: JourneyRide? { if case .ride(let r) = self { return r } else { return nil } }
    var walk: Kante_V1_Walk? { if case .walk(let w) = self { return w } else { return nil } }
}

nonisolated struct Journey: Identifiable, Sendable {
    /// The engine's journey.
    var api: Kante_V1_Journey
    /// It as it was planned, for asking what it says now (`asked`): also where they have taken another vehicle since.
    var held: Kante_V1_HeldJourney
    /// Only a newly planned station journey carries this provenance. Rides and IDs can match a saved or onboard journey.
    var fromPublicPlan = false
    /// What the engine said of it last, where `api.said` goes by the place of the vehicle they are in (`RideLive.engine`).
    var engineSaid: Kante_V1_JourneySaid?
    /// Its legs as the trip is shown, in order.
    var parts: [JourneyPart]
    /// When it arrives as timetabled (a later live arrival is the rides'): the last ride's arrival plus the walk after
    /// it, to the nearest minute.
    var timetabledArrival: UInt32
    /// Seconds waited before a walk after the last ride (an entrance that opens later), by the walk's place in `parts`.
    var waits: [Int: Int] = [:]
    /// Planned without the via: it was too close to the start or the destination.
    var viaLeftOut = false
    /// The engine's walks where the parts have a station's own way in their place (`setWalk`), by part.
    var engineWalks: [Int: Kante_V1_Walk] = [:]
    /// How long it keeps the traveller outside ("Less outside"); nil: nobody has worked it out.
    var outside: Outside? { api.hasOutside ? Outside(api.outside) : nil }

    var id: String { api.id }
    var dep: UInt32 { api.dep }
    var arr: UInt32 { api.arr }
    var departure: Date { Date(kante: api.dep) }
    var arrival: Date { Date(kante: api.arr) }
    var durationS: Int { Int(api.durationS) }
    var transfers: Int { Int(api.transfers) }
    var alerts: [Kante_V1_JourneyAlert] { api.alerts }
    var rides: [JourneyRide] { parts.compactMap(\.ride) }
    var walks: [Kante_V1_Walk] { parts.compactMap(\.walk) }
    /// On foot all the way.
    var isWalkOnly: Bool { rides.isEmpty }
    var cancelled: Bool { rides.contains { $0.cancelled } }

    init(_ api: Kante_V1_Journey) {
        self.api = api
        held = Kante_V1_HeldJourney(api.legs)
        let result = TimelineWire.assemble(.init(arr: Double(api.arr), legs: api.legs.map {
            $0.rideLeg?.timelineLeg ?? .init(walk: $0.walkLeg?.timelineFoot)
        }))
        parts = []
        timetabledArrival = UInt32(clamping: Int(result?.arrival ?? Double(api.arr)))
        for part in result?.parts ?? [] {
            if part.ride != nil {
                let legs = api.legs[part.first ... part.last].compactMap(\.rideLeg)
                parts.append(.ride(JourneyRide(legs: legs, part: part)))
            } else if let w = api.legs[part.first].walkLeg {
                if part.waitS > 0 { waits[parts.count] = Int(part.waitS) }
                parts.append(.walk(w))
            }
        }
        tellRides()
    }

    static func shownSeconds(_ w: Kante_V1_Walk) -> Int {
        Int(TimelineWire
            .walkTime(.init(distanceM: Double(w.distanceM), durationS: Double(w.durationS))) ?? Double(w.durationS))
    }

    /// The rides it makes, by their names ("" with none).
    var ridesKey: String { api.legs.compactMap(\.rideLeg?.key).joined(separator: " ") }

    /// The walks the journey makes that are longer than the maximum walk of Settings (to the first stop: access, from
    /// the last: egress).
    var longWalks: Set<Kante_V1_WalkKind> {
        Set(api.alerts.filter { $0.kind == .longWalk && $0.hasLeg && Int($0.leg) < api.legs.count }
            .compactMap { api.legs[Int($0.leg)].walkLeg?.kind })
    }
    /// Of these walks only: there may be several to and from a via, and each is long or not by itself.
    func longWalks(_ walks: [Kante_V1_Walk]) -> Set<Kante_V1_WalkKind> {
        Set(api.alerts.lazy.filter { $0.kind == .longWalk && $0.hasLeg && Int($0.leg) < api.legs.count }
            .compactMap { a in
                guard let w = api.legs[Int(a.leg)].walkLeg,
                      (w.kind != .toVia && w.kind != .fromVia) || walks.contains(where: { $0.dep == w.dep })
                else { return nil }
                return w.kind
            })
    }

    /// The first time of the journey as a headline: "14:05 – 15:10 · IC 8 → Tram 6".
    var headline: String {
        let lines = rides.map { $0.line.label }.joined(separator: " → ")
        return "\(SwissTime.clock(dep)) – \(SwissTime.clock(timetabledArrival)) · \(lines.isEmpty ? String(localized: "On foot") : lines)"
    }
}
