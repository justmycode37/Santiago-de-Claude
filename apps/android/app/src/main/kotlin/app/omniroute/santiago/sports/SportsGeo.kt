package app.omniroute.santiago.sports

import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min

/** A position in degrees. */
data class LngLat(val lon: Double, val lat: Double)

/** Metres in a degree of latitude, as apps/web/src/extensions/ski/route.ts counts them. */
internal const val M_PER_DEG = 111_195.0

/** Flat-earth distance in metres: exact enough over a ski area and fast. */
internal fun distM(lon1: Double, lat1: Double, lon2: Double, lat2: Double): Double {
    val k = cos(((lat1 + lat2) / 2) * PI / 180)
    return hypot((lon1 - lon2) * k, lat1 - lat2) * M_PER_DEG
}

internal fun distM(a: LngLat, b: LngLat) = distM(a.lon, a.lat, b.lon, b.lat)

/** A polyline as parallel arrays; `z` is the terrain height of each vertex where the data has it (bike trails). */
class Line(val lon: DoubleArray, val lat: DoubleArray, val z: DoubleArray? = null) {
    val size
        get() = lon.size

    val firstLon
        get() = lon[0]

    val firstLat
        get() = lat[0]

    val lastLon
        get() = lon[lon.size - 1]

    val lastLat
        get() = lat[lat.size - 1]

    fun lengthM(): Double {
        var m = 0.0
        for (i in 1 until size) m += distM(lon[i - 1], lat[i - 1], lon[i], lat[i])
        return m
    }

    fun points(reversed: Boolean = false): List<LngLat> {
        val out = ArrayList<LngLat>(size)
        if (reversed) for (i in size - 1 downTo 0) out.add(LngLat(lon[i], lat[i]))
        else for (i in 0 until size) out.add(LngLat(lon[i], lat[i]))
        return out
    }
}

/** How far a point is from a line, how far along it, and the edge it is nearest to (i - 1 to i) and the share of it. */
internal data class Beside(val d: Double, val along: Double, val i: Int, val t: Double)

internal fun beside(line: Line, lon: Double, lat: Double): Beside {
    val ky = M_PER_DEG
    val kx = cos(lat * PI / 180) * ky
    var d = Double.POSITIVE_INFINITY
    var along = 0.0
    var run = 0.0
    var at = 1
    var share = 0.0
    for (i in 1 until line.size) {
        val ax = (line.lon[i - 1] - lon) * kx
        val ay = (line.lat[i - 1] - lat) * ky
        val dx = (line.lon[i] - lon) * kx - ax
        val dy = (line.lat[i] - lat) * ky - ay
        val len = hypot(dx, dy)
        val t = if (len > 0) max(0.0, min(1.0, -(ax * dx + ay * dy) / (len * len))) else 0.0
        val e = hypot(ax + t * dx, ay + t * dy)
        if (e < d) {
            d = e
            along = run + t * len
            at = i
            share = t
        }
        run += len
    }
    return Beside(d, along, at, share)
}

internal fun pointAt(line: Line, i: Int, t: Double) =
    LngLat(
        line.lon[i - 1] + (line.lon[i] - line.lon[i - 1]) * t,
        line.lat[i - 1] + (line.lat[i] - line.lat[i - 1]) * t,
    )

/** A box widened by `m` metres, as inBox() in route.ts: the metres east-west counted at the point's latitude. */
internal fun inBox(lon: Double, lat: Double, w: Double, s: Double, e: Double, n: Double, m: Double = 0.0): Boolean {
    val mLat = m / M_PER_DEG
    val mLon = mLat / cos(lat * PI / 180)
    return lon >= w - mLon && lon <= e + mLon && lat >= s - mLat && lat <= n + mLat
}
