import Foundation

/// The compass smoothed, with how far it wavers (compass.ts `CompassFilter`).
nonisolated struct CompassFilter {
    private(set) var deg: Double?
    private(set) var spread = 70.0
    private var at = -Double.infinity
    private var jitter = 0.0

    mutating func update(_ reading: Double, accuracy: Double?, t: Double) {
        let fresh = deg == nil || t - at > 2, off = fresh ? 0 : IndoorFilter.angle(reading, deg!)
        jitter = fresh ? 225 : 0.92 * jitter + 0.08 * off * off
        let target = min(70, max(15, accuracy ?? 22, 1.5 * jitter.squareRoot()))
        deg = fresh ? reading : (deg! + off * 0.25 + 360).truncatingRemainder(dividingBy: 360)
        spread = fresh ? target : spread + (target - spread) * 0.1
        at = t
    }
}

/// Steps and the way you walk from the phone's motion (indoorloc.ts `SensorsImpl`): a step is a rise and fall of the
/// upward acceleration; the heading is turned by the gyroscope and drawn to the compass over 20 s, as steel in the
/// platforms bends a compass for a while.
nonisolated struct IndoorMotion {
    struct Step: Sendable { var length: Double; var heading: Double?; var sigma: Double? }

    private(set) var heading: Double?
    private(set) var headingSigma = 90.0
    private var compass = CompassFilter()
    private var headingAt: Double?
    private var handHeld = true
    private var recent: [Double] = []
    private var high = -1e9, low = 1e9, rising = false
    private var lastStep = 0.0
    private var pressures: [Double] = []

    /// A compass reading, in degrees from true north.
    mutating func compass(_ deg: Double, accuracy: Double?, t: Double) {
        compass.update(deg, accuracy: accuracy, t: t)
        guard let c = compass.deg else { return }
        guard let h = heading, let last = headingAt else {
            heading = c
            headingSigma = accuracy.map { $0 > 0 ? max(20, $0) : 30 } ?? 30
            headingAt = t
            return
        }
        let dt = min(1, max(0, t - last)), k = dt / 5
        headingAt = t
        heading = (h + dt / 20 * IndoorFilter.angle(c, h) + 360).truncatingRemainder(dividingBy: 360)
        headingSigma = min(45, max(15, headingSigma * (1 - k) + k * abs(IndoorFilter.angle(c, heading!))))
    }

    /// The time a reading of the motion sensors stands for: since the one before, but no turn is carried on over a gap. Nil: it is not newer.
    static func interval(since last: Double?, _ t: Double) -> Double? {
        guard let last else { return 1.0 / 60 }
        return t > last ? min(0.2, t - last) : nil
    }

    /// One reading of the motion sensors: gravity and your own acceleration in g, rotation in rad/s, all in the phone's
    /// axes. Gives a step when one has just ended.
    mutating func motion(
        t: Double,
        dt: Double,
        gravity g: SIMD3<Double>,
        acceleration a: SIMD3<Double>,
        rotation r: SIMD3<Double>
    ) -> Step? {
        let n = max(1e-6, (g * g).sum().squareRoot()), down = g / n
        // (0°: flat, the screen up; 90°: upright. Past 80° it hangs in a hand or a pocket)
        handHeld = abs(atan2(-g.y, -g.z) * 180 / .pi) < 80
        let yaw = (r * down).sum() * 180 / .pi
        if let h = heading { heading = (h + yaw * dt + 360).truncatingRemainder(dividingBy: 360) }
        return step(t: t, up: (a * down).sum() * 9.81)
    }

    /// `up`: the upward acceleration, m/s².
    mutating func step(t: Double, up: Double) -> Step? {
        recent = recent.suffix(4) + [up]
        let sm = recent.reduce(0, +) / Double(recent.count)
        high = max(high, sm); low = min(low, sm); rising = rising || sm > 1.2
        guard rising, sm < 0, t - lastStep > 0.3 else { return nil }
        let length = min(0.95, max(0.45, 0.48 * pow(max(high - low, 0.5), 0.25))), gap = t - lastStep
        lastStep = t; high = -1e9; low = 1e9; rising = false
        if gap > 2.5 { return nil }
        let h = handHeld ? heading : nil
        return Step(length: length, heading: h, sigma: h == nil ? nil : max(20, headingSigma))
    }

    /// The middle of the last five readings; nil for one that cannot be.
    mutating func pressure(_ hPa: Double) -> Double? {
        guard hPa > 500 else { return nil }
        pressures = pressures.suffix(4) + [hPa]
        return pressures.sorted()[pressures.count / 2]
    }
}
