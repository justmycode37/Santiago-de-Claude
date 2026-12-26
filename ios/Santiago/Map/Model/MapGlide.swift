import Foundation

/// A curve of time from 0,0 to 1,1 with two handles, as CSS writes it.
nonisolated struct TimeCurve: Sendable {
    let x1: Double, y1: Double, x2: Double, y2: Double
    init(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double) { (self.x1, self.y1, self.x2, self.y2) = (x1, y1, x2, y2) }

    /// CSS's `ease`: what the web's map moves with where nothing else is said.
    static let ease = TimeCurve(0.25, 0.1, 0.25, 1)
    /// What a thrown map runs out with.
    static let thrown = TimeCurve(0, 0, 0.3, 1)

    func callAsFunction(_ x: Double) -> Double {
        if x <= 0 { return 0 }
        if x >= 1 { return 1 }
        func at(_ t: Double, _ a: Double, _ b: Double) -> Double { ((1 - 3 * b + 3 * a) * t + 3 * b - 6 * a) * t * t + 3 * a * t }
        var (low, high, t) = (0.0, 1.0, x)
        for _ in 0..<40 {
            let miss = at(t, x1, x2) - x
            if abs(miss) < 1e-9 { break }
            if miss > 0 { high = t } else { low = t }
            let slope = (3 * (1 - 3 * x2 + 3 * x1) * t + 2 * (3 * x2 - 6 * x1)) * t + 3 * x1, next = t - miss / slope
            t = next > low && next < high ? next : (low + high) / 2
        }
        return at(t, y1, y2)
    }
}

/// One move of the camera from where it is to somewhere else, as the web's map makes it (`easeTo` and `flyTo` of MapLibre GL JS).
nonisolated struct MapGlide: Sendable {
    enum Pace: Sendable {
        case curve(TimeCurve)
        case even
        /// Slower and slower, half as fast after each `half` seconds (a map that was twisted).
        case runsOut(half: Double)

        func done(_ t: Double, takes: Double) -> Double {
            switch self {
            case .curve(let c): return c(t)
            case .even: return t
            case .runsOut(let half): return t >= 1 ? 1 : (1 - exp2(-t * takes / half)) / (1 - exp2(-takes / half))
            }
        }
    }

    /// Where it goes; what is not said stays as it is.
    struct Goal: Sendable {
        var place: SIMD2<Double>?, zoom: Double?, heading: Double?, pitch: Double?, edges: SIMD4<Double>?
        /// This place stays under the point it is under.
        var around: SIMD2<Double>?
        /// `place` comes to lie this far from the middle.
        var beside = SIMD2<Double>.zero
    }

    private enum Way: Sendable {
        case still(SIMD2<Double>, at: SIMD2<Double>)
        /// Faster at first where it zooms in, slower where it zooms out: it is even on the screen.
        case straight(base: Double)
        /// Out and in again (van Wijk's way), `length` long.
        case flight(rho: Double, r0: Double, w0: Double, distance: Double, length: Double)
        /// …without going anywhere.
        case dive(rho: Double, length: Double)
    }

    private let way: Way, from: MapEye, start: Double
    /// Where the camera's ground begins, and how far it goes.
    private let origin: SIMD2<Double>, by: SIMD2<Double>
    private let zoom: Double, heading: Double, pitch: Double, edges: SIMD4<Double>, beside: SIMD2<Double>, pace: Pace
    /// Seconds.
    let takes: Double

    static let usual = 0.5

    /// There in one move.
    init(_ eye: MapEye, to goal: Goal, at t: Double, takes: Double = usual, pace: Pace = .curve(.ease)) {
        let first = eye.place(at: eye.middle + goal.beside), end = eye.held(goal.place ?? first, goal.zoom ?? eye.zoom), scale = exp2(end.zoom - eye.zoom)
        let way: Way = goal.around.map { .still($0, at: eye.point(of: $0)) } ?? .straight(base: end.zoom > eye.zoom ? min(2, scale) : max(0.5, scale))
        self.init(way, eye, goal, from: first, to: end, at: t, takes: takes, pace: pace)
    }

    /// Over there in a flight, out and in again.
    /// - Parameters:
    ///   - takes: nil: as long as the way is long, at this `speed`
    ///   - most: a flight that would take longer is not made: it is there at once
    init(flying eye: MapEye, to goal: Goal, at t: Double, takes: Double? = nil, speed: Double = 1.2, most: Double = .infinity) {
        let first = eye.place(at: eye.middle + goal.beside), end = eye.held(goal.place ?? first, goal.zoom ?? eye.zoom)
        let w0 = max(eye.size.x, eye.size.y), w1 = w0 / exp2(end.zoom - eye.zoom), d = (end.place - first) * eye.world, u1 = (d.x * d.x + d.y * d.y).squareRoot()
        let out = eye.held(end.place, min(MapZoom.min, eye.zoom, end.zoom)).zoom, widest = w0 / exp2(out - eye.zoom)
        let rho = min(1.42, (widest / u1 * 2).squareRoot()), r2 = rho * rho
        func turning(_ descent: Bool) -> Double {
            let b = (w1 * w1 - w0 * w0 + (descent ? -1 : 1) * r2 * r2 * u1 * u1) / (2 * (descent ? w1 : w0) * r2 * u1)
            return log((b * b + 1).squareRoot() - b)
        }
        let r0 = turning(false), length = (turning(true) - r0) / rho
        let flies = u1 >= 0.000002 && length.isFinite, way: Way, long: Double
        if flies { (way, long) = (.flight(rho: rho, r0: r0, w0: w0, distance: u1, length: length), length) } else {
            guard abs(w0 - w1) >= 0.000001 else { self.init(eye, to: goal, at: t, takes: takes ?? Self.usual); return }
            long = abs(log(w1 / w0)) / rho
            way = .dive(rho: w1 < w0 ? -rho : rho, length: long)
        }
        let time = takes ?? long / speed
        self.init(way, eye, goal, from: first, to: end, at: t, takes: time > most ? 0 : time, pace: .curve(.ease))
    }

    private init(_ way: Way, _ eye: MapEye, _ goal: Goal, from first: SIMD2<Double>, to end: (place: SIMD2<Double>, zoom: Double), at t: Double, takes: Double, pace: Pace) {
        (self.way, from, start, origin, by, zoom) = (way, eye, t, first, end.place - first, end.zoom)
        // (the short way round)
        heading = goal.heading.map { eye.heading + MapEye.turned($0 - eye.heading) } ?? eye.heading
        (pitch, edges, beside, self.pace, self.takes) = (goal.pitch ?? eye.pitch, goal.edges ?? eye.edges, goal.beside, pace, takes)
    }

    var end: Double { start + takes }

    /// - Parameter land: where the map ends now
    func aimed(_ goal: Goal, land: GeoBox) -> MapGlide {
        var from = from
        from.set(land: land)
        return switch way {
        case .flight, .dive: MapGlide(flying: from, to: goal, at: start, takes: takes)
        case .still, .straight: MapGlide(from, to: goal, at: start, takes: takes, pace: pace)
        }
    }

    /// The camera at a time; `eye`: where it is now.
    func eye(_ eye: MapEye, at t: Double) -> MapEye {
        let share = takes > 0 ? min(1, max(0, (t - start) / takes)) : 1, k = share == 1 ? 1 : pace.done(share, takes: takes)
        var e = eye
        func swing() {
            if heading != from.heading { e.turn(to: from.heading + (heading - from.heading) * k) }
            if pitch != from.pitch { e.tilt(to: from.pitch + (pitch - from.pitch) * k) }
            if edges != from.edges { e.set(edges: from.edges + (edges - from.edges) * k) }
        }
        func go(_ share: Double) { e.put(origin + by * share, at: e.middle + beside) }
        switch way {
        case .still(let place, let point):
            if zoom != from.zoom { e.zoom(to: from.zoom + (zoom - from.zoom) * k) }
            swing()
            e.put(place, at: point)
        case .straight(let base):
            if zoom != from.zoom { e.zoom(to: from.zoom + (zoom - from.zoom) * k) }
            swing()
            go(k * pow(base, 1 - k))
        case .flight(let rho, let r0, let w0, let distance, let length):
            swing()
            let r = r0 + rho * k * length
            e.zoom(to: k == 1 ? zoom : from.zoom + log2(cosh(r) / cosh(r0)))
            go(k == 1 ? 1 : w0 * (cosh(r0) * tanh(r) - sinh(r0)) / (rho * rho) / distance)
        case .dive(let rho, let length):
            swing()
            e.zoom(to: k == 1 ? zoom : from.zoom - rho * k * length / log(2))
            go(k == 1 ? 1 : 0)
        }
        return e
    }
}
