import CoreLocation
import Foundation

// The map supplies each active hop and its measured track to the shared display
// rules. Paths and vehicle bodies remain in the renderer's cache.

/// How a vehicle moves on a hop: from `dep`, speeding up at `accel` (m/s²) to `cruise` (m/s), running at it, braking at
/// `brake` (m/s²) into the stop at `arr`; `lenM`: the hop's length on its way.
nonisolated struct HopMotion: Sendable, Equatable, Encodable {
    private enum CodingKeys: String, CodingKey { case accel, brake, cruise, lenM }
    var accel: Double
    var brake: Double
    var cruise: Double
    var lenM: Double
    /// A train's, by what its line allows: it tells more than the others (`TrainRun`).
    var run: TrainRun?
}

/// An encoded polyline as a key: its line is looked up many times a frame, and to hash hundreds of letters each time would
/// cost more than all the rest.
nonisolated struct EncodedPath: Hashable, Sendable {
    let text: String
    /// Where beside that line it is driven.
    let side: TrackSide?
    /// That line, where it is known already: a train's over the points to its platform (`TrackNet`). It follows from the other two.
    private let laid: LiveLine?
    /// What the survey knows of the tracks along it. It follows from them too.
    let survey: WaySurvey?
    private let hash: Int

    init(_ text: String, side: TrackSide? = nil, laid: LiveLine? = nil, survey: WaySurvey? = nil) {
        self.survey = survey
        self.text = text
        self.side = side
        self.laid = laid
        var h = Hasher()
        h.combine(text)
        h.combine(side)
        hash = h.finalize()
    }

    /// The same, and what the survey knows of it.
    func surveyed(_ s: WaySurvey?) -> EncodedPath {
        EncodedPath(text, side: side, laid: laid, survey: s)
    }

    /// That line where it was known already (`RideLog`).
    var laidLine: LiveLine? { laid }

    /// What is driven on.
    var line: LiveLine {
        if let laid { return laid }
        let points = Polyline.decode(text, precision: Polyline.hopPrecision)
        return side?.line(points) ?? LiveLine(points)
    }

    static func == (a: EncodedPath, b: EncodedPath) -> Bool {
        a.hash == b.hash && a.side == b.side && a.text == b.text
    }
    func hash(into h: inout Hasher) {
        h.combine(hash)
    }
}

/// A vehicle's way between two stops: a polyline (precision 5) that may be only part of the whole way (`start`…`end` are
/// the shares of the whole way's length it starts and ends at), and how the vehicle moves on it.
nonisolated struct HopWayData: Sendable, Equatable {
    var path: EncodedPath?
    var start = 0.0
    var end = 1.0
    var motion: HopMotion?
    /// A train's tracks before it, up to where it starts, and beyond its end (`TrackNet`): one that turns round at a stop, begins or ends there stands on them with half its length. nil: not known.
    var beyond: Beyond?

    /// (one object for all that tell of the way: a hop is copied many times in a frame)
    final class Beyond: Sendable, Equatable {
        let start: EncodedPath, end: EncodedPath
        /// Metres of track there are before and after the way where the track ends, at a buffer: no part of a train stands further on. nil: it goes on, or that is not known.
        let before: Double?, after: Double?
        init(start: EncodedPath, end: EncodedPath, before: Double? = nil, after: Double? = nil) {
            (
                self.start,
                self.end,
                self.before,
                self.after
            ) = (start, end, before, after)
        }
        static func == (a: Beyond,
                        b: Beyond) -> Bool
        {
            a === b || a.start == b.start && a.end == b.end && a.before == b.before && a.after == b
                .after
        }
    }

    init(path: String? = nil, side: TrackSide? = nil, start: Double = 0, end: Double = 1, motion: HopMotion? = nil) {
        self.path = path.map { EncodedPath($0, side: side) }
        self.start = start
        self.end = end
        self.motion = motion
    }

    init(_ w: Kante_V1_HopWay, _ mode: Kante_V1_Mode = .unspecified) {
        if w.hasSpan { start = Double(w.span.start); end = Double(w.span.end) }
        path = w.hasPath && !w.path.isEmpty ? EncodedPath(w.path, side: .of(mode)) : nil
        if w.hasMotion { motion = HopMotion(
            accel: Double(w.motion.accel),
            brake: Double(w.motion.brake),
            cruise: Double(w.motion.cruise),
            lenM: Double(w.motion.lenM)
        ) }
    }
}

/// The hop a vehicle drives after the one it is on.
nonisolated struct OnwardHop: Sendable, Equatable {
    var nextSeq: Int
    var to: CLLocationCoordinate2D
    var dep: Double
    var arr: Double
    var way: HopWayData

    static func == (a: OnwardHop,
                    b: OnwardHop) -> Bool
    {
        a.nextSeq == b.nextSeq && a.dep == b.dep && a.arr == b.arr && a.way == b.way
    }
}

/// One hop of one vehicle, as an answer of the engine tells it (`Vehicle`). Times are Unix seconds on the engine's clock.
nonisolated struct VehicleHop: Sendable {
    var from: CLLocationCoordinate2D
    var to: CLLocationCoordinate2D
    var dep: Double
    var arr: Double
    var nextSeq: Int
    /// How far along the hop it was at `t` (the answer's time); nil: by the times.
    var frac: Double?
    var t: Double?
    var way: HopWayData?
    /// Where it is on its track or road when it stands at a stop.
    var point: CLLocationCoordinate2D?
    var onward: OnwardHop?
    var mode: Kante_V1_Mode = .bus
    /// The way it came to the stop it stands at or leaves: its rear end still lies on it.
    var behind: HopWayData?
    /// It drives on after this hop (its front may reach beyond the stop).
    var goesOn = false
    /// `tripID|serviceDate`, if it is known.
    var trip = ""
    /// At a boarding point between two tracks, which of them it is given where it leaves and where it goes to (`TrackWays`).
    var sides = (from: 0, to: 0)
    /// The line's name, for where that line halts at a tram stop.
    var lineName = ""
    /// It halts at the stop it goes to only where somebody wants it.
    var onRequest = false
    /// Its times are those it most likely runs at (`likely`), not the ones the answer told.
    var isLikely = false

    /// The same hop with the same times and the same part of its way, wherever on it the vehicle is by now.
    func tellsTheSame(_ b: VehicleHop) -> Bool {
        nextSeq == b.nextSeq && dep == b.dep && arr == b.arr && way == b.way && behind == b.behind && onward == b.onward
            && standing == b.standing && onRequest == b.onRequest
    }

    /// It stands at a stop (the hop goes nowhere).
    var standing: Bool { from.latitude == to.latitude && from.longitude == to.longitude }
    var onRoad: Bool { mode == .bus || mode == .onDemand }

    init(
        from: CLLocationCoordinate2D,
        to: CLLocationCoordinate2D,
        dep: Double,
        arr: Double,
        nextSeq: Int,
        frac: Double? = nil,
        t: Double? = nil,
        way: HopWayData? = nil,
        point: CLLocationCoordinate2D? = nil,
        onward: OnwardHop? = nil,
        mode: Kante_V1_Mode = .bus
    ) {
        self.from = from; self.to = to; self.dep = dep; self.arr = arr; self.nextSeq = nextSeq
        self.frac = frac; self.t = t; self.way = way; self.point = point; self.onward = onward; self.mode = mode
    }

    /// The hop a vehicle of the engine's answer is on, as of the answer's time `t`.
    init(_ v: Kante_V1_Vehicle, t: Double) {
        from = v.from.coordinate
        to = v.to.coordinate
        dep = Double(v.dep)
        arr = Double(v.arr)
        nextSeq = Int(v.nextSeq)
        frac = Double(v.frac)
        self.t = t
        way = v.hasWay ? HopWayData(v.way, v.line.mode) : nil
        point = v.hasPoint && !v.point.isZero ? v.point.coordinate : nil
        onward = v.hasOnward && v.onward.hasTo ? OnwardHop(
            nextSeq: Int(v.onward.nextSeq),
            to: v.onward.to.coordinate,
            dep: Double(v.onward.dep),
            arr: Double(v.onward.arr),
            way: v.onward.hasWay ? HopWayData(v.onward.way, v.line.mode) : HopWayData()
        ) : nil
        mode = v.line.mode
        behind = v.hasBehind ? HopWayData(v.behind, v.line.mode) : nil
        lineName = v.line.name
        trip = v.tripKey
    }
}

/// The decoded ways of the hops, by their encoded path (a way is the same string in every answer for it).
nonisolated final class HopPaths {
    private var lines: [EncodedPath: LiveLine] = [:]
    private var order: [EncodedPath] = []
    private let capacity: Int
    private var handles: [EncodedPath: Int] = [:]
    private(set) var registered: [Int: EncodedPath] = [:]
    private static let lock = NSLock()
    nonisolated(unsafe) private static var oldest = 1
    private struct Measured: Encodable { var points: [[Double]], cum: [Double], loop: [Double]? }

    private func handle(_ path: EncodedPath) -> Int? {
        if let id = handles[path], Self.lock.withLock({ id >= Self.oldest }) { return id }
        let l = line(path)
        let data = Measured(points: l.points.map(VehicleBodies.point), cum: l.cum,
                            loop: l.loop.map { [$0.from, $0.to, $0.middle, $0.length] })
        guard let info: [Double] = Rules.ask(.vehicleMap, ["register": data]) else { return nil }
        let id = Int(info[0])
        Self.lock.withLock { Self.oldest = max(Self.oldest, Int(info[1])) }
        if let old = handles.updateValue(id, forKey: path) { registered[old] = nil }
        registered[id] = path
        return id
    }

    func way(_ w: HopWayData?, beyond: Bool = true) -> VehicleBodies.Way? {
        guard let w, let path = w.path, let id = handle(path) else { return nil }
        let extra = beyond ? w.beyond : nil
        return .init(id: id, start: w.start, end: w.end, before: extra?.before, after: extra?.after,
                     tail: extra.flatMap { handle($0.start) }, lead: extra.flatMap { handle($0.end) })
    }

    init(capacity: Int = 600) {
        self.capacity = capacity
    }

    func line(_ path: EncodedPath) -> LiveLine {
        if let l = lines[path] { return l }
        let l = path.line
        lines[path] = l
        order.append(path)
        if order.count > capacity {
            let old = order.removeFirst()
            lines[old] = nil
            if let id = handles.removeValue(forKey: old) { registered[id] = nil }
        }
        return l
    }
}

nonisolated enum VehicleMotion {
    static func clamp01(_ x: Double?) -> Double {
        guard let x, x > 0 else { return 0 }
        return x < 1 ? x : 1
    }

    /// How far along its hop (0…1, by time) a vehicle is at `tNow`: from its `frac` at the answer's time, going on at the
    /// pace of its dep→arr.
    static func hopFrac(_ v: VehicleHop, _ tNow: Double) -> Double {
        let sample: [Double]? = Rules.ask(.vehicleMap, ["sample": Schedule(v, tNow)])
        return sample?.first ?? clamp01(v.frac)
    }

    static func wayShare(_ m: HopMotion?, _ t: Double, _ f: Double) -> Double {
        let f = clamp01(f)
        let sample: [Double]? = Rules.ask(.vehicleMap, ["sample": Schedule(m, duration: t, share: f)])
        return sample?[1] ?? f
    }

    /// Where a way's part sent starts and ends in the whole way (shares of its length).
    static func span(_ w: HopWayData?) -> (Double, Double) {
        w.map { ($0.start, $0.end) } ?? (0, 1)
    }

    /// A funicular's two cars hang on one rope and meet in the middle of their loop, wherever that is on the line as it is drawn (its steep part is shorter there than the rope): what is half of the way
    /// for the time is that place, and before and after it all is shifted along by less and less. Only for a way from one end to the other; `f`, a share of the whole way, else stays.
    static func onRope(_ f: Double, _ way: HopWayData?, _ line: LiveLine) -> Double {
        guard let l = line.loop else { return f }
        let (a, b) = span(way)
        return Rules.ask(.vehicleMap, ["rope": [f, a, b, l.from, l.to, l.middle, l.length]]) ?? f
    }

    private struct SamplePoint: Encodable {
        var from: [Double], to: [Double], point: [Double]?, f: Double, way: VehicleBodies.Way?
        var behind: VehicleBodies.Way? = nil, ahead: VehicleBodies.Way? = nil
        var mode: Int
        init(_ v: VehicleHop, _ f: Double, _ paths: HopPaths) {
            from = place(v.from)
            to = place(v.to)
            point = v.point.map(place)
            self.f = f
            mode = v.mode.rawValue
            way = paths.way(v.way, beyond: false)
            if v.standing {
                if v.mode == .rail || v.behind?.path?.side != nil { behind = paths.way(v.behind, beyond: false) }
                if v.mode == .rail || v.onward?.way.path?
                    .side != nil { ahead = paths.way(v.onward?.way, beyond: false) }
            }
        }
    }

    static func point(_ v: VehicleHop, share f: Double, paths: HopPaths) -> CLLocationCoordinate2D {
        let rows: [[Double]]? = Rules.ask(.vehicleMap, ["points": [SamplePoint(v, f, paths)]])
        return rows?.first.map(VehicleBodies.coordinate) ?? v.point ?? v.from
    }

    /// Where a vehicle is at `tNow` (unix s).
    static func position(_ v: VehicleHop, at tNow: Double, paths: HopPaths) -> CLLocationCoordinate2D {
        let h = hopAt(v, tNow, paths: paths)
        let sample: [Double]? = Rules.ask(.vehicleMap, ["sample": Schedule(h, tNow)])
        return point(h, share: sample?[1] ?? clamp01(h.frac), paths: paths)
    }

    /// The hop a vehicle is on at `tNow` by its own times, when that is later than its answer: past the end of its hop it
    /// stands at the stop it was heading for (where its way ends), and from the onward hop's departure it drives that one.
    static func hopAt(_ v: VehicleHop, _ tNow: Double, paths: HopPaths) -> VehicleHop {
        active([v], tNow, paths: paths)[0]
    }

    private struct Phase: Encodable { var standing: Bool, now: Double, arr: Double, onward: Double? }
    static func active(_ hops: [VehicleHop], _ now: Double, paths: HopPaths) -> [VehicleHop] {
        let query = hops.map { Phase(standing: $0.standing, now: now, arr: $0.arr, onward: $0.onward?.dep) }
        guard let phases: [Int] = Rules.ask(.vehicleMap, ["phase": query]) else { return hops }
        return zip(hops, phases).map { resolve($0.0, $0.1, paths) }
    }

    private static func resolve(_ v: VehicleHop, _ phase: Int, _ paths: HopPaths) -> VehicleHop {
        guard phase != 0, let o = v.onward else { return v }
        let stop = v.standing ? v.from : v.to
        if phase == 1 {
            var s = v
            s.from = stop
            s.to = stop
            s.dep = o.dep
            s.point = v.way?.path != nil ? point(v, share: 1, paths: paths) : stop
            s.frac = nil
            s.t = nil
            s.behind = v.way?.path != nil ? v.way : nil
            s.way = nil
            return s
        }
        var n = v
        n.from = stop
        n.to = o.to
        n.nextSeq = o.nextSeq
        n.dep = o.dep
        n.arr = o.arr
        n.frac = nil
        n.t = nil
        n.way = o.way
        n.point = nil
        n.onward = nil
        n.goesOn = true
        if !v.standing { n.behind = v.way?.path != nil ? v.way : nil }
        return n
    }

    // MARK: What is shown

    /// What is shown of a vehicle: the hop it is shown on, how far along it (`f`, a share of the way's length), where that
    /// is, and how fast it is shown going (m/s: it changes no faster than a vehicle speeds up or brakes).
    struct Shown: Sendable {
        var hop: VehicleHop
        var f: Double
        var coordinate: CLLocationCoordinate2D
        var speed: Double
        /// The hop it was shown on before this one.
        var before: VehicleHop?
        /// It goes over to another track: seconds since that began. It fades out where it is and in where it is to be, and is never seen in between; meanwhile the camera that goes with it glides there.
        var change: Double?
        fileprivate(set) var left: CLLocationCoordinate2D?
        init(
            hop: VehicleHop,
            f: Double,
            coordinate: CLLocationCoordinate2D,
            speed: Double,
            before: VehicleHop? = nil,
            change: Double? = nil,
            left: CLLocationCoordinate2D? = nil
        ) {
            (self.hop, self.f, self.coordinate, self.speed, self.before, self.change, self.left) = (
                hop,
                f,
                coordinate,
                speed,
                before,
                change,
                left
            )
        }
        /// How much of it is there, 0…1.
        var strength: Double { change.map { abs(1 - 2 * $0 / VehicleMotion.changeS) } ?? 1 }
        /// Where the camera looks that goes with it.
        var eye: CLLocationCoordinate2D {
            guard let change, let left else { return coordinate }
            let u = clamp01(2 * change / VehicleMotion.changeS - 1), k = u * u * (3 - 2 * u)
            return CLLocationCoordinate2D(
                latitude: left.latitude + (coordinate.latitude - left.latitude) * k,
                longitude: left.longitude + (coordinate.longitude - left.longitude) * k
            )
        }
    }

    static let changeS = 0.6, beside = 2.0, far = 300.0, accelMax = 2.0

    /// One hop, and driven on the same lines: a share of it is one place.
    static func isSameWay(_ a: VehicleHop, _ b: VehicleHop) -> Bool {
        a.nextSeq == b.nextSeq && a.standing == b.standing && a.goesOn == b.goesOn && same(a.from, b.from) && same(
            a.to,
            b.to
        ) && a.way?.path == b.way?.path && span(a.way) == span(b.way)
            && a.behind?.path == b.behind?.path && a.onward?.way.path == b.onward?.way.path
            && a.way?.beyond == b.way?.beyond && a.behind?.beyond == b.behind?.beyond && a.onward?.way.beyond == b
            .onward?.way.beyond && a.point.map { p in b.point.map { same(
                p,
                $0
            ) } ?? false } ?? (b.point == nil)
    }

    /// Metres of a hop's whole way (its motion's `lenM`, else as sent and drawn, else as the crow flies).
    static func wayLenM(_ v: VehicleHop, paths: HopPaths) -> Double {
        if let len = v.way?.motion?.lenM, len > 0 { return len }
        if let path = v.way?.path {
            let line = paths.line(path)
            if line.points.count >= 2 { let (a, b) = span(v.way); return line.lengthKm * 1000 / max(1e-6, b - a) }
        }
        return max(1, LiveGeo.distM(v.from, v.to))
    }
    private static func same(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Bool {
        a.latitude == b.latitude && a.longitude == b.longitude
    }

    private static func place(_ p: CLLocationCoordinate2D) -> [Double] {
        [p.latitude, p.longitude]
    }

    private struct Schedule: Encodable {
        var now: Double, dep: Double, arr: Double, anchor: [Double]? = nil, motion: HopMotion?, run: Int?

        init(_ motion: HopMotion?, duration: Double, share: Double) {
            (now, dep, arr, anchor, self.motion) = (0, 0, duration, [0, share], motion)
            run = motion?.run?.id
        }

        init(_ hop: VehicleHop, _ time: Double) {
            (now, dep, arr, motion) = (time, hop.dep, hop.arr, hop.way?.motion)
            if let t = hop.t, let f = hop.frac { anchor = [t, f] }
            run = motion?.run?.id
        }
    }

    private struct Hop: Encodable {
        var from: [Double], to: [Double], seq: Int, len: Double, duration: Double
        init(_ v: VehicleHop, _ paths: HopPaths) {
            (from, to, seq) = (place(v.from), place(v.to), v.nextSeq)
            (len, duration) = (wayLenM(v, paths: paths), v.arr - v.dep)
        }
    }

    private struct Previous: Encodable { var f: Double, speed: Double, hop: Hop? }
    private struct Alignment: Encodable {
        var at: [Double], plan: SamplePoint
        func encode(to encoder: Encoder) throws {
            var row = encoder.unkeyedContainer()
            try row.encode(at)
            try row.encode(plan)
        }
    }
    private struct Replacement: Encodable {
        var old: [Double], new: [Double], from: Bool, to: Bool, force = false, alignment: Alignment?

        init?(_ s: Shown, _ v: VehicleHop, _ paths: HopPaths) {
            let a = s.hop.way?.path, b = v.way?.path
            guard a != b else { return nil }
            func measured(_ w: HopWayData?) -> [Double] {
                let (start, end) = span(w)
                return [start, end, w?.path.map { paths.line($0).lengthKm * 1000 } ?? 0]
            }
            (old, new) = (measured(s.hop.way), measured(v.way))
            (from, to) = (a?.side?.from != b?.side?.from, a?.side?.to != b?.side?.to)
            alignment = Alignment(at: place(s.coordinate), plan: SamplePoint(v, s.f, paths))
        }
    }

    struct Picture {
        var old: Shown? = nil
        var hop: VehicleHop, dt: Double
    }
    private struct Frame: Encodable {
        var hop: Hop, time: Schedule, dt: Double, rail: Bool, snap = false
        var previous: Previous? = nil, replacement: Replacement? = nil

        init(_ p: Picture, _ now: Double, _ paths: HopPaths) {
            let v = p.hop
            (hop, time, dt, rail) = (Hop(v, paths), Schedule(v, now), p.dt, v.mode == .rail)
            if let s = p.old {
                let changed = s.hop.nextSeq != v.nextSeq || !same(s.hop.from, v.from) || !same(s.hop.to, v.to)
                    || s.hop.way?.path != v.way?.path || s.hop.dep != v.dep || s.hop.arr != v.arr
                    || s.hop.way?.motion?.lenM != v.way?.motion?.lenM || span(s.hop.way) != span(v.way)
                previous = Previous(f: s.f, speed: s.speed, hop: changed ? Hop(s.hop, paths) : nil)
                replacement = Replacement(s, v, paths)
            }
        }
    }
    private struct Step: Decodable {
        enum Source: String, Decodable { case answer, previous, kept, adjacent }
        enum Rear: String, Decodable { case none, keep, arrival }
        var source: Source, rear: Rear, f: Double, speed: Double, check: Double?, jump: Bool
    }
    private struct Fade: Encodable {
        var was: [Double], at: [Double], jump: Bool, change: Double?, stay: Frame
    }
    private struct Transition: Decodable {
        var change: Double?, `switch`: Bool, pan: Bool, stay: [Double]?
    }

    /// The shared rules choose the hop, speed and distance. The map resolves
    /// track references locally and checks only possible jumps in a second batch.
    static func display(_ rows: [Picture], at now: Double, paths: HopPaths) -> [Shown] {
        guard !rows.isEmpty else { return [] }
        let frames = rows.map { Frame($0, now, paths) }
        guard let steps: [Step] = Rules.ask(.vehicleMap, ["display": frames]) else {
            return rows.map { p in
                let f = clamp01(p.hop.frac)
                return p.old ?? Shown(hop: p.hop, f: f, coordinate: point(p.hop, share: f, paths: paths), speed: 0)
            }
        }
        let resolved = zip(rows, steps).map { p, step -> (VehicleHop, VehicleHop?) in
            var v = p.hop, before: VehicleHop?
            if let s = p.old {
                switch step.source {
                case .answer: break
                case .previous: v = s.hop
                case .kept, .adjacent:
                    v.way = s.hop.way
                    v.way?.motion = p.hop.way?.motion ?? s.hop.way?.motion
                    if step.source == .adjacent {
                        v.behind = s.hop.behind
                        v.onward?.way = s.hop.onward?.way ?? HopWayData()
                    }
                }
                switch step.rear {
                case .keep: before = s.before
                case .arrival: before = s.hop
                case .none: break
                }
            }
            return (v, before)
        }
        let samples = zip(resolved, steps).map { SamplePoint($0.0.0, $0.1.f, paths) }
        let points: [[Double]]? = Rules.ask(.vehicleMap, ["points": samples])
        var out: [Shown] = [], fades: [Fade] = [], indexes: [Int] = []
        out.reserveCapacity(rows.count)
        for (i, step) in steps.enumerated() {
            let p = rows[i], (v, before) = resolved[i]
            let at = points.map { VehicleBodies.coordinate($0[i]) } ?? v.from
            out.append(Shown(hop: v, f: step.f, coordinate: at, speed: step.speed, before: before))
            guard let s = p.old, step.check != nil || s.change != nil else { continue }
            let test = step.check.map { $0 == step.f ? at : point(v, share: $0, paths: paths) } ?? s.coordinate
            if s.change == nil, same(s.coordinate, test) { continue }
            indexes.append(i)
            let stay = Frame(Picture(old: s, hop: s.hop, dt: p.dt), now, paths)
            fades.append(Fade(was: place(s.coordinate), at: place(test), jump: step.jump, change: s.change, stay: stay))
        }
        if !fades.isEmpty, let transitions: [Transition] = Rules.ask(.vehicleMap, ["fade": fades]) {
            for (i, fade) in zip(indexes, transitions) {
                guard var s = rows[i].old else { continue }
                if let stay = fade.stay {
                    if stay[0] != s.f { s.coordinate = point(s.hop, share: stay[0], paths: paths) }
                    (s.f, s.speed, s.left) = (stay[0], stay[1], nil)
                    out[i] = s
                } else if fade.switch {
                    out[i].before = nil
                    out[i].left = fade.pan ? s.coordinate : nil
                } else if fade.change != nil { out[i].left = s.left }
                out[i].change = fade.change
            }
        }
        return out
    }

    static func show(_ s: Shown?, answer: VehicleHop, at tNow: Double, dt: Double, paths: HopPaths) -> Shown {
        let hop = hopAt(answer, tNow, paths: paths)
        return display([Picture(old: s, hop: hop, dt: dt)], at: tNow, paths: paths)[0]
    }

    /// Where one that stands at a stop is: where the way it came on ends, or the one it leaves on begins.
    static func standing(_ v: VehicleHop, paths: HopPaths) -> CLLocationCoordinate2D {
        point(v, share: 0, paths: paths)
    }

    // MARK: Boxes

    /// The engine refuses boxes larger than this (diagonal, km).
    static let maxBoxKm = 120.0

    /// The box to ask for: grown by `share`, or by as much as the engine allows; nil: it is too large by itself.
    static func askable(_ b: LiveBox, _ share: Double) -> LiveBox? {
        [share, share / 2, share / 4, 0].lazy.map { pad(b, $0) }.first(where: \.isAskable)
    }

    /// A box (south, west, north, east) grown by `share` of its size each way.
    static func pad(_ b: LiveBox, _ share: Double) -> LiveBox {
        let dy = (b.north - b.south) * share, dx = (b.east - b.west) * share
        return LiveBox(south: b.south - dy, west: b.west - dx, north: b.north + dy, east: b.east + dx)
    }
}

/// A box on the map in degrees.
nonisolated struct LiveBox: Sendable, Equatable {
    var south: Double
    var west: Double
    var north: Double
    var east: Double

    init(south: Double, west: Double, north: Double, east: Double) {
        self.south = south; self.west = west; self.north = north; self.east = east
    }

    init(_ r: LiveRegion) {
        south = r.latitude - r.latitudeDelta / 2; north = r.latitude + r.latitudeDelta / 2
        west = r.longitude - r.longitudeDelta / 2; east = r.longitude + r.longitudeDelta / 2
    }

    /// The box to ask for the vehicles of rides, the one under way first: round as many of them as the engine answers for with a margin, round the first one alone if it does so at all; nil: it does not, or no way is known.
    static func watched(_ ways: [[CLLocationCoordinate2D]]) -> LiveBox? {
        func box(_ p: [CLLocationCoordinate2D]) -> LiveBox? {
            guard let south = p.map(\.latitude).min(), let west = p.map(\.longitude).min() else { return nil }
            return LiveBox(south: south, west: west, north: p.map(\.latitude).max()!, east: p.map(\.longitude).max()!)
        }
        for n in stride(from: ways.count, to: 1, by: -1) { if let b = box(ways.prefix(n).flatMap { $0 }),
                                                              VehicleMotion.pad(
                                                                  b,
                                                                  0.3
                                                              ).isAskable { return b }
        }
        return ways.first.flatMap(box).flatMap { $0.isAskable ? $0 : nil }
    }

    /// So many metres larger on every side.
    func grown(by m: Double) -> LiveBox {
        let dy = m / LiveGeo.mPerDeg, dx = m / LiveGeo.kx(at: (south + north) / 2)
        return LiveBox(south: south - dy, west: west - dx, north: north + dy, east: east + dx)
    }
    func union(_ b: LiveBox) -> LiveBox {
        LiveBox(
            south: min(south, b.south),
            west: min(west, b.west),
            north: max(north, b.north),
            east: max(east, b.east)
        )
    }

    /// The point is inside the box.
    func contains(point p: CLLocationCoordinate2D) -> Bool {
        p.latitude >= south && p.latitude <= north && p.longitude >= west && p.longitude <= east
    }

    /// The box contains `inner` all the way.
    func contains(_ inner: LiveBox) -> Bool {
        inner.south >= south && inner.west >= west && inner
            .north <= north && inner.east <= east
    }

    var diagonalKm: Double {
        LiveGeo.distKm(
            CLLocationCoordinate2D(latitude: south, longitude: west),
            CLLocationCoordinate2D(latitude: north, longitude: east)
        )
    }

    var isAskable: Bool { diagonalKm <= VehicleMotion.maxBoxKm }

    var proto: Kante_V1_BBox {
        var b = Kante_V1_BBox()
        b.southWest = Kante_V1_Coord(CLLocationCoordinate2D(latitude: south, longitude: west))
        b.northEast = Kante_V1_Coord(CLLocationCoordinate2D(latitude: north, longitude: east))
        return b
    }
}

/// A region as centre and span in degrees (MapKit's `MKCoordinateRegion` is not available to the Mac logic tests).
nonisolated struct LiveRegion: Sendable {
    var latitude: Double
    var longitude: Double
    var latitudeDelta: Double
    var longitudeDelta: Double
}
