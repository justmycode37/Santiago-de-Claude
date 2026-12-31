import CoreLocation
import Foundation

/// What the recognition of the own vehicle got on a real ride and what it made of it, line by line as JSON, so that the ride can be gone through again in a test (`read`, `RideLogTests`; docs/live.md, "Ride recording"). It knows nothing
/// of files: `RideRecorder` keeps them.
nonisolated enum RideLog {
    /// 1: with how each ran and where each stood as it was drawn (`run`, `stands`). Since 2 Rust works that out, of what is known of the ways.
    static let version = 2

    /// What the tracker was told, in the order it was told it.
    enum Event: Sendable {
        case head(Head)
        /// (with what the map answered to it)
        case fix(LiveFix, Asked = .init())
        /// (with every vehicle that was near then, also those that were as before)
        case know([OwnTracker.Near])
        case plan(OwnTracker.Plan?)
        /// They walk on the ways of a station.
        case walks
        /// The phone has counted so many steps in all.
        case steps(Int, up: Double?)
        case reset
        /// The app came into sight, or went out of it.
        case isInFront(Bool)
        case said(Said)
    }

    /// What the tracker asked the map while it took a fix.
    struct Asked: Sendable {
        /// Only of an old one: where the middle of a vehicle was that stood at the stop at a metre of its way.
        var stands: [(id: String, stop: Double, at: Double)] = []
        /// How far along its hop the map had the one they were found in.
        var shown: [(id: String, seq: Int, share: Double)] = []
        var dot: CLLocationCoordinate2D?
    }

    /// Where the vehicles stood at their stops in an old recording, as far as that has been said: metres ahead of the stop.
    struct Stands: Sendable {
        /// What the tracker is told of that. nil: nothing has been said, as in any newer recording.
        var told: ((String, Double) -> Double)? { all.isEmpty ? nil : { at($0, $1) } }
        private var all: [String: [(stop: Double, by: Double)]] = [:]
        /// (gone through again, a way is longer or shorter by a little)
        private static let sameM = 5.0
        private func which(_ id: String, _ stop: Double) -> Int? {
            all[id]?.indices.filter { abs(all[id]![$0].stop - stop) < Self.sameM }
                .min { abs(all[id]![$0].stop - stop) < abs(all[id]![$1].stop - stop) }
        }

        func at(_ id: String, _ stop: Double) -> Double {
            which(id, stop).map { stop + all[id]![$0].by } ?? stop
        }
        mutating func take(_ asked: Asked) {
            for s in asked.stands {
                if let k = which(s.id, s.stop) { all[s.id]![k] = (s.stop, s.at - s.stop) }
                else { all[s.id, default: []].append((s.stop, s.at - s.stop)) }
            }
        }
    }

    /// Which app wrote it, and when it began (Unix seconds of the device).
    struct Head: Codable, Sendable, Equatable {
        var version = RideLog.version
        var app: String, system: String, began: Double
    }

    /// What the tracker thought at a moment.
    struct Said: Codable, Sendable, Equatable {
        /// The vehicle they are in; where its middle is on its way (m), how fast it goes (m/s), and where in it they sit (m from its middle).
        var id: String?, middle: Double?, speed: Double?, seat: Double?
        /// The phone has it now, and its times are said.
        var isSeen = false, isSure = false
        /// The number of the stop it waits at.
        var waits: Int?
        /// How much speaks against it, and which other one may be theirs.
        var doubt: Double?, rival: String?
        /// Why they are not in the last one any more.
        var out: String?
        /// When it is at its next stops: number, arrival and departure of each.
        var times: [[Double]] = []

        /// It says something else than a moment before, and not only the same a little further on.
        func isOther(than b: Said) -> Bool {
            id != b.id || isSeen != b.isSeen || isSure != b.isSure || waits != b.waits || rival != b.rival || out != b
                .out
        }
    }

    // MARK: Writing

    struct Writer: Sendable {
        private var paths: [EncodedPath: Int] = [:]
        /// Of each vehicle that was near: its number, and the line that told of it last.
        private var known: [String: (n: Int, last: Vehicle)] = [:]
        private var last: (said: Said, t: Double)?
        /// What stays the same is written again after so many seconds.
        static let everyS = 10.0

        init() {}

        mutating func write(_ what: Event, at t: Double) -> Data {
            var out = Data(), line = Line(t: t)
            switch what {
            case .head(let h): line.head = h
            case .fix(let f, let map):
                line.fix = Fix(f)
                line.dot = map.dot.map(Spot.init)
                if !map.shown.isEmpty { line.shown = map.shown.map { .init(id: $0.id, seq: $0.seq, share: $0.share) } }
            case .know(let all):
                var near: [Vehicle] = [], still: [Int] = []
                for v in all {
                    let n = known[v.id]?.n ?? known.count
                    let now = Vehicle(n: n, v, hop: hop(v.hop, &out, t))
                    if let was = known[v.id]?.last, was == now { still.append(n) } else { near.append(now) }
                    known[v.id] = (n, now)
                }
                (line.near, line.still) = (near, still)
            case .plan(let p):
                line.plan = Planned(id: p?.id)
                if let p {
                    line.plan = Planned(
                        id: p.id,
                        hops: p.hops.map { hop($0, &out, t) },
                        length: p.length,
                        isLive: p.isLive,
                        follows: p.follows,
                        isSure: p.isSure,
                        from: p.from,
                        to: p.to
                    )
                }
            case .walks: line.walks = true
            case .steps(let n, let up): (line.steps, line.up) = (n, up)
            case .reset: line.reset = true
            case .isInFront(let on): line.front = on
            case .said(let s):
                if let last, !s.isOther(than: last.said), (0 ..< Self.everyS).contains(t - last.t) { return out }
                last = (s, t)
                line.said = s
            }
            out.append(data(line))
            return out
        }

        /// One for all of its lines: to make one costs more than a short line does.
        private let encoder: JSONEncoder = {
            let e = JSONEncoder()
            e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            // (a number that is none must not cost the whole line)
            e.nonConformingFloatEncodingStrategy = .convertToString(
                positiveInfinity: "inf",
                negativeInfinity: "-inf",
                nan: "nan"
            )
            return e
        }()
        private func data(_ l: Line) -> Data {
            ((try? encoder.encode(l)) ?? Data()) + Data([0x0A])
        }

        /// A way's number; one that is new is written before what goes on it.
        private mutating func number(_ p: EncodedPath?, _ out: inout Data, _ t: Double) -> Int? {
            guard let p else { return nil }
            if let n = paths[p] { return n }
            paths[p] = paths.count
            var l = Line(t: t)
            l.path = Path(p)
            out.append(data(l))
            return paths.count - 1
        }
        private mutating func way(_ w: HopWayData?, _ out: inout Data, _ t: Double) -> Way? {
            guard let w else { return nil }
            return Way(
                path: number(w.path, &out, t),
                start: w.start,
                end: w.end,
                motion: w.motion.map { [$0.accel, $0.brake, $0.cruise, $0.lenM] },
                before: number(w.beyond?.start, &out, t),
                after: number(w.beyond?.end, &out, t),
                free: w.beyond.flatMap { $0.before == nil && $0.after == nil ? nil : [$0.before, $0.after] }
            )
        }
        private mutating func hop(_ h: VehicleHop, _ out: inout Data, _ t: Double) -> Hop {
            Hop(
                from: Spot(h.from), to: Spot(h.to), dep: h.dep, arr: h.arr, seq: h.nextSeq, way: way(h.way, &out, t),
                onward: h.onward.flatMap { o in
                    way(o.way, &out, t)
                        .map { Onward(seq: o.nextSeq, to: Spot(o.to), dep: o.dep, arr: o.arr, way: $0) }
                },
                behind: way(h.behind, &out, t), mode: h.mode.rawValue, name: h.lineName,
                onRequest: h.onRequest ? true : nil,
                marks: h.marks.contains { $0 != nil } ? h.marks.map { $0.map(Spot.init) } : nil, likely: h.likely
            )
        }
    }

    // MARK: Reading

    /// What a recording tells of, with the engine's time of each. A last line that was cut off, or one that nobody understands, is left out.
    static func read(_ file: Data) -> [(t: Double, what: Event)] {
        let d = JSONDecoder()
        d.nonConformingFloatDecodingStrategy = .convertFromString(
            positiveInfinity: "inf",
            negativeInfinity: "-inf",
            nan: "nan"
        )
        var out: [(t: Double, what: Event)] = [], known: [Int: OwnTracker.Near] = [:], paths = Ways()
        for l in file.split(separator: 0x0A) {
            guard let l = try? d.decode(Line.self, from: l) else { continue }
            if let p = l.path { paths.all.append(p.path) }
            if let h = l.head { paths.isOld = h.version < 2; out.append((l.t, .head(h))) }
            if let f = l.fix {
                out.append((l.t, .fix(f.fix, .init(
                    stands: (l.stands ?? []).map { ($0.id, $0.stop, $0.at) },
                    shown: (l.shown ?? []).map { ($0.id, $0.seq, $0.share) }, dot: l.dot?.c
                ))))
            }
            if let near = l.near {
                for v in near { known[v.n] = v.near(paths) }
                out.append((l.t, .know((near.map(\.n) + (l.still ?? [])).compactMap { known[$0] })))
            }
            if let p = l.plan { out.append((l.t, .plan(p.plan(paths)))) }
            if l.walks == true { out.append((l.t, .walks)) }
            if let n = l.steps { out.append((l.t, .steps(n, up: l.up))) }
            if l.reset == true { out.append((l.t, .reset)) }
            if let on = l.front { out.append((l.t, .isInFront(on))) }
            if let s = l.said { out.append((l.t, .said(s))) }
        }
        return out
    }

    // MARK: The lines

    /// One of its parts is there, and the engine's time it was told at.
    private struct Line: Codable {
        var t: Double
        var head: Head?, fix: Fix?, path: Path?, near: [Vehicle]?, still: [Int]?, plan: Planned?, walks: Bool?,
            steps: Int?, up: Double?, reset: Bool?, front: Bool?, said: Said?, stands: [Stand]?, shown: [Shown]?,
            dot: Spot?
        init(t: Double) {
            self.t = t
        }
    }

    /// The ways that were told of so far.
    private struct Ways { var all: [EncodedPath] = [], isOld = false }

    private struct Stand: Codable { var id: String, stop: Double, at: Double }
    private struct Shown: Codable { var id: String, seq: Int, share: Double }

    private struct Spot: Codable, Equatable {
        var lat: Double, lon: Double
        init(_ c: CLLocationCoordinate2D) {
            (lat, lon) = (c.latitude, c.longitude)
        }
        var c: CLLocationCoordinate2D { .init(latitude: lat, longitude: lon) }
    }

    private struct Fix: Codable {
        var at: Spot, accuracy: Double, time: Double, speed: Double?, course: Double?, speedAccuracy: Double?
        init(_ f: LiveFix) {
            (at, accuracy, time, speed, course, speedAccuracy) = (
                Spot(f.coordinate),
                f.accuracy,
                f.time,
                f.speed,
                f.course,
                f.speedAccuracy
            )
        }
        var fix: LiveFix {
            LiveFix(
                coordinate: at.c,
                accuracy: accuracy,
                time: time,
                speed: speed,
                course: course,
                speedAccuracy: speedAccuracy
            )
        }
    }

    /// A way as it is driven, with what the app has laid it on.
    private struct Path: Codable {
        var text: String, from: Spot?, to: Spot?, right: Double?, passes: Bool?, isPlain: Bool
        /// Where it lies, and how it is measured where that is not its own length.
        var laid: String?, cum: [Double]?, loop: [Double]?, levels: [Int]?
        /// How fast trains may go along it (`WaySurvey.limits`).
        var limits: Data?

        init(_ p: EncodedPath) {
            text = p.text
            isPlain = p.side == nil
            from = p.side?.from.map { Spot($0.coordinate) }
            to = p.side?.to.map { Spot($0.coordinate) }
            right = p.side?.right
            passes = p.side?.passes
            limits = p.survey?.known.map { Data($0) }
            guard let l = p.laidLine else { return }
            laid = Polyline.encode(l.points)
            if case let own = LiveLine(l.points).cum,
               zip(own, l.cum).contains(where: { abs($0 - $1) > 1e-6 }) { cum = l.cum }
            loop = l.loop.map { [$0.from, $0.to, $0.middle, $0.length] }
            levels = l.levels
        }
        var path: EncodedPath {
            var side: TrackSide?
            if !isPlain {
                side = TrackSide(
                    from: from.map { .init($0.c) },
                    to: to.map { .init($0.c) },
                    right: right ?? 0,
                    passes: passes ?? false
                )
            }
            let points = laid.map { Polyline.decode($0) }
            var line = points
                .map { p in cum.flatMap { $0.count == p.count ? LiveLine(p, cum: $0) : nil } ?? LiveLine(p) }
            if let l = loop, l.count == 4 { line?.loop = .init(from: l[0], to: l[1], middle: l[2], length: l[3]) }
            line?.levels = levels
            return EncodedPath(
                text, side: side, laid: line, survey: limits.map { WaySurvey(sea: [], limits: [UInt8]($0)) }
            )
        }
    }

    private struct Way: Codable, Equatable {
        var path: Int?, start: Double, end: Double, motion: [Double]?, run: [[Double]]? = nil, before: Int?, after: Int?
        /// Metres of track there are before and after it, where that is known.
        var free: [Double?]?

        func way(_ paths: Ways) -> HopWayData {
            func at(_ n: Int?) -> EncodedPath? {
                n.flatMap { paths.all.indices.contains($0) ? paths.all[$0] : nil }
            }
            var w = HopWayData(start: start, end: end)
            w.path = at(path)
            if let m = motion, m.count == 4 {
                w.motion = HopMotion(
                    accel: m[0],
                    brake: m[1],
                    cruise: m[2],
                    lenM: m[3]
                )
                // (one of which it says nothing went as others do)
                if paths.isOld { w.told = run ?? [] }
            }
            if let a = at(before), let b = at(after) { w.beyond = .init(
                start: a,
                end: b,
                before: free?.first ?? nil,
                after: free?.last ?? nil
            ) }
            return w
        }
    }

    private struct Onward: Codable, Equatable { var seq: Int, to: Spot, dep: Double, arr: Double, way: Way }

    /// (how far along it is at the answer's time is left out: the tracker goes by the times)
    private struct Hop: Codable, Equatable {
        var from: Spot, to: Spot, dep: Double, arr: Double, seq: Int, way: Way?, onward: Onward?, behind: Way?,
            mode: Int, name: String, onRequest: Bool?, marks: [Spot?]?, likely: OwnWire.Forecast?

        func hop(_ paths: Ways) -> VehicleHop {
            var h = VehicleHop(
                from: from.c, to: to.c, dep: dep, arr: arr, nextSeq: seq, way: way?.way(paths),
                onward: onward.map { .init(
                    nextSeq: $0.seq,
                    to: $0.to.c,
                    dep: $0.dep,
                    arr: $0.arr,
                    way: $0.way.way(paths)
                ) },
                mode: Kante_V1_Mode(rawValue: mode) ?? .unspecified
            )
            (h.behind, h.lineName, h.onRequest) = (behind?.way(paths), name, onRequest ?? false)
            (h.marks, h.likely) = (marks?.map { $0?.c } ?? [], likely)
            return h
        }
    }

    private struct Vehicle: Codable, Equatable {
        var n: Int, id: String, hop: Hop, length: Double, isLive: Bool
        init(n: Int, _ v: OwnTracker.Near, hop: Hop) {
            (self.n, id, self.hop, length, isLive) = (n, v.id, hop, v.length, v.isLive)
        }
        func near(_ paths: Ways) -> OwnTracker.Near {
            .init(
                id: id,
                hop: hop.hop(paths),
                length: length,
                isLive: isLive
            )
        }
    }

    private struct Planned: Codable {
        var id: String?, hops: [Hop] = [], length = 0.0, isLive = false, follows: String?, isSure = false, from: Int?,
            to: Int?
        func plan(_ paths: Ways) -> OwnTracker.Plan? {
            id.map { .init(
                id: $0,
                hops: hops.map { $0.hop(paths) },
                length: length,
                isLive: isLive,
                follows: follows,
                isSure: isSure,
                from: from,
                to: to
            ) }
        }
    }
}

/// What may be recorded, for how long, and how much of it is kept.
nonisolated enum RideKeeping {
    /// Where the app came from.
    enum Origin: Sendable { case debug, testFlight, appStore, unknown }

    /// Only who tests the app can record a ride: in the App Store's app there is no such thing, nor where nobody can tell for sure which one it is.
    static func isOffered(_ o: Origin) -> Bool {
        o == .debug || o == .testFlight
    }

    /// In TestFlight's app it records by itself while the app is used, until somebody turns that off.
    static func isByItself(_ o: Origin) -> Bool {
        o == .testFlight
    }

    /// It turns itself off after so long (s), once the ride is over for so long, and when a file is so large (bytes).
    static let mostS = 4 * 3600.0, afterRideS = 600.0, mostBytes = 40_000_000
    /// So long a recording is kept at most (s), and so much of all of them (bytes).
    static let keepS = 7 * 86400.0, keepBytes = 100_000_000

    /// Whether it ends by itself now.
    /// - Parameters:
    ///   - leftAt: when they left the last vehicle they were in, if they are in none now
    static func isOver(began: Double, leftAt: Double?, bytes: Int, now: Double) -> Bool {
        // (a clock that was put back must not make it go on for ever)
        now < began - 60 || now - began >= mostS || bytes >= mostBytes || leftAt.map { now - $0 >= afterRideS } == true
    }

    struct File: Sendable, Equatable { var name: String, began: Double, bytes: Int }
    /// Those that have to go: the old ones, and the oldest where all together are too large.
    static func toDelete(_ all: [File], now: Double) -> [File] {
        var sum = 0
        return all.sorted { $0.began > $1.began }.filter { f in
            // (one from the future is of a clock that was wrong: nobody knows how old it is)
            let isOld = now - f.began >= keepS || f.began > now + 86400
            if !isOld { sum += f.bytes }
            return isOld || sum > keepBytes
        }
    }
}
