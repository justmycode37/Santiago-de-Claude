package app.omniroute.santiago.map

import android.opengl.GLES20
import android.os.SystemClock
import android.util.Log
import app.omniroute.santiago.terrain.AndroidShaderApi
import app.omniroute.santiago.terrain.BuildingCellData
import app.omniroute.santiago.terrain.BuildingRules
import app.omniroute.santiago.terrain.BuildingSource
import app.omniroute.santiago.terrain.CellBuildings
import app.omniroute.santiago.terrain.ProgramBuilder
import app.omniroute.santiago.terrain.ProgramResult
import app.omniroute.santiago.terrain.WorldFrame
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Job
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.atomic.AtomicInteger
import kotlin.coroutines.coroutineContext
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.min

private const val TAG = "CityBuildings"

// ---------- The detailed buildings' GL side (on CityBuildingsView's GL thread) ----------
// Every frame: the cells round the map's middle from BuildingSource (decoded off this thread), each cell's mesh
// (DetailedMesher, off this thread, kept for a lost context), uploaded a few hundred kB a frame, then drawn nearest
// first with depth, each rising as it comes and sinking towards the edge of what is loaded. Before them the route and
// the map's names go into a half-size mask, which makes a building's pixels over them see-through. The output is
// premultiplied colour on a cleared, transparent surface, composited over MapLibre's.

/** What the main thread hands the GL thread; every field is read once a frame. */
internal class CityShared {
    @Volatile var camera: CityCamera? = null
    @Volatile var enabled = false
    @Volatile var theme = BaseMap.DAY
    @Volatile var saver = false
    @Volatile var animate = true
    @Volatile var lowMemory = false
    @Volatile var paused = true
    @Volatile var route: List<DoubleArray> = emptyList()
    val routeVersion = AtomicInteger()
    @Volatile var labels: List<CityLabel> = emptyList()
    /** The lines (longitude, latitude pairs) whose names MapLibre placed along them: streets, rivers. With [labels]. */
    @Volatile var labelLines: List<DoubleArray> = emptyList()
    val labelsVersion = AtomicInteger()
    /** Active glass-station footprints and version: opaque buildings under them are left out. */
    @Volatile var glass = GlassSnapshot(0, GlassFootprints.EMPTY)
    val stationsVersion = AtomicInteger()
    /** Where the detailed buildings stand (for MapLibre's extrusions), set by the GL thread. */
    @Volatile var hole: CityHole? = null
}

/** The GPU's abilities that decide whether (and with which shaders) the buildings can be drawn. */
internal class CityGpuCaps(val es3: Boolean, val derivatives: Boolean, val highp: Boolean) {
    val supported get() = highp && (derivatives || es3)
    /** GLSL ES 3.00 only where the ES2 extension for derivatives is missing. */
    val useEs3 get() = !derivatives && es3
}

/**
 * Colours by map (the web app's LOOKS, retuned for the native map): walls, roofs, the tone the far ones fade into and
 * how much, and how strongly a roof's slope shows which way it faces ([roofLight]). The far tone is what MapLibre's
 * block extrusions ([BLOCK_DAY], [BLOCK_NIGHT], MapStyles) look like over the map, so the detailed city's edge meets
 * the blocks round it instead of fading into the ground first.
 */
internal class CityLook(val wall: FloatArray, val roof: FloatArray, val ground: FloatArray, val groundMix: Float, val roofLight: Float) {
    companion object {
        /** The block extrusions' colours (fill-extrusion-color) and opacity, chosen with the looks below. */
        const val BLOCK_DAY = "#d9d6d0"
        const val BLOCK_NIGHT = "#4b5468"
        const val BLOCK_OPACITY = 0.85
        val DAY = CityLook(floatArrayOf(0.925f, 0.918f, 0.905f), floatArrayOf(0.83f, 0.815f, 0.795f), floatArrayOf(0.89f, 0.882f, 0.865f), 0.6f, 0.8f)
        // (night: walls and roofs well off the dark ground, roofs a little under the walls' lit side, so the volumes
        // and the roofs' slopes read; the far tone is the night blocks' over the dark map)
        val NIGHT = CityLook(floatArrayOf(0.31f, 0.335f, 0.40f), floatArrayOf(0.27f, 0.29f, 0.345f), floatArrayOf(0.255f, 0.28f, 0.345f), 0.5f, 1.0f)
        /** Over the photo: a neutral pale grey that stands out of it; far ones fade out rather than to a colour. */
        val AERIAL = CityLook(floatArrayOf(0.88f, 0.87f, 0.85f), floatArrayOf(0.74f, 0.73f, 0.71f), floatArrayOf(0.5f, 0.5f, 0.5f), 0f, 0.8f)
        fun of(theme: BaseMap) = when (theme) { BaseMap.DAY -> DAY; BaseMap.NIGHT -> NIGHT; BaseMap.AERIAL -> AERIAL }
    }
}

/** The building shader's light on the CPU (BUILDING_FRAGMENT), for the tests: a face's factor by its unit normal. */
internal object CityLighting {
    private const val LX = -0.4472f; private const val LY = 0.5367f; private const val LZ = 0.7155f
    /** The colour factor of a face with normal ([nx], [ny], [nz]) seen head on, before height and distance. */
    fun factor(nx: Float, ny: Float, nz: Float, roofLight: Float): Float {
        val lit = max(nx * LX + ny * LY + nz * LZ, 0f)
        return if (nz > 0.5f) (1f + roofLight * (lit - LZ)).coerceIn(0.55f, 1.3f) else 0.74f + 0.34f * lit
    }
}

internal object CityShaders {
    const val BUILDING_VERTEX = """
uniform mat4 uMatrix;
uniform float uScale;
uniform float uLift;
uniform vec2 uCell;
attribute vec4 aPos;
varying vec3 vPos;
varying vec2 vGround;
void main() {
    vec3 p = vec3(aPos.xy, aPos.z * uLift);
    vPos = p * uScale;
    vGround = uCell + vPos.xy;
    gl_Position = uMatrix * vec4(p, 1.0);
}
"""
    /** buildings.ts LIT and FS: the face's own normal from screen derivatives, lit from the north-west, above. */
    const val BUILDING_FRAGMENT = """
precision highp float;
uniform vec3 uEye;
uniform vec3 uWall;
uniform vec3 uRoof;
uniform vec3 uGround;
uniform float uGroundMix;
uniform float uRadius;
uniform float uOpacity;
uniform sampler2D uMask;
uniform vec2 uInvScreen;
uniform vec2 uSee;
uniform float uRoofLight;
varying vec3 vPos;
varying vec2 vGround;
const vec3 LIGHT = vec3(-0.4472, 0.5367, 0.7155);
void main() {
    vec3 d = cross(dFdx(vPos), dFdy(vPos));
    float l = length(d);
    vec3 n = l > 1e-10 ? d / l : vec3(0.0, 0.0, 1.0);
    vec3 toEye = uEye - vPos;
    if (dot(n, toEye) < 0.0) n = -n;
    float lit = max(dot(n, LIGHT), 0.0);
    // (a roof by where its slope faces: a flat one as before, one towards the light brighter, one away darker)
    vec3 c = n.z > 0.5 ? uRoof * clamp(1.0 + uRoofLight * (lit - LIGHT.z), 0.55, 1.3) : uWall * (0.74 + 0.34 * lit);
    c *= mix(0.84, 1.0, smoothstep(0.0, 7.0, vPos.z));
    // (faces seen edge on a little darker: the corners and eaves of a block stand apart from each other)
    c *= mix(0.86, 1.0, smoothstep(0.0, 0.35, abs(dot(n, normalize(toEye)))));
    float far = length(vGround) / uRadius;
    c = mix(c, uGround, uGroundMix * smoothstep(0.5, 1.0, far));
    vec2 m = texture2D(uMask, gl_FragCoord.xy * uInvScreen).rg;
    float a = uOpacity * (1.0 - smoothstep(1.0, 1.18, far)) * (1.0 - max(m.r * uSee.x, m.g * uSee.y));
    gl_FragColor = vec4(c * a, a);
}
"""
    /** The route (and named streets) as bands of constant screen width (buildings.ts MASK_VS), one quad a segment. */
    const val ROUTE_VERTEX = """
uniform mat4 uMatrix;
uniform vec2 uHalf;
uniform float uWidth;
uniform float uNear;
attribute vec4 aSeg;
attribute vec2 aCorner;
varying float vAcross;
void main() {
    vAcross = aCorner.y;
    vec4 ca = uMatrix * vec4(aSeg.xy, 0.0, 1.0);
    vec4 cb = uMatrix * vec4(aSeg.zw, 0.0, 1.0);
    if (ca.w < uNear && cb.w < uNear) { gl_Position = vec4(2.0, 2.0, 2.0, 1.0); return; }
    if (ca.w < uNear) ca = mix(ca, cb, (uNear - ca.w) / (cb.w - ca.w));
    if (cb.w < uNear) cb = mix(cb, ca, (uNear - cb.w) / (ca.w - cb.w));
    vec2 sa = ca.xy / ca.w * uHalf;
    vec2 sb = cb.xy / cb.w * uHalf;
    vec2 d = sb - sa;
    vec2 dir = length(d) > 1e-4 ? normalize(d) : vec2(1.0, 0.0);
    vec2 across = vec2(-dir.y, dir.x);
    bool atA = aCorner.x < 0.5;
    vec4 c = atA ? ca : cb;
    vec2 off = across * aCorner.y * uWidth * 0.5 + dir * (atA ? -1.0 : 1.0) * uWidth * 0.5;
    gl_Position = vec4(c.xy + off / uHalf * c.w, 0.0, c.w);
}
"""
    /** Into the route's channel (red) or the names' (green), by uChannel. */
    const val ROUTE_FRAGMENT = """
precision mediump float;
uniform vec2 uChannel;
varying float vAcross;
void main() {
    float v = 1.0 - smoothstep(0.6, 1.0, abs(vAcross));
    gl_FragColor = vec4(v * uChannel.x, v * uChannel.y, 0.0, 0.0);
}
"""
    /** A name's soft box, screen-aligned round its anchor on the ground. */
    const val LABEL_VERTEX = """
uniform mat4 uMatrix;
uniform vec2 uPx;
uniform float uNear;
attribute vec2 aAnchor;
attribute vec4 aBox;
varying vec2 vUv;
void main() {
    vUv = aBox.zw;
    vec4 c = uMatrix * vec4(aAnchor, 0.0, 1.0);
    if (c.w < uNear) { gl_Position = vec4(2.0, 2.0, 2.0, 1.0); return; }
    gl_Position = vec4(c.xy + aBox.xy * uPx * c.w, 0.0, c.w);
}
"""
    const val LABEL_FRAGMENT = """
precision mediump float;
varying vec2 vUv;
void main() {
    float e = length(max(abs(vUv) - 0.55, 0.0)) / 0.45;
    gl_FragColor = vec4(0.0, 1.0 - smoothstep(0.55, 1.0, e), 0.0, 0.0);
}
"""

    fun vertex(source: String, es3: Boolean) =
        if (!es3) source else "#version 300 es\n" + source.replace("attribute ", "in ").replace("varying ", "out ")

    fun fragment(source: String, es3: Boolean, derivatives: Boolean): String {
        if (!es3) return (if (derivatives) "#extension GL_OES_standard_derivatives : enable\n" else "") + source
        return "#version 300 es\n" + source.replace("varying ", "in ").replace("texture2D(", "texture(")
            .replace("gl_FragColor", "fragColor").replaceFirst("void main()", "out vec4 fragColor;\nvoid main()")
    }
}

/** One cell's buffers on the GPU, uploaded a part at a time. */
private class GpuCell(val mesh: DetailedCellMesh) {
    val vbo = IntArray(mesh.parts.size)
    val ibo = IntArray(mesh.parts.size)
    var uploaded = 0
    var lastFrame = 0L
    val done get() = uploaded == mesh.parts.size
}

/**
 * Off-thread cell-mesh cache for [CityBuildingsRenderer], free of GL calls so job cancellation,
 * removed-glass restoration, live toggles and memory caps are directly unit-testable on the JVM.
 */
internal class CityMeshCache(
    private val frame: WorldFrame,
    private val buildScope: CoroutineScope,
    private val requestRender: () -> Unit,
    private val onOutOfMemory: (String) -> Unit = { key -> Log.w(TAG, "Cell $key ran out of memory building its mesh") },
    private val buildMesh: (
        key: String,
        originLon: Double,
        originLat: Double,
        buildings: CellBuildings,
        frame: WorldFrame,
        footprints: GlassFootprints,
        check: () -> Unit,
    ) -> DetailedCellMesh? = { key, lon, lat, b, f, fp, check ->
        DetailedMesher.build(key, lon, lat, b, f, fp, check)
    },
) {
    private class Entry(val data: BuildingCellData) {
        @Volatile var mesh: DetailedCellMesh? = null
        var ready = false
        var readyVersion = -1
        var hadHidden = false
        var job: Job? = null
        var buildingVersion = -1
        var buildingTouched = false
        var lastFrame = 0L
    }

    private val lock = Any()
    private val entries = HashMap<String, Entry>()
    private var replacedMesh = false

    val cachedCount: Int get() = synchronized(lock) { entries.size }
    val activeJobCount: Int get() = synchronized(lock) { entries.values.count { it.job?.isActive == true } }
    val cachedMeshBytes: Long get() = synchronized(lock) { entries.values.sumOf { it.mesh?.bytes ?: 0L } }

    operator fun get(key: String): DetailedCellMesh? = synchronized(lock) { entries[key]?.mesh }

    /** True when a cell finished building with all of its swissBUILDINGS3D geometry hidden under glass. */
    fun isHiddenOnly(key: String): Boolean = synchronized(lock) {
        val e = entries[key]
        e != null && e.ready && e.mesh == null && e.hadHidden
    }

    fun collectLive(out: MutableSet<DetailedCellMesh>) {
        synchronized(lock) {
            for (e in entries.values) e.mesh?.let(out::add)
        }
    }

    /**
     * Schedules or cancels mesh builds for [cells] at [glass], cancelling jobs for cells no longer
     * wanted or whose glass state became obsolete (including when glass is removed), and bounding
     * cached off-screen meshes by count and heap bytes. Returns true if any live mesh was replaced
     * or evicted so the caller can release orphan GPU buffers immediately.
     */
    fun update(
        cells: List<BuildingCellData>,
        glass: GlassSnapshot,
        low: Boolean,
        frameNo: Long,
        onEvict: (String) -> Unit = {},
    ): Boolean {
        val toStart = ArrayList<Job>(4)
        val evicted = ArrayList<String>(4)
        synchronized(lock) {
            val hasGlass = !glass.footprints.isEmpty
            for (d in cells) {
                val key = d.cell.key
                var e = entries[key]
                if (e == null || e.data !== d) {
                    e?.job?.cancel()
                    if (e?.mesh != null) replacedMesh = true
                    e = Entry(d)
                    entries[key] = e
                }
                e.lastFrame = frameNo
                val touchesNow = hasGlass && glass.footprints.touches(d.cell)
                val active = e.job?.isActive == true
                if (active) {
                    if (e.buildingVersion != glass.version && (e.buildingTouched || touchesNow || e.hadHidden)) {
                        e.job?.cancel()
                        e.job = null
                        toStart.add(prepareJobLocked(e, glass, touchesNow))
                    }
                    continue
                }
                e.job = null
                if (!e.ready) {
                    toStart.add(prepareJobLocked(e, glass, touchesNow))
                } else if (e.readyVersion != glass.version) {
                    if (e.hadHidden || touchesNow) {
                        toStart.add(prepareJobLocked(e, glass, touchesNow))
                    } else {
                        e.readyVersion = glass.version
                    }
                }
            }

            // Cancel in-flight jobs for cells the camera panned away from so worker slots serve the live view.
            var unusedCount = 0
            var unusedBytes = 0L
            for (e in entries.values) {
                if (e.lastFrame < frameNo) {
                    if (e.job != null) {
                        e.job?.cancel()
                        e.job = null
                    }
                    unusedCount++
                    unusedBytes += e.mesh?.bytes ?: 0L
                }
            }

            val maxEntries = if (low) MAX_CELLS_LOW else MAX_CELLS
            val maxUnusedBytes = if (low) MAX_UNUSED_BYTES_LOW else MAX_UNUSED_BYTES
            if (entries.size > maxEntries || unusedBytes > maxUnusedBytes ||
                (unusedCount > 0 && (low || frameNo % 120L == 0L))
            ) {
                val unused = ArrayList<Map.Entry<String, Entry>>(unusedCount)
                for (kv in entries.entries) {
                    if (kv.value.lastFrame < frameNo) unused.add(kv)
                }
                unused.sortBy { it.value.lastFrame }
                val staleAge = if (low) 2L else 600L
                for (kv in unused) {
                    val age = frameNo - kv.value.lastFrame
                    val overCap = entries.size > maxEntries || unusedBytes > maxUnusedBytes
                    if (!overCap && age <= ANCIENT_FRAMES && !(low && age > staleAge)) break
                    val removed = entries.remove(kv.key) ?: continue
                    removed.job?.cancel()
                    removed.job = null
                    val b = removed.mesh?.bytes ?: 0L
                    unusedBytes -= b
                    if (removed.mesh != null) replacedMesh = true
                    evicted.add(kv.key)
                }
            }

        }
        for (k in evicted) onEvict(k)
        for (job in toStart) job.start()
        // A cache hit or a small mesh can finish before start() returns. Include
        // that replacement in this frame's cleanup. Later commits request a frame.
        return synchronized(lock) { replacedMesh.also { replacedMesh = false } }
    }

    private fun prepareJobLocked(e: Entry, glass: GlassSnapshot, touchesNow: Boolean): Job {
        val d = e.data
        val c = d.cell
        val fp = if (touchesNow) glass.footprints else GlassFootprints.EMPTY
        var selfRef: Job? = null
        val job = buildScope.launch(start = CoroutineStart.LAZY) {
            val ctx = coroutineContext
            val built = try {
                buildMesh(
                    c.key,
                    (c.west + c.east) * 0.5,
                    (c.south + c.north) * 0.5,
                    d.buildings,
                    frame,
                    fp,
                ) { ctx.ensureActive() }
            } catch (_: OutOfMemoryError) {
                onOutOfMemory(c.key)
                ctx.ensureActive()
                null
            }
            ctx.ensureActive()
            val committed: Boolean
            synchronized(lock) {
                if (entries[c.key] === e && e.job === selfRef) {
                    val prev = e.mesh
                    e.mesh = built
                    e.ready = true
                    e.readyVersion = glass.version
                    e.hadHidden = if (built != null) {
                        built.hiddenPieces > 0
                    } else {
                        touchesNow && d.buildings.triangleCount > 0
                    }
                    e.job = null
                    if (prev != null && prev !== built) replacedMesh = true
                    committed = true
                } else {
                    committed = false
                }
            }
            if (committed) requestRender()
        }
        selfRef = job
        e.job = job
        e.buildingVersion = glass.version
        e.buildingTouched = touchesNow
        return job
    }

    /** When 3D buildings turn off or the camera goes flat: cancels active builds immediately. */
    fun idle(low: Boolean = false, onEvict: (String) -> Unit = {}) {
        val evicted = ArrayList<String>()
        synchronized(lock) {
            for (e in entries.values) {
                if (e.job != null) {
                    e.job?.cancel()
                    e.job = null
                }
            }
            if (low && entries.isNotEmpty()) {
                for ((k, e) in entries) {
                    if (e.mesh != null) replacedMesh = true
                    evicted.add(k)
                }
                entries.clear()
            }
        }
        for (k in evicted) onEvict(k)
    }

    /** On memory pressure: drops every cell not drawn in [frameNo]. */
    fun trim(frameNo: Long, onEvict: (String) -> Unit = {}) {
        val evicted = ArrayList<String>()
        synchronized(lock) {
            val it = entries.entries.iterator()
            while (it.hasNext()) {
                val (k, e) = it.next()
                if (e.lastFrame >= frameNo) continue
                e.job?.cancel()
                e.job = null
                if (e.mesh != null) replacedMesh = true
                it.remove()
                evicted.add(k)
            }
        }
        for (k in evicted) onEvict(k)
    }

    fun release() {
        synchronized(lock) {
            for (e in entries.values) {
                e.job?.cancel()
                e.job = null
            }
            entries.clear()
            replacedMesh = false
        }
    }

    companion object {
        const val MAX_CELLS_LOW = 24
        const val MAX_CELLS = 96
        const val MAX_UNUSED_BYTES_LOW = 6L shl 20
        const val MAX_UNUSED_BYTES = 24L shl 20
        private const val ANCIENT_FRAMES = 3600L
    }
}

internal class CityBuildingsRenderer(
    private val shared: CityShared,
    private val source: () -> BuildingSource,
    private val frame: WorldFrame,
    /** Where meshes are built (a small share of Dispatchers.Default). */
    private val buildScope: CoroutineScope,
    private val requestRender: () -> Unit,
    /** Told on the GL thread when [CityShared.hole] changed. */
    private val onHole: () -> Unit,
) {
    private var caps: CityGpuCaps? = null
    private var building = 0
    private var route = 0
    private var label = 0
    private var ub = IntArray(0)
    private var ur = IntArray(0)
    private var ul = IntArray(0)
    private var failed = false
    private val gpu = HashMap<DetailedCellMesh, GpuCell>()
    private val meshCache = CityMeshCache(frame, buildScope, requestRender)
    private val shownAt = HashMap<String, Long>()
    private var frameNo = 0L
    private var loading = false
    private var transfer: ByteBuffer = ByteBuffer.allocateDirect(1 shl 16).order(ByteOrder.nativeOrder())
    private val m = FloatArray(16)
    private val range = DoubleArray(2)
    private val v2 = DoubleArray(3)
    // The mask: a half-size texture, the route's and the names' quads round a shared origin.
    private var maskFbo = 0
    private var maskTex = 0
    private var maskW = 0
    private var maskH = 0
    private var maskBroken = false
    private var maskOrigin: CityOrigin? = null
    private var maskReach = 0.0
    private var routeVersion = -1
    private var labelsVersion = -1
    private var routeVbo = 0
    private var routeIbo = 0
    private var routeQuads = 0
    private var labelVbo = 0
    private var labelIbo = 0
    private var labelQuads = 0
    private var lineVbo = 0
    private var lineIbo = 0
    private var lineQuads = 0
    private var holeKey = 0L
    var drawnCells = 0
        private set
    var drawnTriangles = 0
        private set

    /** A new context (after a loss too): builds the programs. False when this GPU cannot draw the buildings. */
    fun init(caps: CityGpuCaps): Boolean {
        contextLost()
        this.caps = caps
        if (!caps.supported) { failed = true; return false }
        val es3 = caps.useEs3
        fun build(vs: String, fs: String, attrs: List<String>): Int =
            when (val r = ProgramBuilder.build(AndroidShaderApi, CityShaders.vertex(vs, es3),
                CityShaders.fragment(fs, es3, caps.derivatives), attrs)) {
                is ProgramResult.Ok -> r.program
                is ProgramResult.Error -> { Log.w(TAG, "Shader ${r.stage}: ${r.log}"); 0 }
            }
        building = build(CityShaders.BUILDING_VERTEX, CityShaders.BUILDING_FRAGMENT, listOf("aPos"))
        if (building == 0) { failed = true; return false }
        route = build(CityShaders.ROUTE_VERTEX, CityShaders.ROUTE_FRAGMENT, listOf("aSeg", "aCorner"))
        label = build(CityShaders.LABEL_VERTEX, CityShaders.LABEL_FRAGMENT, listOf("aAnchor", "aBox"))
        if (route == 0 || label == 0) maskBroken = true
        fun loc(p: Int, names: List<String>) = IntArray(names.size) { GLES20.glGetUniformLocation(p, names[it]) }
        ub = loc(building, listOf("uMatrix", "uScale", "uLift", "uCell", "uEye", "uWall", "uRoof", "uGround",
            "uGroundMix", "uRadius", "uOpacity", "uMask", "uInvScreen", "uSee", "uRoofLight"))
        if (route != 0) ur = loc(route, listOf("uMatrix", "uHalf", "uWidth", "uNear", "uChannel"))
        if (label != 0) ul = loc(label, listOf("uMatrix", "uPx", "uNear"))
        failed = false
        return true
    }

    /** Every GL handle is gone with the context; meshes and decoded cells stay, and are uploaded again. */
    fun contextLost() {
        gpu.clear()
        building = 0; route = 0; label = 0
        maskFbo = 0; maskTex = 0; maskW = 0; maskH = 0
        routeVbo = 0; routeIbo = 0; routeQuads = 0; labelVbo = 0; labelIbo = 0; labelQuads = 0
        lineVbo = 0; lineIbo = 0; lineQuads = 0
        routeVersion = -1; labelsVersion = -1; maskOrigin = null
        maskBroken = false
    }

    /**
     * One frame into the current surface ([width] × [height] px). Returns null when nothing was drawn (the surface
     * was cleared), else whether another frame is wanted (cells rising or still uploading or building).
     */
    fun render(width: Int, height: Int, now: Long = SystemClock.uptimeMillis()): Boolean? {
        frameNo++
        drawnCells = 0; drawnTriangles = 0
        val camera = shared.camera
        val visibility = if (camera != null && shared.enabled && !failed && building != 0) {
            DetailedRules.visibility(camera.zoom, camera.tilt)
        } else 0f
        if (camera == null || visibility <= 0f || camera.width <= 0 || camera.height <= 0) {
            if (loading) { source().idle(); loading = false }
            meshCache.idle(shared.lowMemory) { shownAt.remove(it) }
            releaseOrphans()
            publishHole(emptyList(), visibility)
            clear(width, height)
            return null
        }
        val low = shared.lowMemory
        val saver = shared.saver || low
        val radius = DetailedRules.radius(camera.zoom, saver)
        loading = true
        // The whole radius, moving or not: BuildingSource keeps only what is wanted, so a smaller one while moving (as
        // the web fetches) would drop the outer cells already here, and the extrusions under them stay hidden.
        val cells = source().want(camera.longitude, camera.latitude, radius, saver)
        val view = DetailedView(camera)
        // (a mesh being built asks for its frame when done: no frames on the vsync meanwhile)
        var more = false
        val replaced = meshCache.update(cells, shared.glass, low, frameNo) { shownAt.remove(it) }
        // Which cells this frame draws: uploaded, on the screen, the nearest first, within the triangle budget.
        val animate = shared.animate
        var uploadBudget = if (low) 256 shl 10 else 640 shl 10
        val maxTriangles = BuildingRules.maxTriangles(low)
        val drawn = ArrayList<GpuCell>(cells.size)
        val lifts = ArrayList<Float>(cells.size)
        val fades = ArrayList<Float>(cells.size)
        val settled = ArrayList<BuildingCellData>(cells.size)
        var nearest = Double.POSITIVE_INFINITY
        var farthest = 0.0
        for (d in cells) {
            val key = d.cell.key
            val mesh = meshCache[key]
            if (mesh == null) {
                if (meshCache.isHiddenOnly(key)) {
                    val sink = DetailedRules.sink(CityHole.boxDistance(d.cell, camera.longitude, camera.latitude), radius)
                    if (sink > 0.5) settled.add(d)
                }
                continue
            }
            var g = gpu[mesh]
            if (g == null) { g = GpuCell(mesh); gpu[mesh] = g }
            g.lastFrame = frameNo
            // (a part a frame at least: the budget is spent once it goes below zero)
            while (!g.done && uploadBudget > 0) {
                if (!upload(g)) break
                uploadBudget -= g.mesh.parts[g.uploaded - 1].bytes.toInt()
            }
            if (!g.done) { more = true; continue }
            val since = now - shownAt.getOrPut(key) { now }
            val sink = DetailedRules.sink(CityHole.boxDistance(d.cell, camera.longitude, camera.latitude), radius)
            if (sink < 0.01) continue
            val rise = DetailedRules.rise(since, animate)
            if (rise < 1.0) more = true
            val lift = (visibility * sink * rise).toFloat()
            if (lift < 0.005f) continue
            if (!view.box(mesh.originLon, mesh.originLat, mesh.minX, mesh.minY, mesh.maxX, mesh.maxY, mesh.top * lift, range)) continue
            if (drawnTriangles + mesh.triangles > maxTriangles) break
            drawnTriangles += mesh.triangles
            nearest = min(nearest, range[0]); farthest = max(farthest, range[1])
            drawn.add(g); lifts.add(lift); fades.add(DetailedRules.arrival(rise))
            if (rise >= 1.0 && sink > 0.5) settled.add(d)
        }
        evictGpu(BuildingRules.gpuBudget(low))
        if (replaced || frameNo % 60L == 0L) releaseOrphans()
        publishHole(settled.map { it.cell }.let { list -> if (visibility >= 0.5f) list else emptyList() }, visibility)
        if (drawn.isEmpty()) { clear(width, height); return if (more) true else null }
        val nearPx = max(view.near, nearest * 0.9)
        val farPx = max(farthest * 1.02 + 1.0, nearPx * 1.5)
        // The mask first: switching framebuffers after the screen's was touched costs a tiled GPU a copy of it.
        val masked = drawMask(view, camera, radius, width, height)
        clear(width, height)
        drawBuildings(view, camera, drawn, lifts, fades, nearPx, farPx, radius, visibility, masked, width, height)
        drawnCells = drawn.size
        return more
    }

    private fun clear(width: Int, height: Int) {
        GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, 0)
        GLES20.glViewport(0, 0, width, height)
        GLES20.glClearColor(0f, 0f, 0f, 0f)
        GLES20.glDepthMask(true)
        GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT or GLES20.GL_DEPTH_BUFFER_BIT)
    }

    /** One more part of [g] onto the GPU; false when GL could not make a buffer (tried again next frame). */
    private fun upload(g: GpuCell): Boolean {
        val part = g.mesh.parts[g.uploaded]
        val ids = IntArray(2)
        GLES20.glGenBuffers(2, ids, 0)
        if (ids[0] == 0 || ids[1] == 0) { GLES20.glDeleteBuffers(2, ids, 0); return false }
        val vb = bytes(part.positions.size * 2)
        vb.asShortBuffer().put(part.positions)
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, ids[0])
        GLES20.glBufferData(GLES20.GL_ARRAY_BUFFER, part.positions.size * 2, vb, GLES20.GL_STATIC_DRAW)
        val ib = bytes(part.indices.size * 2)
        ib.asShortBuffer().put(part.indices)
        GLES20.glBindBuffer(GLES20.GL_ELEMENT_ARRAY_BUFFER, ids[1])
        GLES20.glBufferData(GLES20.GL_ELEMENT_ARRAY_BUFFER, part.indices.size * 2, ib, GLES20.GL_STATIC_DRAW)
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, 0)
        GLES20.glBindBuffer(GLES20.GL_ELEMENT_ARRAY_BUFFER, 0)
        g.vbo[g.uploaded] = ids[0]
        g.ibo[g.uploaded] = ids[1]
        g.uploaded++
        return true
    }

    private fun bytes(n: Int): ByteBuffer {
        if (transfer.capacity() < n) transfer = ByteBuffer.allocateDirect(Integer.highestOneBit(n - 1) shl 1).order(ByteOrder.nativeOrder())
        transfer.clear()
        transfer.limit(n)
        return transfer
    }

    private fun release(g: GpuCell) {
        for (i in 0 until g.uploaded) GLES20.glDeleteBuffers(2, intArrayOf(g.vbo[i], g.ibo[i]), 0)
        g.uploaded = 0
    }

    /** GPU copies not drawn this frame, the least lately drawn first, beyond [budget] bytes. */
    private fun evictGpu(budget: Long) {
        var total = 0L
        for (g in gpu.values) total += uploadedBytes(g)
        if (total <= budget) return
        for (g in gpu.values.filter { it.lastFrame < frameNo }.sortedBy { it.lastFrame }) {
            if (total <= budget) break
            total -= uploadedBytes(g)
            release(g)
            gpu.remove(g.mesh)
        }
    }

    /** GPU copies of meshes no cell holds any more (built again for a glass station, or let go): freed at once. */
    private fun releaseOrphans() {
        if (gpu.isEmpty()) return
        val live = HashSet<DetailedCellMesh>(meshCache.cachedCount * 2 + 4)
        meshCache.collectLive(live)
        val it = gpu.entries.iterator()
        while (it.hasNext()) {
            val g = it.next().value
            if (g.mesh in live || g.lastFrame == frameNo) continue
            release(g)
            it.remove()
        }
    }

    private fun uploadedBytes(g: GpuCell): Long {
        var b = 0L
        for (i in 0 until g.uploaded) b += g.mesh.parts[i].bytes
        return b
    }

    /** On memory pressure: every GPU copy and mesh not drawn in the last frame. */
    fun trim() {
        evictGpu(0)
        meshCache.trim(frameNo) { shownAt.remove(it) }
        releaseOrphans()
        // (the staging buffer back to its first size)
        if (transfer.capacity() > 1 shl 16) transfer = ByteBuffer.allocateDirect(1 shl 16).order(ByteOrder.nativeOrder())
    }

    /** The GL thread ends: frees what the context holds (if it is still current) and stops the mesh builds. */
    fun release() {
        for (g in gpu.values) release(g)
        gpu.clear()
        meshCache.release()
        shownAt.clear()
        if (maskFbo != 0) GLES20.glDeleteFramebuffers(1, intArrayOf(maskFbo), 0)
        if (maskTex != 0) GLES20.glDeleteTextures(1, intArrayOf(maskTex), 0)
        for (b in intArrayOf(routeVbo, routeIbo, labelVbo, labelIbo, lineVbo, lineIbo)) if (b != 0) GLES20.glDeleteBuffers(1, intArrayOf(b), 0)
        for (p in intArrayOf(building, route, label)) if (p != 0) GLES20.glDeleteProgram(p)
        contextLost()
    }

    private fun publishHole(cells: List<app.omniroute.santiago.terrain.BuildingCell>, visibility: Float) {
        var key = if (visibility <= 0f) 0L else 1L
        for (c in cells) key = key * 1_000_003L + c.key.hashCode()
        if (key == holeKey) return
        holeKey = key
        val hole = if (visibility <= 0f) null else CityHole.of(cells)
        if (hole != shared.hole) { shared.hole = hole; onHole() }
    }

    // ---- the mask ----

    /** The route and the names into the mask; whether the buildings should read it this frame. */
    private fun drawMask(view: DetailedView, camera: CityCamera, radius: Double, width: Int, height: Int): Boolean {
        if (maskBroken) return false
        val lines = shared.route
        val labels = shared.labels
        val named = shared.labelLines
        if (lines.isEmpty() && labels.isEmpty() && named.isEmpty()) return false
        val reach = radius * 1.45
        var origin = maskOrigin
        val rv = shared.routeVersion.get()
        val lv = shared.labelsVersion.get()
        val moved = origin == null || reach > maskReach * 1.1 ||
            cityDistance(origin.longitude, origin.latitude, camera.longitude, camera.latitude) > maskReach / 3
        if (moved) { origin = CityOrigin(camera.longitude, camera.latitude); maskOrigin = origin; maskReach = reach }
        if (moved || rv != routeVersion) {
            routeVersion = rv
            val segs = CityRoute.segments(lines, origin, reach)
            routeQuads = min(segs.size / 4, 16_383)
            if (routeQuads > 0) {
                if (routeVbo == 0) routeVbo = genBuffer()
                if (routeIbo == 0) routeIbo = genBuffer()
                uploadFloats(routeVbo, CityMaskMesh.route(segs.copyOf(routeQuads * 4)))
                uploadShorts(routeIbo, CityMaskMesh.indices(routeQuads))
            }
        }
        if (moved || lv != labelsVersion) {
            labelsVersion = lv
            labelQuads = min(labels.size, 16_383)
            if (labelQuads > 0) {
                if (labelVbo == 0) labelVbo = genBuffer()
                if (labelIbo == 0) labelIbo = genBuffer()
                uploadFloats(labelVbo, CityMaskMesh.labels(labels.subList(0, labelQuads), origin))
                uploadShorts(labelIbo, CityMaskMesh.indices(labelQuads))
            }
            val segs = CityRoute.segments(named, origin, reach, max = MAX_NAMED_SEGMENTS)
            lineQuads = segs.size / 4
            if (lineQuads > 0) {
                if (lineVbo == 0) lineVbo = genBuffer()
                if (lineIbo == 0) lineIbo = genBuffer()
                uploadFloats(lineVbo, CityMaskMesh.route(segs))
                uploadShorts(lineIbo, CityMaskMesh.indices(lineQuads))
            }
        }
        if (routeQuads == 0 && labelQuads == 0 && lineQuads == 0) return false
        if (!maskTarget(width, height)) return false
        val o = origin
        GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, maskFbo)
        GLES20.glViewport(0, 0, maskW, maskH)
        GLES20.glDisable(GLES20.GL_DEPTH_TEST)
        GLES20.glDisable(GLES20.GL_CULL_FACE)
        GLES20.glClearColor(0f, 0f, 0f, 0f)
        GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT)
        GLES20.glEnable(GLES20.GL_BLEND)
        GLES20.glBlendFunc(GLES20.GL_ONE, GLES20.GL_ONE)
        view.matrix(o.longitude, o.latitude, 1.0, view.near, view.near * 4000, m)
        val density = camera.ratio.toFloat()
        fun band(vbo: Int, ibo: Int, quads: Int, widthDp: Float, red: Float, green: Float) {
            GLES20.glUseProgram(route)
            GLES20.glUniformMatrix4fv(ur[0], 1, false, m, 0)
            GLES20.glUniform2f(ur[1], maskW / 2f, maskH / 2f)
            GLES20.glUniform1f(ur[2], widthDp * density / 2f)
            GLES20.glUniform1f(ur[3], view.near.toFloat())
            GLES20.glUniform2f(ur[4], red, green)
            GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, vbo)
            GLES20.glEnableVertexAttribArray(0); GLES20.glEnableVertexAttribArray(1)
            GLES20.glVertexAttribPointer(0, 4, GLES20.GL_FLOAT, false, CityMaskMesh.ROUTE_STRIDE * 4, 0)
            GLES20.glVertexAttribPointer(1, 2, GLES20.GL_FLOAT, false, CityMaskMesh.ROUTE_STRIDE * 4, 16)
            GLES20.glBindBuffer(GLES20.GL_ELEMENT_ARRAY_BUFFER, ibo)
            GLES20.glDrawElements(GLES20.GL_TRIANGLES, quads * 6, GLES20.GL_UNSIGNED_SHORT, 0)
        }
        if (routeQuads > 0) band(routeVbo, routeIbo, routeQuads, ROUTE_BAND_DP, 1f, 0f)
        // (a street's name runs somewhere along it: a narrow, fainter band along the named stretch on the screen)
        if (lineQuads > 0) band(lineVbo, lineIbo, lineQuads, NAME_BAND_DP, 0f, NAME_LINE_SEE)
        if (labelQuads > 0) {
            GLES20.glUseProgram(label)
            GLES20.glUniformMatrix4fv(ul[0], 1, false, m, 0)
            GLES20.glUniform2f(ul[1], 2f / camera.width, -2f / camera.height)
            GLES20.glUniform1f(ul[2], view.near.toFloat())
            GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, labelVbo)
            GLES20.glEnableVertexAttribArray(0); GLES20.glEnableVertexAttribArray(1)
            GLES20.glVertexAttribPointer(0, 2, GLES20.GL_FLOAT, false, CityMaskMesh.LABEL_STRIDE * 4, 0)
            GLES20.glVertexAttribPointer(1, 4, GLES20.GL_FLOAT, false, CityMaskMesh.LABEL_STRIDE * 4, 8)
            GLES20.glBindBuffer(GLES20.GL_ELEMENT_ARRAY_BUFFER, labelIbo)
            GLES20.glDrawElements(GLES20.GL_TRIANGLES, labelQuads * 6, GLES20.GL_UNSIGNED_SHORT, 0)
        }
        GLES20.glDisableVertexAttribArray(1)
        GLES20.glDisable(GLES20.GL_BLEND)
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, 0)
        GLES20.glBindBuffer(GLES20.GL_ELEMENT_ARRAY_BUFFER, 0)
        GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, 0)
        GLES20.glViewport(0, 0, width, height)
        return true
    }

    private fun maskTarget(width: Int, height: Int): Boolean {
        val w = ceil(width / 2.0).toInt().coerceAtLeast(1)
        val h = ceil(height / 2.0).toInt().coerceAtLeast(1)
        if (maskFbo != 0 && w == maskW && h == maskH) return true
        if (maskFbo != 0) GLES20.glDeleteFramebuffers(1, intArrayOf(maskFbo), 0)
        if (maskTex != 0) GLES20.glDeleteTextures(1, intArrayOf(maskTex), 0)
        val ids = IntArray(1)
        GLES20.glGenTextures(1, ids, 0); maskTex = ids[0]
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, maskTex)
        GLES20.glTexImage2D(GLES20.GL_TEXTURE_2D, 0, GLES20.GL_RGBA, w, h, 0, GLES20.GL_RGBA, GLES20.GL_UNSIGNED_BYTE, null)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE)
        GLES20.glGenFramebuffers(1, ids, 0); maskFbo = ids[0]
        GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, maskFbo)
        GLES20.glFramebufferTexture2D(GLES20.GL_FRAMEBUFFER, GLES20.GL_COLOR_ATTACHMENT0, GLES20.GL_TEXTURE_2D, maskTex, 0)
        val ok = GLES20.glCheckFramebufferStatus(GLES20.GL_FRAMEBUFFER) == GLES20.GL_FRAMEBUFFER_COMPLETE
        GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, 0)
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, 0)
        if (!ok) {
            Log.w(TAG, "Mask framebuffer incomplete: buildings drawn without see-through")
            GLES20.glDeleteFramebuffers(1, intArrayOf(maskFbo), 0); GLES20.glDeleteTextures(1, intArrayOf(maskTex), 0)
            maskFbo = 0; maskTex = 0; maskBroken = true
            return false
        }
        maskW = w; maskH = h
        return true
    }

    private fun genBuffer(): Int = IntArray(1).also { GLES20.glGenBuffers(1, it, 0) }[0]

    private fun uploadFloats(buffer: Int, data: FloatArray) {
        val b = bytes(data.size * 4)
        b.asFloatBuffer().put(data)
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, buffer)
        GLES20.glBufferData(GLES20.GL_ARRAY_BUFFER, data.size * 4, b, GLES20.GL_DYNAMIC_DRAW)
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, 0)
    }

    private fun uploadShorts(buffer: Int, data: ShortArray) {
        val b = bytes(data.size * 2)
        b.asShortBuffer().put(data)
        GLES20.glBindBuffer(GLES20.GL_ELEMENT_ARRAY_BUFFER, buffer)
        GLES20.glBufferData(GLES20.GL_ELEMENT_ARRAY_BUFFER, data.size * 2, b, GLES20.GL_DYNAMIC_DRAW)
        GLES20.glBindBuffer(GLES20.GL_ELEMENT_ARRAY_BUFFER, 0)
    }

    // ---- the buildings ----

    private fun drawBuildings(
        view: DetailedView, camera: CityCamera, drawn: List<GpuCell>, lifts: List<Float>, fades: List<Float>,
        nearPx: Double, farPx: Double,
        radius: Double, visibility: Float, masked: Boolean, width: Int, height: Int,
    ) {
        val look = CityLook.of(shared.theme)
        GLES20.glEnable(GLES20.GL_DEPTH_TEST)
        GLES20.glDepthFunc(GLES20.GL_LESS)
        GLES20.glDepthMask(true)
        GLES20.glDisable(GLES20.GL_BLEND)
        GLES20.glDisable(GLES20.GL_CULL_FACE)
        GLES20.glUseProgram(building)
        GLES20.glUniform3fv(ub[5], 1, look.wall, 0)
        GLES20.glUniform3fv(ub[6], 1, look.roof, 0)
        GLES20.glUniform3fv(ub[7], 1, look.ground, 0)
        GLES20.glUniform1f(ub[8], look.groundMix)
        GLES20.glUniform1f(ub[9], radius.toFloat())
        GLES20.glUniform1f(ub[14], look.roofLight)
        // (a soft arrival as the tilt or zoom brings them: no flat slabs over the map at the very start; and each cell
        // fades in as it rises, so it grows out of the blocks it replaces rather than covering them with a dark plate)
        val opacity = min(1f, visibility * 4f)
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, if (masked) maskTex else 0)
        GLES20.glUniform1i(ub[11], 0)
        GLES20.glUniform2f(ub[12], 1f / width, 1f / height)
        if (masked) GLES20.glUniform2f(ub[13], ROUTE_SEE, LABEL_SEE) else GLES20.glUniform2f(ub[13], 0f, 0f)
        GLES20.glEnableVertexAttribArray(0)
        for ((i, g) in drawn.withIndex()) {
            val mesh = g.mesh
            val origin = CityOrigin(mesh.originLon, mesh.originLat)
            view.matrix(mesh.originLon, mesh.originLat, mesh.scale, nearPx, farPx, m)
            GLES20.glUniformMatrix4fv(ub[0], 1, false, m, 0)
            GLES20.glUniform1f(ub[1], mesh.scale.toFloat())
            GLES20.glUniform1f(ub[2], lifts[i])
            GLES20.glUniform1f(ub[10], opacity * fades[i])
            view.middleIn(origin, v2)
            GLES20.glUniform2f(ub[3], (-v2[0]).toFloat(), (-v2[1]).toFloat())
            view.eyeIn(origin, v2)
            GLES20.glUniform3f(ub[4], v2[0].toFloat(), v2[1].toFloat(), v2[2].toFloat())
            for (p in mesh.parts.indices) {
                GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, g.vbo[p])
                GLES20.glVertexAttribPointer(0, 4, GLES20.GL_SHORT, false, 8, 0)
                GLES20.glBindBuffer(GLES20.GL_ELEMENT_ARRAY_BUFFER, g.ibo[p])
                GLES20.glDrawElements(GLES20.GL_TRIANGLES, mesh.parts[p].indices.size, GLES20.GL_UNSIGNED_SHORT, 0)
            }
        }
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, 0)
        GLES20.glBindBuffer(GLES20.GL_ELEMENT_ARRAY_BUFFER, 0)
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, 0)
        if (camera.width != width || camera.height != height) requestRender() // (resizing: once more at the new size)
    }

    companion object {
        /** The route's band in the mask (dp): wider than the route itself, so its edge shows too (buildings.ts). */
        const val ROUTE_BAND_DP = 22f
        /** How much of a building over the route, and over a name, is see-through. */
        const val ROUTE_SEE = 0.7f
        const val LABEL_SEE = 0.85f
        /** The band along a named street (dp, about a name's height) and how much of the names' see-through it gets. */
        const val NAME_BAND_DP = 18f
        const val NAME_LINE_SEE = 0.7f
        /** Segments of named lines in the mask at most (one quad each). */
        const val MAX_NAMED_SEGMENTS = 4_000
    }
}
