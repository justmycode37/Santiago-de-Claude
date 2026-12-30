package app.omniroute.santiago.map

import kotlin.math.hypot
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.double
import kotlinx.serialization.json.doubleOrNull

// ---------- What the detailed buildings must not hide: the journey's route ----------
// The buildings are drawn over the map's ground and lines, so the route under them would be covered. As on the web
// (buildings.ts, "see-through where they would hide the journey's route"), the route's lines go into a screen mask
// each frame: a building's pixels over them are mostly see-through, as if frosted glass. The engine says which
// stretches lie open on the ground (`transit.lines`). The map's names need none of this: they are drawn after the
// buildings (EnginePictures.SIGNS).

/** What the engine says of a journey (`transit.lines`): its open lines, and the widest one's width in points. */
internal class OpenRoute(val width: Double, val lines: List<DoubleArray>) {
    companion object {
        fun parse(json: String?): OpenRoute = runCatching {
            val said = Json.parseToJsonElement(json.orEmpty()) as JsonObject
            OpenRoute(
                (said["width"] as JsonPrimitive).double,
                (said["lines"] as JsonArray).map { line ->
                    (line as JsonArray).let { DoubleArray(it.size) { i -> (it[i] as JsonPrimitive).double } }
                },
            )
        }
            .getOrDefault(OpenRoute(0.0, emptyList()))
    }
}

/** Lines on the ground, longitude/latitude pairs each: the trails', from the GeoJSON MapSurface gives MapLibre. */
internal object CityRoute {
    private val json = Json { ignoreUnknownKeys = true }

    /** The lines of a FeatureCollection (null, malformed: none). */
    fun parse(geojson: String?): List<DoubleArray> {
        if (geojson.isNullOrBlank()) return emptyList()
        val root = runCatching { json.parseToJsonElement(geojson) as? JsonObject }.getOrNull() ?: return emptyList()
        val features = root["features"] as? JsonArray ?: return emptyList()
        val out = ArrayList<DoubleArray>()
        for (f in features) {
            val o = f as? JsonObject ?: continue
            val geometry = o["geometry"] as? JsonObject ?: continue
            val coords = geometry["coordinates"] as? JsonArray ?: continue
            when ((geometry["type"] as? JsonPrimitive)?.contentOrNull) {
                "LineString" -> line(coords)?.let(out::add)
                "MultiLineString" -> for (l in coords) (l as? JsonArray)?.let(::line)?.let(out::add)
            }
        }
        return out
    }

    private fun line(coords: JsonArray): DoubleArray? {
        if (coords.size < 2) return null
        val out = DoubleArray(coords.size * 2)
        var n = 0
        for (p in coords) {
            val a = p as? JsonArray ?: continue
            val lon = (a.getOrNull(0) as? JsonPrimitive)?.doubleOrNull ?: continue
            val lat = (a.getOrNull(1) as? JsonPrimitive)?.doubleOrNull ?: continue
            if (!lon.isFinite() || !lat.isFinite()) continue
            out[n++] = lon
            out[n++] = lat
        }
        return if (n >= 4) out.copyOf(n) else null
    }

    /**
     * The segments (x0, y0, x1, y1, metres round [origin]) of [lines] that come within [reach] m of the origin, at most
     * [max]: what the mask draws (a segment's ends may lie further; the mask's shader cuts it at the eye).
     */
    fun segments(lines: List<DoubleArray>, origin: CityOrigin, reach: Double, max: Int = 12_000): FloatArray {
        val out = ArrayList<Float>()
        // (a box in degrees, a tenth wider, so a far stretch is passed by before it is measured)
        val dLon = reach * 1.1 / (111_320 * kotlin.math.cos(Math.toRadians(origin.latitude)))
        val dLat = reach * 1.1 / 110_540
        val w = origin.longitude - dLon
        val e = origin.longitude + dLon
        val s = origin.latitude - dLat
        val n = origin.latitude + dLat
        var count = 0
        for (l in lines) {
            var i = 2
            while (i + 1 < l.size && count < max) {
                val lon0 = l[i - 2]
                val lat0 = l[i - 1]
                val lon1 = l[i]
                val lat1 = l[i + 1]
                i += 2
                if (
                    (lon0 < w && lon1 < w) || (lon0 > e && lon1 > e) || (lat0 < s && lat1 < s) || (lat0 > n && lat1 > n)
                )
                    continue
                val x0 = origin.x(lon0)
                val y0 = origin.y(lat0)
                val x1 = origin.x(lon1)
                val y1 = origin.y(lat1)
                val dx = x1 - x0
                val dy = y1 - y0
                val len2 = dx * dx + dy * dy
                val f = if (len2 > 0) (-(x0 * dx + y0 * dy) / len2).coerceIn(0.0, 1.0) else 0.0
                if (hypot(x0 + dx * f, y0 + dy * f) > reach) continue
                out.add(x0.toFloat())
                out.add(y0.toFloat())
                out.add(x1.toFloat())
                out.add(y1.toFloat())
                count++
            }
        }
        return out.toFloatArray()
    }
}

/** The mask's vertices: every segment is a quad of its own (4 corners, 6 indices). */
internal object CityMaskMesh {
    /** Floats a corner: the segment's ends (a.xy, b.xy) and which corner (along 0/1, across ±1). */
    const val ROUTE_STRIDE = 6

    fun route(segments: FloatArray): FloatArray {
        val n = segments.size / 4
        val out = FloatArray(n * 4 * ROUTE_STRIDE)
        var o = 0
        for (s in 0 until n) {
            for (corner in 0 until 4) {
                out[o++] = segments[4 * s]
                out[o++] = segments[4 * s + 1]
                out[o++] = segments[4 * s + 2]
                out[o++] = segments[4 * s + 3]
                out[o++] = (corner shr 1).toFloat()
                out[o++] = if (corner and 1 == 0) -1f else 1f
            }
        }
        return out
    }

    /** Quads' indices: corners 0, 1, 2 and 1, 3, 2 of each (n quads; n ≤ 16 383). */
    fun indices(n: Int): ShortArray {
        require(n <= 16_383)
        val out = ShortArray(n * 6)
        for (q in 0 until n) {
            val b = q * 4
            out[q * 6] = b.toShort()
            out[q * 6 + 1] = (b + 1).toShort()
            out[q * 6 + 2] = (b + 2).toShort()
            out[q * 6 + 3] = (b + 1).toShort()
            out[q * 6 + 4] = (b + 3).toShort()
            out[q * 6 + 5] = (b + 2).toShort()
        }
        return out
    }
}
