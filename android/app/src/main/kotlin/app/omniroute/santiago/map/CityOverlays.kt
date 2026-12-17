package app.omniroute.santiago.map

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.doubleOrNull
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min

// ---------- What the detailed buildings must not hide: the journey's route and the map's names ----------
// The buildings are drawn over the map (CityBuildingsView sits above MapLibre's surface), so whatever MapLibre draws
// under them would be covered. As on the web (buildings.ts, "see-through where they would hide the journey's
// route"), the route's lines go into a screen mask each frame, and the names MapLibre placed (asked for when the map
// rests) go in as soft boxes: a building's pixels over either are mostly see-through, as if frosted glass.

/** The route's (and trails') lines, longitude/latitude pairs each, from the GeoJSON MapSurface gives MapLibre. */
internal object CityRoute {
    private val json = Json { ignoreUnknownKeys = true }
    /** Lines on the ground the buildings would hide (not tunnels, underpasses, nor covered walks: under them). */
    private val drawn = setOf("ride", "walk", "guess")

    /** The lines of a FeatureCollection (null, malformed: none). Features without a kind (trails) all count. */
    fun parse(geojson: String?): List<DoubleArray> {
        if (geojson.isNullOrBlank()) return emptyList()
        val root = runCatching { json.parseToJsonElement(geojson) as? JsonObject }.getOrNull() ?: return emptyList()
        val features = root["features"] as? JsonArray ?: return emptyList()
        val out = ArrayList<DoubleArray>()
        for (f in features) {
            val o = f as? JsonObject ?: continue
            val kind = ((o["properties"] as? JsonObject)?.get("kind") as? JsonPrimitive)?.contentOrNull
            if (kind != null && kind !in drawn) continue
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
            out[n++] = lon; out[n++] = lat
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
        val w = origin.longitude - dLon; val e = origin.longitude + dLon
        val s = origin.latitude - dLat; val n = origin.latitude + dLat
        var count = 0
        for (l in lines) {
            var i = 2
            while (i + 1 < l.size && count < max) {
                val lon0 = l[i - 2]; val lat0 = l[i - 1]; val lon1 = l[i]; val lat1 = l[i + 1]
                i += 2
                if ((lon0 < w && lon1 < w) || (lon0 > e && lon1 > e) || (lat0 < s && lat1 < s) || (lat0 > n && lat1 > n)) continue
                val x0 = origin.x(lon0); val y0 = origin.y(lat0); val x1 = origin.x(lon1); val y1 = origin.y(lat1)
                val dx = x1 - x0; val dy = y1 - y0; val len2 = dx * dx + dy * dy
                val f = if (len2 > 0) (-(x0 * dx + y0 * dy) / len2).coerceIn(0.0, 1.0) else 0.0
                if (hypot(x0 + dx * f, y0 + dy * f) > reach) continue
                out.add(x0.toFloat()); out.add(y0.toFloat()); out.add(x1.toFloat()); out.add(y1.toFloat())
                count++
            }
        }
        return out.toFloatArray()
    }
}

/**
 * A name (or dot) MapLibre placed: its anchor on the ground and its box on the screen, in px round the anchor
 * (centre [dx], [dy]; half sizes [halfW], [halfH]).
 */
internal class CityLabel(val lon: Double, val lat: Double, val dx: Float, val dy: Float, val halfW: Float, val halfH: Float)

internal object CityLabels {
    /** Names asked for at most (MapLibre places a few dozen on a phone's screen). */
    const val MAX = 160

    private val stations = setOf("railway_station", "halt", "tram_stop", "bus_stop", "funicular_stop",
        "cable_car_station", "gondola_station", "chair_lift_station", "aerialway_station", "elevator",
        "subway_entrance", "subway_stop", "ferry", "car_ferry", "ferry_terminal")

    /**
     * The box of a name of [text] (null: an icon or dot) at [density] px a dp. [anchorLeft]: the text starts at the
     * anchor and runs right (the route's platform signs); otherwise it is centred, a little below for two-line names.
     */
    fun box(lon: Double, lat: Double, text: String?, density: Float, anchorLeft: Boolean = false,
            dot: Boolean = false, subclass: String? = null, zoom: Double = 15.0): CityLabel {
        if (dot || text.isNullOrBlank()) {
            val r = (if (dot) 13f else 16f) * density
            return CityLabel(lon, lat, 0f, 0f, r, r)
        }
        if (!anchorLeft && subclass in stations) {
            // Both swisstopo styles anchor these labels bottom-left, next to the stop dot.
            // The size and offset are in ems of poi_rank1 (rail) or poi_rank2 (other stops).
            val rail = subclass == "railway_station"
            val em = if (rail) 13f + 1.4f * (zoom.toFloat() - 13f).coerceIn(0f, 5f)
                     else 12f + 1.5f * (zoom.toFloat() - 14f).coerceIn(0f, 4f)
            val size = em * density
            val offsetX = size * if (rail) .5f else .4f
            val offsetY = size * if (rail) .15f else .1f
            val width = (.54f * text.length).coerceIn(1f, 10.5f) * size
            val lines = ((text.length + 17) / 18).coerceIn(1, 3)
            val height = (1.16f * lines) * size
            // The mask feathers out near its edges. Leave the halo and the stop itself inside.
            return CityLabel(lon, lat, (width + offsetX) * .5f, offsetY - height * .5f,
                (width + offsetX) * .62f + 5f * density, height * .62f + 4f * density)
        }
        val lines = max(1, min(3, (text.length + 15) / 16))
        val chars = min(text.length, 18)
        val halfW = (chars * 7.2f + 14f) * density / 2
        val halfH = (lines * 16f + 8f) * density / 2
        return if (anchorLeft) CityLabel(lon, lat, halfW + 6f * density, 0f, halfW + 4f * density, halfH)
        else CityLabel(lon, lat, 0f, (lines - 1) * 8f * density, halfW, halfH)
    }
}

/**
 * The lines MapLibre placed names along (streets, rivers), longitude/latitude pairs each, gathered from a read of the
 * names: the same line again (one a tile) once, at most [MAX_LINES] lines and [MAX_POINTS] points in all.
 */
internal class CityNamedLines {
    private val seen = HashSet<Int>()
    private var points = 0
    val lines = ArrayList<DoubleArray>()

    fun add(coordinates: List<org.maplibre.geojson.Point>) {
        if (coordinates.size < 2 || lines.size >= MAX_LINES || points + coordinates.size > MAX_POINTS) return
        val out = DoubleArray(coordinates.size * 2)
        var n = 0
        for (p in coordinates) {
            val lon = p.longitude(); val lat = p.latitude()
            if (!lon.isFinite() || !lat.isFinite()) continue
            out[n++] = lon; out[n++] = lat
        }
        addLonLat(if (n == out.size) out else out.copyOf(n))
    }

    /** A line given as longitude/latitude pairs. */
    fun addLonLat(line: DoubleArray) {
        if (line.size < 4 || lines.size >= MAX_LINES || points + line.size / 2 > MAX_POINTS) return
        if (!seen.add(line.contentHashCode())) return
        lines.add(line)
        points += line.size / 2
    }

    companion object {
        const val MAX_LINES = 120
        const val MAX_POINTS = 6_000
    }
}

/** The mask's vertices: GLES2 has no instancing, so every segment and box is a quad of its own (4 corners, 6 indices). */
internal object CityMaskMesh {
    /** Floats a corner: the segment's ends (a.xy, b.xy) and which corner (along 0/1, across ±1). */
    const val ROUTE_STRIDE = 6
    /** Floats a corner: the anchor (xy, metres), the corner's offset (px) and where in the box (±1, ±1). */
    const val LABEL_STRIDE = 6

    fun route(segments: FloatArray): FloatArray {
        val n = segments.size / 4
        val out = FloatArray(n * 4 * ROUTE_STRIDE)
        var o = 0
        for (s in 0 until n) {
            for (corner in 0 until 4) {
                out[o++] = segments[4 * s]; out[o++] = segments[4 * s + 1]
                out[o++] = segments[4 * s + 2]; out[o++] = segments[4 * s + 3]
                out[o++] = (corner shr 1).toFloat()
                out[o++] = if (corner and 1 == 0) -1f else 1f
            }
        }
        return out
    }

    fun labels(labels: List<CityLabel>, origin: CityOrigin): FloatArray {
        val out = FloatArray(labels.size * 4 * LABEL_STRIDE)
        var o = 0
        for (l in labels) {
            val x = origin.x(l.lon).toFloat(); val y = origin.y(l.lat).toFloat()
            for (corner in 0 until 4) {
                val u = if (corner shr 1 == 0) -1f else 1f
                val v = if (corner and 1 == 0) -1f else 1f
                out[o++] = x; out[o++] = y
                out[o++] = l.dx + u * l.halfW; out[o++] = l.dy + v * l.halfH
                out[o++] = u; out[o++] = v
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
            out[q * 6] = b.toShort(); out[q * 6 + 1] = (b + 1).toShort(); out[q * 6 + 2] = (b + 2).toShort()
            out[q * 6 + 3] = (b + 1).toShort(); out[q * 6 + 4] = (b + 3).toShort(); out[q * 6 + 5] = (b + 2).toShort()
        }
        return out
    }
}
