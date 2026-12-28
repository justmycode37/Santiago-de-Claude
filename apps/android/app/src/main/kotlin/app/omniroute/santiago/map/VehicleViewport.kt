package app.omniroute.santiago.map

import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.storage.metres
import kante.v1.BBox
import kotlin.math.cos

/**
 * One instance per visible map subscription. A GPS nudge should not download a new full snapshot, but zooming in should
 * not leave a city-wide stream running for a single stop.
 */
internal class VehicleViewport {
    private var subscribed: BBox? = null
    private var initialSpan = 0.0

    fun cover(view: BBox?): BBox? {
        if (view == null) return clear()
        val sw = view.southWest
        val ne = view.northEast
        if (sw.lat >= ne.lat || sw.lon >= ne.lon || sw.lat < -90 || ne.lat > 90 || sw.lon < -180 || ne.lon > 180) {
            return clear()
        }
        val span = metres(sw, ne).toDouble()
        if (span <= 0.0 || span > MAX_M) return clear()
        subscribed?.let {
            if (span >= initialSpan * 0.55 && it.contains(sw) && it.contains(ne)) return it
        }
        val marginM = (span * 0.12).coerceIn(120.0, 1_500.0)
        val dy = marginM / 111_195.0
        val dx = dy / cos(Math.toRadians((sw.lat + ne.lat) / 2)).coerceAtLeast(0.1)
        val expanded =
            BBox.newBuilder()
                .setSouthWest(coord((sw.lat - dy).coerceAtLeast(-90.0), (sw.lon - dx).coerceAtLeast(-180.0)))
                .setNorthEast(coord((ne.lat + dy).coerceAtMost(90.0), (ne.lon + dx).coerceAtMost(180.0)))
                .build()
        initialSpan = span
        return (if (metres(expanded.southWest, expanded.northEast) > MAX_M) view else expanded).also { subscribed = it }
    }

    private fun clear(): BBox? {
        subscribed = null
        return null
    }

    companion object {
        // The engine allows 120 km corner to corner. Leave room for distance rounding.
        const val MAX_M = 119_000
    }
}
