import CoreLocation
import Foundation

// A journey laid out for following it (src/app/journey-steps.ts steps, src/app/tracking.ts tripLayout / stopKms / timeProgress /
// vehicleState): its steps end to end, each with its line on the map, its times as the live data has them, and for a ride its
// stops along the way. All pure: the tracking screen and the tests read the same thing.

/// A stop of a ride, with where it is along the ride's line and its times (Unix seconds, expected).
nonisolated struct TripStop: Sendable, Equatable {
    var name: String
    var station: String
    /// The trip the vehicle arrives on and its call's seq there, and the trip it leaves on (they differ where a vehicle goes
    /// on as another trip and you stay seated).
    var arrTrip: String?
    var arrSeq: Int?
    var depTrip: String?
    var depSeq: Int?
    /// Km along the ride's line.
    var km: Double
    var arr: Double?
    var dep: Double?
    var aimedArr: Double?
    var aimedDep: Double?
    var live: Bool
    var platform: String
    /// The platform as timetabled where it has changed.
    var plannedPlatform: String?
    var position: CLLocationCoordinate2D
    /// The quay the call is at (the engine's id), to ask for a walk to the platform itself.
    var quay = ""

    static func == (a: TripStop, b: TripStop) -> Bool {
        a.station == b.station && a.km == b.km && a.arr == b.arr && a.dep == b.dep && a.platform == b.platform && a.arrSeq == b.arrSeq && a.depSeq == b.depSeq
    }

    /// The expected time of arrival, falling back on the departure.
    var expectedArr: Double? { arr ?? dep }
    var expectedDep: Double? { dep ?? arr }
    var delayArrMin: Int { Self.minutes(arr, aimedArr) }
    var delayDepMin: Int { Self.minutes(dep, aimedDep) }
    private static func minutes(_ a: Double?, _ b: Double?) -> Int { a != nil && b != nil ? Int(((a! - b!) / 60).rounded()) : 0 }
}

/// One step of the trip, in order: a ride, a walk (to the first stop, or from the last), or a change.
nonisolated struct TripStep: Sendable {
    enum Kind: Sendable { case ride, walk, change }

    var index: Int
    var kind: Kind
    var line: LiveLine
    /// When the step starts and ends (Unix seconds, expected); a walk to a ride or a change ends when the ride leaves.
    var t0: Double?
    var t1: Double?
    /// The walk's own time (s), and whether it is only a straight line (no way found).
    var walkS: Double = 0
    var approximate = false
    /// The last walk of the trip (to the destination).
    var isFinal = false
    var destination: String = ""
    // A ride:
    var shown: ShownLine?
    var headsign = ""
    var stops: [TripStop] = []
    /// `tripID|serviceDate` of each trip the ride goes on as (more than one where you stay seated).
    var trips: [String] = []
    var cancelled = false
    /// The ride you are on already (planned from on board).
    var onboard = false
    /// The mode, to size the pace.
    var mode: LineMode = .bus

    var isRide: Bool { kind == .ride }
    var rideFrom: TripStop? { stops.first }
    var rideTo: TripStop? { stops.last }
    /// When the ride leaves where it is boarded (expected).
    var departs: Double? { stops.first?.expectedDep }
    var arrives: Double? { stops.last?.expectedArr }
}

nonisolated struct TripPlan: Sendable {
    var steps: [TripStep]
    /// Where the trip ends: the destination, or where its last line ends.
    var destination: CLLocationCoordinate2D?
    var destinationName: String
    /// The steps' lengths (km) and where each starts (km), laid end to end.
    private(set) var lens: [Double] = []
    private(set) var km0: [Double] = []
    private(set) var total = 0.0

    init(steps: [TripStep], destination: CLLocationCoordinate2D?, destinationName: String) {
        self.steps = steps
        self.destination = destination
        self.destinationName = destinationName
        layout()
    }

    mutating func layout() {
        lens = steps.map { $0.line.lengthKm }
        km0 = []
        total = 0
        for l in lens { km0.append(total); total += l }
    }

    func nextRide(after i: Int) -> TripStep? { steps.dropFirst(i + 1).first(where: \.isRide) }
    func previousRide(before i: Int) -> TripStep? { steps[..<i].last(where: \.isRide) }

    /// Where the trip's line ends: the door or the place of its last walk, else where its last ride ends.
    var end: CLLocationCoordinate2D? { steps.last(where: { !$0.line.isEmpty })?.line.points.last }

    /// The first time of the trip, for `isLive`.
    var firstTime: Double? { steps.compactMap(\.t0).first }
    var lastTime: Double? { steps.reversed().compactMap(\.t1).first }

    /// The trip is under way (or about to be): only then does GPS move you along it, so a trip planned for later is left
    /// alone: from 30 minutes before it starts to 30 minutes after it ends.
    func isLive(now: Double) -> Bool {
        guard let first = firstTime, let last = lastTime else { return false }
        return now >= first - 30 * 60 && now <= last + 30 * 60
    }
}

// MARK: Building it from a journey

nonisolated extension TripPlan {
    init(journey: Journey, destinationName: String) {
        var steps: [TripStep] = []
        let parts = journey.parts
        for (i, part) in parts.enumerated() {
            switch part {
            case .ride(let r):
                steps.append(Self.rideStep(index: i, ride: r))
            case .walk(let w):
                let path = Polyline.decode(w.geometry)
                let pts = path.count >= 2 ? path : [w.from.pos.coordinate, w.to.pos.coordinate].filter { !$0.isZeroCoordinate }
                var s = TripStep(index: i, kind: w.kind == .transfer ? .change : .walk, line: LiveLine(pts))
                s.walkS = Double(Journey.shownSeconds(w))
                s.approximate = w.approximate || path.count < 2
                s.isFinal = w.kind == .egress || w.kind == .direct
                s.t0 = w.dep > 0 ? Double(w.dep) : nil
                s.destination = w.to.name
                steps.append(s)
            }
        }
        let dest = steps.reversed().first(where: { !$0.line.isEmpty })?.line.points.last
        self.init(steps: steps, destination: dest, destinationName: destinationName)
        retime()
    }

    /// A ride as a step: the line it takes, its stops along it.
    static func rideStep(index: Int, ride r: JourneyRide) -> TripStep {
        let path = JourneyGeometry.ridePath(r)
        var s = TripStep(index: index, kind: .ride, line: LiveLine(path))
        s.shown = r.line
        s.headsign = r.headsign
        s.mode = r.line.mode
        s.cancelled = r.cancelled
        s.onboard = r.legs.contains { $0.onboard }
        s.trips = r.legs.map { "\($0.tripID)|\($0.serviceDate)" }
        var stops: [TripStop] = []
        for (n, leg) in r.legs.enumerated() {
            let key = "\(leg.tripID)|\(leg.serviceDate)"
            let calls = [leg.from] + leg.intermediate + [leg.to]
            for (k, call) in calls.enumerated() {
                if call.skipped && k > 0 && k < calls.count - 1 { continue }
                var stop = tripStop(call, key: key)
                if n > 0 && k == 0, let old = stops.popLast() {
                    // the stop where the trip changes: arrives on one trip, leaves on the next
                    stop.arrTrip = old.arrTrip
                    stop.arrSeq = old.arrSeq
                    stop.arr = old.arr
                    stop.aimedArr = old.aimedArr
                }
                stops.append(stop)
            }
        }
        // each stop's km along the line: exact where the engine laid the one trip onto the rails and roads (each stop is a
        // vertex of the path), else each stop is projected onto the line drawn through them, going forward
        if r.legs.count == 1, let leg = r.legs.first, !leg.path.isEmpty, leg.pathAt.count == leg.intermediate.count + 2,
           leg.pathAt.allSatisfy({ Int($0) < s.line.points.count }) {
            let calls = [leg.from] + leg.intermediate + [leg.to]
            var kms: [Double] = []
            for (k, call) in calls.enumerated() where !(call.skipped && k > 0 && k < calls.count - 1) { kms.append(s.line.cum[Int(leg.pathAt[k])]) }
            if kms.count == stops.count { for k in stops.indices { stops[k].km = kms[k] } }
            else { project(&stops, onto: s.line) }
        } else {
            project(&stops, onto: s.line)
        }
        s.stops = stops
        s.t0 = stops.first?.expectedDep
        s.t1 = stops.last?.expectedArr
        return s
    }

    private static func tripStop(_ c: Kante_V1_StopCall, key: String) -> TripStop {
        TripStop(name: c.stopName, station: c.quay.stationID, arrTrip: key, arrSeq: Int(c.seq), depTrip: key, depSeq: Int(c.seq), km: 0,
                 arr: c.hasArr ? Double(c.arr) : nil, dep: c.hasDep ? Double(c.dep) : nil,
                 aimedArr: c.hasAimedArr ? Double(c.aimedArr) : nil, aimedDep: c.hasAimedDep ? Double(c.aimedDep) : nil,
                 live: c.live, platform: c.platform, plannedPlatform: c.hasPlannedLabel ? c.plannedLabel : nil, position: c.quay.pos.coordinate, quay: c.quay.id)
    }

    /// Each stop's km: its nearest place on the line, going forward (the line runs through every stop: the first pass, not a
    /// later one nearby).
    private static func project(_ stops: inout [TripStop], onto line: LiveLine) {
        guard line.points.count >= 2 else { for k in stops.indices { stops[k].km = 0 }; return }
        var j0 = 0
        for k in stops.indices {
            var best: (d: Double, j: Int, km: Double)?
            for j in j0..<(line.points.count - 1) {
                let q = LiveGeo.project(stops[k].position, onSegment: line.points[j], line.points[j + 1])
                if best == nil || q.d < best!.d { best = (q.d, j, line.cum[j] + q.t * (line.cum[j + 1] - line.cum[j])) }
                if q.d < 40 { break }
            }
            guard let best else { stops[k].km = line.lengthKm; continue }
            j0 = best.j
            stops[k].km = best.km
        }
    }

    // MARK: Times

    /// The walks' times follow the rides': a walk to a ride and a change last until the ride leaves, a walk from the last ride
    /// starts when it gets there.
    mutating func retime() {
        for i in steps.indices {
            if steps[i].isRide { steps[i].t0 = steps[i].departs ?? steps[i].t0; steps[i].t1 = steps[i].arrives ?? steps[i].t1; continue }
            let prev = previousRide(before: i), next = nextRide(after: i)
            if steps[i].kind == .change {
                steps[i].t0 = prev?.t1 ?? steps[i].t0
                steps[i].t1 = next?.t0
            } else if steps[i].isFinal {
                steps[i].t0 = prev?.t1 ?? steps[i].t0
                if let t0 = steps[i].t0 { steps[i].t1 = t0 + steps[i].walkS }
            } else {
                // to a ride: from when the plan sets out until the ride leaves
                if let prev { steps[i].t0 = prev.t1 }
                steps[i].t1 = next?.t0 ?? steps[i].t0.map { $0 + steps[i].walkS }
            }
        }
    }

    // MARK: Live

    /// The plan with what the engine's trips say now: the stops' times and platforms, which ride is cancelled.
    func applying(_ trips: [String: Kante_V1_Trip]) -> TripPlan {
        var out = self
        for i in out.steps.indices where out.steps[i].isRide {
            for k in out.steps[i].stops.indices {
                var stop = out.steps[i].stops[k]
                if let key = stop.arrTrip, let seq = stop.arrSeq, let c = trips[key]?.calls.first(where: { Int($0.seq) == seq }) {
                    if c.hasArr { stop.arr = Double(c.arr) }
                    if c.hasAimedArr { stop.aimedArr = Double(c.aimedArr) }
                    stop.live = c.live
                    if stop.arrTrip == stop.depTrip {
                        stop.platform = c.platform
                        stop.plannedPlatform = c.hasPlannedLabel ? c.plannedLabel : nil
                    }
                }
                if let key = stop.depTrip, let seq = stop.depSeq, let c = trips[key]?.calls.first(where: { Int($0.seq) == seq }) {
                    if c.hasDep { stop.dep = Double(c.dep) }
                    if c.hasAimedDep { stop.aimedDep = Double(c.aimedDep) }
                    stop.live = c.live
                    stop.platform = c.platform
                    stop.plannedPlatform = c.hasPlannedLabel ? c.plannedLabel : nil
                }
                out.steps[i].stops[k] = stop
            }
            out.steps[i].cancelled = out.steps[i].trips.contains { trips[$0]?.cancelled == true }
        }
        out.retime()
        return out
    }
}

// MARK: Where you are on it, by the clock and the vehicle

/// A place on the trip: the step and how many km into that step's line.
nonisolated struct TripPlace: Sendable, Equatable {
    var i: Int
    var kmIn: Double
    /// The last timed step is over.
    var ended = false
}

nonisolated extension TripPlan {
    /// Where the live timetable says you are, or nil before the trip starts. A ride's km is where its vehicle is by the live
    /// times (`vehicle`), a change's the walk's pace.
    func timeProgress(now: Double, vehicle: (TripStep, Double) -> VehiclePlace? = { _, _ in nil }) -> TripPlace? {
        var last: TripPlace?
        for (i, st) in steps.enumerated() {
            guard let t0 = st.t0, let t1 = st.t1 else { continue }
            if now < t0 { return last } // between steps: waiting where the last one ended
            let len = lens[i]
            if now >= t1 { last = TripPlace(i: i, kmIn: len); continue }
            var k: Double?
            if st.isRide { k = vehicle(st, now)?.km } else if st.kind == .change, st.walkS > 0 { k = min(1, (now - t0) / st.walkS) * len }
            if k == nil { k = (now - t0) / max(1, t1 - t0) * len }
            return TripPlace(i: i, kmIn: k!)
        }
        return last.map { TripPlace(i: $0.i, kmIn: $0.kmIn, ended: true) }
    }

    /// The ride's vehicle by its live stop times alone: at a stop while it is due there, else between two stops in proportion
    /// to time. nil: not on this part of its route.
    func timedVehicle(_ st: TripStep, now: Double) -> VehiclePlace? {
        struct P { var km: Double; var a: Double; var d: Double; var name: String }
        let pts: [P] = st.stops.compactMap { s in
            let a = s.arr ?? s.dep, d = s.dep ?? s.arr
            guard let a, let d else { return nil }
            return P(km: s.km, a: a, d: d, name: s.name)
        }
        guard pts.count >= 2, now >= pts[0].d, now <= pts[pts.count - 1].a else { return nil }
        for n in 0..<(pts.count - 1) {
            let p = pts[n], q = pts[n + 1]
            if now <= p.d { return VehiclePlace(km: p.km, at: p.name, from: nil, to: nil) }
            if now < q.a { return VehiclePlace(km: p.km + (q.km - p.km) * ((now - p.d) / max(1, q.a - p.d)), at: nil, from: p.name, to: q.name) }
        }
        let z = pts[pts.count - 1]
        return VehiclePlace(km: z.km, at: z.name, from: nil, to: nil)
    }
}

/// Where a ride's vehicle is along the ride's line: at a stop (its name), or between two.
nonisolated struct VehiclePlace: Sendable, Equatable {
    var km: Double
    var at: String?
    var from: String?
    var to: String?
}
