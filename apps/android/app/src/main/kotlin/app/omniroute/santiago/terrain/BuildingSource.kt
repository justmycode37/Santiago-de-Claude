package app.omniroute.santiago.terrain

import android.os.SystemClock
import android.util.Log
import java.util.Arrays
import java.util.concurrent.atomic.AtomicInteger
import kotlin.coroutines.CoroutineContext
import kotlin.coroutines.EmptyCoroutineContext
import kotlin.coroutines.coroutineContext
import kotlin.math.abs
import kotlin.math.hypot
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Job
import kotlinx.coroutines.TimeoutCancellationException
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout

private const val TAG = "TerrainBuildings"

/** What the source has of a cell. */
internal class BuildingCellData(val cell: BuildingCell, val buildings: CellBuildings) {
    /** Grounded vertices (BuildingMesh layout), the elevation version they were made with, and when. */
    @Volatile var vertices: FloatArray? = null
    @Volatile var demVersion = -1
    @Volatile var groundedAt = 0L
    @Volatile var grounding = false
    /** Changes whenever [vertices] do; rises across the whole source, so a cell decoded again never reuses one. */
    @Volatile var version = 0
    val minX: Float
    val minY: Float
    val maxX: Float
    val maxY: Float

    init {
        var x0 = Double.POSITIVE_INFINITY
        var y0 = Double.POSITIVE_INFINITY
        var x1 = Double.NEGATIVE_INFINITY
        var y1 = Double.NEGATIVE_INFINITY
        val xs = buildings.x
        val ys = buildings.y
        for (i in xs.indices) {
            val px = xs[i]
            val py = ys[i]
            if (px < x0) x0 = px
            if (px > x1) x1 = px
            if (py < y0) y0 = py
            if (py > y1) y1 = py
        }
        if (x0 <= x1 && y0 <= y1) {
            minX = x0.toFloat()
            minY = y0.toFloat()
            maxX = x1.toFloat()
            maxY = y1.toFloat()
        } else {
            minX = 0f
            minY = 0f
            maxX = 0f
            maxY = 0f
        }
    }

    fun eyeFlat(eyeX: Float, eyeY: Float): Float {
        val dx = maxOf(maxOf(minX - eyeX, 0f), eyeX - maxX)
        val dy = maxOf(maxOf(minY - eyeY, 0f), eyeY - maxY)
        return hypot(dx, dy)
    }

    /** Heap the cell takes once grounded: the decoded points and room for its vertices (reserved before grounding). */
    val cost
        get() = BuildingSource.cost(buildings.bytes, buildings.triangleCount, vertices?.size)
}

/**
 * Fetches and decodes the cells the view wants, nearest first and only as many as the heap and triangle budgets hold
 * (so the cells wanted never outgrow what is kept, and nothing is decoded and evicted again and again). Remembers for
 * the visit the empty cells (403), those that cannot be read here and those too big to keep. At most 3 cells are
 * between fetch and decode (1 when low on memory), so downloaded bytes stay bounded; at most 2 decode or ground at
 * once. Thread-safe; [want] is called from the GL thread.
 */
internal class BuildingSource(
    private val scope: CoroutineScope,
    private val fetch: suspend (String, Int) -> Fetched,
    private val frame: WorldFrame,
    private val lowMemory: () -> Boolean,
    private val onChange: () -> Unit,
    private val clock: () -> Long = { SystemClock.uptimeMillis() },
    private val log: (String, Throwable?) -> Unit = { m, e -> Log.w(TAG, m, e) },
    /** Where decoding and grounding run (Dispatchers.Default on the phone); empty: where the load runs. */
    private val cpuContext: CoroutineContext = EmptyCoroutineContext,
    /** Called (outside any lock) when the heap ran out, at most once while low on memory and once per 30 s. */
    private val onPressure: () -> Unit = {},
) {
    private val inflight = Semaphore(IN_FLIGHT)
    private val lean = Semaphore(1)
    private val cpu = Semaphore(CPU)
    private val versions = AtomicInteger()
    private val ready = LinkedHashMap<String, BuildingCellData>(64, 0.75f, true)
    private val jobs = HashMap<String, Job>()
    private val grounds = HashMap<String, Job>()
    private val empty = HashSet<String>()
    private val unreadable = HashSet<String>()
    private val giant = HashSet<String>()
    private val failedAt = HashMap<String, Long>()
    private val attempts = HashMap<String, Int>()
    /** Cost and triangles of cells decoded before, so a cell let go is judged by what it really takes. */
    private val measured = HashMap<String, LongArray>()
    private var wanted: Set<String> = emptySet()
    private var datasets: List<BuildingDataset>? = null
    private var lastAt: Triple<Long, Long, Long>? = null
    private var lastCells: List<BuildingCell> = emptyList()
    private val aroundBuf = ArrayList<BuildingCell>(256)
    private var rankedPool = Array(256) { RankedSlot() }
    private var rankedCount = 0
    private var rankedVisibleCount = 0
    private val measureScratch = DoubleArray(3)
    private var costsBuf = LongArray(64)
    private var trisBuf = LongArray(64)
    private val wantedA = HashSet<String>(128)
    private val wantedB = HashSet<String>(128)
    private var membershipStamp = 0
    private var viewAnchored = false
    private var anchorX = 0.0
    private var anchorY = 0.0
    private var anchorZ = 0.0
    private var anchorDistance = 0.0
    private var anchorRadius = 0.0
    private var anchorPitch = 0.0
    private var anchorBearing = 0.0
    private var anchorAspect = 0.0
    private var anchorStamp = -1
    private var datasetJob: Job? = null
    private var datasetTries = 0
    private var datasetFailedAt = 0L
    private var pressureAt = Long.MIN_VALUE
    private var pressedWhileLow = false
    @Volatile
    var disabled = false
        private set

    @Volatile private var closed = false

    private fun loadDatasets() {
        if (
            datasetJob?.isActive == true ||
                datasetTries >= 3 ||
                clock() - datasetFailedAt < BuildingRules.RETRY_MS * datasetTries
        )
            return
        datasetJob = scope.launch {
            try {
                val list =
                    withTimeout(20_000) {
                        val root =
                            (fetch(BUILDINGS_BASE + "tileset.json", 200_000) as? Fetched.Bytes)?.data
                                ?: throw java.io.IOException("no root tileset")
                        BuildingCells.datasetTilesets(String(root, Charsets.UTF_8)).mapNotNull { (name, url) ->
                            if (name !in BUILDING_LEAF_LEVEL) return@mapNotNull null
                            val t = (fetch(url, 200_000) as? Fetched.Bytes)?.data ?: return@mapNotNull null
                            BuildingCells.dataset(name, url, String(t, Charsets.UTF_8))
                        }
                    }
                synchronized(this@BuildingSource) {
                    datasets = list
                    membershipStamp++
                }
                onChange()
            } catch (e: CancellationException) {
                if (e !is TimeoutCancellationException) throw e
                datasetFailed(e)
            } catch (e: Exception) {
                datasetFailed(e)
            }
        }
    }

    private fun datasetFailed(e: Throwable) {
        log("Building tilesets failed", e)
        synchronized(this) {
            datasetTries++
            datasetFailedAt = clock()
            if (datasetTries >= 3) disabled = true
        }
    }

    /**
     * Asks for the cells round [lon], [lat] within [radius] m, nearest first (known empty, unreadable and too big ones
     * not counted), as many as the budgets hold (12 at most with [saver]); others are cancelled. Returns the cells
     * wanted that are decoded, nearest first.
     */
    fun want(lon: Double, lat: Double, radius: Double, saver: Boolean = false): List<BuildingCellData> {
        if (closed || disabled) return emptyList()
        val out = ArrayList<BuildingCellData>()
        val start = ArrayList<Job>()
        synchronized(this) {
            val ds =
                datasets
                    ?: run {
                        loadDatasets()
                        return emptyList()
                    }
            viewAnchored = false
            // The cells round the middle again only when it moved ~10 m or the radius changed (not every frame).
            val memo = Triple(Math.round(lon * 1e4), Math.round(lat * 1e4), Math.round(radius))
            val cells =
                if (memo == lastAt) lastCells
                else
                    BuildingCells.around(ds, lon, lat, radius).also {
                        lastCells = it
                        lastAt = memo
                    }
            val lm = lowMemory()
            if (!lm) pressedWhileLow = false
            val maxCells = BuildingRules.maxCells(lm).let { if (saver) minOf(it, SAVER_CELLS) else it }
            val candidates = ArrayList<BuildingCell>()
            for (c in cells) {
                val k = c.key
                if (k in empty || k in unreadable || k in giant) continue
                candidates.add(c)
                if (candidates.size >= maxCells) break
            }
            // What a cell not decoded yet takes: what it took before, else the mean of those decoded, else a guess.
            var sumCost = 0L
            var sumTris = 0L
            for (m in measured.values) {
                sumCost += m[0]
                sumTris += m[1]
            }
            val guessCost = if (measured.isEmpty()) GUESS_COST else sumCost / measured.size
            val guessTris = if (measured.isEmpty()) GUESS_TRIANGLES else sumTris / measured.size
            val costs = LongArray(candidates.size)
            val tris = LongArray(candidates.size)
            for ((i, c) in candidates.withIndex()) {
                val have = ready[c.key]
                val m = measured[c.key]
                costs[i] = have?.cost ?: m?.get(0) ?: guessCost
                tris[i] = have?.buildings?.triangleCount?.toLong() ?: m?.get(1) ?: guessTris
            }
            val n = fit(costs, tris, BuildingRules.heapBudget(lm), BuildingRules.maxTriangles(lm).toLong())
            val keys = HashSet<String>(n * 2)
            val now = clock()
            for (i in 0 until n) {
                val c = candidates[i]
                val k = c.key
                keys.add(k)
                val have = ready[k]
                if (have != null) {
                    out.add(have)
                    continue
                }
                if (jobs[k]?.isActive == true) continue
                val failed = failedAt[k]
                if (failed != null) {
                    val tries = attempts[k] ?: 1
                    if (tries >= MAX_ATTEMPTS || now - failed < (BuildingRules.RETRY_MS shl (tries - 1).coerceIn(0, 3)))
                        continue
                }
                // Registered before it starts, so even a load that runs at once finds itself the owner.
                val job = scope.launch(start = CoroutineStart.LAZY) { load(c) }
                jobs[k] = job
                start.add(job)
            }
            wanted = keys
            for (k in jobs.keys.filter { it !in keys }) jobs.remove(k)?.cancel()
            trimLocked(lm, all = false)
        }
        for (j in start) j.start()
        return out
    }

    /**
     * View-aware cell selection for the tilted 3D terrain viewer: ranks cells inside [BuildingView.radius] so visible
     * foreground and view-centre cells fill the cell, heap and triangle budgets before any offscreen cell, with camera
     * and frustum hysteresis to avoid thrash, while keeping already grounded visible stand-ins drawn as new cells load.
     */
    fun want(view: BuildingView, saver: Boolean = false): List<BuildingCellData> {
        if (closed || disabled) {
            view.cutoffWorld = Float.POSITIVE_INFINITY
            return emptyList()
        }
        val out: ArrayList<BuildingCellData>
        val start = ArrayList<Job>()
        val cancel = ArrayList<Job>()
        synchronized(this) {
            val ds =
                datasets
                    ?: run {
                        loadDatasets()
                        view.cutoffWorld = Float.POSITIVE_INFINITY
                        return emptyList()
                    }
            val lm = lowMemory()
            if (!lm) pressedWhileLow = false
            val needReRank =
                !viewAnchored ||
                    anchorStamp != membershipStamp ||
                    hypot(view.targetX - anchorX, view.targetY - anchorY) >=
                        BuildingView.RE_RANK_PAN_M * view.stretch ||
                    abs(view.targetZ - anchorZ) >= BuildingView.RE_RANK_PAN_M * view.stretch ||
                    // The load radius is clamped at both ends. A zoom or viewport
                    // resize can still change the visible cells considerably.
                    abs(view.distance - anchorDistance) >= anchorDistance * 0.025 ||
                    abs(view.radius - anchorRadius) >= BuildingView.RE_RANK_RADIUS_M ||
                    abs(view.pitchDeg - anchorPitch) >= BuildingView.RE_RANK_ANGLE_DEG ||
                    BuildingView.angleDelta(view.bearingDeg, anchorBearing) >= BuildingView.RE_RANK_ANGLE_DEG ||
                    abs(view.aspect - anchorAspect) >= 0.04
            if (needReRank) {
                anchorX = view.targetX
                anchorY = view.targetY
                anchorRadius = view.radius
                anchorZ = view.targetZ
                anchorDistance = view.distance
                anchorPitch = view.pitchDeg
                anchorBearing = view.bearingDeg
                anchorAspect = view.aspect
                anchorStamp = membershipStamp
                viewAnchored = true
                BuildingCells.collectAround(ds, view.lon, view.lat, view.radius, aroundBuf)
                if (aroundBuf.size > rankedPool.size) {
                    val old = rankedPool
                    var cap = old.size
                    while (cap < aroundBuf.size) cap *= 2
                    rankedPool = Array(cap) { if (it < old.size) old[it] else RankedSlot() }
                }
                var count = 0
                var visCount = 0
                for (i in 0 until aroundBuf.size) {
                    val c = aroundBuf[i]
                    val k = c.key
                    if (k in empty || k in unreadable || k in giant) continue
                    val active = k in wanted || jobs[k]?.isActive == true
                    val vis = view.measure(frame, c, active, measureScratch)
                    val slot = rankedPool[count++]
                    slot.cell = c
                    slot.rank = measureScratch[0]
                    slot.eyeFlat = measureScratch[1]
                    slot.eyeFlatFar = measureScratch[2]
                    slot.visible = vis
                    if (vis) visCount++
                }
                for (i in count until rankedCount) rankedPool[i].cell = null
                rankedCount = count
                rankedVisibleCount = visCount
                if (count > 1) Arrays.sort(rankedPool, 0, count)
            }

            val maxCells = BuildingRules.maxCells(lm).let { if (saver) minOf(it, SAVER_CELLS) else it }
            val limit = minOf(rankedCount, maxCells)
            var sumCost = 0L
            var sumTris = 0L
            for (m in measured.values) {
                sumCost += m[0]
                sumTris += m[1]
            }
            val guessCost = if (measured.isEmpty()) GUESS_COST else sumCost / measured.size
            val guessTris = if (measured.isEmpty()) GUESS_TRIANGLES else sumTris / measured.size
            if (limit > costsBuf.size) {
                val cap = maxOf(limit, costsBuf.size * 2)
                costsBuf = LongArray(cap)
                trisBuf = LongArray(cap)
            }
            for (i in 0 until limit) {
                val k = rankedPool[i].cell!!.key
                val have = ready[k]
                val m = measured[k]
                costsBuf[i] = have?.cost ?: m?.get(0) ?: guessCost
                trisBuf[i] = have?.buildings?.triangleCount?.toLong() ?: m?.get(1) ?: guessTris
            }
            val n = fit(costsBuf, trisBuf, limit, BuildingRules.heapBudget(lm), BuildingRules.maxTriangles(lm).toLong())
            val keys = if (wanted === wantedA) wantedB else wantedA
            keys.clear()
            val now = clock()
            var pendingLoads = 0
            for (i in 0 until n) {
                val c = rankedPool[i].cell!!
                val k = c.key
                keys.add(k)
                val have = ready[k]
                if (have != null) {
                    if (have.vertices == null) pendingLoads++
                    continue
                }
                if (jobs[k]?.isActive == true) {
                    pendingLoads++
                    continue
                }
                val failed = failedAt[k]
                if (failed != null) {
                    val tries = attempts[k] ?: 1
                    if (tries >= MAX_ATTEMPTS || now - failed < (BuildingRules.RETRY_MS shl (tries - 1).coerceIn(0, 3)))
                        continue
                }
                val job = scope.launch(start = CoroutineStart.LAZY) { load(c) }
                jobs[k] = job
                start.add(job)
                pendingLoads++
            }
            wanted = keys
            val it = jobs.entries.iterator()
            while (it.hasNext()) {
                val e = it.next()
                if (e.key !in keys) {
                    cancel.add(e.value)
                    it.remove()
                }
            }
            trimLocked(lm, all = false)
            out = ArrayList(n + minOf(pendingLoads, maxOf(0, rankedVisibleCount - n)))
            for (i in 0 until n) {
                ready[rankedPool[i].cell!!.key]?.let { out.add(it) }
            }
            if (pendingLoads > 0) {
                var standIns = 0
                for (i in n until rankedVisibleCount) {
                    val have = ready[rankedPool[i].cell!!.key]
                    if (have != null && have.vertices != null) {
                        out.add(have)
                        if (++standIns >= pendingLoads) break
                    }
                }
            }
            view.cutoffWorld =
                if (n > 0 && n < rankedVisibleCount) {
                    // The first excluded tile might graze the near edge. Fade
                    // toward the farthest retained row, never from that sliver.
                    var far = 0.0
                    for (i in 0 until n) {
                        val tile = rankedPool[i]
                        far = maxOf(far, (tile.eyeFlat + tile.eyeFlatFar) * 0.5)
                    }
                    far.toFloat()
                } else Float.POSITIVE_INFINITY
        }
        for (j in cancel) j.cancel()
        for (j in start) j.start()
        return out
    }

    private class RankedSlot : Comparable<RankedSlot> {
        var cell: BuildingCell? = null
        var rank = 0.0
        var eyeFlat = 0.0
        var eyeFlatFar = 0.0
        var visible = false

        override fun compareTo(other: RankedSlot): Int {
            if (visible != other.visible) return if (visible) -1 else 1
            val c = rank.compareTo(other.rank)
            return if (c != 0) c else (cell?.key ?: "").compareTo(other.cell?.key ?: "")
        }
    }

    private fun owns(k: String, me: Job) = synchronized(this) { !closed && jobs[k] === me } && me.isActive

    private suspend fun load(c: BuildingCell) {
        val k = c.key
        val me = coroutineContext[Job] ?: return
        var changed = false
        try {
            changed = inflight.withPermit {
                if (lowMemory()) lean.withPermit { fetchAndDecode(c, me) } else fetchAndDecode(c, me)
            }
        } catch (e: OutOfMemoryError) {
            log("Cell $k ran out of memory", null)
            relieve(k)
        } finally {
            synchronized(this) { if (jobs[k] === me) jobs.remove(k) }
        }
        if (changed) onChange()
    }

    /** True when the cell was added. */
    private suspend fun fetchAndDecode(c: BuildingCell, me: Job): Boolean {
        val k = c.key
        if (!owns(k, me)) return false
        val got =
            try {
                withTimeout(20_000) { fetch(c.url, BuildingRules.MAX_CELL_BYTES) }
            } catch (e: CancellationException) {
                if (e !is TimeoutCancellationException) throw e
                failed(k)
                return false
            } catch (e: java.io.IOException) {
                // The fetcher refuses a file over the size given: it will be as big next time.
                if (e.message?.contains("too large", ignoreCase = true) == true) {
                    return synchronized(this) {
                        if (giant.add(k)) membershipStamp++
                        k in wanted
                    }
                }
                failed(k)
                return false
            } catch (e: Exception) {
                failed(k)
                return false
            }
        val bytes =
            when (got) {
                is Fetched.Absent ->
                    return synchronized(this) {
                        if (empty.size < 10_000 && empty.add(k)) membershipStamp++
                        failedAt.remove(k)
                        attempts.remove(k)
                        k in wanted
                    }
                is Fetched.Bytes -> got.data
            }
        if (!owns(k, me)) return false
        val data =
            cpu.withPermit {
                if (!owns(k, me)) return false
                // Computing the bounds scans every vertex. Keep it off the lock used by want() on GL.
                withContext(cpuContext) { decode(k, bytes, me)?.let { BuildingCellData(c, it) } }
            } ?: return synchronized(this) { k in wanted }
        val buildings = data.buildings
        synchronized(this) {
            if (closed || jobs[k] !== me || !me.isActive) return false
            val lm = lowMemory()
            val cost = cost(buildings.bytes, buildings.triangleCount, null)
            if (measured.size >= 4096) measured.clear()
            measured[k] = longArrayOf(cost, buildings.triangleCount.toLong())
            failedAt.remove(k)
            attempts.remove(k)
            if (
                cost > BuildingRules.heapBudget(lm) / 2 || buildings.triangleCount > BuildingRules.maxTriangles(lm) / 2
            ) {
                log("Cell $k left out: too big (${cost shr 10} KiB, ${buildings.triangleCount} triangles)", null)
                if (giant.add(k)) membershipStamp++
                return k in wanted
            }
            ready[k] = data
            trimLocked(lm, all = false)
        }
        return true
    }

    /** A cell's buildings, or null (and left out for the visit) when its file cannot be read: that will not change. */
    private fun decode(k: String, bytes: ByteArray, me: Job): CellBuildings? =
        try {
            CellBuildings.of(
                B3dm.parse(bytes),
                frame,
                check = { if (!me.isActive) throw CancellationException("cell $k no longer wanted") },
            )
        } catch (e: CancellationException) {
            throw e
        } catch (e: DracoUnsupported) {
            log("Cell $k left out: ${e.message}", null)
            synchronized(this) { if (unreadable.add(k)) membershipStamp++ }
            null
        } catch (e: Exception) {
            log("Cell $k cannot be read", e)
            synchronized(this) { if (unreadable.add(k)) membershipStamp++ }
            null
        }

    /**
     * A fetch that may work later: again after RETRY_MS, doubling, and not after MAX_ATTEMPTS (until [retryFailed]).
     */
    private fun failed(k: String) =
        synchronized(this) {
            failedAt[k] = clock()
            attempts[k] = (attempts[k] ?: 0) + 1
            if (attempts.size > 10_000) attempts.clear()
        }

    /** The heap ran out: [k] is left out for the visit, what is not wanted goes, and the owner hears of it once. */
    private fun relieve(k: String?) {
        var tell = false
        synchronized(this) {
            if (k != null) {
                if (giant.add(k)) membershipStamp++
                grounds.remove(k)?.cancel()
                ready.remove(k)
            }
            trimLocked(lowMemory(), all = true)
            val now = clock()
            val lm = lowMemory()
            if (!(lm && pressedWhileLow) && (pressureAt == Long.MIN_VALUE || now - pressureAt >= PRESSURE_MS)) {
                pressureAt = now
                tell = true
                if (lm) pressedWhileLow = true
            }
        }
        if (tell) onPressure()
    }

    /**
     * Puts a cell on the land (off the GL thread); the land as loaded now ([demVersion]). Not again for the same land,
     * not more often than every 1.5 s (0.4 s while it has no vertices), at most [GROUNDS] at once, and only for a cell
     * the source still keeps. Vertices that come out the same do not change [BuildingCellData.version].
     */
    fun ground(d: BuildingCellData, demVersion: Int, landMetres: (Double, Double) -> Double?) {
        val k = d.cell.key
        val job: Job
        synchronized(this) {
            if (closed || d.grounding || d.demVersion == demVersion) return
            if (ready[k] !== d || grounds.size >= GROUNDS) return
            val since = clock() - d.groundedAt
            if (d.groundedAt != 0L && since < (if (d.vertices != null) REGROUND_MS else REGROUND_EMPTY_MS)) return
            d.grounding = true
            job = scope.launch(start = CoroutineStart.LAZY) { groundNow(d, demVersion, landMetres) }
            grounds[k] = job
        }
        job.start()
    }

    private suspend fun groundNow(d: BuildingCellData, demVersion: Int, landMetres: (Double, Double) -> Double?) {
        val k = d.cell.key
        val me = coroutineContext[Job] ?: return
        var changed = false
        try {
            val v = cpu.withPermit {
                if (synchronized(this) { grounds[k] !== me }) return
                withContext(cpuContext) { d.buildings.ground(frame, landMetres) }
            }
            synchronized(this) {
                if (closed || grounds[k] !== me || ready[k] !== d || !me.isActive) return
                val old = d.vertices
                if (v != null && (old == null || !old.contentEquals(v))) {
                    d.vertices = v
                    d.version = versions.incrementAndGet()
                    changed = true
                }
                d.demVersion = demVersion
                d.groundedAt = clock().coerceAtLeast(1L)
                if (changed) trimLocked(lowMemory(), all = false)
            }
        } catch (e: OutOfMemoryError) {
            log("Cell $k ran out of memory grounding", null)
            relieve(k)
        } finally {
            d.grounding = false
            synchronized(this) { if (grounds[k] === me) grounds.remove(k) }
        }
        if (changed) onChange()
    }

    /** Drops cells not wanted now, least recently used first, beyond the heap budget ([all]: every one not wanted). */
    private fun trimLocked(lm: Boolean, all: Boolean) {
        var bytes = 0L
        for (d in ready.values) bytes += d.cost
        val budget = if (all) -1L else BuildingRules.heapBudget(lm)
        if (bytes <= budget) return
        val it = ready.entries.iterator()
        while (bytes > budget && it.hasNext()) {
            val e = it.next()
            if (e.key in wanted) continue
            bytes -= e.value.cost
            grounds.remove(e.key)?.cancel()
            it.remove()
        }
    }

    /** On memory pressure: drop what is not drawn now. */
    fun trim() = synchronized(this) { trimLocked(lowMemory(), all = true) }

    /** The layer is hidden: stops every load and grounding; the decoded cells stay for coming back. */
    fun idle() {
        val stop =
            synchronized(this) {
                wanted = emptySet()
                viewAnchored = false
                (jobs.values + grounds.values).also {
                    jobs.clear()
                    grounds.clear()
                }
            }
        // Cancelled outside the lock (a cancelled load may finish on this thread); one never started resets nothing.
        stop.forEach { it.cancel() }
        for (d in synchronized(this) { ready.values.toList() }) d.grounding = false
    }

    fun retryFailed() =
        synchronized(this) {
            failedAt.clear()
            attempts.clear()
            if (disabled) {
                disabled = false
                datasetTries = 0
            }
        }

    fun status() = synchronized(this) { intArrayOf(ready.size, jobs.size, failedAt.size, empty.size) }

    fun close() {
        closed = true
        val stop =
            synchronized(this) {
                ready.clear()
                rankedCount = 0
                viewAnchored = false
                (jobs.values + grounds.values).also {
                    jobs.clear()
                    grounds.clear()
                }
            }
        stop.forEach { it.cancel() }
        datasetJob?.cancel()
    }

    companion object {
        const val IN_FLIGHT = 3
        const val CPU = 2
        const val GROUNDS = 4
        const val SAVER_CELLS = 12
        const val MAX_ATTEMPTS = 4
        const val REGROUND_MS = 1500L
        const val REGROUND_EMPTY_MS = 400L
        const val PRESSURE_MS = 30_000L
        const val GUESS_COST = 1L shl 20
        const val GUESS_TRIANGLES = 20_000L

        /** Heap a cell takes: its decoded points plus its grounded vertices (reserved until it has them). */
        fun cost(decodedBytes: Long, triangles: Int, vertexFloats: Int?): Long =
            decodedBytes + maxOf(vertexFloats ?: 0, triangles * 3 * BuildingMesh.STRIDE) * 4L

        /**
         * How many of the cells (nearest first) the budgets hold: stops at the first that does not fit, so the set only
         * grows or shrinks at its far edge. The nearest one is always taken.
         */
        fun fit(costs: LongArray, triangles: LongArray, heap: Long, maxTriangles: Long): Int =
            fit(costs, triangles, costs.size, heap, maxTriangles)

        fun fit(costs: LongArray, triangles: LongArray, count: Int, heap: Long, maxTriangles: Long): Int {
            var bytes = 0L
            var tris = 0L
            val n = minOf(count, minOf(costs.size, triangles.size))
            for (i in 0 until n) {
                if (i > 0 && (bytes + costs[i] > heap || tris + triangles[i] > maxTriangles)) return i
                bytes += costs[i]
                tris += triangles[i]
            }
            return n
        }
    }
}
