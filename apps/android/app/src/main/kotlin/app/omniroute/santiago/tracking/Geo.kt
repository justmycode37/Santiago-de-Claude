package app.omniroute.santiago.tracking

import kante.v1.BBox
import kotlin.math.PI
import kotlin.math.asin
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.sqrt

/** A position in degrees. Tracking works on plain doubles; Kante's Coord is converted once per line. */
data class LL(val lat: Double, val lon: Double)

/** The nearest place of a segment to a point: metres off it, and how far along it (0…1). */
internal data class SegFoot(val d: Double, val t: Double)

/** The nearest place of a line to a point: metres off it, and km along the line. */
internal data class LineFoot(val d: Double, val km: Double)

/** The geometry of apps/web/src/geo.ts, enough for tracking: distances in km or m, bearings clockwise from north. */
internal object Geo {
    private const val EARTH_KM = 6371.0088
    private const val RAD = PI / 180

    fun distKm(a: LL, b: LL): Double {
        val dLat = (b.lat - a.lat) * RAD
        val dLon = (b.lon - a.lon) * RAD
        val h = sin(dLat / 2).let { it * it } + cos(a.lat * RAD) * cos(b.lat * RAD) * sin(dLon / 2).let { it * it }
        return 2 * EARTH_KM * asin(min(1.0, sqrt(h)))
    }

    fun distM(a: LL, b: LL): Double = distKm(a, b) * 1000

    fun offset(p: LL, east: Double, north: Double): LL {
        val m = EARTH_KM * 1000 * RAD
        return LL(p.lat + north / m, p.lon + east / (m * cos(p.lat * RAD)))
    }

    fun bearingDeg(a: LL, b: LL): Double {
        val f1 = a.lat * RAD
        val f2 = b.lat * RAD
        val dl = (b.lon - a.lon) * RAD
        val y = sin(dl) * cos(f2)
        val x = cos(f1) * sin(f2) - sin(f1) * cos(f2) * cos(dl)
        return (atan2(y, x) / RAD + 360) % 360
    }

    /** Cumulative km along a line, one per point. */
    fun cumKm(cs: List<LL>): DoubleArray {
        val out = DoubleArray(cs.size)
        for (i in 1 until cs.size) out[i] = out[i - 1] + distKm(cs[i - 1], cs[i])
        return out
    }

    fun lengthKm(cs: List<LL>): Double = if (cs.size < 2) 0.0 else cumKm(cs).last()

    /** The point km along a line, clamped to it. */
    fun pointAtKm(cs: List<LL>, cum: DoubleArray, km: Double): LL? {
        if (cs.isEmpty()) return null
        if (cs.size == 1 || km <= 0) return cs.first()
        if (km >= cum.last()) return cs.last()
        var lo = 0
        var hi = cum.size - 1
        while (hi - lo > 1) {
            val mid = (lo + hi) ushr 1
            if (cum[mid] <= km) lo = mid else hi = mid
        }
        val seg = cum[hi] - cum[lo]
        val t = if (seg > 0) (km - cum[lo]) / seg else 0.0
        return lerp(cs[lo], cs[hi], t)
    }

    fun lerp(a: LL, b: LL, t: Double) = LL(a.lat + (b.lat - a.lat) * t, a.lon + (b.lon - a.lon) * t)

    /** The foot of p on segment a–b, on a local flat projection around p (good to well under a metre over a few km). */
    fun projectOnSeg(p: LL, a: LL, b: LL): SegFoot {
        val kx = cos(p.lat * RAD) * EARTH_KM * 1000 * RAD
        val ky = EARTH_KM * 1000 * RAD
        val ax = (a.lon - p.lon) * kx
        val ay = (a.lat - p.lat) * ky
        val bx = (b.lon - p.lon) * kx
        val by = (b.lat - p.lat) * ky
        val dx = bx - ax
        val dy = by - ay
        val len2 = dx * dx + dy * dy
        val t = if (len2 > 0) max(0.0, min(1.0, -(ax * dx + ay * dy) / len2)) else 0.0
        val x = ax + dx * t
        val y = ay + dy * t
        return SegFoot(sqrt(x * x + y * y), t)
    }

    /** The nearest place of a line to p (from fromKm on, when given); null for an empty line. */
    fun projectOnto(cs: List<LL>, cum: DoubleArray, p: LL, fromKm: Double = Double.NEGATIVE_INFINITY): LineFoot? {
        if (cs.isEmpty()) return null
        if (cs.size == 1) return LineFoot(distM(p, cs[0]), 0.0)
        var best: LineFoot? = null
        for (j in 0 until cs.size - 1) {
            if (cum[j + 1] < fromKm) continue
            val q = projectOnSeg(p, cs[j], cs[j + 1])
            var km = cum[j] + q.t * (cum[j + 1] - cum[j])
            var d = q.d
            if (km < fromKm) {
                km = fromKm
                d = distM(p, pointAtKm(cs, cum, fromKm)!!)
            }
            if (best == null || d < best.d) best = LineFoot(d, km)
        }
        return best
    }

    /** The direction of a line at km, looking `aheadKm` on (a bend does not swing it); null on a stretch too short. */
    fun bearingAlong(cs: List<LL>, cum: DoubleArray, km: Double, aheadKm: Double = 0.025): Double? {
        val a = pointAtKm(cs, cum, km) ?: return null
        val b = pointAtKm(cs, cum, km + aheadKm) ?: return null
        return if (distKm(a, b) > 0.008) bearingDeg(a, b) else null
    }

    fun turnDeg(x: Double, y: Double): Double {
        val d = kotlin.math.abs(((x - y) % 360 + 360) % 360)
        return min(d, 360 - d)
    }
}

/** The square around [here] that reaches [halfM] metres each way. */
internal fun boxAround(here: LL, halfM: Double): BBox =
    BBox.newBuilder()
        .setSouthWest(Geo.offset(here, -halfM, -halfM).coord())
        .setNorthEast(Geo.offset(here, halfM, halfM).coord())
        .build()
