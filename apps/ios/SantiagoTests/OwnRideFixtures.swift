// LOGIC_TEST
import CoreLocation
import Foundation
@testable import Santiago

/// Rides to replay: a vehicle that really goes somewhere, a phone in it whose fixes are as wrong, as late and as often missing as real ones, and what the engine says of the vehicles around.
nonisolated struct Dice: RandomNumberGenerator {
    var state: UInt64
    init(_ seed: Int) {
        state = UInt64(seed) &* 0x9E37_79B9_7F4A_7C15 &+ 0xD1B5_4A32_D192_ED03
    }
    mutating func next() -> UInt64 {
        state ^= state << 13; state ^= state >> 7; state ^= state << 17; return state
    }
    mutating func share() -> Double {
        Double(next() >> 11) / Double(1 << 53)
    }
    mutating func bell(_ sigma: Double = 1) -> Double {
        sigma * (-2 * log(max(1e-12, share())))
            .squareRoot() * cos(2 * .pi * share())
    }
}

/// A line in the country, measured in metres, and others beside it.
nonisolated struct RideLine: Sendable {
    let line: LiveLine
    var length: Double { line.lengthKm * 1000 }
    init(_ points: [CLLocationCoordinate2D]) {
        line = LiveLine(points)
    }

    /// Bends to and fro as railways do.
    static func bends(
        _ metres: Double,
        from zero: CLLocationCoordinate2D = CLLocationCoordinate2D(latitude: 46.9, longitude: 7.5),
        course: Double = 60,
        swing: Double = 35,
        every: Double = 2600
    ) -> RideLine {
        var p = zero, out = [zero], m = 0.0
        while m < metres {
            let step = min(25, metres - m), c = (course + swing * sin(2 * .pi * m / every)) * .pi / 180
            p = LiveGeo.offset(p, east: sin(c) * step, north: cos(c) * step)
            m += step
            out.append(p)
        }
        return RideLine(out)
    }
    /// So many metres to the right of it all along.
    func beside(_ right: Double) -> RideLine {
        let p = line.points
        return RideLine(p.indices.map { k in
            let v = LiveGeo.xy(p[min(k + 1, p.count - 1)], from: p[max(0, k - 1)]), l = max(hypot(v.x, v.y), 0.001)
            return LiveGeo.offset(p[k], east: v.y / l * right, north: -v.x / l * right)
        })
    }
    var back: RideLine { RideLine(line.points.reversed()) }
    func at(_ s: Double) -> CLLocationCoordinate2D {
        line.point(atKm: s / 1000)!
    }
    func course(_ s: Double) -> Double {
        LiveGeo.bearing(at(max(0, s - 5)), at(min(length, s + 5)))
    }
}

/// What a vehicle does second by second: its place and speed ten times a second.
nonisolated struct RealRide: Sendable {
    let line: RideLine, stops: [Double], from: Double
    private(set) var s: [Double] = [], v: [Double] = []
    private(set) var arr: [Double] = [], dep: [Double] = []

    /// - Parameters:
    ///   - stops: metres; it starts at the first and ends at the last
    ///   - halts: where it stands on the open track, and for how long
    ///   - dwells: how long it stands at a stop, by its number, where that is not `dwell`
    ///   - passes: the stops it runs through, by their number: on request, and nobody wanted it
    init(
        _ line: RideLine,
        stops: [Double],
        passes: Set<Int> = [],
        from: Double,
        cruise: Double = 30,
        accel: Double = 0.6,
        brake: Double = 0.65,
        dwell: Double = 40,
        dwells: [Int: Double] = [:],
        waits: Double = 30,
        halts: [(at: Double, for: Double)] = [],
        slower: [(from: Double, to: Double, cruise: Double)] = []
    ) {
        (self.line, self.stops, self.from) = (line, stops, from)
        var s = stops[0], v = 0.0, t = from, next = 1, wait = waits, open = halts
        arr = [from]
        func note() {
            self.s.append(s); self.v.append(v)
        }
        while next < stops.count {
            if wait > 0 { wait -= 0.1; note(); t += 0.1; if wait <= 0, dep.count < next { dep.append(t) }; continue }
            if passes.contains(next), s >= stops[next] { arr.append(t); dep.append(t); next += 1; continue }
            let halt = open.first.map(\.at) ?? .infinity, goal = min(
                stops[(next...).first { !passes.contains($0) }!],
                halt
            ), most = slower.first { s >= $0.from && s < $0.to }?.cruise ?? cruise
            let can = (2 * brake * max(0, goal - s)).squareRoot(), want = min(most, can)
            v = max(min(v + accel * 0.1, want), v - 1.1 * brake * 0.1, 0.25)
            s += v * 0.1
            t += 0.1
            if goal - s < 0.3 {
                (s, v) = (goal, 0)
                if goal == halt { wait = open.removeFirst().for }
                else { arr.append(t); wait = dwells[next] ?? dwell; next += 1 }
            }
            note()
        }
        for _ in 0 ..< 1200 { note() }
    }
    var end: Double { from + Double(s.count) / 10 }
    private func k(_ t: Double) -> Int {
        min(s.count - 1, max(0, Int((t - from) * 10)))
    }
    func at(_ t: Double) -> Double {
        let x = min(Double(s.count - 1), max(0, (t - from) * 10)), i = Int(x), j = min(i + 1, s.count - 1)
        return s[i] + (s[j] - s[i]) * (x - Double(i))
    }
    func speed(_ t: Double) -> Double {
        v[k(t)]
    }

    /// What the engine says of it: when it thinks it is where. `off`: by how many seconds it is wrong at each stop, more or less; `late`: all along.
    /// `beside`: how many metres before or behind its place at the platform it halts, more or less.
    func hops(
        _ dice: inout Dice,
        off: Double = 12,
        late: Double = 0,
        beside: Double = 15,
        on engine: RideLine? = nil,
        mode: Kante_V1_Mode = .rail
    ) -> [VehicleHop] {
        let engine = engine ?? line
        var last = -Double.infinity, out: [VehicleHop] = []
        let stops = stops.enumerated().map { min(
            engine.length,
            max(0, $0.element + ($0.offset == 0 ? 0 : dice.bell(beside)))
        ) }
        for k in 0 ..< (stops.count - 1) {
            let dep = max(last + 10, dep[k] + late + dice.bell(off)), arr = max(
                dep + 20,
                arr[k + 1] + late + dice.bell(off)
            )
            last = arr
            let a = stops[k], b = stops[k + 1]
            let points = [engine.at(a)] + zip(engine.line.points, engine.line.cum)
                .filter { $0.1 * 1000 > a + 1 && $0.1 * 1000 < b - 1 }.map(\.0) + [engine.at(b)]
            out.append(VehicleHop(
                from: points[0],
                to: points.last!,
                dep: dep,
                arr: arr,
                nextSeq: k + 1,
                way: HopWayData(path: Polyline.encode(points, precision: Polyline.hopPrecision)),
                mode: mode
            ))
        }
        return out
    }
}

/// The phone: where it sits in the vehicle, and what its GPS makes of that.
nonisolated struct RidePhone: Sendable {
    /// Metres ahead of the middle of the vehicle.
    var seat = 0.0
    /// How accurate it says it is, from and to (m).
    var accuracy = 5.0 ... 12.0
    /// Where there is no signal (metres of the line, or seconds since the start).
    var tunnels: [ClosedRange<Double>] = [], gaps: [ClosedRange<Double>] = []
    var hasSpeed = true
    /// Metres to the right of the line: a car on the road beside it.
    var right = 0.0
    /// The harder things. Errors that stay: so many metres off in one direction (degrees), for so long, while it says 20 m.
    var stays: [(from: Double, for: Double, metres: Double, to: Double)] = []
    /// The share of the fixes that are a cell tower's: 200 to 500 m off, and some of them do not say so.
    var towers = 0.0
    /// Seconds from one fix to the next; nil: a second.
    var every: ClosedRange<Double>?
    var hasCourse = true
    /// Seconds after which it comes.
    var delay: ClosedRange<Double>?
    /// From so many seconds after the start on, for so long, the speed is wrong by so much (m/s), and may be as it says.
    var speedOff: (from: Double, for: Double, by: Double, accuracy: Double)?
    /// Who gets up and walks through the vehicle: from when, how fast, for how long.
    var walks: [(from: Double, speed: Double, for: Double)] = []

    func seat(_ t: Double) -> Double {
        walks.reduce(seat) { $0 + $1.speed * min($1.for, max(0, t - $1.from)) }
    }

    /// When each fix comes, and what it says.
    func fixes(of r: RealRide, _ dice: inout Dice) -> [(comes: Double, fix: LiveFix)] {
        var out: [(comes: Double, fix: LiveFix)] = [], e = dice.bell(4), n = dice.bell(4), t = r.from + 0.3, rough = 0.0
        while t < r.end {
            defer {
                t += every.map { $0.lowerBound + ($0.upperBound - $0.lowerBound) * dice.share() } ?? 1 + dice
                    .bell(0.02)
            }
            let s = r.at(t) + seat(t), stay = stays.first { t - r.from >= $0.from && t - r.from < $0.from + $0.for },
                isTower = towers > 0 && dice.share() < towers
            var acc = accuracy.lowerBound + (accuracy.upperBound - accuracy.lowerBound) * dice.share()
            // (what it is off changes slowly, and jumps about a little)
            e = e * 0.96 + dice.bell(0.28 * acc * 0.5); n = n * 0.96 + dice.bell(0.28 * acc * 0.5)
            if tunnels.contains(where: { $0.contains(s) }) || gaps
                .contains(where: { $0.contains(t - r.from) }) { rough = 3; continue }
            // (the first ones after a tunnel are worse)
            let bad = rough > 0 ? 25.0 : 0
            rough -= 1
            let c = r.line.course(min(max(0, s), r.line.length)), rad = c * .pi / 180, inside = min(
                max(0, s),
                r.line.length
            ), over = s - inside
            var p = r.line.at(inside)
            p = LiveGeo.offset(p, east: sin(rad) * over + cos(rad) * right, north: cos(rad) * over - sin(rad) * right)
            p = LiveGeo.offset(p, east: e + dice.bell(1) + dice.bell(bad), north: n + dice.bell(1) + dice.bell(bad))
            if let stay { p = LiveGeo.offset(
                p,
                east: stay.metres * sin(stay.to * .pi / 180),
                north: stay.metres * cos(stay.to * .pi / 180)
            ); acc = 20 }
            if isTower {
                let far = 200 + 300 * dice.share(), to = 2 * .pi * dice.share()
                p = LiveGeo.offset(p, east: far * sin(to), north: far * cos(to))
                acc = dice.share() < 0.3 ? 45 : far
            }
            let v = abs(r.speed(t - 0.4) + walks
                .reduce(0) { $0 + (t > $1.from && t < $1.from + $1.for ? $1.speed : 0) })
            let hasSpeed = hasSpeed && !isTower,
                off = speedOff.flatMap { t - r.from >= $0.from && t - r.from < $0.from + $0.for ? $0 : nil }
            out.append((
                t +
                    (delay.map { $0.lowerBound + ($0.upperBound - $0.lowerBound) * dice.share() } ?? 0.3 + 1.2 * dice
                        .share()),
                LiveFix(
                    coordinate: p,
                    accuracy: acc + bad * 1.5,
                    time: t * 1000,
                    speed: hasSpeed ? max(0, (v < 0.2 ? abs(dice.bell(0.1)) : v + dice.bell(0.35)) + (off?.by ?? 0)) :
                        nil,
                    course: hasSpeed && hasCourse && v > 1.5 ? LiveGeo.norm(c + dice.bell(4)) : nil,
                    speedAccuracy: hasSpeed ? off?.accuracy ?? 0.5 : nil
                )
            ))
        }
        return out.sorted { $0.comes < $1.comes }
    }
}

nonisolated func whole(_ x: Double) -> String {
    x.isFinite ? "\(Int(x.rounded()))" : "-"
}
nonisolated func share(_ x: [Double], _ p: Double) -> Double {
    x.isEmpty ? .nan : x.sorted()[min(
        x.count - 1,
        Int(Double(x.count) * p)
    )]
}
