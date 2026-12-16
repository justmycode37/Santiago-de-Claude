package app.omniroute.santiago.community

import org.json.JSONArray
import org.json.JSONObject
import java.io.InputStream
import kotlin.math.hypot

/** Where the bundled files are read from: the app's assets, or a folder in the tests. */
internal fun interface AssetSource {
    fun open(path: String): InputStream
}

internal fun AssetSource.text(path: String): String = open(path).bufferedReader(Charsets.UTF_8).use { it.readText() }

/** How one kind of place is shown: its group, its glyph, its rank (1 hospitals … 5 benches) and its label. */
internal data class PlaceCategory(val group: String, val glyph: String, val rank: Int, val label: String)

/** A tile of public/map-places/: its key, its box and how many places it has. */
internal data class PlaceTile(val key: String, val box: GeoBox, val count: Int)

internal class PlaceIndex(
    val version: String,
    val about: String,
    val sources: List<String>,
    val cats: List<PlaceCategory>,
    val tiles: List<PlaceTile>,
)

/** One place of a tile: where, its category (an index into the index's cats), its name and its details (see MapPlaceDetails). */
internal class PlaceRow(
    val lon: Double,
    val lat: Double,
    val category: Int,
    val name: String?,
    val details: Map<String, Any>?,
) {
    fun text(key: String): String? = (details?.get(key) as? String)?.takeIf { it.isNotEmpty() }
    fun flag(key: String): Boolean = (details?.get(key) as? Number)?.toInt() == 1
}

internal object PlaceFiles {
    fun parseIndex(json: String): PlaceIndex {
        val o = JSONObject(json)
        val cats = o.getJSONArray("cats").let { a ->
            (0 until a.length()).map { i ->
                val c = a.getJSONArray(i)
                PlaceCategory(c.getString(0), c.getString(1), c.getInt(2), c.getString(3))
            }
        }
        val tiles = o.getJSONArray("tiles").let { a ->
            (0 until a.length()).map { i ->
                val t = a.getJSONArray(i)
                PlaceTile(t.getString(0), GeoBox(t.getDouble(1), t.getDouble(2), t.getDouble(3), t.getDouble(4)), t.getInt(5))
            }
        }
        val sources = o.getJSONArray("sources").let { a -> (0 until a.length()).map { a.getString(it) } }
        return PlaceIndex(o.getString("version"), o.optString("about"), sources, cats, tiles)
    }

    /**
     * The rows of a tile file (src/map-places-file.ts rowsOfTile): positions as steps in millionths of a degree, the
     * categories as runs, the names, and per detail field the rows that have it. Null when the file is of another build
     * than the index (its categories would point into other tables) or does not add up.
     */
    fun rowsOfTile(json: String, version: String): List<PlaceRow>? {
        val file = JSONObject(json)
        if (file.optString("v") != version) return null
        val x = file.optJSONArray("x") ?: return null
        val y = file.optJSONArray("y") ?: return null
        val c = file.optJSONArray("c") ?: return null
        val n = file.optJSONArray("n") ?: return null
        val d = file.optJSONObject("d") ?: return null
        val count = x.length()
        if (y.length() != count || n.length() != count || c.length() % 2 != 0) return null
        val lon = DoubleArray(count)
        val lat = DoubleArray(count)
        val category = IntArray(count)
        var at = 0
        var px = 0L
        var py = 0L
        var r = 0
        while (r < c.length()) {
            val end = at + c.getInt(r + 1)
            if (end <= at || end > count) return null
            while (at < end) {
                px += x.getLong(at)
                py += y.getLong(at)
                lon[at] = px / 1e6
                lat[at] = py / 1e6
                category[at] = c.getInt(r)
                at++
            }
            r += 2
        }
        if (at != count) return null
        val details = arrayOfNulls<MutableMap<String, Any>>(count)
        for (key in d.keys()) {
            val field = d.optJSONArray(key) ?: return null
            val steps = field.optJSONArray(0) ?: return null
            val values = field.optJSONArray(1) ?: return null
            if (steps.length() != values.length()) return null
            var i = 0
            for (j in 0 until steps.length()) {
                i += steps.getInt(j)
                if (i < 0 || i >= count || (j > 0 && steps.getInt(j) == 0)) return null
                val value = values.get(j)
                if (value != JSONObject.NULL) (details[i] ?: LinkedHashMap<String, Any>().also { details[i] = it })[key] = value
            }
        }
        return List(count) { i ->
            val name = n.opt(i)
            PlaceRow(lon[i], lat[i], category[i], (name as? String)?.takeIf { it.isNotEmpty() }, details[i])
        }
    }
}

/** A place of a tile, with the category it has in the index. */
internal class LocatedPlace(val row: PlaceRow, val category: PlaceCategory)

/**
 * The offline places: the index of public/map-places/ and the tiles read as they are asked for, the last few kept.
 * Not thread-safe by itself: its calls are synchronized, and run on a background dispatcher.
 */
internal class PlaceStore(private val assets: AssetSource, private val keep: Int = 24) {
    private var index: PlaceIndex? = null
    private var failed = false
    private val cache = object : LinkedHashMap<String, List<PlaceRow>>(32, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, List<PlaceRow>>?) = size > keep
    }

    @Synchronized
    fun index(): PlaceIndex? {
        index?.let { return it }
        if (failed) return null
        return runCatching { PlaceFiles.parseIndex(assets.text("public/map-places/index.json")) }
            .onFailure { failed = true }.getOrNull()?.also { index = it }
    }

    @Synchronized
    fun tile(key: String): List<PlaceRow>? {
        val idx = index() ?: return null
        cache[key]?.let { return it }
        val rows = runCatching { PlaceFiles.rowsOfTile(assets.text("public/map-places/$key.c.json"), idx.version) }.getOrNull() ?: return null
        cache[key] = rows
        return rows
    }

    /** The tiles that touch the box, the ones nearest its middle first. */
    fun tilesIn(box: GeoBox): List<PlaceTile> {
        val idx = index() ?: return emptyList()
        val cx = box.centerLon
        val cy = box.centerLat
        fun away(t: PlaceTile) = hypot(maxOf(t.box.west - cx, 0.0, cx - t.box.east), maxOf(t.box.south - cy, 0.0, cy - t.box.north))
        return idx.tiles.filter { it.box.intersects(box) }.sortedBy(::away)
    }

    /** Every place inside the box of the tiles that touch it. */
    fun placesIn(box: GeoBox, maxTiles: Int = 12): List<LocatedPlace> {
        val idx = index() ?: return emptyList()
        val out = ArrayList<LocatedPlace>()
        for (tile in tilesIn(box).take(maxTiles)) {
            val rows = tile(tile.key) ?: continue
            for (row in rows) {
                if (box.contains(row.lon, row.lat)) out += LocatedPlace(row, idx.cats.getOrNull(row.category) ?: continue)
            }
        }
        return out
    }

    /** The place at a point (the one a pin was made from), or null. */
    fun placeAt(lon: Double, lat: Double): LocatedPlace? {
        val idx = index() ?: return null
        val tile = tilesIn(GeoBox(lon - 1e-6, lat - 1e-6, lon + 1e-6, lat + 1e-6)).firstNotNullOfOrNull { t ->
            tile(t.key)?.firstOrNull { Math.abs(it.lon - lon) < 6e-7 && Math.abs(it.lat - lat) < 6e-7 }
        } ?: return null
        return LocatedPlace(tile, idx.cats.getOrNull(tile.category) ?: return null)
    }

    fun sourceOf(row: PlaceRow): String {
        val idx = index() ?: return ""
        val s = (row.details?.get("s") as? Number)?.toInt() ?: 0
        return idx.sources.getOrNull(s) ?: idx.sources.firstOrNull().orEmpty()
    }
}

/** An optional JSONArray as strings. */
internal fun JSONArray.stringList(): List<String> = (0 until length()).map { getString(it) }
