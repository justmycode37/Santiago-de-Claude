package app.omniroute.santiago.community

import java.io.ByteArrayInputStream
import java.io.File
import java.io.FileNotFoundException
import java.io.InputStream
import org.json.JSONArray
import org.json.JSONObject

/** Files kept in memory. */
internal class MemoryAssets(private val files: MutableMap<String, String> = mutableMapOf()) : AssetSource {
    operator fun set(path: String, text: String) {
        files[path] = text
    }

    override fun open(path: String): InputStream =
        ByteArrayInputStream((files[path] ?: throw FileNotFoundException(path)).toByteArray(Charsets.UTF_8))
}

internal class MemoryValues : KeyValues {
    val map = mutableMapOf<String, String>()

    override fun get(key: String) = map[key]

    override fun put(key: String, value: String) {
        map[key] = value
    }
}

/** The repository's own files (the checkout above apps/android/app), or null when the tests run somewhere else. */
internal fun repoRoot(): File? {
    var dir: File? = File("").absoluteFile
    repeat(5) {
        if (dir != null && File(dir, "data/map-places/index.json").isFile) return dir
        dir = dir?.parentFile
    }
    return null
}

/** public/… of the checkout: map-places/ is read from data/, where the website has it from too. */
internal class RepoAssets(private val root: File) : AssetSource {
    override fun open(path: String): InputStream {
        val file = File(root, "data/" + path.removePrefix("public/"))
        return file.inputStream()
    }
}

internal class SampleRow(
    val lon: Double,
    val lat: Double,
    val category: Int,
    val name: String?,
    val details: Map<String, Any> = emptyMap(),
)

/**
 * The tile file the web build makes (src/map-places-file.ts tileFile): the same encoding, so a round trip checks the
 * decoder.
 */
internal fun tileJson(version: String, rows: List<SampleRow>): String {
    val x = JSONArray()
    val y = JSONArray()
    val c = JSONArray()
    val n = JSONArray()
    val d = LinkedHashMap<String, Pair<JSONArray, JSONArray>>()
    val lastRow = HashMap<String, Int>()
    var lx = 0L
    var ly = 0L
    var runCat = -1
    var runCount = 0
    fun flush() {
        if (runCount > 0) {
            c.put(runCat)
            c.put(runCount)
        }
    }
    rows.forEachIndexed { i, r ->
        val mx = Math.round(r.lon * 1e6)
        val my = Math.round(r.lat * 1e6)
        x.put(mx - lx)
        y.put(my - ly)
        lx = mx
        ly = my
        if (runCount > 0 && runCat == r.category) runCount++
        else {
            flush()
            runCat = r.category
            runCount = 1
        }
        n.put(r.name ?: 0)
        for ((k, v) in r.details) {
            val field = d.getOrPut(k) { JSONArray() to JSONArray() }
            field.first.put(i - (lastRow[k] ?: 0))
            field.second.put(v)
            lastRow[k] = i
        }
    }
    flush()
    val dObject = JSONObject()
    for ((k, v) in d) dObject.put(k, JSONArray().put(v.first).put(v.second))
    return JSONObject().put("v", version).put("x", x).put("y", y).put("c", c).put("n", n).put("d", dObject).toString()
}

internal fun indexJson(
    version: String,
    cats: List<List<Any>>,
    tiles: List<List<Any>>,
    sources: List<String> = listOf("OpenStreetMap"),
): String =
    JSONObject()
        .put("version", version)
        .put("about", "test")
        .put("sources", JSONArray(sources))
        .put("cats", JSONArray(cats.map { JSONArray(it) }))
        .put("tiles", JSONArray(tiles.map { JSONArray(it) }))
        .toString()

internal fun eventJson(
    id: String,
    cat: String = "language",
    title: String = "Event $id",
    lon: Double = 8.54,
    lat: Double = 47.37,
    tags: List<String> = emptyList(),
    through: String? = null,
    extra: JSONObject.() -> Unit = {},
): JSONObject =
    JSONObject()
        .put("id", id)
        .put("cat", cat)
        .put("title", title)
        .put("lon", lon)
        .put("lat", lat)
        .put("city", "Zürich")
        .put("venue", "Venue, Street 1")
        .put("when", "Tuesdays")
        .put("about", "About $id")
        .put("audience", "Everyone")
        .put("tags", JSONArray(tags))
        .put("url", "https://example.org/$id")
        .also { if (through != null) it.put("through", through) }
        .also(extra)

internal fun eventsFile(vararg events: JSONObject): String =
    JSONObject().put("version", 1).put("events", JSONArray(events.toList())).toString()
