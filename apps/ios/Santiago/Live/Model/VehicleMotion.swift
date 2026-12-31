import CoreLocation
import Foundation

// The hops of the engine's answers and their paths. How a vehicle goes along them is for the shared fleet to say
// (`VehicleLayout`), which knows a path by its number (`HopPaths`).

/// How a vehicle moves on a hop: from `dep`, speeding up at `accel` (m/s²) to `cruise` (m/s), running at it, braking at
/// `brake` (m/s²) into the stop at `arr`; `lenM`: the hop's length on its way.
nonisolated struct HopMotion: Sendable, Equatable, Encodable {
    var accel: Double
    var brake: Double
    var cruise: Double
    var lenM: Double
}

/// An encoded polyline as a key: its line is looked up many times a frame, and to hash hundreds of letters each time would
/// cost more than all the rest.
nonisolated struct EncodedPath: Hashable, Sendable {
    let text: String
    /// Where beside that line it is driven.
    let side: TrackSide?
    /// That line, where it is known already: a train's over the points to its platform (`TrackNet`). It follows from the other two, once the tracks are known.
    private let laid: LiveLine?
    /// What the survey knows of the tracks along it. It follows from them too.
    let survey: WaySurvey?
    /// A number for the path as it was sent, and one for where beside it is driven.
    let key: UInt64, shape: Double
    private let hash: Int

    init(_ text: String, side: TrackSide? = nil, laid: LiveLine? = nil, survey: WaySurvey? = nil) {
        self.survey = survey
        self.text = text
        self.side = side
        self.laid = laid
        var h = Hasher()
        h.combine(text)
        key = UInt64(bitPattern: Int64(h.finalize()))
        h = Hasher()
        h.combine(key)
        h.combine(side)
        h.combine(laid != nil)
        hash = h.finalize()
        // (as many of its bits as a number in JSON has room for)
        shape = Double(UInt64(bitPattern: Int64(hash)) >> 12)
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
        a.hash == b.hash && a.side == b.side && a.text == b.text && (a.laid == nil) == (b.laid == nil)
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
    /// Only of an old recording (`RideLog`): how it was taken to run then. Else Rust works that out.
    var told: [[Double]]?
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
    /// How the engine found its times: by that Rust says when a train most likely runs. nil: by the times as they are, as for the journey under way.
    var likely: OwnWire.Forecast?
    /// Where the cab of a tram of its line halts, for the vehicle the phone is in: where it leaves, where it goes to and at the stop after that (`VehicleBodies.marks`).
    var marks: [CLLocationCoordinate2D?] = []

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

nonisolated extension OwnWire.Forecast: Equatable {
    static func == (a: Self, b: Self) -> Bool {
        (a.category, a.basis, a.observedSeq, a.observedKind, a.dep, a.onward)
            == (b.category, b.basis, b.observedSeq, b.observedKind, b.dep, b.onward)
    }
    /// None for what is no train.
    init?(_ v: Kante_V1_Vehicle) {
        guard v.line.mode == .rail else { return nil }
        self.init(
            basis: v.basis.rawValue, category: v.line.category,
            dep: v.hasForecastDep ? Double(v.forecastDep) : nil,
            observedKind: v.liveInfo.observedKind.rawValue,
            observedSeq: v.liveInfo.hasObservedSeq ? Int(v.liveInfo.observedSeq) : nil,
            onward: v.onward.hasForecastDep ? Double(v.onward.forecastDep) : nil
        )
    }
}

/// The decoded ways of the hops, by their encoded path (a way is the same string in every answer for it), and their numbers in the shared rules.
nonisolated final class HopPaths {
    private var lines: [EncodedPath: LiveLine] = [:]
    private var order: [EncodedPath] = []
    private let capacity: Int
    private var handles: [EncodedPath: Int] = [:]
    /// Told of again since they were last looked through: those stay.
    private var used: Set<EncodedPath> = []
    private var registered: [Int: EncodedPath] = [:]
    private static let lock = NSLock()
    nonisolated(unsafe) private static var oldest = 1
    private struct Measured: Encodable {
        var points: [[Double]], cum: [Double], loop: [Double]?, levels: [Int]?, limits: [UInt8]?
    }

    private func handle(_ path: EncodedPath) -> Int? {
        if let id = handles[path], Self.lock.withLock({ id >= Self.oldest }) { used.insert(path); return id }
        let l = line(path)
        let data = Measured(points: l.points.map(VehicleBodies.point), cum: l.cum,
                            loop: l.loop.map { [$0.from, $0.to, $0.middle, $0.length] }, levels: l.levels,
                            limits: path.survey?.known)
        guard let info: [Double] = Rules.ask(.vehicleMap, ["register": data]) else { return nil }
        let id = Int(info[0])
        Self.lock.withLock { Self.oldest = max(Self.oldest, Int(info[1])) }
        handles[path] = id
        // (one may still be shown on the number it had)
        if registered.count > 2 * capacity { registered = Dictionary(uniqueKeysWithValues: handles.map { ($1, $0) }) }
        registered[id] = path
        return id
    }

    /// What was registered under a number, or the road a bus was laid on by the shared rules (`MapRoads`). That is a path of its own: heights and decks are asked for by where it is driven, not by the way that was sent.
    func path(_ id: Int) -> EncodedPath? {
        if let known = registered[id] { return known }
        guard let road = RoadsWire.line(id) else { return nil }
        let line = LiveLine(road.points.map(VehicleBodies.coordinate), cum: road.cum)
        let path = EncodedPath("road \(id)", laid: line)
        registered[id] = path
        return path
    }

    func way(_ w: HopWayData?, _ mode: Kante_V1_Mode) -> VehicleBodies.Way? {
        guard let w, let path = w.path, let id = handle(path) else { return nil }
        let extra = w.beyond, side = path.side
        return .init(id: id, start: w.start, end: w.end, before: extra?.before, after: extra?.after,
                     tail: extra.flatMap { handle($0.start) }, lead: extra.flatMap { handle($0.end) },
                     key: path.key, laid: path.laidLine != nil || side != nil ? [0, path.shape] : nil,
                     sides: side.map { [$0.from, $0.to].map { $0.map { [$0.latitude, $0.longitude] } } })
    }

    init(capacity: Int = 600) {
        self.capacity = capacity
    }

    func line(_ path: EncodedPath) -> LiveLine {
        if let l = lines[path] { return l }
        let l = path.line
        lines[path] = l
        order.append(path)
        while order.count > capacity {
            let old = order.removeFirst()
            if used.remove(old) != nil { order.append(old); continue }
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

    private struct Sample: Encodable {
        var now = 0.0, dep = 0.0, arr: Double, anchor: [Double], motion: HopMotion?
    }
    /// The share of a hop's way it has gone after a share of its time.
    static func wayShare(_ m: HopMotion?, _ t: Double, _ f: Double) -> Double {
        let f = clamp01(f)
        let sample: [Double]? = Rules.ask(.vehicleMap, ["sample": Sample(
            arr: t, anchor: [0, f], motion: m
        )])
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
        for n in stride(from: ways.count, to: 1, by: -1) {
            if let b = box(ways.prefix(n).flatMap { $0 }), b.padded(0.3).isAskable { return b }
        }
        return ways.first.flatMap(box).flatMap { $0.isAskable ? $0 : nil }
    }

    /// Grown by a share of its size each way.
    func padded(_ share: Double) -> LiveBox {
        let dy = (north - south) * share, dx = (east - west) * share
        return LiveBox(south: south - dy, west: west - dx, north: north + dy, east: east + dx)
    }
    /// So many metres to every side of a place.
    init(round c: CLLocationCoordinate2D, metres m: Double) {
        let dy = m / LiveGeo.mPerDeg, dx = m / LiveGeo.kx(at: c.latitude)
        self.init(south: c.latitude - dy, west: c.longitude - dx, north: c.latitude + dy, east: c.longitude + dx)
    }

    /// What the engine is asked for: a box round what is looked at, which was so many kilometres from corner to corner.
    struct Cover: Equatable { var box: LiveBox, size: Double }
    /// The box to ask for the vehicles in this one; the last one while that is still good. nil: this is more than the engine answers for.
    /// - Parameter goes: whoever looks at it goes somewhere: those round them are needed well before they are seen
    func cover(had: Cover? = nil, goes: Bool = false) -> Cover? {
        struct Had: Encodable {
            var c: Cover
            func encode(to encoder: Encoder) throws {
                var a = encoder.unkeyedContainer()
                try a.encode(c.box.corners)
                try a.encode(c.size)
            }
        }
        struct Query: Encodable { var view: [Double], had: Had?, goes: Bool }
        struct Answer: Decodable { var box: [Double], size: Double, same: Bool }
        let query = Query(view: corners, had: had.map(Had.init), goes: goes)
        guard let a: Answer = Rules.ask(.vehicleMap, ["cover": query]) else { return nil }
        if a.same, let had { return had }
        return Cover(box: LiveBox(south: a.box[0], west: a.box[1], north: a.box[2], east: a.box[3]), size: a.size)
    }
    var corners: [Double] { [south, west, north, east] }

    /// The point is inside the box.
    func contains(point p: CLLocationCoordinate2D) -> Bool {
        p.latitude >= south && p.latitude <= north && p.longitude >= west && p.longitude <= east
    }

    /// The box contains `inner` all the way.
    func contains(_ inner: LiveBox) -> Bool {
        inner.south >= south && inner.west >= west && inner
            .north <= north && inner.east <= east
    }

    var isAskable: Bool { cover() != nil }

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
