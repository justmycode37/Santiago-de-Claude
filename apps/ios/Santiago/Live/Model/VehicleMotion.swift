import CoreLocation
import Foundation

// Where a vehicle on the map is at a moment (apps/web/src/live.ts, `hopFrac`, `wayShare`, `hopAt`, `showVehicle`). Switzerland
// publishes no live GPS positions of vehicles: the engine places each one from stop times. An answer says which hop a
// vehicle is on (the boarding points of two stops, its way on the rails and roads between them, the times it leaves and
// reaches them, how it speeds up and brakes) and how far along it is at the answer's time. This moves it on from there,
// at the pace of the hop, along its way, and between answers glides what is shown towards where it is, never back.

/// How a vehicle moves on a hop: from `dep`, speeding up at `accel` (m/s²) to `cruise` (m/s), running at it, braking at
/// `brake` (m/s²) into the stop at `arr`; `lenM`: the hop's length on its way.
nonisolated struct HopMotion: Sendable, Equatable {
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

    init(capacity: Int = 600) {
        self.capacity = capacity
    }

    func line(_ path: EncodedPath) -> LiveLine {
        if let l = lines[path] { return l }
        let l = path.line
        lines[path] = l
        order.append(path)
        if order.count > capacity { lines[order.removeFirst()] = nil }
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
        let span = v.arr - v.dep
        if let f = v.frac, let t = v.t { return clamp01(f + (span > 0 ? (tNow - t) / span : 0)) }
        return clamp01(span > 0 ? (tNow - v.dep) / span : (tNow >= v.arr ? 1 : 0))
    }

    /// How far along its way (a share of its length) a vehicle is a share `f` of the time into its hop: speeding up away
    /// from the stop, running, braking into the next (the engine's `motion`); at an even pace without one.
    static func wayShare(_ m: HopMotion?, _ t: Double, _ f: Double) -> Double {
        let f = clamp01(f)
        if let run = m?.run { return run.share(f) }
        guard let m, m.lenM > 0, t > 0, m.accel > 0, m.brake > 0 else { return f }
        let tau = f * t, t1 = m.cruise / m.accel, t3 = m.cruise / m.brake
        let d: Double
        if tau < t1 { d = 0.5 * m.accel * tau * tau }
        else if tau < t - t3 { d = 0.5 * m.cruise * t1 + m.cruise * (tau - t1) }
        else { d = m.lenM - 0.5 * m.brake * pow(t - tau, 2) }
        return clamp01(d / m.lenM)
    }

    /// Where a way's part sent starts and ends in the whole way (shares of its length).
    static func span(_ w: HopWayData?) -> (Double, Double) {
        w.map { ($0.start, $0.end) } ?? (0, 1)
    }

    /// A funicular's two cars hang on one rope and meet in the middle of their loop, wherever that is on the line as it is drawn (its steep part is shorter there than the rope): what is half of the way
    /// for the time is that place, and before and after it all is shifted along by less and less. Only for a way from one end to the other; `f`, a share of the whole way, else stays.
    static func onRope(_ f: Double, _ way: HopWayData?, _ line: LiveLine) -> Double {
        guard let l = line.loop, case let (a, b) = span(way), b > a, l.to > l.from else { return f }
        // (a part of the way may be all that was sent)
        let whole = (l.to - l.from) / (b - a), start = l.from - a * whole, left = l.length - start - whole,
            off = (l.middle - start) / whole - 0.5
        // (the track may go on past both stations, 130 m on the Stoosbahn, but by as much: from a stop on the way it does not)
        guard max(abs(start), abs(left)) < 150, abs(start - left) < 45, abs(off) < 0.2 else { return f }
        return f + 4 * off * f * (1 - f)
    }

    /// The point a share `f` of the way (of its length) along a vehicle's hop: on its way on the rails and roads where
    /// known, else on the straight line between the stops.
    static func point(_ v: VehicleHop, share f: Double, paths: HopPaths) -> CLLocationCoordinate2D {
        let f = clamp01(f)
        if let path = v.way?.path {
            let line = paths.line(path)
            if line.points.count >= 2 {
                // the same share of the way's length as of the time; on the part sent, where it starts and ends in the whole way
                // (a vehicle that has run off the part sent stays at its end, outside the window, until the next answer)
                let (a, b) = span(v.way)
                return line.point(atShare: b > a ? (onRope(f, v.way, line) - a) / (b - a) : 0) ?? v.from
            }
        }
        if let p = v.point, v.standing { return p }
        return CLLocationCoordinate2D(latitude: v.from.latitude + (v.to.latitude - v.from.latitude) * f,
                                      longitude: v.from.longitude + (v.to.longitude - v.from.longitude) * f)
    }

    /// The point a share `f` (of the time) along a vehicle's hop.
    static func point(_ v: VehicleHop, timeShare f: Double, paths: HopPaths) -> CLLocationCoordinate2D {
        point(v, share: wayShare(v.way?.motion, v.arr - v.dep, f), paths: paths)
    }

    /// Where a vehicle is at `tNow` (unix s).
    static func position(_ v: VehicleHop, at tNow: Double, paths: HopPaths) -> CLLocationCoordinate2D {
        let h = hopAt(v, tNow, paths: paths)
        return point(h, timeShare: hopFrac(h, tNow), paths: paths)
    }

    /// The hop a vehicle is on at `tNow` by its own times, when that is later than its answer: past the end of its hop it
    /// stands at the stop it was heading for (where its way ends), and from the onward hop's departure it drives that one.
    static func hopAt(_ v: VehicleHop, _ tNow: Double, paths: HopPaths) -> VehicleHop {
        guard let o = v.onward, v.standing || tNow >= v.arr else { return v }
        let stop = v.standing ? v.from : v.to
        if tNow < o.dep {
            // (standing until it leaves on the onward hop: that is its departure)
            if v.standing { return v }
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

    static let glideS = 3.0, jumpS = 60.0
    /// How fast a train goes at most to make good what it is behind (m/s): 200 km/h, as fast as any line allows but the two new ones.
    private static let fastest = 55.6
    /// How long a train takes to go and to come on another track, and how far off its place another track is (m); further than `far` the camera does not glide there, but looks there at once while nothing of the train is seen.
    static let changeS = 0.6, beside = 2.0, far = 300.0
    /// From so many metres on one is seen to leap.
    private static let leapM = 25.0
    static let accelMax = 2.0,
               brakeInto = 1.2 // m/s²: the most its shown speed changes; how it brakes into a place it is to reach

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
    /// Of the whole way, as the part of it that was sent is drawn.
    private static func drawnLen(_ w: HopWayData?, paths: HopPaths) -> Double? {
        guard let w, let path = w.path, w.end > w.start, case let l = paths.line(path).lengthKm,
              l > 0 else { return nil }
        return l * 1000 / (w.end - w.start)
    }

    /// How far along its trip a vehicle shown on a hop a share `f` along is: heading for stop n, n − ½ … n; standing at n, n.
    private static func progress(_ x: VehicleHop,
                                 _ f: Double) -> Double
    {
        Double(x.nextSeq) - (x.standing ? 0 : 0.5 * (1 - f))
    }

    private static func same(_ a: CLLocationCoordinate2D,
                             _ b: CLLocationCoordinate2D) -> Bool
    {
        a.latitude == b.latitude && a.longitude == b.longitude
    }

    /// Whether two answers tell of the same hop. A train's platform may be another one from one answer to the next, and with it the place it leaves or reaches: that is the same hop.
    private static func sameHop(_ a: VehicleHop, _ b: VehicleHop) -> Bool {
        a.nextSeq == b.nextSeq && a.standing == b
            .standing && (same(a.from, b.from) && same(a.to, b.to) || a.mode == .rail && isStation(
                a.from,
                b.from
            ) && isStation(a.to, b.to))
    }
    /// Whether the hop `b` begins at the stop where `a` ends, or stands there.
    private static func follows(_ b: VehicleHop, _ a: VehicleHop) -> Bool {
        same(a.to, b.from) || a.mode == .rail && a.nextSeq + (b.standing ? 0 : 1) == b.nextSeq && isStation(
            a.to,
            b.from
        )
    }
    /// Two platforms of one station, for stops that are known to be the same.
    private static func isStation(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Bool {
        LiveGeo.distM(
            a,
            b
        ) < 1000
    }

    /// Where vehicle `answer` (the newest answer) is shown at `tNow` (the engine's clock), `dt` seconds after the last time
    /// it was shown as `s`. A newer answer is followed, not jumped to: on the same hop; into the stop at the end of the hop
    /// it is shown on; out of the stop it is shown at onto the next hop. Anything else ahead is jumped to; anything behind
    /// what is shown (a delay, an answer worked out a moment before the last) is waited for: a vehicle shown never goes
    /// back along its way. What is shown has a speed of its own, which changes no faster than a vehicle speeds up or brakes:
    /// it never halts or sets off at once, and it comes to a stand at every stop (the end of each hop).
    /// A train that is to be on another track than it is shown on, as its platform is another one now, stays on its own to the stop and changes there (`Shown.change`).
    /// One that is a minute or more ahead of where it is shown, as its departure is known only now, goes there in the same way: it is never seen to leap.
    static func show(_ s: Shown?, answer: VehicleHop, at tNow: Double, dt rawDt: Double, paths: HopPaths) -> Shown {
        let dt = s == nil ? 0 : min(1, max(0, rawDt))
        var (new, off) = next(s, answer: answer, at: tNow, dt: dt, paths: paths, isWatched: rawDt < 2)
        guard let s, off > beside || s.change != nil else { return new }
        var c = s.change ?? 0
        guard off > beside else {
            c = max(c, changeS - c) + dt
            if c < changeS { (new.change, new.left) = (c, s.left) }
            return new
        }
        if c > changeS / 2 { c = changeS - c }
        // (it begins to go from the next picture on, however long ago the last one was)
        if s.change != nil { c += dt }
        if c >= changeS / 2 {
            // (what it came on is another track: its rear end is on the way the newest answer has)
            (new.change, new.left, new.before) = (changeS / 2, off > far ? nil : s.coordinate, nil)
            return new
        }
        // Until it is gone it goes on as it did, but not out of a stop.
        var on = s
        if s.hop.standing || s.f >= 1 { on.speed = 0 } else {
            var hop = s.hop
            hop.onward = nil
            on = next(s, answer: hop, at: tNow, dt: dt, paths: paths, isWatched: true, leaps: false).shown
            on.hop.onward = s.hop.onward
        }
        (on.change, on.left) = (c, nil)
        return on
    }

    /// Where it is shown next, and for a train how many metres beside where it is shown now that begins, or how far it leaps, if it `isWatched` (it was shown a moment ago).
    private static func next(
        _ s: Shown?,
        answer: VehicleHop,
        at tNow: Double,
        dt: Double,
        paths: HopPaths,
        isWatched: Bool,
        leaps: Bool = true
    ) -> (shown: Shown, off: Double) {
        let v = hopAt(answer, tNow, paths: paths)
        // shares of the way's length (so a newer answer with other times or motion for the same hop moves nothing by
        // itself), and how fast that share grows (a second on)
        func share(_ x: VehicleHop, _ t: Double) -> Double {
            wayShare(x.way?.motion, x.arr - x.dep, hopFrac(x, t))
        }
        func rate(_ x: VehicleHop) -> Double {
            max(0, share(x, tNow + 1) - share(x, tNow))
        }
        // on average (a hop given no time, as measured times can leave one: as if driven at 25 m/s, not leapt)
        func pace(_ x: VehicleHop) -> Double {
            1 / max(x.arr - x.dep, wayLenM(x, paths: paths) / 25, 1)
        }

        // what it follows: on hop `rec` towards share `goal` going on at `goalRate` (shares a second); `jumped`: put there
        var rec = v, goal = 0.0, goalRate = 0.0, from = s?.f ?? 0, speed = s?.speed ?? 0, jumped = false
        if let s {
            if sameHop(s.hop, v) {
                if !v.standing { goal = share(v, tNow); goalRate = rate(v) }
                // the way as it was first sent while it still reaches well past the vehicle: kept (another part sent for
                // another box is the same way, give or take a metre: none of that shows)
                // (but for a train whose platform at the next stop is known only now, or is another one: it is led there while that is still far ahead)
                // (at the end of its last hop it takes the one of the newest answer, if that is known up to there: it stands there for good, and changes its track now)
                if let was = s.hop.way?.path, v.way?.path != was, s.f < 1 || (v.way?.end ?? 0) < 1, wayLeft(
                    s.hop,
                    s.f,
                    paths: paths
                ) > 0.4, !isLedOn(s, to: v, paths: paths) {
                    rec.way = s.hop.way
                    rec.way?.motion = v.way?.motion ?? s.hop.way?.motion
                    // (what it came on and what it goes on to belong to the track it is on)
                    if v.mode == .rail, v.way?.path?.side != was.side {
                        rec.behind = s.hop.behind
                        rec.onward?.way = s.hop.onward?.way ?? HopWayData()
                    }
                } else if v.mode == .rail, !v.standing, v.way?.path != s.hop.way?.path {
                    // (to another platform the way may be some metres longer or shorter: it goes on from where it is)
                    if let a = drawnLen(s.hop.way, paths: paths), let b = drawnLen(v.way, paths: paths),
                       case let k = a / b, abs(k - 1) > 1e-6
                    {
                        func off(_ f: Double) -> Double {
                            LiveGeo.distM(point(v, share: f, paths: paths), s.coordinate)
                        }
                        from = [s.f, clamp01(s.f * k), clamp01(1 - (1 - s.f) * k)].min { off($0) < off($1) } ?? s.f
                    }
                }
            } else if v.standing, !s.hop.standing, s.f >= 1, s.hop.nextSeq == v.nextSeq {
                // it has come to its stop
            } else if !s.hop.standing, s.f < 1, v.standing ? s.hop.nextSeq == v.nextSeq : follows(v, s.hop) {
                rec = s
                    .hop; goal = 1; goalRate =
                    0 // the answer has it at (or already past) the stop its hop leads to: into it first
            } else if !v.standing, s.hop.standing || s.f >= 1, follows(v, s.hop) {
                from = 0; goal = share(v, tNow); goalRate = rate(v) // it has left the stop it is shown at: out of it
            } else if v.standing, !s.hop.standing, follows(s.hop, v) {
                rec = s.hop; goal = s
                    .f // shown leaving a stop that a newer answer has it still standing at (a delay): it stops
            } else {
                jumped = true
            }
        } else {
            jumped = true
        }
        // never back along its way: an answer behind what is shown is waited for, the vehicle coming to a stand
        if let s, progress(rec, jumped ? (rec.standing ? 0 : share(rec, tNow)) : goal) < progress(
            s.hop,
            sameHop(s.hop, rec) ? from : s.f
        ) - 1e-9 {
            rec = s.hop; from = s.f; goal = s.f; goalRate = 0; jumped = false
        }
        let start = from
        var f: Double
        if rec.standing {
            f = 0
            speed = 0
        } else {
            let len = wayLenM(rec, paths: paths)
            if jumped {
                f = share(rec, tNow)
                speed = rate(rec) * len
            } else {
                // metres along the hop: where it is shown, where it is to be and how fast that goes on
                let at = from * len, to = goal * len, r = goalRate * len, err = to - at
                if leaps, err > jumpS * max(r, pace(rec) * len) {
                    f = goal
                    speed = r
                    jumped = true
                } else {
                    // the speed it is to have: its own, closing a gap in about glideS (or braking into it: no creeping up
                    // on it), at most twice its pace; behind it, slower (never back); and slow enough to stand at the stop
                    // the hop ends at
                    let cap = min(
                        max(2 * r, 2 * pace(rec) * len, 1),
                        v.mode == .rail ? max(r, Self.fastest) : .infinity
                    )
                    var want = err >= 0 ? min(cap, max(r + err / glideS, (2 * brakeInto * err).squareRoot())) : max(
                        0,
                        r + err / glideS
                    )
                    want = min(want, (2 * brakeInto * max(0, len - at)).squareRoot())
                    speed += max(-accelMax * dt, min(accelMax * dt, want - speed))
                    speed = max(0, speed)
                    var m = at + speed * dt
                    if m >= len - 0.02 { m = len; speed = 0 }
                    f = len > 0 ? m / len : 1
                }
            }
        }
        f = clamp01(f)
        // (the hop before, while it is this one's: a train's rear end is still on it)
        var before: VehicleHop?
        if let s {
            if sameHop(s.hop, rec) { before = s.before }
            else if follows(rec, s.hop) { before = s.hop.standing ? s.before : s.hop }
        }
        let at = rec.standing ? standing(rec, paths: paths) : point(rec, share: f, paths: paths)
        var off = 0.0
        if let s, !jumped, v.mode == .rail,
           rec.standing || rec.standing != s.hop.standing || rec.way?.path != s.hop.way?.path
        {
            off = LiveGeo.distM(rec.standing ? at : point(rec, share: start, paths: paths), s.coordinate)
        }
        if let s, jumped, isWatched, case let gone = LiveGeo.distM(at, s.coordinate), gone > leapM { off = gone }
        return (Shown(hop: rec, f: f, coordinate: at, speed: speed, before: before), off)
    }

    /// The way it is shown on and the one of a newer answer lead to two tracks of a stop, but are the same all along the train and for a while before it.
    private static func isLedOn(_ s: Shown, to v: VehicleHop, paths: HopPaths) -> Bool {
        guard let was = s.hop.way, let new = v.way, was.path?.side != new.path?.side else { return false }
        let len = wayLenM(v, paths: paths), at = s.f * len, a = was.path?.side, b = new.path?.side
        // (a part of the way sent for another box may end just before the train)
        guard new.start <= was.start || at - new.start * len > longest, new.end >= was.end || wayLeft(
            v,
            s.f,
            paths: paths
        ) > 0.4 else { return false }
        let x = TrackNet.led(was.start, was.end, of: len), y = TrackNet.led(new.start, new.end, of: len)
        return (a?.from == b?.from || at > max(x.from, y.from) + longest / 2) && (a?.to == b?.to || len - at > max(
            x.to,
            y.to
        ) + longest / 2)
    }
    /// Metres of the longest trains.
    private static let longest = 400.0

    /// Where one that stands at a stop is: where the way it came on ends, or the one it leaves on begins.
    static func standing(_ v: VehicleHop, paths: HopPaths) -> CLLocationCoordinate2D {
        func isOwn(_ p: EncodedPath) -> Bool {
            p.side != nil || v.mode == .rail
        }
        if let w = v.behind, w.end >= 1, let path = w.path, isOwn(path),
           let p = paths.line(path).points.last { return p }
        if let w = v.onward?.way, w.start <= 0, let path = w.path, isOwn(path),
           let p = paths.line(path).points.first { return p }
        return v.point ?? v.from
    }

    /// Km of its way sent (its way's `path`) left beyond share `f` (the way's whole length unknown: as if it were 1 km).
    static func wayLeft(_ v: VehicleHop, _ f: Double, paths: HopPaths) -> Double {
        guard let path = v.way?.path else { return 0 }
        let line = paths.line(path)
        guard line.points.count >= 2 else { return 0 }
        let (a, b) = span(v.way)
        if f < a { return 0 }
        if b >= 1 { return .infinity }
        return b > a ? ((b - f) / (b - a)) * line.lengthKm : 0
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
