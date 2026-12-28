import CoreLocation
import Foundation

/// How fast trains may go on each of the survey's tracks (OpenStreetMap's `maxspeed`; `scripts/make-rail-speeds.py` makes the file and tells what is in it).
nonisolated struct RailSpeeds: Sendable {
    /// From each point of `RailTracks` to the next one, in steps of 5 km/h; 0: not known.
    private let steps: [UInt8]

    /// nil: not such a file, a damaged one, or one made for other tracks.
    init?(_ file: Data, for tracks: RailTracks) {
        guard file.count > 16, file.starts(with: Array("SNRV".utf8)) else { return nil }
        func word(_ at: Int) -> Int { Int(UInt32(littleEndian: file.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: UInt32.self) })) }
        guard word(4) == 1, word(8) == tracks.pointCount, word(12) == tracks.pointCount,
              let raw = try? (file.subdata(in: file.startIndex + 16..<file.endIndex) as NSData).decompressed(using: .zlib) as Data, raw.count == tracks.pointCount else { return nil }
        steps = Array(raw)
    }

    subscript(_ point: Int32) -> UInt8 { steps.indices.contains(Int(point)) ? steps[Int(point)] : 0 }
}

/// The tracks trains stand on at platforms whose boarding point is nearer to another one, or not clearly beside its own (`scripts/make-platform-tracks.py` makes the file and tells what is in it).
nonisolated struct PlatformTracks: Sendable {
    struct Place: Hashable, Sendable { var x: Int32, y: Int32 }
    /// A line of `RailTracks`, or two of them: those on both sides of the point.
    private var lines: [Place: [Int32]] = [:]

    /// nil: not such a file, a damaged one, or one made for other tracks.
    init?(_ file: Data, for tracks: RailTracks) {
        guard file.count > 16, file.starts(with: Array("SNPT".utf8)) else { return nil }
        func word(_ d: Data, _ at: Int) -> Int32 { Int32(littleEndian: d.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: Int32.self) }) }
        guard word(file, 4) == 1, word(file, 8) == tracks.pointCount, case let n = Int(word(file, 12)), n > 0, n < 1 << 20,
              let raw = try? (file.subdata(in: file.startIndex + 16..<file.endIndex) as NSData).decompressed(using: .zlib) as Data, raw.count == n * 16 else { return nil }
        var x: Int32 = 0, y: Int32 = 0
        for i in 0..<n {
            (x, y) = (x &+ word(raw, i * 4), y &+ word(raw, (n + i) * 4))
            let own = [word(raw, (2 * n + i) * 4), word(raw, (3 * n + i) * 4)].filter { $0 >= 0 }
            guard own.allSatisfy({ $0 < tracks.count }) else { return nil }
            lines[Place(x: x, y: y)] = own
        }
    }

    static func place(_ c: CLLocationCoordinate2D) -> Place { Place(x: Int32((c.longitude * 1e5).rounded()), y: Int32((c.latitude * 1e5).rounded())) }

    /// Which lines a platform's boarding point is known to belong to. (The engine has it to the centimetre, the table to the metre.)
    subscript(_ c: CLLocationCoordinate2D) -> [Int32] {
        guard abs(c.latitude) < 80, abs(c.longitude) < 180 else { return [] }
        let p = Self.place(c)
        for (dx, dy) in [(0, 0), (1, 0), (-1, 0), (0, 1), (0, -1), (1, 1), (1, -1), (-1, 1), (-1, -1)] as [(Int32, Int32)] { if let l = lines[Place(x: p.x + dx, y: p.y + dy)] { return l } }
        return []
    }
}

/// What is known of the survey's tracks beside where they are. Each is nil where there is no such file.
nonisolated struct RailFacts: Sendable {
    var speeds: RailSpeeds?, platforms: PlatformTracks?

    static func app(_ tracks: RailTracks) -> RailFacts {
        func file(_ name: String) -> Data? { (Bundle.main.url(forResource: name, withExtension: "bin", subdirectory: "Data/Map") ?? Bundle.main.url(forResource: name, withExtension: "bin")).flatMap { try? Data(contentsOf: $0) } }
        return RailFacts(speeds: file("rail-speeds").flatMap { RailSpeeds($0, for: tracks) }, platforms: file("platform-tracks").flatMap { PlatformTracks($0, for: tracks) })
    }
}

/// What the survey knows of the tracks along a way, every `step` metres: how high they are, and how fast trains may go there.
nonisolated final class WaySurvey: Sendable {
    static let step = 20.0
    /// Metres above the sea; not a number where no track is known.
    let sea: [Float]
    /// Steps of 5 km/h; 0: not known.
    let limits: [UInt8]

    init(sea: [Float], limits: [UInt8]) { (self.sea, self.limits) = (sea, limits) }

    init?(_ line: LiveLine, _ tracks: RailTracks, _ speeds: RailSpeeds?) {
        guard let t = RideTrack(line, .rail, tracks, step: Self.step) else { return nil }
        sea = t.sea.map(Float.init)
        limits = t.points.map { p in p < 0 ? 0 : speeds?[p] ?? 0 }
    }

    /// How high it is so many metres along the way.
    func sea(at metres: Double) -> Double? {
        guard !sea.isEmpty, metres > -Self.step, metres < Double(sea.count) * Self.step else { return nil }
        let h = sea[min(sea.count - 1, max(0, Int((metres / Self.step).rounded())))]
        return h.isNaN ? nil : Double(h)
    }
}

nonisolated extension RideWay {
    /// How high the survey has the track so many metres along the ways; nil: not known.
    func sea(at metres: Double) -> Double? {
        if metres < 0, let behind { return behind.survey?.sea(at: back + metres) }
        if metres > length, let next { return next.survey?.sea(at: metres - length) }
        return now.survey?.sea(at: metres)
    }
}

/// How a train runs from one stop to the next, as those who drive it do: away from the platform as its engine can, as fast as the line lets it, slower where that is slower, and braking into the
/// stop. As a share of the way for each share of the time: all of it is as much slower than the fastest run as the timetable leaves (measured on 820 hops: some 9 %, the same on short and long ones).
nonisolated final class TrainRun: Sendable, Equatable {
    /// Shares of the time and of the way, and the speed there, shares of the way in all of the time. In between it speeds up or brakes evenly.
    private let times: [Double], places: [Double], speeds: [Double]
    /// Seconds of the fastest run; nil: part of the way is not known.
    let least: Double?
    static func == (a: TrainRun, b: TrainRun) -> Bool { a === b || a.times == b.times && a.places == b.places }

    /// How much longer than the fastest run a train takes, mostly.
    private static let ease = 1.03...1.25
    /// How fast any may go (m/s), and most lines let them; and what is not known is never taken for slower than the last.
    private static let most = (long: 200 / 3.6, regional: 160 / 3.6), usual = (long: 140 / 3.6, regional: 110 / 3.6), slowest = 8.0
    /// Watts for each kilogram, and metres of train that have to be past a slow place.
    private static let power = (long: 8.0, regional: 11.0), metres = (long: 300.0, regional: 150.0)
    /// Metres from one look to the next.
    private static let step = 25.0

    /// - Parameters:
    ///   - motion: the engine's: how long the way is, and how such trains speed up and brake
    ///   - seconds: from stop to stop
    ///   - known: the part of the way that is known (shares of it), and what the survey says of it. Along the rest it goes as fast as leaves it the time it has.
    init?(_ motion: HopMotion, seconds: Double, known: (from: Double, to: Double, survey: WaySurvey)?) {
        guard motion.lenM > 300, motion.lenM < 500_000, seconds > 20, motion.accel > 0, motion.brake > 0 else { return nil }
        let n = max(12, Int((motion.lenM / Self.step).rounded(.up))), ds = motion.lenM / Double(n), isLong = motion.accel < 0.7
        let most = isLong ? Self.most.long : Self.most.regional, power = isLong ? Self.power.long : Self.power.regional, half = Int((isLong ? Self.metres.long : Self.metres.regional) / 2 / ds)
        let calm = isLong ? 0.8 : 0.9, accel = motion.accel * calm, brake = motion.brake * calm
        // (0: not known)
        var limits = [Double](repeating: 0, count: n + 1), isOpen = true
        if let known, known.to > known.from, known.survey.limits.contains(where: { $0 > 0 }) {
            let l = known.survey.limits, long = Double(l.count - 1)
            // (a piece of track that does not tell is as the one before it)
            var filled = [UInt8](repeating: 0, count: l.count), last: UInt8 = l.first { $0 > 0 } ?? 0
            for i in l.indices { if l[i] > 0 { last = l[i] }; filled[i] = last }
            isOpen = false
            for i in 0...n {
                let f = Double(i) / Double(n), u = (f - known.from) / (known.to - known.from)
                if u >= -1e-6, u <= 1 + 1e-6, long > 0 { limits[i] = min(most, Double(filled[Int((min(1, max(0, u)) * long).rounded())]) * 5 / 3.6) } else { isOpen = true }
            }
        }
        var v = [Double](repeating: 0, count: n + 1)
        /// Seconds of the fastest run where it goes at `open` along what is not known.
        func run(_ open: Double) -> Double {
            for i in 0...n {
                var l = Double.infinity
                for k in max(0, i - half)...min(n, i + half) { l = min(l, limits[k] > 0 ? limits[k] : open) }
                v[i] = l
            }
            v[0] = 0
            for i in 1...n { v[i] = min(v[i], (v[i - 1] * v[i - 1] + 2 * min(accel, power / max(1, v[i - 1])) * ds).squareRoot()) }
            v[n] = 0
            for i in stride(from: n - 1, through: 0, by: -1) { v[i] = min(v[i], (v[i + 1] * v[i + 1] + 2 * brake * ds).squareRoot()) }
            var t = 0.0
            for i in 0..<n { t += 2 * ds / (v[i] + v[i + 1]) }
            return t
        }
        var whole = run(isOpen ? isLong ? Self.usual.long : Self.usual.regional : most)
        least = isOpen ? nil : whole
        // (along what is not known as fast as on most lines, if that fits the time it has: else as fast as makes it fit)
        if isOpen, !Self.ease.contains(seconds / whole) {
            let ease = seconds < whole ? Self.ease.lowerBound : Self.ease.upperBound
            var (low, high) = (Self.slowest, most)
            for _ in 0..<12 { let mid = (low + high) / 2; if run(mid) * ease > seconds { low = mid } else { high = mid } }
            whole = run(high)
        }
        var times = [0.0], places = [0.0], speeds = [0.0], t = 0.0
        for i in 1...n {
            t += 2 * ds / (v[i - 1] + v[i])
            // (as long as it keeps its speed the two ends tell it all)
            if i < n, abs(v[i] - v[i - 1]) < 1e-9, abs(v[i + 1] - v[i]) < 1e-9 { continue }
            times.append(t / whole); places.append(Double(i) / Double(n)); speeds.append(v[i] * whole / motion.lenM)
        }
        (times[times.count - 1], places[places.count - 1]) = (1, 1)
        (self.times, self.places, self.speeds) = (times, places, speeds)
    }

    /// How far along its way it is after a share of its time.
    func share(_ f: Double) -> Double {
        guard f > 0 else { return 0 }
        guard f < 1 else { return 1 }
        var low = 1, up = times.count - 1
        while low < up { let i = (low + up) / 2; if times[i] < f { low = i + 1 } else { up = i } }
        let long = times[low] - times[low - 1], x = f - times[low - 1], a = long > 0 ? (speeds[low] - speeds[low - 1]) / long : 0
        return min(places[low], max(places[low - 1], places[low - 1] + speeds[low - 1] * x + a * x * x / 2))
    }
}

/// The runs of the trains of the last answers: each is worked out once for a way and a time.
nonisolated struct TrainRuns {
    private struct Name: Hashable { var path: EncodedPath?, start: Double, end: Double, metres: Double, accel: Double, seconds: Int }
    private var made: [Name: TrainRun] = [:]

    /// A train with the runs of its ways. Where its times leave less than the fastest run takes it arrives later.
    mutating func run(_ v: VehicleHop) -> VehicleHop {
        func least(_ w: HopWayData?) -> Double { (w?.motion?.run?.least ?? 0) * 0.97 }
        var v = v
        if !v.standing, let w = v.way {
            v.way = run(w, seconds: v.arr - v.dep)
            v.arr = max(v.arr, v.dep + least(v.way))
        }
        if var o = v.onward {
            o.way = run(o.way, seconds: o.arr - o.dep)
            // (where it is late it stands for some seconds at least)
            if !v.standing { o.dep = max(o.dep, v.arr + 20) }
            o.arr = max(o.arr, o.dep + least(o.way))
            v.onward = o
        }
        return v
    }

    /// The way with its run. - Parameter seconds: from stop to stop
    private mutating func run(_ w: HopWayData, seconds: Double) -> HopWayData {
        guard var m = w.motion else { return w }
        // (what a second changes of an hour is not seen)
        let round = max(1, (seconds / 100).rounded(.down)), name = Name(path: w.path, start: w.start, end: w.end, metres: m.lenM, accel: m.accel, seconds: Int((seconds / round).rounded() * round))
        guard let run = made[name] ?? TrainRun(m, seconds: Double(name.seconds), known: w.path?.survey.map { (w.start, w.end, $0) }) else { return w }
        if made.count > 600 { made = [:] }
        made[name] = run
        m.run = run
        var w = w
        w.motion = m
        return w
    }
}
