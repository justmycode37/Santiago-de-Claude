package app.omniroute.santiago.terrain

import android.opengl.GLES20
import android.os.SystemClock
import android.util.Log
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withTimeout
import java.nio.ByteBuffer
import java.nio.ByteOrder

private const val TAG = "TerrainBuildings"

// ---------- swissBUILDINGS3D in the tilted terrain view (docs/map-terrain.md, "Buildings in 3D") ----------
// BuildingSource fetches and decodes the cells round the view (off the GL thread) and puts them on the land as the
// terrain draws it; BuildingDraw uploads and draws them on the GL thread. Cells come from the web app's public tiles
// only; a cell that cannot be read, or whose land is not loaded yet, is not drawn (never a guessed building).

/** When buildings stand, and how many: the web app's rules, smaller budgets on a phone low on memory. */
internal object BuildingRules {
    /** From zoom 15, tilted (the web app's minzoom), fully in by 15.5 and 25°. */
    fun visibility(zoom: Double, pitchDeg: Double): Float {
        val z = ((zoom - 15.0) / 0.5).coerceIn(0.0, 1.0)
        val p = ((pitchDeg - 10.0) / 15.0).coerceIn(0.0, 1.0)
        return (z * p).toFloat()
    }
    fun maxCells(lowMemory: Boolean) = if (lowMemory) 16 else 64
    fun maxTriangles(lowMemory: Boolean) = if (lowMemory) 90_000 else 320_000
    /** Decoded cells kept on the heap (bytes). */
    fun heapBudget(lowMemory: Boolean) = if (lowMemory) 12L shl 20 else 40L shl 20
    /** Uploaded cells kept on the GPU (bytes), for coming back. */
    fun gpuBudget(lowMemory: Boolean) = if (lowMemory) 10L shl 20 else 32L shl 20
    const val MAX_CELL_BYTES = 6_000_000
    const val RISE_MS = 450L
    const val RETRY_MS = 20_000L
}

/** What the source has of a cell. */
internal class BuildingCellData(val cell: BuildingCell, val buildings: CellBuildings) {
    /** Grounded vertices (BuildingMesh layout), the elevation version they were made with, and when. */
    @Volatile var vertices: FloatArray? = null
    @Volatile var demVersion = -1
    @Volatile var groundedAt = 0L
    @Volatile var grounding = false
    @Volatile var version = 0
}

/**
 * Fetches and decodes the cells the view wants, 4 at a time; remembers the empty ones (403) and those Draco cannot be
 * read here for the visit. Thread-safe; [want] is called from the GL thread.
 */
internal class BuildingSource(
    private val scope: CoroutineScope,
    private val fetch: suspend (String, Int) -> Fetched,
    private val frame: WorldFrame,
    private val lowMemory: () -> Boolean,
    private val onChange: () -> Unit,
    private val clock: () -> Long = { SystemClock.uptimeMillis() },
    private val log: (String, Throwable?) -> Unit = { m, e -> Log.w(TAG, m, e) },
) {
    private val gate = Semaphore(4)
    private val ready = LinkedHashMap<String, BuildingCellData>(64, 0.75f, true)
    private val jobs = HashMap<String, Job>()
    private val empty = HashSet<String>()
    private val unreadable = HashSet<String>()
    private val failedAt = HashMap<String, Long>()
    private var datasets: List<BuildingDataset>? = null
    private var lastAt: Triple<Long, Long, Long>? = null
    private var lastCells: List<BuildingCell> = emptyList()
    private var datasetJob: Job? = null
    private var datasetTries = 0
    private var datasetFailedAt = 0L
    @Volatile var disabled = false
        private set
    @Volatile private var closed = false

    private fun loadDatasets() {
        if (datasetJob?.isActive == true || datasetTries >= 3 || clock() - datasetFailedAt < BuildingRules.RETRY_MS * datasetTries) return
        datasetJob = scope.launch {
            try {
                val list = withTimeout(20_000) {
                    val root = (fetch(BUILDINGS_BASE + "tileset.json", 200_000) as? Fetched.Bytes)?.data ?: throw java.io.IOException("no root tileset")
                    BuildingCells.datasetTilesets(String(root, Charsets.UTF_8)).mapNotNull { (name, url) ->
                        if (name !in BUILDING_LEAF_LEVEL) return@mapNotNull null
                        val t = (fetch(url, 200_000) as? Fetched.Bytes)?.data ?: return@mapNotNull null
                        BuildingCells.dataset(name, url, String(t, Charsets.UTF_8))
                    }
                }
                synchronized(this@BuildingSource) { datasets = list }
                onChange()
            } catch (e: kotlinx.coroutines.CancellationException) {
                throw e
            } catch (e: Exception) {
                log("Building tilesets failed", e)
                synchronized(this@BuildingSource) {
                    datasetTries++; datasetFailedAt = clock()
                    if (datasetTries >= 3) disabled = true
                }
            }
        }
    }

    /**
     * Asks for the cells round [lon], [lat] within [radius] m, nearest first (known empty ones not counted); others are
     * cancelled. Returns the cells wanted that are decoded, nearest first.
     */
    fun want(lon: Double, lat: Double, radius: Double): List<BuildingCellData> {
        if (closed || disabled) return emptyList()
        val out = ArrayList<BuildingCellData>()
        val start = ArrayList<BuildingCell>()
        synchronized(this) {
            val ds = datasets ?: run { loadDatasets(); return emptyList() }
            // The cells round the middle again only when it moved ~10 m or the radius changed (not every frame).
            val memo = Triple(Math.round(lon * 1e4), Math.round(lat * 1e4), Math.round(radius))
            val cells = if (memo == lastAt) lastCells else BuildingCells.around(ds, lon, lat, radius).also { lastCells = it; lastAt = memo }
            val wanted = HashSet<String>()
            val now = clock()
            for (c in cells) {
                if (wanted.size >= BuildingRules.maxCells(lowMemory())) break
                val k = c.key
                if (k in empty || k in unreadable) continue
                wanted.add(k)
                val have = ready[k]
                if (have != null) { out.add(have); continue }
                if (jobs[k]?.isActive == true) continue
                val failed = failedAt[k]
                if (failed != null && now - failed < BuildingRules.RETRY_MS) continue
                start.add(c)
            }
            val gone = jobs.keys.filter { it !in wanted }
            for (k in gone) jobs.remove(k)?.cancel()
            for (c in start) jobs[c.key] = scope.launch { load(c) }
        }
        return out
    }

    private suspend fun load(c: BuildingCell) {
        val k = c.key
        val me = kotlin.coroutines.coroutineContext[Job]
        try {
            gate.withPermit {
                val got = withTimeout(20_000) { fetch(c.url, BuildingRules.MAX_CELL_BYTES) }
                when (got) {
                    is Fetched.Absent -> synchronized(this) { if (empty.size < 10_000) empty.add(k) }
                    is Fetched.Bytes -> {
                        val data = try {
                            BuildingCellData(c, CellBuildings.of(B3dm.parse(got.data), frame))
                        } catch (e: DracoUnsupported) {
                            log("Cell $k left out: ${e.message}", null)
                            synchronized(this) { unreadable.add(k) }
                            null
                        } catch (e: kotlinx.serialization.SerializationException) {
                            synchronized(this) { unreadable.add(k) }
                            null
                        } catch (e: IllegalArgumentException) {
                            synchronized(this) { unreadable.add(k) }
                            null
                        }
                        if (data != null) synchronized(this) { ready[k] = data; failedAt.remove(k); trimLocked() }
                    }
                }
            }
            onChange()
        } catch (e: kotlinx.coroutines.TimeoutCancellationException) {
            synchronized(this) { failedAt[k] = clock() }
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (e: OutOfMemoryError) {
            synchronized(this) { failedAt[k] = clock(); ready.clear() }
        } catch (e: Exception) {
            synchronized(this) { failedAt[k] = clock() }
        } finally {
            synchronized(this) { if (jobs[k] === me) jobs.remove(k) }
        }
    }

    /** Puts a cell on the land (off the GL thread); the land as loaded now ([demVersion]). */
    fun ground(d: BuildingCellData, demVersion: Int, landMetres: (Double, Double) -> Double?) {
        if (d.grounding || closed) return
        d.grounding = true
        scope.launch {
            try {
                val v = d.buildings.ground(frame, landMetres)
                if (v != null) { d.vertices = v; d.version++; onChange() }
                d.demVersion = demVersion
                d.groundedAt = clock()
            } catch (e: OutOfMemoryError) {
                synchronized(this@BuildingSource) { ready.remove(d.cell.key) }
            } finally {
                d.grounding = false
            }
        }
    }

    private fun trimLocked() {
        var bytes = 0L
        for (d in ready.values) bytes += d.buildings.bytes + (d.vertices?.size ?: 0) * 4L
        val budget = BuildingRules.heapBudget(lowMemory())
        val it = ready.entries.iterator()
        while (bytes > budget && ready.size > 1 && it.hasNext()) {
            val e = it.next()
            bytes -= e.value.buildings.bytes + (e.value.vertices?.size ?: 0) * 4L
            it.remove()
        }
    }

    /** On memory pressure: drop what is not drawn now. */
    fun trim() = synchronized(this) { trimLocked() }

    fun retryFailed() = synchronized(this) {
        failedAt.clear()
        if (disabled) { disabled = false; datasetTries = 0 }
    }

    fun status() = synchronized(this) { intArrayOf(ready.size, jobs.size, failedAt.size, empty.size) }

    fun close() {
        closed = true
        synchronized(this) { jobs.values.forEach { it.cancel() }; jobs.clear(); ready.clear() }
        datasetJob?.cancel()
    }
}

/** Something solid the terrain view draws with the buildings' look: buildings' cells now, bridges later. */
internal class TerrainSolid(
    /** BuildingMesh layout: x, y, foot z, lift, shade; three vertices a triangle, world units of the scene's frame. */
    val vertices: FloatArray,
    /** Changes whenever [vertices] do, so the GPU copy is renewed. */
    val version: Int = 0,
)

internal object BuildingShaders {
    const val VERTEX = """
uniform mat4 uMvp;
uniform vec2 uFogCenter;
uniform vec2 uFogRange;
uniform float uRise;
uniform vec3 uEdge;
attribute vec3 aPos;
attribute float aLift;
attribute float aShade;
varying float vFog;
varying float vShade;
void main() {
    vFog = smoothstep(uFogRange.x, uFogRange.y, length(aPos.xy - uFogCenter));
    // Towards the edge of the loading radius they sink into the land, so none pops in or out there.
    float edge = smoothstep(uEdge.z * 0.7, uEdge.z, length(aPos.xy - uEdge.xy));
    // Darker towards the foot, as the web app draws them.
    vShade = aShade * mix(0.86, 1.0, clamp(aLift / 12.0, 0.0, 1.0));
    gl_Position = uMvp * vec4(aPos.xy, aPos.z + aLift * uRise * (1.0 - edge), 1.0);
}
"""
    const val FRAGMENT = "precision mediump float;\n" + TerrainShaders.HAZE + """
uniform vec3 uColor;
varying float vFog;
varying float vShade;
void main() {
    gl_FragColor = vec4(mix(uColor * vShade, haze(), vFog), 1.0);
}
"""
    /** Matte and quiet: warm pale on the map, a neutral grey that stands out of the photo on the satellite view. */
    fun color(satellite: Boolean) = if (satellite) floatArrayOf(0.86f, 0.85f, 0.83f) else floatArrayOf(0.95f, 0.93f, 0.90f)
}

private class GpuSolid(var vbo: Int = 0, var count: Int = 0, var version: Int = -1, var bytes: Long = 0, var lastUsed: Long = 0, var shownAt: Long = 0)

/**
 * The GL side, owned by TerrainRenderer: call [onSurfaceCreated] in its onSurfaceCreated (a new context: all GL handles
 * are gone, the decoded cells are not) and [draw] after the terrain, with depth on. One upload a frame at most.
 */
internal class BuildingDraw(private val api: ShaderApi = AndroidShaderApi) {
    private var program = 0
    private var failed = false
    private var u = IntArray(0)
    private val gpu = HashMap<Any, GpuSolid>()
    private var frame = 0L
    var drawnCells = 0
        private set
    var drawnTriangles = 0
        private set

    fun onSurfaceCreated() {
        gpu.clear()
        program = 0
        failed = false
    }

    private fun ensureProgram(): Boolean {
        if (program != 0) return true
        if (failed) return false
        when (val r = ProgramBuilder.build(api, BuildingShaders.VERTEX, BuildingShaders.FRAGMENT, listOf("aPos", "aLift", "aShade"))) {
            is ProgramResult.Ok -> program = r.program
            is ProgramResult.Error -> { failed = true; Log.w(TAG, "Building shader ${r.stage}: ${r.log}"); return false }
        }
        u = intArrayOf(
            GLES20.glGetUniformLocation(program, "uMvp"), GLES20.glGetUniformLocation(program, "uFogCenter"),
            GLES20.glGetUniformLocation(program, "uFogRange"), GLES20.glGetUniformLocation(program, "uRise"),
            GLES20.glGetUniformLocation(program, "uColor"), GLES20.glGetUniformLocation(program, "uView"),
            GLES20.glGetUniformLocation(program, "uEdge"),
        )
        return true
    }

    /**
     * Draws [cells] (nearest first, within [maxTriangles]) and [extra] solids. Returns true while something still
     * rises or waits to upload, so the caller asks for another frame.
     */
    fun draw(
        cells: List<BuildingCellData>, extra: List<TerrainSolid>, mvp: FloatArray, view: FloatArray,
        fogCenterX: Float, fogCenterY: Float, fogStart: Float, fogEnd: Float,
        edgeX: Float, edgeY: Float, edgeRadius: Float,
        visibility: Float, satellite: Boolean, maxTriangles: Int, gpuBudget: Long, now: Long,
    ): Boolean {
        frame++
        drawnCells = 0; drawnTriangles = 0
        if ((cells.isEmpty() && extra.isEmpty()) || !ensureProgram()) { evict(gpuBudget); return false }
        var uploads = 1
        var pending = false
        GLES20.glUseProgram(program)
        GLES20.glUniformMatrix4fv(u[0], 1, false, mvp, 0)
        GLES20.glUniform2f(u[1], fogCenterX, fogCenterY)
        GLES20.glUniform2f(u[2], fogStart, fogEnd)
        val c = BuildingShaders.color(satellite)
        GLES20.glUniform3f(u[4], c[0], c[1], c[2])
        GLES20.glUniform4f(u[5], view[0], view[1], view[2], view[3])
        GLES20.glUniform3f(u[6], edgeX, edgeY, edgeRadius)
        GLES20.glEnableVertexAttribArray(0); GLES20.glEnableVertexAttribArray(1); GLES20.glEnableVertexAttribArray(2)
        fun one(key: Any, vertices: FloatArray?, version: Int, rise: Float, budgeted: Boolean): Boolean {
            val g = gpu.getOrPut(key) { GpuSolid() }
            g.lastUsed = frame
            if (vertices != null && g.version != version) {
                if (uploads > 0) {
                    uploads--
                    g.vbo = upload(g.vbo, vertices)
                    g.count = vertices.size / BuildingMesh.STRIDE
                    g.bytes = vertices.size * 4L
                    // A cell already standing keeps standing when its land is refined; a new one rises in.
                    if (g.version < 0) g.shownAt = now
                    g.version = version
                } else pending = true
            }
            if (g.vbo == 0 || g.count == 0) return false
            if (budgeted && drawnTriangles + g.count / 3 > maxTriangles) return false
            val arrival = ((now - g.shownAt).toFloat() / BuildingRules.RISE_MS).coerceIn(0f, 1f)
            if (arrival < 1f) pending = true
            GLES20.glUniform1f(u[3], rise * arrival * (2f - arrival))
            GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, g.vbo)
            val stride = BuildingMesh.STRIDE * 4
            GLES20.glVertexAttribPointer(0, 3, GLES20.GL_FLOAT, false, stride, 0)
            GLES20.glVertexAttribPointer(1, 1, GLES20.GL_FLOAT, false, stride, 12)
            GLES20.glVertexAttribPointer(2, 1, GLES20.GL_FLOAT, false, stride, 16)
            GLES20.glDrawArrays(GLES20.GL_TRIANGLES, 0, g.count)
            drawnTriangles += g.count / 3
            return true
        }
        // Faces are drawn from both sides (the data has some open ones); depth sorts them against the land.
        GLES20.glDisable(GLES20.GL_CULL_FACE)
        if (visibility > 0f) for (d in cells) if (one(d.cell, d.vertices, d.version, visibility, true)) drawnCells++
        if (extra.isNotEmpty()) {
            GLES20.glUniform3f(u[6], edgeX, edgeY, 1e9f)
            for (s in extra) one(s, s.vertices, s.version, 1f, false)
        }
        GLES20.glDisableVertexAttribArray(1); GLES20.glDisableVertexAttribArray(2)
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, 0)
        evict(gpuBudget)
        return pending
    }

    /** Lets go of GPU copies not drawn in this frame, oldest first, beyond [budget]. */
    private fun evict(budget: Long) {
        var bytes = gpu.values.sumOf { it.bytes }
        if (bytes <= budget) return
        for ((k, g) in gpu.entries.filter { it.value.lastUsed < frame }.sortedBy { it.value.lastUsed }) {
            if (bytes <= budget) break
            if (g.vbo != 0) GLES20.glDeleteBuffers(1, intArrayOf(g.vbo), 0)
            bytes -= g.bytes
            gpu.remove(k)
        }
    }

    /** On memory pressure: every GPU copy not drawn in the last frame. */
    fun trim() = evict(0)

    private fun upload(existing: Int, data: FloatArray): Int {
        val id = if (existing != 0) existing else IntArray(1).also { GLES20.glGenBuffers(1, it, 0) }[0]
        val fb = ByteBuffer.allocateDirect(data.size * 4).order(ByteOrder.nativeOrder()).asFloatBuffer()
        fb.put(data).position(0)
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, id)
        GLES20.glBufferData(GLES20.GL_ARRAY_BUFFER, data.size * 4, fb, GLES20.GL_STATIC_DRAW)
        return id
    }
}
