package app.omniroute.santiago.hiking

import android.content.Context
import java.io.File
import java.io.IOException
import java.security.SecureRandom
import kotlin.math.abs
import org.json.JSONArray
import org.json.JSONObject

private const val MAX_STORE_FILE_BYTES = KEEP_CHARS * 4L
private const val MAX_STORED_HIKES = 200
private const val MAX_STORED_NAME_LEN = 200
private const val MAX_STORED_STRETCH_LEN = 240
private val RANDOM = SecureRandom()

/** Outcome of persisting the local imported-hikes list. */
sealed interface StorageWriteResult {
    data object Saved : StorageWriteResult

    data object QuotaExceeded : StorageWriteResult

    data class Failed(val cause: Throwable? = null) : StorageWriteResult
}

/** Persistence abstraction for locally imported GPX hikes. */
interface HikeStore {
    fun load(): List<Hike>

    fun saveAll(hikes: List<Hike>): StorageWriteResult
}

/** Generate a unique local hike id (`"g:..."`) matching the web add-on's convention. */
fun newImportedHikeId(nowMs: Long = System.currentTimeMillis()): String {
    val timePart = nowMs.coerceAtLeast(0L).toString(36)
    val randVal = RANDOM.nextInt(1_679_616) // 36^4
    val randPart = randVal.toString(36).padStart(4, '0')
    return "g:$timePart$randPart"
}

/**
 * Serialize imported hikes using the same compact JSON schema as `ext:hiking:hikes`: `[{ "id": "g:...", "name": "...",
 * "stretch": "...", "points": [[lng, lat, ele?], ...] }]`.
 */
fun serializeHikesJson(hikes: List<Hike>): String {
    val out = JSONArray()
    for (hike in hikes) {
        if (!hike.isImported || hike.points.size < 2) continue
        val points = JSONArray()
        for (p in hike.points) {
            if (!p.lon.isFinite() || !p.lat.isFinite()) continue
            val point = JSONArray().put(p.lon).put(p.lat)
            val ele = p.ele
            if (ele != null && ele.isFinite()) {
                point.put(ele)
            }
            points.put(point)
        }
        out.put(
            JSONObject()
                .put("id", hike.id.take(80))
                .put("name", hike.name.take(MAX_STORED_NAME_LEN))
                .put("stretch", hike.stretch.take(MAX_STORED_STRETCH_LEN))
                .put("points", points)
                .apply { if (hike.gapKm > 0.0 && hike.gapKm.isFinite()) put("gapKm", hike.gapKm) },
        )
    }
    return out.toString()
}

/**
 * Parse stored hikes JSON with per-entry validation: a single malformed hike is dropped rather than discarding the
 * entire list (matching `docs/hiking.md`).
 */
fun parseHikesJson(raw: String): List<Hike> {
    if (raw.isBlank() || raw.length > KEEP_CHARS + 100_000) return emptyList()
    val arr =
        try {
            JSONArray(raw)
        } catch (_: Exception) {
            return emptyList()
        }
    val out = ArrayList<Hike>(minOf(arr.length(), MAX_STORED_HIKES))
    val seenIds = HashSet<String>()
    val limit = minOf(arr.length(), MAX_STORED_HIKES)
    for (i in 0 until limit) {
        val obj = arr.optJSONObject(i) ?: continue
        val hike = parseStoredHike(obj) ?: continue
        if (seenIds.add(hike.id)) {
            out.add(hike)
        }
    }
    return out
}

private fun parseStoredHike(obj: JSONObject): Hike? {
    if (obj.isNull("id") || obj.isNull("name") || obj.isNull("stretch")) return null
    val id = obj.optString("id", "")
    if (!id.startsWith("g:") || id.length < 3 || id.length > 80) return null
    val name = obj.optString("name", "").take(MAX_STORED_NAME_LEN)
    val stretch = obj.optString("stretch", "").take(MAX_STORED_STRETCH_LEN)
    val ptsArr = obj.optJSONArray("points") ?: return null
    val count = ptsArr.length()
    if (count < 2 || count > KEEP_POINTS * 2) return null

    val points = ArrayList<HikePoint>(count)
    for (i in 0 until count) {
        val pt = ptsArr.optJSONArray(i) ?: return null
        val len = pt.length()
        if (len != 2 && len != 3) return null
        val lon = pt.optDouble(0, Double.NaN)
        val lat = pt.optDouble(1, Double.NaN)
        if (!lon.isFinite() || !lat.isFinite() || abs(lon) > 180.0 || abs(lat) > 90.0) return null
        val ele =
            if (len == 3) {
                val e = pt.optDouble(2, Double.NaN)
                if (!e.isFinite()) return null
                e
            } else {
                null
            }
        points.add(HikePoint(lon = lon, lat = lat, ele = ele))
    }
    return Hike(
        id = id,
        name = name.ifBlank { "Hike" },
        stretch = stretch,
        points = points,
        gapKm = obj.optDouble("gapKm", 0.0).takeIf { it.isFinite() && it > 0.0 } ?: 0.0,
    )
}

/**
 * Atomic file-backed [HikeStore] in app-private storage (`filesDir/hiking_hikes.json`). Enforces the
 * 2,000,000-character device quota before writing.
 */
class FileHikeStore(
    private val file: File,
    private val maxChars: Int = KEEP_CHARS,
) : HikeStore {

    constructor(context: Context) : this(File(context.applicationContext.filesDir, STORE_FILE_NAME))

    @Synchronized
    override fun load(): List<Hike> {
        if (!file.isFile) return emptyList()
        return try {
            if (file.length() > MAX_STORE_FILE_BYTES) return emptyList()
            val raw =
                file.inputStream().use { input ->
                    val bytes = readBoundedBytes(input, MAX_STORE_FILE_BYTES) ?: return emptyList()
                    String(bytes, Charsets.UTF_8)
                }
            parseHikesJson(raw)
        } catch (_: Exception) {
            emptyList()
        }
    }

    @Synchronized
    override fun saveAll(hikes: List<Hike>): StorageWriteResult {
        val json =
            try {
                serializeHikesJson(hikes)
            } catch (t: Throwable) {
                return StorageWriteResult.Failed(t)
            }
        if (json.length > maxChars) {
            return StorageWriteResult.QuotaExceeded
        }
        return try {
            val parent = file.parentFile
            if (parent != null && !parent.exists()) {
                parent.mkdirs()
            }
            val tmp = File(parent, "${file.name}.tmp")
            tmp.writeText(json, Charsets.UTF_8)
            if (!tmp.renameTo(file)) {
                // Fallback when target already exists on filesystems where renameTo does not overwrite
                file.writeText(json, Charsets.UTF_8)
                tmp.delete()
            }
            StorageWriteResult.Saved
        } catch (e: IOException) {
            StorageWriteResult.Failed(e)
        } catch (e: SecurityException) {
            StorageWriteResult.Failed(e)
        }
    }

    companion object {
        const val STORE_FILE_NAME = "hiking_hikes.json"
    }
}

/** In-memory [HikeStore] for unit tests and previews. */
class InMemoryHikeStore(
    initial: List<Hike> = emptyList(),
    private val maxChars: Int = KEEP_CHARS,
) : HikeStore {
    private var payload: String = serializeHikesJson(initial)

    @Synchronized override fun load(): List<Hike> = parseHikesJson(payload)

    @Synchronized
    override fun saveAll(hikes: List<Hike>): StorageWriteResult {
        val json = serializeHikesJson(hikes)
        if (json.length > maxChars) return StorageWriteResult.QuotaExceeded
        payload = json
        return StorageWriteResult.Saved
    }
}
