package app.omniroute.santiago.sports

import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.hypot

/**
 * The operators' own piste maps (src/extensions/ski/pistemap.ts, ski/maps.json, by hand): the picture, its size in px,
 * and control points [lon, lat, x, y] where the metadata has them, to put you on it. An entry with no size or points is
 * a link only (the operator's PDF or map page).
 */
class PisteMap(val url: String, val w: Double, val h: Double, val points: List<DoubleArray>) {
    /** A picture with you on it; else only a page to open. */
    val placed
        get() = w > 0 && h > 0 && points.size >= 3
}

/** ski/maps.json in full: by area id, each area's maps (its panels, or the maps of its parts). Only https addresses. */
internal fun parsePisteMaps(text: String): Map<String, List<PisteMap>> {
    val o = MiniJson.parse(text) as? Map<*, *> ?: return emptyMap()
    val out = HashMap<String, List<PisteMap>>()
    for ((k, v) in o) {
        val id = k as? String ?: continue
        val list =
            (if (v is List<*>) v else listOf(v)).mapNotNull { e ->
                val m = e as? Map<*, *> ?: return@mapNotNull null
                val url = (m["url"] as? String)?.takeIf { it.startsWith("https://") } ?: return@mapNotNull null
                val pts =
                    (m["p"] as? List<*>).orEmpty().mapNotNull { q ->
                        val c = (q as? List<*>)?.mapNotNull { it as? Double } ?: return@mapNotNull null
                        if (c.size == 4 && c.all { it.isFinite() }) c.toDoubleArray() else null
                    }
                PisteMap(url, (m["w"] as? Double) ?: 0.0, (m["h"] as? Double) ?: 0.0, pts)
            }
        if (list.isNotEmpty()) out[id] = list
    }
    return out
}

internal object PisteMapMath {
    /** 1.5 km in degrees of latitude: how far from its nearest control point a map is still trusted. */
    private const val NEAR = 1.5 / 111.195

    /**
     * The pixel of `at` on the map. A piste map is drawn, not projected: the flattest surface through its control
     * points, an affine picture plus a cone at each of them (a linear radial basis), so it is exact at them. NaN for
     * points in a line.
     */
    fun pixel(m: PisteMap, at: LngLat): DoubleArray {
        val p = m.points
        val n = p.size
        val nn = n + 3
        val lon0 = p[0][0]
        val lat0 = p[0][1]
        val k = cos(lat0 * PI / 180)
        fun basis(lon: Double, lat: Double): DoubleArray {
            val u = (lon - lon0) * k
            val v = lat - lat0
            return DoubleArray(nn) { i ->
                if (i < n) hypot(u - (p[i][0] - lon0) * k, v - (p[i][1] - lat0))
                else if (i == n) 1.0 else if (i == n + 1) u else v
            }
        }
        val a = Array(nn) { DoubleArray(nn + 2) }
        for (i in 0 until n) {
            val b = basis(p[i][0], p[i][1])
            for (j in 0 until nn) a[i][j] = b[j]
            a[i][nn] = p[i][2]
            a[i][nn + 1] = p[i][3]
        }
        for (j in n until nn) for (i in 0 until n) a[j][i] = a[i][j]
        for (c in 0 until nn) {
            var r = c
            for (i in c + 1 until nn) if (abs(a[i][c]) > abs(a[r][c])) r = i
            val t = a[c]
            a[c] = a[r]
            a[r] = t
            if (!(abs(a[c][c]) > 1e-10)) return doubleArrayOf(Double.NaN, Double.NaN)
            for (i in 0 until nn) if (i != c) {
                val f = a[i][c] / a[c][c]
                for (j in c until nn + 2) a[i][j] -= f * a[c][j]
            }
        }
        val b = basis(at.lon, at.lat)
        var x = 0.0
        var y = 0.0
        for (i in 0 until nn) {
            x += b[i] * a[i][nn] / a[i][i]
            y += b[i] * a[i][nn + 1] / a[i][i]
        }
        return doubleArrayOf(x, y)
    }

    /**
     * Where `at` is on the map, or null when it is not on it: further than NEAR from all its control points, or off the
     * picture.
     */
    fun onMap(m: PisteMap, at: LngLat): DoubleArray? {
        if (!m.placed) return null
        val k = cos(at.lat * PI / 180)
        if (m.points.none { hypot((it[0] - at.lon) * k, it[1] - at.lat) <= NEAR }) return null
        val xy = pixel(m, at)
        return if (xy[0] >= 0 && xy[0] <= m.w && xy[1] >= 0 && xy[1] <= m.h) xy else null
    }

    /**
     * The map to offer at `at` of the areas `ids` it is in (boxes overlap), best first: one that puts you on its
     * picture, of several the one whose control points' centre is nearest; else the first map of ids[0] only; null when
     * it has none.
     */
    fun pick(maps: Map<String, List<PisteMap>>, ids: List<String>, at: LngLat?): Pair<String, PisteMap>? {
        var first: Pair<String, PisteMap>? = null
        var best: Pair<String, PisteMap>? = null
        var bd = Double.POSITIVE_INFINITY
        val k = cos((at?.lat ?: 0.0) * PI / 180)
        for (id in ids) for (m in maps[id].orEmpty()) {
            if (id == ids[0] && first == null) first = id to m
            if (at == null || onMap(m, at) == null) continue
            val cx = m.points.sumOf { it[0] } / m.points.size
            val cy = m.points.sumOf { it[1] } / m.points.size
            val d = ((cx - at.lon) * k).let { it * it } + (cy - at.lat).let { it * it }
            if (d < bd) {
                bd = d
                best = id to m
            }
        }
        return best ?: first
    }
}
