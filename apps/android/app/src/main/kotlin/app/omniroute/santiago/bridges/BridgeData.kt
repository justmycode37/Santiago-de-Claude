package app.omniroute.santiago.bridges

import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.hypot
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.intOrNull

/**
 * Switzerland's measured bridge decks, as the web app's `bridges/` holds them (built by tools/build_bridges.py from
 * swisstopo's swissTLM3D, with OpenStreetMap's `bridge:structure` where known; docs/map-terrain.md "Its real height").
 * Pure: no Android types, so plain JVM tests read the real files.
 */

/** How a bridge is built (OSM `bridge:structure`), as the web draws it (src/bridge-shapes.ts). */
enum class BridgeStructure(val key: String) {
    BEAM("beam"),
    ARCH("arch"),
    TRUSS("truss"),
    SUSPENSION("suspension"),
    CABLE_STAYED("cable-stayed");

    companion object {
        fun of(key: String?): BridgeStructure? = entries.firstOrNull { it.key == key }
    }
}

/**
 * One measured bridge: its deck line from end A to end B, [deck] the measured deck height (m over the sea, swissTLM3D,
 * not exaggerated) at each point, [along] metres along it at each point. [structure] null where OSM does not say (drawn
 * as a beam bridge on piers, as on the web).
 */
class RealBridge(
    val id: Int,
    /** The data's class: `rail` or `road`. */
    val cls: String,
    val structure: BridgeStructure?,
    val lon: DoubleArray,
    val lat: DoubleArray,
    val deck: DoubleArray,
    val along: DoubleArray,
) {
    val size
        get() = lon.size

    val length
        get() = along[along.size - 1]

    val rail
        get() = cls == "rail"

    val west
        get() = lon.min()

    val east
        get() = lon.max()

    val south
        get() = lat.min()

    val north
        get() = lat.max()

    /** The deck height (m) s m along it, clamped to its ends. */
    fun deckAt(s: Double): Double = interp(along, deck, s)
}

/** Deck widths (m) as the web's widthOf(): a railway's 5 m, a road's (class `road`, ROAD_HALF's default 2.5) 6 m. */
fun deckWidth(cls: String): Double =
    when (cls) {
        "rail" -> 5.0
        "transit" -> 4.0
        else -> 2 * 2.5 + 1
    }

/** Reads bridges/index.json and bridges/12-x-y.json. Malformed input never throws: it reads as null or is skipped. */
object BridgeCodec {
    const val ZOOM = 12
    /** The largest tile today is 40 kB; refuse anything far past that. */
    const val MAX_TILE_BYTES = 512 * 1024
    const val MAX_INDEX_BYTES = 256 * 1024
    /** Per tile at most (the densest has a few hundred) and points per bridge at most. */
    const val MAX_BRIDGES = 5000
    const val MAX_POINTS = 2000

    private val json = Json { isLenient = false }

    /** The tiles that have a file ("x-y"), or null when the index is unreadable or not of zoom 12. */
    fun index(bytes: ByteArray?): Set<String>? {
        if (bytes == null || bytes.size > MAX_INDEX_BYTES) return null
        val root = parse(bytes) as? JsonObject ?: return null
        val z = (root["z"] as? JsonPrimitive)?.intOrNull
        if (z != null && z != ZOOM) return null
        val tiles = root["tiles"] as? JsonArray ?: return null
        val out = HashSet<String>(tiles.size * 2)
        for (t in tiles) {
            val s = (t as? JsonPrimitive)?.takeIf { it.isString }?.content ?: continue
            if (TILE_KEY.matches(s)) out += s
        }
        return out
    }

    /** A tile's bridges, or null when the file is unreadable; a bad bridge in it is skipped, the rest kept. */
    fun tile(bytes: ByteArray?): List<RealBridge>? {
        if (bytes == null || bytes.size > MAX_TILE_BYTES) return null
        val root = parse(bytes) as? JsonObject ?: return null
        val list = root["bridges"] as? JsonArray ?: return null
        val out = ArrayList<RealBridge>(minOf(list.size, MAX_BRIDGES))
        for (e in list) {
            if (out.size >= MAX_BRIDGES) break
            bridge(e as? JsonObject ?: continue)?.let { out += it }
        }
        return out
    }

    private fun parse(bytes: ByteArray) =
        try {
            json.parseToJsonElement(bytes.decodeToString())
        } catch (_: Exception) {
            null
        }

    /** One bridge: `p` holds deltas of lon·1e6, lat·1e6 and height·10, from a first absolute point (decodeBridges). */
    private fun bridge(o: JsonObject): RealBridge? {
        val id = (o["i"] as? JsonPrimitive)?.intOrNull ?: return null
        val cls = (o["c"] as? JsonPrimitive)?.takeIf { it.isString }?.content ?: return null
        if (cls.isEmpty() || cls.length > 16) return null
        val structure = BridgeStructure.of((o["s"] as? JsonPrimitive)?.takeIf { it.isString }?.content)
        val p = o["p"] as? JsonArray ?: return null
        val n = minOf(p.size / 3, MAX_POINTS)
        if (n < 2) return null
        val lon = DoubleArray(n)
        val lat = DoubleArray(n)
        val h = DoubleArray(n)
        var x = 0.0
        var y = 0.0
        var z = 0.0
        var m = 0
        for (k in 0 until n) {
            x += num(p[3 * k]) ?: return null
            y += num(p[3 * k + 1]) ?: return null
            z += num(p[3 * k + 2]) ?: return null
            val lo = x / 1e6
            val la = y / 1e6
            val hh = z / 10
            if (lo !in -180.0..180.0 || la !in -85.0..85.0 || hh !in -500.0..9000.0) return null
            // (a repeated point adds nothing)
            if (m > 0 && lo == lon[m - 1] && la == lat[m - 1]) continue
            lon[m] = lo
            lat[m] = la
            h[m] = hh
            m++
        }
        if (m < 2) return null
        val along = DoubleArray(m)
        for (k in 1 until m) along[k] = along[k - 1] + distM(lon[k - 1], lat[k - 1], lon[k], lat[k])
        if (!(along[m - 1] > 0.2) || along[m - 1] > 20_000) return null
        return RealBridge(id, cls, structure, lon.copyOf(m), lat.copyOf(m), h.copyOf(m), along)
    }

    private fun num(e: kotlinx.serialization.json.JsonElement): Double? =
        (e as? JsonPrimitive)?.takeIf { !it.isString }?.doubleOrNull?.takeIf { it.isFinite() }

    private val TILE_KEY = Regex("""\d{1,4}-\d{1,4}""")
}

/** Metres per degree of latitude (geo.ts M_PER_DEG). */
internal const val M_PER_DEG = 111_320.0

/** Metres between two points, flat near them (geo.ts distM). */
internal fun distM(lon1: Double, lat1: Double, lon2: Double, lat2: Double): Double {
    val kx = cos((lat1 + lat2) / 2 * PI / 180) * M_PER_DEG
    return hypot((lon2 - lon1) * kx, (lat2 - lat1) * M_PER_DEG)
}

/** y at x along (xs ascending), clamped to its ends (bridge-decks.ts interp). */
internal fun interp(xs: DoubleArray, ys: DoubleArray, x: Double): Double {
    val n = xs.size - 1
    if (x <= xs[0]) return ys[0]
    if (x >= xs[n]) return ys[n]
    var k = 1
    while (xs[k] < x) k++
    val t = if (xs[k] > xs[k - 1]) (x - xs[k - 1]) / (xs[k] - xs[k - 1]) else 0.0
    return ys[k - 1] + (ys[k] - ys[k - 1]) * t
}
