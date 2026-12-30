package app.omniroute.santiago.camera

import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.kante.uicOf
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.Base64
import kante.v1.Place
import kotlin.math.floor
import kotlin.math.sqrt
import org.json.JSONArray
import org.json.JSONObject

private fun JSONArray.rows() = List(length()) { getJSONArray(it) }

private fun String.bytes() = Base64.getDecoder().decode(this)

private fun String.floats(): FloatArray {
    val buffer = ByteBuffer.wrap(bytes()).order(ByteOrder.LITTLE_ENDIAN).asFloatBuffer()
    return FloatArray(buffer.remaining()).also { buffer.get(it) }
}

/** DINOv2-small [CLS, mean patch], projected exactly like tools/build_stop_images.py. */
internal class PhotoProjection(pca: JSONObject) {
    private val size = pca.getInt("k")
    private val mean = pca.getString("mean").floats()
    private val weights = pca.getString("w").bytes()
    private val scale = pca.getString("scale").floats()

    init {
        require(size == 128 && mean.size == 768 && weights.size == 768 * size && scale.size == size)
    }

    fun fingerprint(hidden: FloatArray): FloatArray {
        val dim = 384
        require(hidden.size >= dim * 2 && hidden.size % dim == 0)
        val vector = FloatArray(dim * 2)
        hidden.copyInto(vector, endIndex = dim)
        for (i in dim until hidden.size) vector[dim + i % dim] += hidden[i]
        normalise(vector, 0, dim, .70710678f)
        normalise(vector, dim, dim * 2, .70710678f)
        val result = FloatArray(size)
        for (i in vector.indices) {
            val centered = vector[i] - mean[i]
            for (j in result.indices) result[j] += centered * weights[i * size + j]
        }
        for (j in result.indices) result[j] *= scale[j]
        normalise(result, 0, size, 1f)
        return result
    }

    private fun normalise(array: FloatArray, from: Int, until: Int, target: Float) {
        var norm = 0f
        for (i in from until until) norm += array[i] * array[i]
        val factor = if (norm == 0f) 1f else target / sqrt(norm)
        for (i in from until until) array[i] *= factor
    }
}

private val bundled = Regex("^t:([a-f0-9]{16}):")
private val pano = Regex("/derivat\\w*/(\\w\\w)/(\\w\\w)/(\\w\\w)/(\\w\\w)/([\\w-]+)/")

internal data class PhotoCredit(val ref: String, val author: String, val licence: String) {
    val localThumbnail = bundled.find(ref)?.let { "public/stop-images/thumbs/" + it.groupValues[1] + ".webp" }
    val source: String?
        get() {
            val original = ref.replaceFirst(bundled, "")
            return when {
                original.startsWith("c:") ->
                    original.drop(2).split('/').getOrNull(2)?.let {
                        "https://commons.wikimedia.org/wiki/File:$it"
                    }
                original.startsWith("p:") ->
                    pano.find(original)?.groupValues?.let {
                        "https://api.panoramax.xyz/#focus=pic&pic=" + it[1] + it[2] + it[3] + it[4] + "-" + it[5]
                    }
                original.startsWith("m:") -> "https://www.mapillary.com/app/?pKey=" + original.drop(2)
                else -> null
            }
        }
}

internal class PhotoReference(
    val credit: PhotoCredit,
    private val heading: Float?,
    private val geotag: Boolean,
    private val embedding: ByteArray,
) {
    private val norm = sqrt(embedding.sumOf { it.toInt() * it }.toFloat()).coerceAtLeast(1f)

    private fun similarity(query: FloatArray): Float? {
        if (query.size != embedding.size) return null
        var dot = 0f
        for (i in query.indices) dot += query[i] * embedding[i]
        return (dot / norm).takeIf { it.isFinite() }
    }

    fun comparison(query: FloatArray): JSONObject =
        JSONObject()
            .put("id", credit.ref)
            .put("similarity", similarity(query))
            .put("provenance", if (geotag) "geo" else "wd")
            .put("heading", heading)
}

/** What leaves from one edge, by its place among the stop's edges, or from the stop where that is not known. */
internal data class EdgeServices(val edge: Int?, val lines: List<String>, val destinations: List<String>)

/** Read only the JSON payload of the packaged stop-image tiles. No scripts or camera requests. */
internal class StopReferences(private val asset: (String) -> ByteArray) {
    private fun script(name: String) =
        JSONObject(
            String(asset("public/stop-images/$name"), Charsets.UTF_8).substringAfter('=').trim().removeSuffix(";"),
        )

    private val index = script("index.js")
    private val packs =
        index.getJSONArray("packs").let { input -> List(input.length()) { input.getString(it) }.toSet() }
    private val size = index.getDouble("tile")
    val projection by lazy { PhotoProjection(script("pca.js")) }
    private val tiles = linkedMapOf<String, JSONObject>()
    private val decoded = linkedMapOf<String, List<PhotoReference>>()

    private fun tile(stop: Place): JSONObject? {
        val a = floor(stop.pos.lat / size).toInt()
        val b = floor(stop.pos.lon / size).toInt()
        val key = a.toString() + "_" + b
        if (!index.getJSONObject("tiles").has(key)) return null
        tiles[key]?.let {
            return it
        }
        val pack =
            (0..8)
                .asSequence()
                .map { level ->
                    level.toString() + "_" + (a shr level) + "_" + (b shr level)
                }
                .firstOrNull { it in packs } ?: return null
        val script = String(asset("public/stop-images/p/$pack.js"), Charsets.UTF_8)
        val start = script.indexOf("STOP_IMAGES_TILE(\"$key\",")
        if (start < 0) return null
        val from = script.indexOf('{', start)
        val until = script.indexOf(");", from)
        if (from < 0 || until < 0) return null
        val tile = JSONObject(script.substring(from, until))
        if (tiles.size >= 16) tiles.remove(tiles.keys.first())
        tiles[key] = tile
        return tile
    }

    fun services(stop: Place): List<EdgeServices> =
        tile(stop)?.optJSONObject("d")?.optJSONArray(uicOf(stop.id).orEmpty())?.rows().orEmpty().map { row ->
            EdgeServices(
                if (row.isNull(0)) null else row.getInt(0),
                row.getString(1).split(' ').filter { it.isNotBlank() },
                row.optString(2).split('|').filter { it.isNotBlank() },
            )
        }

    fun photos(stop: Place): List<PhotoReference> {
        val uic = uicOf(stop.id) ?: return emptyList()
        decoded[uic]?.let {
            return it
        }
        val images =
            tile(stop)?.optJSONObject("s")?.optJSONArray(uic)?.rows().orEmpty().map { row ->
                val credit = PhotoCredit(row.getString(4), row.getString(5), row.getString(6))
                val heading = if (row.isNull(3)) null else row.getDouble(3).toFloat()
                PhotoReference(credit, heading, row.getString(1) == "geo", row.getString(7).bytes())
            }
        if (decoded.size >= 32) decoded.remove(decoded.keys.first())
        return images.also { decoded[uic] = it }
    }
}

internal data class PhotoMatch(val place: Place, val credit: PhotoCredit, val score: Float)

/** Photos only order nearby suggestions. They never establish a sign, a platform or a side of the road. */
internal class PhotoVotes {
    private var previous: String? = null
    private var streak = 0

    fun select(
        candidates: Map<Place, List<PhotoReference>>,
        query: FloatArray,
        heading: Float?,
        still: Boolean,
    ): PhotoMatch? {
        val rows = candidates.entries.toList()
        val albums = JSONArray()
        for ((place, photos) in rows) {
            albums.put(
                JSONObject()
                    .put("photos", JSONArray(photos.map { it.comparison(query) }))
                    .put("streak", 0)
                    .put("suggested", if (place.id == previous) streak else 0),
            )
        }
        val input = JSONObject().put("albums", albums).put("still", still).put("heading", heading)
        val hint = Sight.stateless("photos", input)?.optJSONObject("suggestion")
        val row = hint?.let { rows[it.getInt("index")] }
        previous = row?.key?.id
        streak = hint?.getInt("streak") ?: 0
        if (row == null || hint == null || !hint.getBoolean("show")) return null
        val reference = row.value[hint.getInt("photo")]
        return PhotoMatch(row.key, reference.credit, hint.getDouble("score").toFloat())
    }
}
