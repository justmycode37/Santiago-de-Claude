import CoreLocation
import Foundation

// "Less outside": how long a journey keeps you outside, and which journey to show first when that matters
// (apps/web/src/outside.ts, docs/less-outside.md; the weights and the chances of missing a change are those measured in
// engine/tools/outside/RESULTS.md).
//
// A journey is outside where it walks in the open or under a roof (arcades, the roof of a stop), and where it waits at
// a stop that is open or roofed. Walking indoors or underground, riding, and waiting in the vehicle that already
// stands at the stop are not. What is over a boarding point is OpenStreetMap's (journey-shelter.json): a stop it says
// nothing about counts as open.
//
// The journey shown first is the one with the least `arrival + 2 × minutes outside (weighted)`, arriving at most
// 10 minutes after the quickest, where each change also counts what missing it would cost.

/// What is over the traveller: the open sky, a roof (arcade, a stop's roof), underground, indoors, a vehicle.
nonisolated enum Cover: String, Sendable {
    case open, roof, under, indoor, vehicle

    /// How cold it is there: open 1, roof ½, underground ¼, indoors and in a vehicle 0.
    var weight: Double {
        switch self {
        case .open: return 1
        case .roof: return 0.5
        case .under: return 0.25
        case .indoor, .vehicle: return 0
        }
    }
}

/// A stretch of time of a journey under one cover, Unix seconds.
nonisolated struct OutsideSpan: Sendable, Equatable {
    var t0: Double
    var t1: Double
    var cover: Cover
}

/// The wait before boarding one ride.
nonisolated struct OutsideWait: Sendable, Equatable {
    /// The ride's place among the journey's rides.
    var ride: Int
    /// Seconds waited at the stop, not in the vehicle.
    var secs: Double
    var cover: Cover
    /// Seconds' walk to the nearest indoor space, when one is near.
    var refugeS: Double?
    /// The wait is long enough to spend most of it there.
    var refuge: Bool
}

/// A journey's time outside.
nonisolated struct Outside: Sendable {
    /// Seconds in the open or under a roof.
    var secs: Double
    /// Seconds weighted by how cold it is there.
    var cost: Double
    /// What a missed change is expected to cost: seconds later, and weighted seconds outside.
    var riskS: Double
    var riskCost: Double
    var spans: [OutsideSpan]
    var waits: [OutsideWait]

    /// Whole minutes outside, for a row.
    var minutes: Int { Int((secs / 60).rounded()) }
}

nonisolated extension Outside {
    /// The engine's word. `cost`: how it weighed it.
    init(_ o: Kante_V1_Outside, cost: Double) {
        self.init(secs: o.secs, cost: cost, riskS: 0, riskCost: 0, spans: [], waits: o.waits.map { w in
            OutsideWait(
                ride: Int(w.ride),
                secs: Double(w.secs),
                cover: Cover(w.cover),
                refugeS: w.hasRefugeS ? Double(w.refugeS) : nil,
                refuge: w.refuge
            )
        })
    }
}

nonisolated extension Cover {
    init(_ c: Kante_V1_StopCover) {
        switch c {
        case .roof: self = .roof
        case .underground: self = .under
        case .indoors: self = .indoor
        default: self = .open
        }
    }
}

/// What is over each boarding point: keyed by SLOID without "ch:1:sloid:", with the seconds' walk to an indoor space.
nonisolated struct Shelter: Sendable {
    var covers: [String: (Cover, Double?)]

    static let empty = Shelter(covers: [:])

    /// The data bundled with the app; empty (every stop counts as open) when it cannot be read.
    static let bundled: Shelter = {
        guard let url = Bundle.main.url(forResource: "journey-shelter", withExtension: "json")
            ?? Bundle.main.url(forResource: "journey-shelter", withExtension: "json", subdirectory: "Data/Journey"),
            let data = try? Data(contentsOf: url), let s = try? Shelter(json: data) else { return .empty }
        return s
    }()

    init(covers: [String: (Cover, Double?)]) {
        self.covers = covers
    }

    init(json: Data) throws {
        struct File: Decodable { var s: String }
        self.init(packed: try JSONDecoder().decode(File.self, from: json).s)
    }

    /// The web's packed form (`shelterOf` of apps/web/src/outside.ts): "10 0:1751r43,0:19o62;3 …": per stop the step from the
    /// number before, then its boarding points with a letter for the cover and the seconds to an indoor space.
    init(packed: String) {
        var out: [String: (Cover, Double?)] = [:]
        var stop = 0
        for line in packed.split(separator: ";") {
            let parts = line.split(separator: " ", maxSplits: 1)
            guard parts.count == 2, let step = Int(parts[0]), step >= 0, step < 10_000_000 else { continue }
            stop += step
            for p in parts[1].split(separator: ",") {
                guard let at = p.firstIndex(where: { $0.isASCII && $0.isLowercase }) else { continue }
                let quay = p[..<at], refuge = p[p.index(after: at)...]
                guard quay.allSatisfy({ $0.isNumber || $0 == ":" || $0 == "A" }),
                      refuge.allSatisfy(\.isNumber) else { continue }
                let cover: Cover = ["o": .open, "r": .roof, "u": .under, "i": .indoor][p[at]] ?? .open
                out[quay.isEmpty ? "\(stop)" : "\(stop):\(quay)"] = (cover, Double(refuge))
            }
        }
        covers = out
    }

    /// What is over a boarding point (its quay id, an SLOID): the stop's, else "open".
    func cover(of quay: String?) -> (Cover, Double?) {
        guard let quay, !quay.isEmpty else { return (.open, nil) }
        let id = quay.hasPrefix("ch:1:sloid:") ? String(quay.dropFirst("ch:1:sloid:".count)) : quay
        if let c = covers[id] { return c }
        if let stop = id.split(separator: ":").first, let c = covers[String(stop)] { return c }
        return (.open, nil)
    }
}

nonisolated enum OutsideModel {
    /// Minutes outside are worth this many minutes of arriving later.
    static let worth = 2.0
    /// The most the journey shown first may arrive after the quickest, seconds.
    static let capS = 600.0
    /// Seconds kept in hand at the stop after coming back from the indoor space.
    static let refugeMarginS = 60.0
    // The chance a change is missed, by the seconds it leaves: 0–29, 30–59, 60–119, 120–239, 240–479, 480 or more
    // (measured against the Ist-Daten, November–December 2026).
    static let slackS: [Double] = [0, 30, 60, 120, 240, 480]
    static let pMissByBand: [Double] = [0.49, 0.32, 0.2, 0.12, 0.06, 0.03]

    static func pMiss(_ slack: Double) -> Double {
        var i = 0
        while i + 1 < slackS.count && slack >= slackS[i + 1] { i += 1 }
        return pMissByBand[i]
    }

    /// How often the ride's line runs, seconds (frequency-based trips say so; else by its mode), at most 30 minutes.
    static func headway(_ ride: JourneyRide) -> Double {
        if let h = ride.headwayS { return Double(min(h, 1800)) }
        let cat = ride.legs[0].line.category.uppercased()
        switch ride.legs[0].line.mode {
        case .tram, .metro: return 450
        case .bus: return 600
        case .rail: return cat == "S" || cat == "SN" ? 900 : 1800
        default: return 900
        }
    }

    // MARK: A walk's cover

    /// Each stretch between two points of the walk is under what the engine says (covered: arcade, passage,
    /// underpass, indoors), or underground where its floors are below the street; its seconds are the walk's, by
    /// distance.
    static func walkSpans(_ w: Kante_V1_Walk) -> [OutsideSpan] {
        let t0 = Double(w.dep), t1 = Double(w.arr), secs = max(0, t1 - t0)
        if secs == 0 { return [] }
        let pts = Polyline.decode(w.geometry)
        if w.approximate || pts.count < 2 { return [OutsideSpan(t0: t0, t1: t1, cover: .open)] }
        var kind: [Int: Kante_V1_CoverKind] = [:]
        // (only the stretches the walk has: a `to` far past its end would be counted through one by one)
        let stretches = pts.count - 1
        for c in w.covered where c.to > c.from && Int(c.from) < stretches {
            for i in Int(c.from) ..< min(Int(c.to), stretches) { kind[i] = c.kind }
        }
        func level(_ i: Int) -> Double {
            i < w.levels.count && w.levels[i].hasLevel ? Double(w.levels[i].level) : 0
        }
        var seg: [(m: Double, cover: Cover)] = []
        for i in 0 ..< (pts.count - 1) {
            let m = distanceM(pts[i], pts[i + 1])
            let k = kind[i]
            let cover: Cover
            if k == .indoors { cover = .indoor }
            else if k == .underpass || (level(i) + level(i + 1)) / 2 < 0 { cover = .under }
            else if k == .arcade || k == .passage { cover = .roof }
            else { cover = .open }
            seg.append((m, cover))
        }
        let total = seg.reduce(0) { $0 + $1.m }
        if !(total > 0) { return [OutsideSpan(t0: t0, t1: t1, cover: .open)] }
        var out: [OutsideSpan] = []
        var t = t0
        for x in seg {
            let d = secs * x.m / total
            if var last = out.last, last.cover == x.cover {
                last.t1 = t + d
                out[out.count - 1] = last
            } else if d > 0 {
                out.append(OutsideSpan(t0: t, t1: t + d, cover: x.cover))
            }
            t += d
        }
        return out
    }

    /// Metres between two points (haversine).
    static func distanceM(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let r = 6_371_000.0, rad = Double.pi / 180
        let dLat = (b.latitude - a.latitude) * rad, dLon = (b.longitude - a.longitude) * rad
        let h = sin(dLat / 2) * sin(dLat / 2) + cos(a.latitude * rad) * cos(b.latitude * rad) * sin(dLon / 2) *
            sin(dLon / 2)
        return 2 * r * asin(min(1, sqrt(h)))
    }

    // MARK: A journey

    private static func time(_ c: Kante_V1_StopCall, arrival: Bool) -> Double? {
        let t = arrival ? (c.expectedArr ?? c.timetabledArr) : (c.expectedDep ?? c.timetabledDep)
        return t.map(Double.init)
    }

    /// A journey's time outside, by its expected times.
    static func outside(of j: Journey, shelter: Shelter) -> Outside {
        var spans: [OutsideSpan] = [], waits: [OutsideWait] = []
        var t: Double?
        var riskS = 0.0, riskCost = 0.0
        var rideIndex = -1
        for part in j.plannedParts {
            switch part {
            case .walk(let w):
                spans.append(contentsOf: walkSpans(w))
                t = Double(w.arr)
            case .ride(let ride):
                rideIndex += 1
                let dep = time(ride.from, arrival: false)
                let (cover, refugeS) = shelter.cover(of: ride.from.quay.id)
                if let dep, let t0 = t, dep > t0 {
                    // the vehicle already standing at the stop is waited in
                    let vArr = time(ride.from, arrival: true)
                    let inVehicle = vArr.map { $0 < dep ? dep - max(t0, $0) : 0 } ?? 0
                    let secs = dep - t0 - max(0, inVehicle)
                    let refuge = refugeS
                        .map { cover != .indoor && secs >= 2 * $0 + refugeMarginS && cover.weight > 0 } ?? false
                    if secs > 0 {
                        waits.append(OutsideWait(
                            ride: rideIndex,
                            secs: secs,
                            cover: cover,
                            refugeS: refugeS,
                            refuge: refuge
                        ))
                        if refuge, let r = refugeS {
                            let end = dep - inVehicle
                            spans.append(contentsOf: [
                                OutsideSpan(t0: t0, t1: t0 + r, cover: .open),
                                OutsideSpan(t0: t0 + r, t1: end - r - refugeMarginS, cover: .indoor),
                                OutsideSpan(t0: end - r - refugeMarginS, t1: end - refugeMarginS, cover: .open),
                                OutsideSpan(t0: end - refugeMarginS, t1: end, cover: cover),
                            ])
                        } else {
                            spans.append(OutsideSpan(t0: t0, t1: t0 + secs, cover: cover))
                        }
                    }
                    if inVehicle > 0 { spans.append(OutsideSpan(t0: dep - inVehicle, t1: dep, cover: .vehicle)) }
                }
                // a change (not the first ride): what missing it is expected to cost
                if rideIndex > 0, let dep, let t0 = t {
                    let p = pMiss(dep - t0), h = headway(ride)
                    riskS += p * h
                    riskCost += p * h * cover.weight
                }
                if let dep, let arr = time(ride.to, arrival: true) {
                    spans.append(OutsideSpan(t0: dep, t1: arr, cover: .vehicle))
                    t = arr
                }
            }
        }
        let out = spans.filter { $0.t1 > $0.t0 }
        return Outside(
            secs: out.reduce(0) { $0 + ($1.cover == .open || $1.cover == .roof ? $1.t1 - $1.t0 : 0) },
            cost: out.reduce(0) { $0 + $1.cover.weight * ($1.t1 - $1.t0) },
            riskS: riskS, riskCost: riskCost, spans: out, waits: waits
        )
    }

    /// Of the journeys, the one to show first for less time outside; `fastest` is the one shown first otherwise (the
    /// one that arrives first, or with `arriveBy` the one that leaves last).
    static func pickLessOutside(_ list: [Journey], fastest: Journey, arriveBy: Bool, shelter: Shelter) -> Journey {
        var best = fastest, bestC = Double.infinity
        for j in list {
            if arriveBy ? Double(j.dep) < Double(fastest.dep) - capS : Double(j.arr) > Double(fastest.arr) +
                capS { continue }
            let o = outside(of: j, shelter: shelter)
            // (leaving earlier than the quickest costs the minutes it is earlier; arriving by a time, leaving earlier
            // is the cost)
            let base = arriveBy ? -Double(j.dep) : Double(j.arr) + max(0, Double(fastest.dep) - Double(j.dep))
            let c = base + o.riskS + worth * (o.cost + o.riskCost)
            if c < bestC - 1e-6 { best = j; bestC = c }
        }
        return best
    }
}
