import CoreLocation
import Foundation

/// Where the phone is along the way of the vehicle it is in, how fast that goes and how it changes: a Kalman filter along one line. A fix tells of the moment it was taken, which is up to some seconds ago when it comes; what is
/// asked for is now. A vehicle keeps on speeding up or braking for some seconds, and then rather goes on evenly.
nonisolated struct OwnFilter: Sendable {
    /// Metres along the way, m/s and m/s², at `t` (s).
    private(set) var s: Double, v: Double, a = 0.0, t: Double
    private var p: [Double] // the upper half of how they vary together: ss, sv, sa, vv, va, aa
    /// How much a vehicle speeds up or brakes as a rule (m/s²), and for how long at a time (s).
    private let pull: Double
    private static let lasts = 6.0
    /// The fixes left out that follow each other: far off, but agreeing.
    private var out: [(t: Double, s: Double)] = []

    init(at s: Double, speed v: Double, t: Double, sigma: Double, speedSigma: Double, pull: Double) {
        (self.s, self.v, self.t, self.pull) = (s, v, t, pull)
        p = [sigma * sigma, 0, 0, speedSigma * speedSigma, 0, pull * pull / 4]
    }

    /// How sure the place is (m).
    var sigma: Double { max(0, p[0]).squareRoot() }

    /// Where it is some time after the last fix: as it went on then.
    func ahead(to now: Double) -> (s: Double, v: Double, a: Double) {
        let dt = max(0, now - t), e = exp(-dt / Self.lasts), T = Self.lasts
        let v1 = v + a * T * (1 - e), s1 = s + v * dt + a * T * (dt - T * (1 - e))
        // (one that brakes comes to a stand, and does not go back)
        guard v1 < 0, a < 0, v >= 0 else { return (s1, v1, a * e) }
        let x = min(0.999, v / (-a * T)), stop = -T * log(1 - x)
        return (s + v * stop + a * T * (stop - T * (1 - exp(-stop / T))), 0, 0)
    }

    private mutating func predict(to now: Double) {
        while t < now - 1e-6 {
            let dt = min(0.5, now - t), T = Self.lasts, e = exp(-dt / T), g = T * (1 - e), h = T * (dt - g), q = 2 * pull * pull / T
            (s, v, a) = (s + v * dt + a * h, v + a * g, a * e)
            let (ss, sv, sa, vv, va, aa) = (p[0], p[1], p[2], p[3], p[4], p[5])
            // F = [1 dt h; 0 1 g; 0 0 e]
            let r0 = (ss + dt * sv + h * sa, sv + dt * vv + h * va, sa + dt * va + h * aa), r1 = (sv + g * sa, vv + g * va, va + g * aa)
            p = [r0.0 + dt * r0.1 + h * r0.2 + q * pow(dt, 5) / 20, r0.1 + g * r0.2 + q * pow(dt, 4) / 8, e * r0.2 + q * pow(dt, 3) / 6,
                 r1.1 + g * r1.2 + q * pow(dt, 3) / 3, e * r1.2 + q * dt * dt / 2, e * e * aa + q * dt]
            t += dt
        }
    }

    /// One number that was measured: of the place (`k` 0) or the speed (1).
    private mutating func measure(_ k: Int, _ z: Double, _ sigma: Double) {
        let row = k == 0 ? [p[0], p[1], p[2]] : [p[1], p[3], p[4]], w = row[k] + sigma * sigma, g = row.map { $0 / w }, d = z - (k == 0 ? s : v)
        s += g[0] * d; v += g[1] * d; a += g[2] * d
        p = [p[0] - g[0] * row[0], p[1] - g[0] * row[1], p[2] - g[0] * row[2], p[3] - g[1] * row[1], p[4] - g[1] * row[2], p[5] - g[2] * row[2]]
    }

    enum Taken: Sendable { case yes, late, off, anew }
    /// A fix: its place along the way, and its speed where the phone gives one.
    mutating func take(at z: Double, accuracy: Double, speed: Double?, speedAccuracy: Double?, t at: Double) -> Taken {
        guard at > t + 0.05 else { return .late }
        let sigma = max(3.5, 0.75 * accuracy)
        var next = self
        next.predict(to: at)
        // (the first ones after a tunnel are often far off: one alone moves nothing)
        if abs(z - next.s) > 4 * hypot(next.sigma, sigma) + 25 {
            out = out.filter { at - $0.t < 12 && abs(z - $0.s - next.v * (at - $0.t)) < 3 * sigma + 20 + 6 * (at - $0.t) } + [(at, z)]
            guard out.count >= 3 else { return .off }
            let first = out[0], v = speed ?? max(0, (z - first.s) / max(1, at - first.t))
            self = OwnFilter(at: z, speed: v, t: at, sigma: sigma, speedSigma: 2, pull: pull)
            return .anew
        }
        next.out = []
        next.measure(0, z, sigma)
        if let speed, speed >= 0 {
            // (standing is known for sure)
            next.measure(1, speed, speed < 0.4 ? 0.3 : min(3, max(0.5, speedAccuracy ?? 0.8)))
        }
        if next.v < 0 { next.v = 0; next.a = max(0, next.a) }
        self = next
        return .yes
    }

    /// The way before it has become so much longer.
    mutating func move(by d: Double) { out = out.map { ($0.t, $0.s + d) }; s += d }
}
