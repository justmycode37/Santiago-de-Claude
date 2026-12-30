package app.omniroute.santiago.indoor

import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sqrt

/** Signed difference a − b in degrees, in −180..180. */
internal fun angDiff(a: Double, b: Double): Double = ((a - b + 540.0) % 360.0 + 360.0) % 360.0 - 180.0

/**
 * Steps from the accelerometer, as `Sensors._motion` / `_detectStep` in apps/web/src/indoorloc.ts: gravity by a
 * low-pass (time constant 1 s), vertical acceleration as the projection onto it, a 5-sample mean, and a step at each
 * peak above 1.2 m/s² followed by a fall below 0, at least 0.3 s after the last. Length from the swing (Weinberg),
 * 0.45–0.95 m. The first step after a pause of more than 2.5 s has no length yet and is not reported.
 */
class StepDetector {
    /** A step at [t] seconds, [length] metres. */
    data class Step(val t: Double, val length: Double)

    private var grav = doubleArrayOf(0.0, 0.0, 9.81)
    private var gravInit = false
    private val buf = ArrayDeque<Double>()
    private var lastStep = 0.0
    private var lastT: Double? = null
    private var hi = -1e9
    private var lo = 1e9
    private var rising = false

    /** One accelerometer sample including gravity (m/s², device axes) at [t] seconds. A step, or null. */
    fun sample(ax: Double, ay: Double, az: Double, t: Double): Step? {
        val dt = lastT?.let { (t - it).coerceIn(0.001, 0.2) } ?: 0.016
        lastT = t
        if (!gravInit) {
            grav = doubleArrayOf(ax, ay, az)
            gravInit = true
        }
        val a = dt / (1 + dt)
        grav = doubleArrayOf(grav[0] + a * (ax - grav[0]), grav[1] + a * (ay - grav[1]), grav[2] + a * (az - grav[2]))
        val gn = sqrt(grav[0] * grav[0] + grav[1] * grav[1] + grav[2] * grav[2]).takeIf { it > 0 } ?: 9.81
        val av = (ax * grav[0] + ay * grav[1] + az * grav[2]) / gn - gn
        return vertical(av, t)
    }

    /** One vertical acceleration (gravity removed, m/s²) at [t] seconds. */
    fun vertical(av: Double, t: Double): Step? {
        buf.addLast(av)
        if (buf.size > 5) buf.removeFirst()
        val sm = buf.sum() / buf.size
        hi = max(hi, sm)
        lo = min(lo, sm)
        if (sm > 1.2 && !rising) rising = true
        if (rising && sm < 0 && t - lastStep > 0.3) {
            val swing = hi - lo
            val length = min(0.95, max(0.45, 0.48 * max(swing, 0.5).pow(0.25)))
            val gap = t - lastStep
            lastStep = t
            rising = false
            hi = -1e9
            lo = 1e9
            if (gap > 2.5) return null
            return Step(t, length)
        }
        return null
    }
}

/**
 * The walking heading, as `Sensors._orient` in apps/web/src/indoorloc.ts: the gyro carries it, the compass (true north)
 * pulls it slowly (time constant 20 s), and how far the compass disagrees lately widens its uncertainty (15–45°).
 * Android's gyro has a fixed sign, so it need not be learnt as in the browser.
 */
class HeadingFusion {
    var heading: Double? = null
        private set

    var sigma: Double = 90.0
        private set

    private var lastCompassT: Double? = null

    /** The gyro turned the phone by [deg] about the vertical (positive: clockwise seen from above, like a compass). */
    fun gyro(deg: Double) {
        val h = heading ?: return
        heading = ((h + deg) % 360 + 360) % 360
    }

    /** A compass reading (deg, true north) at [t] seconds; [accuracyDeg] if the sensor gives one. */
    fun compass(deg: Double, t: Double, accuracyDeg: Double? = null) {
        val h = heading
        if (h == null) {
            heading = (deg % 360 + 360) % 360
            sigma = if (accuracyDeg != null && accuracyDeg > 0) max(20.0, accuracyDeg) else 30.0
            lastCompassT = t
            return
        }
        val dt = lastCompassT?.let { (t - it).coerceIn(0.0, 1.0) } ?: 0.02
        lastCompassT = t
        val k = dt / 20
        heading = ((h + k * angDiff(deg, h)) % 360 + 360) % 360
        val kk = dt / 5
        sigma = min(45.0, max(15.0, sigma * (1 - kk) + kk * abs(angDiff(deg, heading!!))))
        if (accuracyDeg != null && accuracyDeg > sigma) sigma = min(60.0, accuracyDeg)
    }

    fun reset() {
        heading = null
        sigma = 90.0
        lastCompassT = null
    }
}

/** A short median (5 readings) against single-sample pressure spikes, fed on at most once a second. */
class PressureSmoother {
    private val buf = ArrayDeque<Double>()
    private var lastOut: Double? = null

    /**
     * A reading (hPa) at [t] seconds; the median to feed, or null (implausible reading, or under a second since the
     * last).
     */
    fun sample(hPa: Double, t: Double): Double? {
        if (!(hPa > 500 && hPa < 1100)) return null
        buf.addLast(hPa)
        if (buf.size > 5) buf.removeFirst()
        val last = lastOut
        if (last != null && t - last < 1.0) return null
        lastOut = t
        return buf.sorted()[buf.size / 2]
    }
}
