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
    var uic: String { Station.uic(of: quay.stationID) ?? quay.stationID }

    /// Minutes late, as the two times are shown (the planned one and these make the expected one; 0 without a forecast beside the timetable's): an extra journey's live time with no timetable
    /// time to be late against is not one.
    func lateMinutes(arrival: Bool) -> Int {
        let expected = arrival ? expectedArr : expectedDep, aimed = arrival ? timetabledArr : timetabledDep
        guard live, let expected, let aimed else { return 0 }
        return Int(expected / 60) - Int(aimed / 60)
    }

    /// The platform or stop edge, as the engine names it: "7", "H"; nil where it only knows the stop.
    var edgeLabel: String? { hasExactEdge && !quay.label.isEmpty ? quay.label : nil }
    var hasExactEdge: Bool { quay.precision == .edge || (quay.precision == .edgeAtStation && !quay.label.isEmpty) }

    /// Becomes `call`, keeping its own arrival or departure (expected and timetabled) where those are not taken.
    mutating func take(_ call: Kante_V1_StopCall, arrival: Bool, departure: Bool) {
        let old = self
        self = call
        if !arrival {
            if old.hasArr { arr = old.arr } else { clearArr() }
            if old.hasAimedArr { aimedArr = old.aimedArr } else { clearAimedArr() }
        }
        if !departure {
            if old.hasDep { dep = old.dep } else { clearDep() }
            if old.hasAimedDep { aimedDep = old.aimedDep } else { clearAimedDep() }
        }
    }
}

nonisolated enum Station {
    /// "st:Parentch:1:sloid:7000" → "8507000".
    static func uic(of stationID: String) -> String? {
        let prefix = "st:Parentch:1:sloid:"
        guard stationID.hasPrefix(prefix), let n = Int(stationID.dropFirst(prefix.count)),
              n < 100_000 else { return nil }
        return String(8_500_000 + n)
    }

    /// 8507000 → "st:Parentch:1:sloid:7000"; nil for anything but a Swiss UIC number.
    static func id(uic: String) -> String? {
        guard let n = Int(uic), n > 8_500_000, n < 8_600_000 else { return nil }
        return "st:Parentch:1:sloid:\(n - 8_500_000)"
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

    init(legs: [Kante_V1_RideLeg]) {
        var stops: [Kante_V1_StopCall] = []
        seqIndex = legs.map { _ in [:] }
        for (n, leg) in legs.enumerated() {
            let calls = leg.calls
            for (k, call) in calls.enumerated() {
                if call.skipped && k > 0 && k < calls.count - 1 { continue } // the vehicle does not stop there today
                if n > 0 && k == 0 {
                    // the stop where the trip changes: arrives on one trip, leaves on the next
                    stops[stops.count - 1].take(call, arrival: false, departure: true)
                } else { stops.append(call) }
                seqIndex[n][call.seq] = stops.count - 1
            }
        }
        live = legs.map { _ in RideLive() }
        self.legs = legs
        self.line = ShownLine(legs[0].line, to: legs[0].headsign)
        self.headsign = legs[0].headsign
        self.stops = stops
    }

    /// Writes what `trip` (leg `n`'s, asked for since) says of the ride's stops. Where the ride goes on as another trip
    /// the arrival stays the one trip's and the departure the other's, and no time goes back behind the one before it.
    /// - Returns: the places in `stops` where one has come in, one after the other
    @discardableResult
    mutating func apply(_ trip: Kante_V1_Trip, leg n: Int) -> [Int] {
        guard legs.indices.contains(n) else { return [] }
        var new: [Int] = []
        for c in trip.calls
            where !c.skipped && c.seq > legs[n].from.seq && c.seq < legs[n].to
            .seq && seqIndex[n][c.seq] == nil
        { if let k = insert(
            c,
            leg: n
        ) { new.append(k) } }
        for c in trip.calls {
            guard let k = seqIndex[n][c.seq] else { continue }
            stops[k].take(
                c,
                arrival: !(n > 0 && c.seq == legs[n].from.seq),
                departure: !(n < legs.count - 1 && c.seq == legs[n].to.seq)
            )
        }
        var last: UInt32 = 0
        for k in stops.indices where !stops[k].skipped {
            if stops[k].hasArr { last = max(last, stops[k].arr); stops[k].arr = last }
            if stops[k].hasDep { last = max(last, stops[k].dep); stops[k].dep = last }
        }
        return new
    }

    /// The ride as `trip` makes it, another vehicle of its line that stops at the same stops from where they board to where they get off: with that
    /// one's calls, times and way. nil: it is none (or the same one, or they stay seated while it goes on as another trip).
    func on(_ trip: Kante_V1_Trip) -> JourneyRide? {
        let line = legs[0].line, stations = stops.filter { !$0.skipped }.map(\.quay.stationID),
            calls = trip.calls.filter { !$0.skipped }
        guard legs.count == 1, !trip.cancelled, (trip.tripID, trip.serviceDate) != (
                  legs[0].tripID,
                  legs[0].serviceDate
              ),
              !stations.contains(""),
              (trip.line.mode, trip.line.category, trip.line.name) == (line.mode, line.category, line.name),
              calls.count >= stations.count,
              let a = (0 ... (calls.count - stations.count))
                  .first(where: { calls[$0...].prefix(stations.count).map(\.quay.stationID) == stations })
        else { return nil }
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
        (leg.from.seq, leg.to.seq) = (.max, calls[a + stations.count - 1].seq)
        var new = JourneyRide(legs: [JourneyPlanning.ride(leg, of: trip, from: calls[a].seq)])
        new.leg = self.leg
        return new
    }

    /// A stop the vehicle makes after all: left out when the trip was planned, or added on the day.
    private mutating func insert(_ c: Kante_V1_StopCall, leg n: Int) -> Int? {
        guard let before = seqIndex[n].filter({ $0.key < c.seq }).max(by: { $0.key < $1.key }) else { return nil }
        let k = before.value + 1
        for i in seqIndex.indices { seqIndex[i] = seqIndex[i].mapValues { $0 >= k ? $0 + 1 : $0 } }
        seqIndex[n][c.seq] = k
        stops.insert(c, at: k)
        return k
    }

    /// The way of leg `n` with the place of its calls in it (by `seq`): the live trip's where it has one, else the plan's.
    private func way(ofLeg n: Int) -> (path: [CLLocationCoordinate2D], at: [UInt32: Int])? {
        let leg = legs[n], calls = leg.calls
        func places(_ calls: some Sequence<Kante_V1_StopCall>, _ at: [Int]) -> [UInt32: Int] {
            Dictionary(zip(
                calls.map(\.seq),
                at
            )) { a, _ in a }
        }
        if let trip = live[n].trip, trip.pathAt.count == trip.calls.count,
           let a = trip.calls.firstIndex(where: { $0.seq == leg.from.seq }),
           let b = trip.calls.firstIndex(where: { $0.seq == leg.to.seq }), b > a,
           seqIndex[n].keys.allSatisfy(Set(trip.calls[a ... b].map(\.seq)).contains)
        {
            let path = Polyline.decode(trip.path), lo = Int(trip.pathAt[a]), hi = Int(trip.pathAt[b]),
                at = trip.pathAt[a ... b].map { Int($0) - lo }
            if hi > lo, hi < path.count, at.allSatisfy({ (0 ... (hi - lo)).contains($0) }) { return (
                Array(path[lo ... hi]),
                places(trip.calls[a ... b], at)
            ) }
        }
        let path = Polyline.decode(leg.path), at = leg.pathAt.map(Int.init)
        return path.count > 1 && at.count == calls.count && at.allSatisfy(path.indices.contains) ? (
            path,
            places(calls, at)
        ) : nil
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
            travel: k == 0 && legs[0].hasBearing ? Double(legs[0].bearing) : nil)
    }

    /// The legs where the vehicle goes on as another line or to another place while you stay on board.
    var continuations: [Kante_V1_RideLeg] {
        legs.enumerated().filter { n, l in
            n > 0 &&
                (ShownLine(l.line, to: l.headsign).label != ShownLine(legs[n - 1].line, to: legs[n - 1].headsign).label
                    || l.headsign != legs[n - 1].headsign)
        }.map(\.element)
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

    func isSameEdge(as o: PlatformPoint) -> Bool {
        edge?.ref == o.edge?.ref && edge?.level == o.edge?.level && quay == o
            .quay
    }
}

nonisolated extension CLLocationCoordinate2D {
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
        var groups: [Group] = []
        var open = false // the last group is a ride legs can be added to
        for (n, leg) in api.legs.enumerated() {
            if let ride = leg.rideLeg {
                if ride.stayOnBoard, open, case .ride(let first, var legs)? = groups.last {
                    legs.append(ride)
                    groups[groups.count - 1] = .ride(first, legs)
                } else {
                    groups.append(.ride(n, [ride]))
                }
                open = true
                continue
            }
            open = false
            guard let walk = leg.walkLeg else { continue }
            // a change at the very same boarding point in no time has no walk (a lift between two platforms at one
            // point has its time and its directions: kept)
            if walk.kind == .transfer && walk.distanceM == 0 && walk.durationS == 0 && walk.steps.isEmpty { continue }
            groups.append(.walk(walk))
        }
        let parts = groups.map { g -> JourneyPart in
            switch g {
            case .ride(let first, let legs):
                var ride = JourneyRide(legs: legs)
                ride.leg = first
                return .ride(ride)
            case .walk(let w): return .walk(w)
            }
        }
        var arrival = Int(api.arr)
        if let last = parts.lastIndex(where: { $0.ride != nil }), let ride = parts[last].ride {
            arrival = Int(ride.to.timetabledArr ?? ride.to.expectedArr ?? api.arr)
            var was = ride.to.expectedArr.map(Int.init)
            for i in parts.indices[(last + 1)...] {
                guard let w = parts[i].walk else { continue }
                if let before = was,
                   Int(w.dep) > before { waits[i] = Int(w.dep) - before; arrival += Int(w.dep) - before }
                arrival += Journey.shownSeconds(w)
                was = Int(w.arr)
            }
            arrival = Int((Double(arrival) / 60).rounded()) * 60
        }
        self.parts = parts
        self.timetabledArrival = UInt32(clamping: arrival)
        tellRides()
    }

    private enum Group { case ride(Int, [Kante_V1_RideLeg]), walk(Kante_V1_Walk) }

    /// A walk's time as the trip shows it: at least half a minute where it has a way to go (10 m or more), so it does
    /// not round to "0 min".
    static func shownSeconds(_ w: Kante_V1_Walk) -> Int {
        w.distanceM >= 10 ? max(30, Int(w.durationS)) : Int(w.durationS)
    }

    /// The rides it makes: the same trips on the same service days between the same stops, in order ("" with none).
    var ridesKey: String { Journey.ridesKey(api) }

    static func ridesKey(_ j: Kante_V1_Journey) -> String {
        j.legs.compactMap(\.rideLeg)
            .map { "\($0.tripID)|\($0.serviceDate)|\($0.from.seq)|\($0.to.seq)" }
            .joined(separator: " ")
    }

    /// The rides that make a journey what it is: a bus, tram or metro (or a call bus) to the first of the others or
    /// from the last is only the way to it, and left out ("" when that leaves out nothing).
    var coreKey: String {
        let legs = api.legs.compactMap(\.rideLeg)
        let local: Set<Kante_V1_Mode> = [.bus, .tram, .metro, .onDemand]
        var a = 0, b = legs.count
        while a < b, local.contains(legs[a].line.mode) { a += 1 }
        while b > a, local.contains(legs[b - 1].line.mode) { b -= 1 }
        if a >= b || (a == 0 && b == legs.count) { return "" }
        return legs[a ..< b].map { "\($0.tripID)|\($0.serviceDate)|\($0.from.seq)|\($0.to.seq)" }.joined(separator: " ")
    }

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
