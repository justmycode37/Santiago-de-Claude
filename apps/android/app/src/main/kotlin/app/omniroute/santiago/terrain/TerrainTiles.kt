package app.omniroute.santiago.terrain

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.yield

/**
 * The public tile sets the viewer reads. URLs carry nothing but z/x/y: no keys, cookies or coordinates of the user.
 * These are the hosts docs/external-services.md already lists.
 */
internal enum class TerrainLayer(val maxZoom: Int, val maxBytes: Int, private val template: String) {
    /** Mapterhorn Terrarium WebP, 512 px; swissALTI3D inside Switzerland. Fetched to zoom 13 like the web app. */
    ELEVATION(13, 1_500_000, "https://tiles.mapterhorn.com/{z}/{x}/{y}.webp"),

    /** swisstopo's national map (WMTS, EPSG:3857, 256 px JPEG). */
    MAP(
        18,
        600_000,
        "https://wmts.geo.admin.ch/1.0.0/ch.swisstopo.pixelkarte-farbe/default/current/3857/{z}/{x}/{y}.jpeg",
    ),

    /** swissTLM map for 3D. Leaves roofs and text to the meshes and projected labels. */
    RELIEF(
        18,
        600_000,
        "https://wmts.geo.admin.ch/1.0.0/ch.swisstopo.swisstlm3d-karte-farbe.3d/default/current/3857/{z}/{x}/{y}.jpeg",
    ),

    /** swisstopo's SWISSIMAGE orthophoto (WMTS, EPSG:3857, 256 px JPEG). */
    PHOTO(18, 600_000, "https://wmts.geo.admin.ch/1.0.0/ch.swisstopo.swissimage/default/current/3857/{z}/{x}/{y}.jpeg");

    fun url(t: TileXY): String {
        require(t.valid && t.z <= maxZoom) { "Tile out of range" }
        return template.replace("{z}", t.z.toString()).replace("{x}", t.x.toString()).replace("{y}", t.y.toString())
    }
}

internal data class TileKey(val layer: TerrainLayer, val tile: TileXY) {
    val url
        get() = layer.url(tile)
}

/** What a fetch can say: the bytes, a definite "no tile here" (outside coverage), or an exception to retry. */
internal sealed interface Fetched {
    class Bytes(val data: ByteArray) : Fetched

    data object Absent : Fetched
}

/**
 * Outside the 3D map's coverage the ordinary printed map can still supply a ground tile. Do not duplicate traffic on
 * transient failures or replace missing photos or heights.
 */
internal suspend fun fetchBaseTile(key: TileKey, read: suspend (TileKey) -> Fetched): Fetched {
    val tile = read(key)
    return if (tile === Fetched.Absent && key.layer == TerrainLayer.RELIEF) read(key.copy(layer = TerrainLayer.MAP))
    else tile
}

internal data class TileStatus(val ready: Int, val loading: Int, val failed: Int, val absent: Int)

/**
 * Loads tiles with at most [parallel] downloads at a time. A tile no longer wanted is cancelled; a failed download is
 * retried with growing pauses ([backoff]) up to [attempts] times, then held as failed until [retryFailed]. Decoded
 * tiles live in an LRU of [capacity] entries; [onEvict] releases one (a bitmap is recycled there). Thread-safe; all
 * state is guarded by this object.
 */
internal class TileLoader<T : Any>(
    private val scope: CoroutineScope,
    private val parallel: Int,
    private var capacity: Int,
    private val fetch: suspend (TileKey) -> Fetched,
    private val decode: (TileKey, ByteArray) -> T,
    private val onEvict: (T) -> Unit = {},
    private val onChange: () -> Unit = {},
    private val attempts: Int = 4,
    private val backoff: (Int) -> Long = { attempt -> minOf(30_000L, 1_000L shl attempt) },
) {
    private val gate = Semaphore(parallel)
    private val ready = LinkedHashMap<TileKey, T>(32, 0.75f, true)
    private val jobs = HashMap<TileKey, Job>()
    private val failed = HashSet<TileKey>()
    private val absent = HashSet<TileKey>()
    private var closed = false

    /** Asks for exactly these tiles, in priority order. Other unfinished downloads are cancelled. */
    fun want(keys: List<TileKey>) {
        val start = ArrayList<TileKey>()
        synchronized(this) {
            if (closed) return
            val wanted = keys.toHashSet()
            val stale = jobs.keys.filter { it !in wanted }
            for (k in stale) jobs.remove(k)?.cancel()
            for (k in keys.distinct()) {
                if (k in ready || k in jobs || k in failed || k in absent) continue
                start += k
            }
            // Register and queue at the FIFO semaphore in camera priority order. If each
            // worker races for a permit on its own dispatcher, outlying tiles can win.
            for (k in start) scope.launch(start = CoroutineStart.UNDISPATCHED) { load(k) }
        }
    }

    private suspend fun load(key: TileKey) {
        val owner = checkNotNull(currentCoroutineContext()[Job])
        // The undispatched prefix runs inside want()'s synchronized block.
        jobs[key] = owner
        var attempt = 0
        try {
            while (true) {
                val result =
                    try {
                        gate.withPermit {
                            // Only admission runs on the rendering thread. The scope's workers
                            // perform all network calls and decoding, including cache hits.
                            yield()
                            fetch(key)
                        }
                    } catch (e: CancellationException) {
                        throw e
                    } catch (_: Exception) {
                        null
                    }
                when (result) {
                    is Fetched.Bytes -> {
                        val value =
                            try {
                                decode(key, result.data)
                            } catch (_: Exception) {
                                null
                            } catch (_: OutOfMemoryError) {
                                null
                            }
                        finish(key, owner, value)
                        return
                    }
                    Fetched.Absent -> {
                        synchronized(this) {
                            if (jobs[key] !== owner) return
                            jobs.remove(key)
                            absent += key
                        }
                        onChange()
                        return
                    }
                    null -> {
                        attempt++
                        if (attempt >= attempts) {
                            finish(key, owner, null)
                            return
                        }
                        delay(backoff(attempt))
                    }
                }
            }
        } catch (e: CancellationException) {
            synchronized(this) { if (jobs[key] === owner) jobs.remove(key) }
            throw e
        }
    }

    private fun finish(key: TileKey, owner: Job, value: T?) {
        var evicted: List<T> = emptyList()
        var orphan: T? = null
        synchronized(this) {
            // Decoding is synchronous. If the view moved away and came back mid-decode,
            // its newer job owns this key, even if the old request completed successfully.
            if (closed || jobs[key] !== owner) orphan = value
            else {
                jobs.remove(key)
                if (value == null) failed += key
                else {
                    ready[key] = value
                    evicted = trim()
                }
            }
        }
        orphan?.let(onEvict)
        evicted.forEach(onEvict)
        onChange()
    }

    private fun trim(): List<T> {
        val out = ArrayList<T>()
        val it = ready.entries.iterator()
        while (ready.size > capacity && it.hasNext()) {
            out += it.next().value
            it.remove()
        }
        return out
    }

    fun get(key: TileKey): T? = synchronized(this) { ready[key] }

    /** Hands a ready tile over to the caller (the GL thread), who then owns and releases it. */
    fun take(key: TileKey): T? = synchronized(this) { ready.remove(key) }

    fun isAbsent(key: TileKey) = synchronized(this) { key in absent }

    fun isFailed(key: TileKey) = synchronized(this) { key in failed }

    fun isLoading(key: TileKey) = synchronized(this) { key in jobs }

    fun status() = synchronized(this) { TileStatus(ready.size, jobs.size, failed.size, absent.size) }

    fun retryFailed() {
        synchronized(this) { failed.clear() }
        onChange()
    }

    /** Shrinks the cache, e.g. on memory pressure. */
    fun resize(newCapacity: Int) {
        val evicted =
            synchronized(this) {
                capacity = newCapacity.coerceAtLeast(1)
                trim()
            }
        evicted.forEach(onEvict)
    }

    fun close() {
        val all: List<T>
        synchronized(this) {
            closed = true
            val running = jobs.values.toList()
            jobs.clear()
            running.forEach { it.cancel() }
            all = ready.values.toList()
            ready.clear()
        }
        all.forEach(onEvict)
    }
}
