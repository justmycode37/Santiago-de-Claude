package app.omniroute.santiago.map

import android.opengl.GLES20
import android.opengl.GLES30
import android.util.Log
import app.omniroute.santiago.rendering.MapLayerPrograms
import app.omniroute.santiago.terrain.BuildingCell
import app.omniroute.santiago.terrain.BuildingCellData
import app.omniroute.santiago.terrain.BuildingRules
import app.omniroute.santiago.terrain.BuildingSource
import app.omniroute.santiago.terrain.CellBuildings
import app.omniroute.santiago.terrain.WorldFrame
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.atomic.AtomicInteger
import kotlin.coroutines.coroutineContext
import kotlin.math.ceil
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Job
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch

private const val TAG = "CityBuildings"

// ---------- The detailed buildings' GL side (on MapLibre's render thread, inside its frame) ----------
// Every frame (CityScene): the cells round the map's middle from BuildingSource (decoded off this thread), each cell's
// mesh (DetailedMesher, off this thread, kept for a lost context), uploaded a few hundred kB a frame, then drawn
// nearest first with depth into the layer's own target, each coming in and going out as CityHandoff says. Before
// them the route goes into a half-size mask, which makes a building's pixels over it see-through. The output is
// premultiplied colour, laid over the map under MapLibre's names.

/** What the main thread hands the render thread; every field is read once a frame. */
internal class CityShared {
    @Volatile var enabled = false
    /** The look of the style the layer is in: changed when that style is loaded, never ahead of it. */
    @Volatile var theme = BaseMap.DAY
    @Volatile var saver = false
    @Volatile var animate = true
    @Volatile var lowMemory = false
    @Volatile var paused = true
    @Volatile var route: List<DoubleArray> = emptyList()
    val routeVersion = AtomicInteger()
    /** Active glass-station footprints and version: opaque buildings under them are left out. */
    @Volatile var glass = GlassSnapshot(0, GlassFootprints.EMPTY)
    val stationsVersion = AtomicInteger()
    /** Where the detailed buildings stand whole (for MapLibre's extrusions), set by the render thread. */
    @Volatile var hole: CityHole? = null
    /** Cells whose block extrusions are, or may still be, hidden by the filter MapLibre has: they must stay drawn. */
    @Volatile var hidden: Set<String> = emptySet()
    /**
     * Set by the render thread when a cell in [hidden] can no longer be drawn: the blocks have to come back at once.
     */
    @Volatile var urgent = false
}

/**
 * Colours by map (the web app's LOOKS, retuned for the native map): walls, roofs, the tone the far ones fade into and
 * how much, and how strongly a roof's slope shows which way it faces ([roofLight]). The far tone is what MapLibre's
 * block extrusions ([BLOCK_DAY], [BLOCK_NIGHT], MapStyles) look like over the map, so the detailed city's edge meets
 * the blocks round it instead of fading into the ground first.
 */
internal class CityLook(
    val wall: FloatArray,
    val roof: FloatArray,
    val ground: FloatArray,
    val groundMix: Float,
    val roofLight: Float,
) {
    companion object {
        /** The block extrusions' colours (fill-extrusion-color) and opacity, chosen with the looks below. */
        const val BLOCK_DAY = "#d9d6d0"
        const val BLOCK_NIGHT = "#4b5468"
        const val BLOCK_OPACITY = 0.85
        val DAY =
            CityLook(
                floatArrayOf(0.925f, 0.918f, 0.905f),
                floatArrayOf(0.83f, 0.815f, 0.795f),
                floatArrayOf(0.89f, 0.882f, 0.865f),
                0.6f,
                0.8f,
            )
        // (night: walls and roofs well off the dark ground, roofs a little under the walls' lit side, so the volumes
        // and the roofs' slopes read; the far tone is the night blocks' over the dark map)
        val NIGHT =
            CityLook(
                floatArrayOf(0.31f, 0.335f, 0.40f),
                floatArrayOf(0.27f, 0.29f, 0.345f),
                floatArrayOf(0.255f, 0.28f, 0.345f),
                0.5f,
                1.0f,
            )
        /** Over the photo: a neutral pale grey that stands out of it; far ones fade out rather than to a colour. */
        val AERIAL =
            CityLook(
                floatArrayOf(0.88f, 0.87f, 0.85f),
                floatArrayOf(0.74f, 0.73f, 0.71f),
                floatArrayOf(0.5f, 0.5f, 0.5f),
                0f,
                0.8f,
            )

        fun of(theme: BaseMap) =
            when (theme) {
                BaseMap.DAY -> DAY
                BaseMap.NIGHT -> NIGHT
                BaseMap.AERIAL -> AERIAL
            }
    }
}

/** The building shader's light on the CPU (BUILDING_FRAGMENT), for the tests: a face's factor by its unit normal. */
internal object CityLighting {
    private const val LX = -0.4472f
    private const val LY = 0.5367f
    private const val LZ = 0.7155f

    /** The colour factor of a face with normal ([nx], [ny], [nz]) seen head on, before height and distance. */
    fun factor(nx: Float, ny: Float, nz: Float, roofLight: Float): Float {
        val lit = max(nx * LX + ny * LY + nz * LZ, 0f)
        return if (nz > 0.5f) (1f + roofLight * (lit - LZ)).coerceIn(0.55f, 1.3f) else 0.74f + 0.34f * lit
    }
}

/** GLSL ES 3.00: the layer draws in MapLibre's context, which is OpenGL ES 3. */
internal object CityShaders {
    const val BUILDING_VERTEX =
        """#version 300 es
uniform mat4 uMatrix;
uniform float uScale;
uniform float uLift;
uniform vec2 uCell;
in vec4 aPos;
out vec3 vPos;
out vec2 vGround;
void main() {
    vec3 p = vec3(aPos.xy, aPos.z * uLift);
    vPos = p * uScale;
    vGround = uCell + vPos.xy;
    gl_Position = uMatrix * vec4(p, 1.0);
}
"""
    /** buildings.ts LIT and FS: the face's own normal from screen derivatives, lit from the north-west, above. */
    const val BUILDING_FRAGMENT =
        """#version 300 es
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
uniform float uSee;
uniform float uRoofLight;
in vec3 vPos;
in vec2 vGround;
out vec4 fragColor;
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
    // (towards the edge of what is loaded the colour goes to the blocks' that stand beyond it)
    float far = length(vGround) / uRadius;
    c = mix(c, uGround, uGroundMix * smoothstep(0.5, 1.0, far));
    float a = uSee > 0.0 ? uOpacity * (1.0 - texture(uMask, gl_FragCoord.xy * uInvScreen).r * uSee) : uOpacity;
    fragColor = vec4(c * a, a);
}
"""
    /** The route as bands of constant screen width (buildings.ts MASK_VS), one quad a segment. */
    const val ROUTE_VERTEX =
        """#version 300 es
uniform mat4 uMatrix;
uniform vec2 uHalf;
uniform float uWidth;
uniform float uNear;
in vec4 aSeg;
in vec2 aCorner;
out float vAcross;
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
    const val ROUTE_FRAGMENT =
        """#version 300 es
precision mediump float;
in float vAcross;
out vec4 fragColor;
void main() {
    float v = 1.0 - smoothstep(0.6, 1.0, abs(vAcross));
    fragColor = vec4(v, 0.0, 0.0, 0.0);
}
"""
}

/** One cell's buffers on the GPU, uploaded a part at a time. */
private class GpuCell(val mesh: DetailedCellMesh) {
    val vao = IntArray(mesh.parts.size)
    val vbo = IntArray(mesh.parts.size)
    val ibo = IntArray(mesh.parts.size)
    val origin = CityOrigin(mesh.originLon, mesh.originLat)
    var uploaded = 0
    var lastFrame = 0L
    val done
        get() = uploaded == mesh.parts.size
}

/**
 * Off-thread cell-mesh cache for [CityBuildingsRenderer], free of GL calls so job cancellation, removed-glass
 * restoration, live toggles and memory caps are directly unit-testable on the JVM.
 */
internal class CityMeshCache(
    private val frame: WorldFrame,
    private val buildScope: CoroutineScope,
    private val requestRender: () -> Unit,
    private val onOutOfMemory: (String) -> Unit = { key ->
        Log.w(TAG, "Cell $key ran out of memory building its mesh")
    },
    private val buildMesh:
        (
            key: String,
            originLon: Double,
            originLat: Double,
            buildings: CellBuildings,
            frame: WorldFrame,
            footprints: GlassFootprints,
            check: () -> Unit,
        ) -> DetailedCellMesh? =
        { key, lon, lat, b, f, fp, check ->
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
    private val toStart = ArrayList<Job>(4)
    private val evicted = ArrayList<String>(4)
    private var replacedMesh = false

    val cachedCount: Int
        get() = synchronized(lock) { entries.size }

    val activeJobCount: Int
        get() = synchronized(lock) { entries.values.count { it.job?.isActive == true } }

    val cachedMeshBytes: Long
        get() = synchronized(lock) { entries.values.sumOf { it.mesh?.bytes ?: 0L } }

    operator fun get(key: String): DetailedCellMesh? = synchronized(lock) { entries[key]?.mesh }

    /** True when a cell finished building with all of its swissBUILDINGS3D geometry hidden under glass. */
    fun isHiddenOnly(key: String): Boolean =
        synchronized(lock) {
            val e = entries[key]
            e != null && e.ready && e.mesh == null && e.hadHidden
        }

    fun collectLive(out: MutableSet<DetailedCellMesh>) {
        synchronized(lock) {
            for (e in entries.values) e.mesh?.let(out::add)
        }
    }

    /**
     * Schedules or cancels mesh builds for [cells] at [glass], cancelling jobs for cells no longer wanted or whose
     * glass state became obsolete (including when glass is removed), and bounding cached off-screen meshes by count and
     * heap bytes ([retain]ed ones count as wanted). Returns true if any live mesh was replaced or evicted so the caller
     * can release orphan GPU buffers immediately.
     */
    fun update(
        cells: List<BuildingCellData>,
        glass: GlassSnapshot,
        low: Boolean,
        frameNo: Long,
        /** Cells to keep although nobody wants them now: still on the screen in place of hidden blocks, or fading. */
        retain: (String) -> Boolean = { false },
        onEvict: (String) -> Unit = {},
    ): Boolean {
        toStart.clear()
        evicted.clear()
        synchronized(lock) {
            val hasGlass = !glass.footprints.isEmpty
            for (d in cells) {
                val key = d.cell.key
                var e = entries[key]
                if (e == null || e.data !== d) {
                    e?.job?.cancel()
                    // (the same cell decoded anew: the mesh it had stays on the map until the new one is built)
                    val standIn = e?.mesh
                    e = Entry(d)
                    e.mesh = standIn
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

            for ((key, e) in entries) if (e.lastFrame < frameNo && retain(key)) e.lastFrame = frameNo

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
            if (
                entries.size > maxEntries ||
                    unusedBytes > maxUnusedBytes ||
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
        val job =
            buildScope.launch(start = CoroutineStart.LAZY) {
                val ctx = coroutineContext
                val built =
                    try {
                        buildMesh(
                            c.key,
                            (c.west + c.east) * 0.5,
                            (c.south + c.north) * 0.5,
                            d.buildings,
                            frame,
                            fp,
                        ) {
                            ctx.ensureActive()
                        }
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
                        e.hadHidden =
                            if (built != null) {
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
    /** Told on the render thread when [CityShared.hole] changed or [CityShared.urgent] was set. */
    private val onHole: () -> Unit,
) {
    private var building = 0
    private var route = 0
    private var ub = IntArray(0)
    private var ur = IntArray(0)
    private var failed = false
    private var vertexArray = 0
    private val gpu = HashMap<DetailedCellMesh, GpuCell>()
    private val meshCache = CityMeshCache(frame, buildScope, requestRender)
    private val handoff = CityHandoff()
    private var frameNo = 0L
    private var loading = false
    private var transfer: ByteBuffer = ByteBuffer.allocateDirect(1 shl 16).order(ByteOrder.nativeOrder())
    private val m = FloatArray(16)
    private val range = DoubleArray(2)
    private val v2 = DoubleArray(3)
    private val ids = IntArray(3)
    // The mask: a half-size texture, the route's quads round an origin of its own.
    private var maskFbo = 0
    private var maskTex = 0
    private var maskW = 0
    private var maskH = 0
    private var maskBroken = false
    private var maskOrigin: CityOrigin? = null
    private var maskReach = 0.0
    private var routeVersion = -1
    private var routeVbo = 0
    private var routeIbo = 0
    private var routeQuads = 0
    private var holeKey = 0L
    /** Tall enough to stand in for the blocks (with some slack, so a zoom or tilt at the edge does not flicker). */
    private var standing = false
    private var idle = false
    private var lostTold = false
    /** Cells are still being uploaded or coming in this frame. */
    private var arriving = false
    // What [plan] decided for this frame.
    private val drawn = ArrayList<GpuCell>()
    private val lifts = ArrayList<Float>()
    private val fades = ArrayList<Float>()
    private val settled = ArrayList<BuildingCell>()
    private val seen = HashSet<String>()
    private val retained = ArrayList<String>()
    private var retainHidden: Set<String> = emptySet()
    private val isRetained: (String) -> Boolean = { it in retainHidden || it in handoff }
    private val forgetHandoff: (String) -> Unit = { handoff.forget(it) }
    private var uploadBound = false
    private var savedVao = 0
    private var savedVbo = 0
    private var uploadBudget = 0
    private var nearest = 0.0
    private var farthest = 0.0
    private var nearPx = 0.0
    private var farPx = 0.0
    private var radius = 0.0
    private var visibility = 0f
    val depthNear: Double
        get() = nearPx

    val depthFar: Double
        get() = farPx

    /** After [plan]: another frame is wanted (cells coming, going, uploading). */
    var more = false
        private set

    var drawnCells = 0
        private set

    var drawnTriangles = 0
        private set

    /** A new context (after a loss too): builds the programs. False when this GPU cannot draw the buildings. */
    fun init(): Boolean {
        contextLost()
        building =
            MapLayerPrograms.build(TAG, CityShaders.BUILDING_VERTEX, CityShaders.BUILDING_FRAGMENT, listOf("aPos"))
        if (building == 0) {
            failed = true
            return false
        }
        route =
            MapLayerPrograms.build(TAG, CityShaders.ROUTE_VERTEX, CityShaders.ROUTE_FRAGMENT, listOf("aSeg", "aCorner"))
        if (route == 0) maskBroken = true
        ub =
            MapLayerPrograms.uniforms(
                building,
                listOf(
                    "uMatrix",
                    "uScale",
                    "uLift",
                    "uCell",
                    "uEye",
                    "uWall",
                    "uRoof",
                    "uGround",
                    "uGroundMix",
                    "uRadius",
                    "uOpacity",
                    "uMask",
                    "uInvScreen",
                    "uSee",
                    "uRoofLight",
                ),
            )
        if (route != 0) ur = MapLayerPrograms.uniforms(route, listOf("uMatrix", "uHalf", "uWidth", "uNear"))
        GLES30.glGenVertexArrays(1, ids, 0)
        vertexArray = ids[0]
        failed = false
        return true
    }

    /** Every GL handle is gone with the context; meshes and decoded cells stay, and are uploaded again. */
    fun contextLost() {
        gpu.clear()
        building = 0
        route = 0
        vertexArray = 0
        maskFbo = 0
        maskTex = 0
        maskW = 0
        maskH = 0
        routeVbo = 0
        routeIbo = 0
        routeQuads = 0
        routeVersion = -1
        maskOrigin = null
        maskBroken = false
    }

    /**
     * Decides what this frame draws and uploads what is new. True when there are buildings to draw; [more] tells
     * whether another frame is wanted either way.
     */
    fun plan(view: CityView, now: Long): Boolean {
        drawn.clear()
        drawnCells = 0
        drawnTriangles = 0
        more = false
        arriving = false
        visibility = if (wants(view)) DetailedRules.visibility(view.zoom, view.tilt) else 0f
        val stood = standing
        standing = visibility >= if (stood) DetailedRules.STAND_LEAVE else DetailedRules.STAND
        if (visibility <= 0f) {
            // (a flat map: let go once, then nothing a frame)
            if (idle) return false
            idle = true
            frameNo++
            settled.clear()
            if (loading) {
                source().idle()
                loading = false
            }
            meshCache.idle(shared.lowMemory) { handoff.forget(it) }
            releaseOrphans()
            publishHole()
            if (stood && shared.hidden.isNotEmpty()) {
                shared.urgent = true
                onHole()
            }
            return false
        }
        idle = false
        frameNo++
        lifts.clear()
        fades.clear()
        settled.clear()
        seen.clear()
        uploadBound = false
        val low = shared.lowMemory
        val saver = shared.saver || low
        radius = DetailedRules.radius(view.zoom, saver)
        loading = true
        // The whole radius, moving or not: BuildingSource keeps only what is wanted, so a smaller one while moving (as
        // the web fetches) would drop the outer cells already here.
        val cells = source().want(view.longitude, view.latitude, radius, saver)
        val hidden = shared.hidden
        retainHidden = hidden
        // (a mesh being built asks for its frame when done: no frames on the vsync meanwhile)
        val replaced = meshCache.update(cells, shared.glass, low, frameNo, isRetained, forgetHandoff)
        val animate = shared.animate
        uploadBudget = if (low) 256 shl 10 else 640 shl 10
        val maxTriangles = BuildingRules.maxTriangles(low)
        nearest = Double.POSITIVE_INFINITY
        farthest = 0.0
        var lost = false
        try {
            // Which cells this frame draws: uploaded, on the screen, the nearest first, within the triangle budget.
            for (d in cells) {
                val key = d.cell.key
                seen.add(key)
                val mesh = meshCache[key]
                if (mesh == null) {
                    // (all of it under a glass station: the station stands there, and the blocks go too)
                    if (meshCache.isHiddenOnly(key) && standing) settled.add(d.cell)
                    continue
                }
                consider(view, key, mesh, d.cell, key in hidden, now, animate, maxTriangles)
            }
            // And those nobody wants any more that still stand in for hidden blocks, or are fading out over them.
            if (handoff.size > 0 || hidden.isNotEmpty()) {
                retained.clear()
                for (key in handoff.keys()) if (key !in seen) retained.add(key)
                for (key in hidden) if (key !in seen && key !in handoff) retained.add(key)
                for (key in retained) {
                    val mesh = meshCache[key]
                    if (mesh == null) {
                        handoff.forget(key)
                        if (key in hidden && !meshCache.isHiddenOnly(key)) lost = true
                        continue
                    }
                    consider(view, key, mesh, null, key in hidden, now, animate, maxTriangles)
                }
            }
            evictGpu(BuildingRules.gpuBudget(low))
            if (replaced || frameNo % 60L == 0L) releaseOrphans()
        } finally {
            if (uploadBound) {
                GLES30.glBindVertexArray(savedVao)
                GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, savedVbo)
                uploadBound = false
            }
        }
        // Cells arrive one after another: the blocks step aside for all of them at once when the last is whole. Not
        // held back when blocks have to come back (below).
        if (!(arriving && standing && !lost)) publishHole()
        // Blocks hidden under buildings that can no longer stand in for them (too low now, or their mesh is gone)
        // have to come back at once, not when the map next rests.
        val sunk = stood && !standing && hidden.isNotEmpty()
        if (sunk || (lost && !lostTold)) {
            shared.urgent = true
            onHole()
        }
        lostTold = lost
        if (drawn.isEmpty()) return false
        nearPx = max(view.near, nearest * 0.9)
        farPx = max(farthest * 1.02 + 1.0, nearPx * 1.5)
        drawnCells = drawn.size
        return true
    }

    /** Whether [drawMask] could bind a mask texture or blend state this frame. */
    fun wantsMask() = !maskBroken && drawn.isNotEmpty() && shared.route.isNotEmpty()

    /** Whether buildings could stand in this frame: switched on, a context that can draw them, tilted and close. */
    fun wants(view: CityView) =
        shared.enabled &&
            !shared.paused &&
            !failed &&
            building != 0 &&
            DetailedRules.visibility(view.zoom, view.tilt) > 0f

    /** One cell: uploaded as far as the frame's budget goes, brought a frame on, and listed if it is on the screen. */
    private fun consider(
        view: CityView,
        key: String,
        mesh: DetailedCellMesh,
        cell: BuildingCell?,
        isHidden: Boolean,
        now: Long,
        animate: Boolean,
        maxTriangles: Int,
    ) {
        var g = gpu[mesh]
        if (g == null) {
            g = GpuCell(mesh)
            gpu[mesh] = g
        }
        g.lastFrame = frameNo
        // (a part a frame at least: the budget is spent once it goes below zero; a cell standing in for hidden blocks
        // is uploaded whole, as after a lost context, so the map is never left without either)
        while (!g.done && (uploadBudget > 0 || isHidden)) {
            if (!upload(g)) break
            uploadBudget -= g.mesh.parts[g.uploaded - 1].bytes.toInt()
        }
        if (!g.done) {
            more = true
            arriving = true
            return
        }
        view.middleIn(g.origin, v2)
        val dx = max(max(mesh.minX - v2[0], v2[0] - mesh.maxX), 0.0)
        val dy = max(max(mesh.minY - v2[1], v2[1] - mesh.maxY), 0.0)
        val near = hypot(dx, dy) < radius * DetailedRules.RISE_WITHIN
        if (!handoff.step(key, cell != null, isHidden, near, now, animate)) return
        if (handoff.moving) {
            more = true
            if (cell != null) arriving = true
        }
        if (cell != null && handoff.settled && standing) settled.add(cell)
        val lift = visibility * handoff.lift
        val alpha = handoff.alpha
        if (lift < 0.005f || alpha < 0.004f) return
        if (
            !view.box(
                mesh.originLon,
                mesh.originLat,
                mesh.minX,
                mesh.minY,
                mesh.maxX,
                mesh.maxY,
                0.0,
                mesh.top * lift,
                range,
            )
        )
            return
        if (!isHidden && drawnTriangles + mesh.triangles > maxTriangles) return
        drawnTriangles += mesh.triangles
        nearest = min(nearest, range[0])
        farthest = max(farthest, range[1])
        drawn.add(g)
        lifts.add(lift)
        fades.add(alpha)
    }

    /** One more part of [g] onto the GPU; false when GL could not make a buffer (tried again next frame). */
    private fun upload(g: GpuCell): Boolean {
        val part = g.mesh.parts[g.uploaded]
        GLES20.glGenBuffers(2, ids, 0)
        if (ids[0] == 0 || ids[1] == 0) {
            GLES20.glDeleteBuffers(2, ids, 0)
            return false
        }
        val vbo = ids[0]
        val ibo = ids[1]
        GLES30.glGenVertexArrays(1, ids, 2)
        val vao = ids[2]
        if (vao == 0) {
            GLES20.glDeleteBuffers(2, ids, 0)
            return false
        }
        if (!uploadBound) {
            GLES20.glGetIntegerv(GLES30.GL_VERTEX_ARRAY_BINDING, ids, 2)
            savedVao = ids[2]
            GLES20.glGetIntegerv(GLES20.GL_ARRAY_BUFFER_BINDING, ids, 2)
            savedVbo = ids[2]
            uploadBound = true
        }
        GLES30.glBindVertexArray(vao)
        val vb = bytes(part.positions.size * 2)
        vb.asShortBuffer().put(part.positions)
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, vbo)
        GLES20.glBufferData(GLES20.GL_ARRAY_BUFFER, part.positions.size * 2, vb, GLES20.GL_STATIC_DRAW)
        GLES20.glEnableVertexAttribArray(0)
        GLES20.glVertexAttribPointer(0, 4, GLES20.GL_SHORT, false, 8, 0)
        val ib = bytes(part.indices.size * 2)
        ib.asShortBuffer().put(part.indices)
        GLES20.glBindBuffer(GLES20.GL_ELEMENT_ARRAY_BUFFER, ibo)
        GLES20.glBufferData(GLES20.GL_ELEMENT_ARRAY_BUFFER, part.indices.size * 2, ib, GLES20.GL_STATIC_DRAW)
        g.vao[g.uploaded] = vao
        g.vbo[g.uploaded] = vbo
        g.ibo[g.uploaded] = ibo
        g.uploaded++
        return true
    }

    private fun bytes(n: Int): ByteBuffer {
        if (transfer.capacity() < n)
            transfer = ByteBuffer.allocateDirect(Integer.highestOneBit(n - 1) shl 1).order(ByteOrder.nativeOrder())
        transfer.clear()
        transfer.limit(n)
        return transfer
    }

    private fun release(g: GpuCell) {
        for (i in 0 until g.uploaded) {
            ids[0] = g.vbo[i]
            ids[1] = g.ibo[i]
            GLES20.glDeleteBuffers(2, ids, 0)
            ids[0] = g.vao[i]
            GLES30.glDeleteVertexArrays(1, ids, 0)
        }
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
        meshCache.trim(frameNo) { handoff.forget(it) }
        releaseOrphans()
        if (maskFbo != 0) {
            ids[0] = maskFbo
            GLES20.glDeleteFramebuffers(1, ids, 0)
            maskFbo = 0
        }
        if (maskTex != 0) {
            ids[0] = maskTex
            GLES20.glDeleteTextures(1, ids, 0)
            maskTex = 0
        }
        maskW = 0
        maskH = 0
        // (the staging buffer back to its first size)
        if (transfer.capacity() > 1 shl 16)
            transfer = ByteBuffer.allocateDirect(1 shl 16).order(ByteOrder.nativeOrder())
    }

    /** The context is about to go: frees what it holds. The meshes stay for the next one. */
    fun contextDestroyed() {
        for (g in gpu.values) release(g)
        if (maskFbo != 0) {
            ids[0] = maskFbo
            GLES20.glDeleteFramebuffers(1, ids, 0)
        }
        if (maskTex != 0) {
            ids[0] = maskTex
            GLES20.glDeleteTextures(1, ids, 0)
        }
        for (b in intArrayOf(routeVbo, routeIbo)) if (b != 0) {
            ids[0] = b
            GLES20.glDeleteBuffers(1, ids, 0)
        }
        for (p in intArrayOf(building, route)) if (p != 0) GLES20.glDeleteProgram(p)
        if (vertexArray != 0) {
            ids[0] = vertexArray
            GLES30.glDeleteVertexArrays(1, ids, 0)
        }
        contextLost()
    }

    /** The map is gone for good: stops the mesh builds and lets the meshes go (no GL here: any thread). */
    fun close() {
        meshCache.release()
    }

    /** The detailed cells standing whole, for the block extrusions to step aside: told when it changes. */
    private fun publishHole() {
        var key = if (visibility <= 0f) 0L else 1L
        for (c in settled) key += c.key.hashCode().toLong() * 1_000_003L
        key = key * 31 + settled.size
        if (key == holeKey) return
        holeKey = key
        val hole = if (visibility <= 0f) null else CityHole.of(settled)
        if (hole != shared.hole) {
            shared.hole = hole
            onHole()
        }
    }

    // ---- the mask ----

    /**
     * The route into the mask, in a framebuffer of its own (bind the target again after); whether the buildings should
     * read it this frame. [density]: physical pixels a dp; [width] × [height]: the target in physical pixels.
     */
    fun drawMask(view: CityView, density: Float, width: Int, height: Int): Boolean {
        if (maskBroken || drawn.isEmpty()) return false
        val lines = shared.route
        if (lines.isEmpty()) return false
        val reach = radius * 1.45
        var origin = maskOrigin
        val rv = shared.routeVersion.get()
        val moved =
            origin == null ||
                reach > maskReach * 1.1 ||
                cityDistance(origin.longitude, origin.latitude, view.longitude, view.latitude) > maskReach / 3
        if (moved) {
            origin = CityOrigin(view.longitude, view.latitude)
            maskOrigin = origin
            maskReach = reach
        }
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
        if (routeQuads == 0) return false
        if (!maskTarget(width, height)) return false
        GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, maskFbo)
        GLES20.glViewport(0, 0, maskW, maskH)
        GLES20.glDisable(GLES20.GL_SCISSOR_TEST)
        GLES20.glDisable(GLES20.GL_DEPTH_TEST)
        GLES20.glDisable(GLES20.GL_STENCIL_TEST)
        GLES20.glDisable(GLES20.GL_CULL_FACE)
        GLES20.glColorMask(true, true, true, true)
        GLES20.glClearColor(0f, 0f, 0f, 0f)
        GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT)
        GLES20.glEnable(GLES20.GL_BLEND)
        GLES20.glBlendEquation(GLES20.GL_FUNC_ADD)
        GLES20.glBlendFunc(GLES20.GL_ONE, GLES20.GL_ONE)
        view.matrix(origin.longitude, origin.latitude, 1.0, view.near, view.near * 4000, m)
        GLES20.glUseProgram(route)
        GLES20.glUniformMatrix4fv(ur[0], 1, false, m, 0)
        GLES20.glUniform2f(ur[1], maskW / 2f, maskH / 2f)
        GLES20.glUniform1f(ur[2], ROUTE_BAND_DP * density / 2f)
        GLES20.glUniform1f(ur[3], view.near.toFloat())
        GLES30.glBindVertexArray(vertexArray)
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, routeVbo)
        GLES20.glEnableVertexAttribArray(0)
        GLES20.glEnableVertexAttribArray(1)
        GLES20.glVertexAttribPointer(0, 4, GLES20.GL_FLOAT, false, CityMaskMesh.ROUTE_STRIDE * 4, 0)
        GLES20.glVertexAttribPointer(1, 2, GLES20.GL_FLOAT, false, CityMaskMesh.ROUTE_STRIDE * 4, 16)
        GLES20.glBindBuffer(GLES20.GL_ELEMENT_ARRAY_BUFFER, routeIbo)
        GLES20.glDrawElements(GLES20.GL_TRIANGLES, routeQuads * 6, GLES20.GL_UNSIGNED_SHORT, 0)
        GLES20.glDisableVertexAttribArray(1)
        GLES20.glDisable(GLES20.GL_BLEND)
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, 0)
        return true
    }

    private fun maskTarget(width: Int, height: Int): Boolean {
        val w = ceil(width / 2.0).toInt().coerceAtLeast(1)
        val h = ceil(height / 2.0).toInt().coerceAtLeast(1)
        if (maskFbo != 0 && w == maskW && h == maskH) return true
        if (maskFbo != 0) {
            ids[0] = maskFbo
            GLES20.glDeleteFramebuffers(1, ids, 0)
        }
        if (maskTex != 0) {
            ids[0] = maskTex
            GLES20.glDeleteTextures(1, ids, 0)
        }
        GLES20.glGenTextures(1, ids, 0)
        maskTex = ids[0]
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, maskTex)
        // Single-channel R8 cuts mask bandwidth and memory 4x (ES 3.0 color-renderable); fall back to RGBA if
        // incomplete.
        GLES20.glTexImage2D(
            GLES20.GL_TEXTURE_2D,
            0,
            GLES30.GL_R8,
            w,
            h,
            0,
            GLES30.GL_RED,
            GLES20.GL_UNSIGNED_BYTE,
            null,
        )
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE)
        GLES20.glGenFramebuffers(1, ids, 0)
        maskFbo = ids[0]
        GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, maskFbo)
        GLES20.glFramebufferTexture2D(
            GLES20.GL_FRAMEBUFFER,
            GLES20.GL_COLOR_ATTACHMENT0,
            GLES20.GL_TEXTURE_2D,
            maskTex,
            0,
        )
        var ok = GLES20.glCheckFramebufferStatus(GLES20.GL_FRAMEBUFFER) == GLES20.GL_FRAMEBUFFER_COMPLETE
        if (!ok) {
            GLES20.glTexImage2D(
                GLES20.GL_TEXTURE_2D,
                0,
                GLES20.GL_RGBA,
                w,
                h,
                0,
                GLES20.GL_RGBA,
                GLES20.GL_UNSIGNED_BYTE,
                null,
            )
            ok = GLES20.glCheckFramebufferStatus(GLES20.GL_FRAMEBUFFER) == GLES20.GL_FRAMEBUFFER_COMPLETE
        }
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, 0)
        if (!ok) {
            Log.w(TAG, "Mask framebuffer incomplete: buildings drawn without see-through")
            ids[0] = maskFbo
            GLES20.glDeleteFramebuffers(1, ids, 0)
            ids[0] = maskTex
            GLES20.glDeleteTextures(1, ids, 0)
            maskFbo = 0
            maskTex = 0
            maskBroken = true
            return false
        }
        maskW = w
        maskH = h
        return true
    }

    private fun genBuffer(): Int {
        GLES20.glGenBuffers(1, ids, 0)
        return ids[0]
    }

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
        GLES30.glBindVertexArray(vertexArray)
        GLES20.glBindBuffer(GLES20.GL_ELEMENT_ARRAY_BUFFER, buffer)
        GLES20.glBufferData(GLES20.GL_ELEMENT_ARRAY_BUFFER, data.size * 2, b, GLES20.GL_DYNAMIC_DRAW)
        GLES20.glBindBuffer(GLES20.GL_ELEMENT_ARRAY_BUFFER, 0)
    }

    // ---- the buildings ----

    /** What [plan] listed, into the bound target ([width] × [height] px, cleared), with depth. */
    fun draw(
        view: CityView,
        masked: Boolean,
        width: Int,
        height: Int,
        nearOverride: Double = nearPx,
        farOverride: Double = farPx,
    ) {
        if (drawn.isEmpty()) return
        val look = CityLook.of(shared.theme)
        GLES20.glEnable(GLES20.GL_DEPTH_TEST)
        GLES20.glDepthFunc(GLES20.GL_LESS)
        GLES20.glDepthMask(true)
        GLES20.glDepthRangef(0f, 1f)
        GLES20.glDisable(GLES20.GL_BLEND)
        GLES20.glDisable(GLES20.GL_CULL_FACE)
        GLES20.glDisable(GLES20.GL_STENCIL_TEST)
        GLES20.glDisable(GLES20.GL_POLYGON_OFFSET_FILL)
        GLES20.glColorMask(true, true, true, true)
        GLES20.glUseProgram(building)
        GLES20.glUniform3fv(ub[5], 1, look.wall, 0)
        GLES20.glUniform3fv(ub[6], 1, look.roof, 0)
        GLES20.glUniform3fv(ub[7], 1, look.ground, 0)
        GLES20.glUniform1f(ub[8], look.groundMix)
        GLES20.glUniform1f(ub[9], radius.toFloat())
        GLES20.glUniform1f(ub[14], look.roofLight)
        // (a soft arrival as the tilt or zoom brings them: no flat slabs over the map at the very start; and each cell
        // fades in as it comes, so it grows out of the blocks it replaces rather than covering them with a dark plate)
        val opacity = min(1f, visibility * 4f)
        if (masked) {
            GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
            GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, maskTex)
            GLES20.glUniform1i(ub[11], 0)
            GLES20.glUniform2f(ub[12], 1f / width, 1f / height)
            GLES20.glUniform1f(ub[13], ROUTE_SEE)
        } else {
            GLES20.glUniform1f(ub[13], 0f)
        }
        for (i in 0 until drawn.size) {
            val g = drawn[i]
            val mesh = g.mesh
            view.matrix(mesh.originLon, mesh.originLat, mesh.scale, nearOverride, farOverride, m)
            GLES20.glUniformMatrix4fv(ub[0], 1, false, m, 0)
            GLES20.glUniform1f(ub[1], mesh.scale.toFloat())
            GLES20.glUniform1f(ub[2], lifts[i])
            GLES20.glUniform1f(ub[10], opacity * fades[i])
            view.middleIn(g.origin, v2)
            GLES20.glUniform2f(ub[3], (-v2[0]).toFloat(), (-v2[1]).toFloat())
            view.eyeIn(g.origin, v2)
            GLES20.glUniform3f(ub[4], v2[0].toFloat(), v2[1].toFloat(), v2[2].toFloat())
            for (p in mesh.parts.indices) {
                GLES30.glBindVertexArray(g.vao[p])
                GLES20.glDrawElements(GLES20.GL_TRIANGLES, mesh.parts[p].indices.size, GLES20.GL_UNSIGNED_SHORT, 0)
            }
        }
        if (masked) GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, 0)
    }

    companion object {
        /** The route's band in the mask (dp): wider than the route itself, so its edge shows too (buildings.ts). */
        const val ROUTE_BAND_DP = 22f
        /** How much of a building over the route is see-through. */
        const val ROUTE_SEE = 0.7f
    }
}
