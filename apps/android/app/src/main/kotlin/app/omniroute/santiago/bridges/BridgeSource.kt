package app.omniroute.santiago.bridges

import kotlin.math.PI
import kotlin.math.floor
import kotlin.math.ln
import kotlin.math.tan
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/**
 * Reads one of the bundled bridge files by name (`index.json`, `12-x-y.json`), at most [maxBytes]; null where it is not
 * there. May throw an IOException (tried again later); must honour cancellation (run it on Dispatchers.IO).
 */
fun interface BridgeFiles {
    suspend fun read(name: String, maxBytes: Int): ByteArray?
}

/**
 * The measured bridges around a place, from the web build's `bridges/` (bundled in the APK at `public/bridges/`, so no
 * network): zoom-12 tiles, only those the index lists, each read once and kept, least recently used dropped past
 * [maxTiles]. A failed read is tried again after [retryMs] at the earliest, as on the web; an unreadable file is kept
 * as empty. Safe to call from several coroutines; cancelling the caller stops between tiles.
 */
class BridgeSource(
    private val files: BridgeFiles,
    private val maxTiles: Int = 24,
    private val retryMs: Long = 30_000,
    private val now: () -> Long = System::currentTimeMillis,
) {
    private val lock = Mutex()
    private var index: Set<String>? = null
    private var indexFailedAt = Long.MIN_VALUE / 2
    private val tiles =
        object : LinkedHashMap<String, List<RealBridge>>(16, 0.75f, true) {
            override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, List<RealBridge>>) = size > maxTiles
        }
    private val failedAt = HashMap<String, Long>()

    /**
     * The bridges in the zoom-12 tiles over a box (degrees), at most [maxTilesPerCall] tiles (nearest the box's middle
     * first), each bridge once. Empty outside the data or while it cannot be read.
     */
    suspend fun around(
        west: Double,
        south: Double,
        east: Double,
        north: Double,
        maxTilesPerCall: Int = 9,
    ): List<RealBridge> {
        if (
            !(west.isFinite() && south.isFinite() && east.isFinite() && north.isFinite()) ||
                west > east ||
                south > north
        )
            return emptyList()
        val keys = tilesIn(west, south, east, north, maxTilesPerCall)
        val out = LinkedHashMap<Int, RealBridge>()
        for (key in keys) {
            currentCoroutineContext().ensureActive()
            for (b in tile(key)) if (b.east >= west && b.west <= east && b.north >= south && b.south <= north)
                out.putIfAbsent(b.id, b)
        }
        return out.values.toList()
    }

    /** One tile's bridges ("x-y" at zoom 12), loading it if needed. */
    suspend fun tile(key: String): List<RealBridge> = lock.withLock {
        tiles[key]?.let {
            return it
        }
        val idx = loadIndex() ?: return emptyList()
        if (key !in idx) return emptyList()
        if (now() - (failedAt[key] ?: Long.MIN_VALUE / 2) < retryMs) return emptyList()
        val bytes =
            try {
                files.read("${BridgeCodec.ZOOM}-$key.json", BridgeCodec.MAX_TILE_BYTES)
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                failedAt[key] = now()
                return emptyList()
            }
        failedAt.remove(key)
        val got = BridgeCodec.tile(bytes) ?: emptyList()
        tiles[key] = got
        got
    }

    /** Tiles kept now (for memory checks). */
    suspend fun cachedTiles(): Int = lock.withLock { tiles.size }

    suspend fun clear() = lock.withLock {
        tiles.clear()
        failedAt.clear()
    }

    private suspend fun loadIndex(): Set<String>? {
        index?.let {
            return it
        }
        if (now() - indexFailedAt < retryMs) return null
        val bytes =
            try {
                files.read("index.json", BridgeCodec.MAX_INDEX_BYTES)
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                indexFailedAt = now()
                return null
            }
        val idx = BridgeCodec.index(bytes)
        if (idx == null) {
            indexFailedAt = now()
            return null
        }
        index = idx
        return idx
    }

    companion object {
        /** The zoom-12 tile keys ("x-y") over a box, nearest its middle first, at most [max]. */
        fun tilesIn(west: Double, south: Double, east: Double, north: Double, max: Int): List<String> {
            val n = 1 shl BridgeCodec.ZOOM
            fun tx(lon: Double) = floor((lon + 180) / 360 * n).toInt().coerceIn(0, n - 1)
            fun ty(lat: Double): Int {
                val phi = lat.coerceIn(-85.0511, 85.0511) * PI / 180
                return floor((1 - ln(tan(phi) + 1 / kotlin.math.cos(phi)) / PI) / 2 * n).toInt().coerceIn(0, n - 1)
            }
            val x0 = tx(west)
            val x1 = tx(east)
            val y0 = ty(north)
            val y1 = ty(south)
            if ((x1 - x0 + 1).toLong() * (y1 - y0 + 1) > 4096) return emptyList() // (a box far too big: nothing)
            val cx = (x0 + x1) / 2.0
            val cy = (y0 + y1) / 2.0
            val all = ArrayList<IntArray>()
            for (x in x0..x1) for (y in y0..y1) all += intArrayOf(x, y)
            return all.sortedBy { (it[0] - cx) * (it[0] - cx) + (it[1] - cy) * (it[1] - cy) }
                .take(max.coerceAtLeast(0))
                .map { "${it[0]}-${it[1]}" }
        }

        /** Reads the files bundled at `public/bridges/` in the APK's assets. */
        fun assets(assets: android.content.res.AssetManager, dir: String = "public/bridges"): BridgeFiles =
            BridgeFiles { name, maxBytes ->
                kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
                    try {
                        assets.open("$dir/$name").use { input -> readBounded(input, maxBytes) }
                    } catch (_: java.io.FileNotFoundException) {
                        null
                    }
                }
            }

        /** At most [maxBytes] of a stream; more is an IOException (a file that should not be there). */
        fun readBounded(input: java.io.InputStream, maxBytes: Int): ByteArray {
            val out = java.io.ByteArrayOutputStream()
            val buf = ByteArray(8192)
            while (true) {
                val n = input.read(buf)
                if (n < 0) break
                if (out.size() + n > maxBytes) throw java.io.IOException("Bridge file too large")
                out.write(buf, 0, n)
            }
            return out.toByteArray()
        }
    }
}
