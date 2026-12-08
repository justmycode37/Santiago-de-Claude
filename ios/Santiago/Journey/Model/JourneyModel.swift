import CoreLocation
import Foundation

// A journey as the app keeps it (`Journey` of src/engine-journey.ts): the engine's journey with its legs laid out as
// the trip is shown. Rides you stay seated on while the vehicle goes on as another trip are one ride; a change at the
// very same boarding point has no walk. Times are Unix seconds, as the engine sends them.

nonisolated extension Kante_V1_Leg {
    var rideLeg: Kante_V1_RideLeg? { if case .ride(let r)? = kind { return r } else { return nil } }
    var walkLeg: Kante_V1_Walk? { if case .walk(let w)? = kind { return w } else { return nil } }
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

    /// Minutes late (0 without a forecast beside the timetable's): an extra journey's live time with no timetable
    /// time to be late against is not one.
    func lateMinutes(arrival: Bool) -> Int {
        let expected = arrival ? expectedArr : expectedDep, aimed = arrival ? timetabledArr : timetabledDep
        guard live, let expected, let aimed else { return 0 }
        return Int((Double(Int(expected) - Int(aimed)) / 60).rounded())
    }

    /// The platform or stop edge, as the engine names it: "7", "H"; nil where it only knows the stop.
    var edgeLabel: String? {
        let exact = quay.precision == .edge || (quay.precision == .edgeAtStation && !quay.label.isEmpty)
        return exact && !quay.label.isEmpty ? quay.label : nil
    }
}

nonisolated enum Station {
    /// "st:Parentch:1:sloid:7000" → "8507000".
    static func uic(of stationID: String) -> String? {
        let prefix = "st:Parentch:1:sloid:"
        guard stationID.hasPrefix(prefix), let n = Int(stationID.dropFirst(prefix.count)), n < 100_000 else { return nil }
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

    var from: Kante_V1_StopCall { stops[0] }
    var to: Kante_V1_StopCall { stops[stops.count - 1] }
    var intermediate: ArraySlice<Kante_V1_StopCall> { stops.dropFirst().dropLast() }
    var cancelled: Bool { legs.contains { $0.cancelled } }
    var headwayS: UInt32? { legs.compactMap { $0.hasHeadwayS && $0.headwayS > 0 ? $0.headwayS : nil }.first }
    /// Every call of every leg, in order (the stops of `stops` plus the ones skipped today).
    var mode: Kante_V1_Mode { legs[0].line.mode }

    init(legs: [Kante_V1_RideLeg]) {
        var stops: [Kante_V1_StopCall] = []
        for (n, leg) in legs.enumerated() {
            let calls = [leg.from] + leg.intermediate + [leg.to]
            for (k, call) in calls.enumerated() {
                if call.skipped && k > 0 && k < calls.count - 1 { continue } // the vehicle does not stop there today
                if n > 0 && k == 0, var at = stops.popLast() {
                    // the stop where the trip changes: arrives on one trip, leaves on the next
                    let old = at
                    at = call
                    if old.hasArr { at.arr = old.arr } else { at.clearArr() }
                    if old.hasAimedArr { at.aimedArr = old.aimedArr } else { at.clearAimedArr() }
                    stops.append(at)
                    continue
                }
                stops.append(call)
            }
        }
        self.legs = legs
        self.line = ShownLine(legs[0].line, to: legs[0].headsign)
        self.headsign = legs[0].headsign
        self.stops = stops
    }

    /// The legs where the vehicle goes on as another line or to another place while you stay on board.
    var continuations: [Kante_V1_RideLeg] {
        legs.enumerated().filter { n, l in
            n > 0 && (ShownLine(l.line, to: l.headsign).label != ShownLine(legs[n - 1].line, to: legs[n - 1].headsign).label
                      || l.headsign != legs[n - 1].headsign)
        }.map(\.element)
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
    /// Its legs as the trip is shown, in order.
    var parts: [JourneyPart]
    /// When it arrives as timetabled (a later live arrival is the rides'): the last ride's arrival plus the walk after
    /// it, to the nearest minute.
    var timetabledArrival: UInt32
    /// How long it keeps the traveller outside ("Less outside"), set by the planner.
    var outside: Outside?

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
    var missedConnection: Bool { api.alerts.contains { $0.kind == .missedConnection } }

    init(_ api: Kante_V1_Journey) {
        self.api = api
        var groups: [Group] = []
        var open = false // the last group is a ride legs can be added to
        for leg in api.legs {
            if let ride = leg.rideLeg {
                if ride.stayOnBoard, open, case .ride(var legs)? = groups.last {
                    legs.append(ride)
                    groups[groups.count - 1] = .ride(legs)
                } else {
                    groups.append(.ride([ride]))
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
            case .ride(let legs): return .ride(JourneyRide(legs: legs))
            case .walk(let w): return .walk(w)
            }
        }
        var arrival = api.arr
        if let last = parts.lastIndex(where: { $0.ride != nil }), let ride = parts[last].ride {
            arrival = ride.to.timetabledArr ?? ride.to.expectedArr ?? api.arr
            for p in parts[(last + 1)...] { if let w = p.walk { arrival += UInt32(Journey.shownSeconds(w)) } }
            arrival = UInt32((Double(arrival) / 60).rounded()) * 60
        }
        self.parts = parts
        self.timetabledArrival = arrival
    }

    private enum Group { case ride([Kante_V1_RideLeg]), walk(Kante_V1_Walk) }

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
        return legs[a..<b].map { "\($0.tripID)|\($0.serviceDate)|\($0.from.seq)|\($0.to.seq)" }.joined(separator: " ")
    }

    /// The walks the journey makes that are longer than the maximum walk of Settings (to the first stop: access, from
    /// the last: egress).
    var longWalks: Set<Kante_V1_WalkKind> {
        Set(api.alerts.filter { $0.kind == .longWalk && $0.hasLeg && Int($0.leg) < api.legs.count }
            .compactMap { api.legs[Int($0.leg)].walkLeg?.kind })
    }

    /// The first time of the journey as a headline: "14:05 – 15:10 · IC 8 → Tram 6".
    var headline: String {
        let lines = rides.map { $0.line.label }.joined(separator: " → ")
        return "\(SwissTime.clock(dep)) – \(SwissTime.clock(timetabledArrival)) · \(lines.isEmpty ? "On foot" : lines)"
    }
}
