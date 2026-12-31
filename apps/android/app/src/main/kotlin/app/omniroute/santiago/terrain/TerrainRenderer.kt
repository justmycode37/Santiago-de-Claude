package app.omniroute.santiago.terrain

import android.app.ActivityManager
import android.content.Context
import android.graphics.Bitmap
import android.opengl.GLES20
import android.opengl.GLSurfaceView
import android.opengl.GLUtils
import android.os.SystemClock
import android.util.Log
import app.omniroute.santiago.bridges.BridgeSource
import app.omniroute.santiago.map.HillLand
import app.omniroute.santiago.map.OwnInTerrain
import app.omniroute.santiago.map.TunnelNetwork
import app.omniroute.santiago.map.VehicleGlyphCache
import app.omniroute.santiago.rendering.MsaaFallbackPolicy
import app.omniroute.santiago.rendering.MsaaFramebuffer
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer
import java.util.concurrent.atomic.AtomicInteger
import javax.microedition.khronos.egl.EGLConfig
import javax.microedition.khronos.opengles.GL10
import kante.v1.VehiclesResponse
import kotlin.math.abs
import kotlin.math.max
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow

private const val TAG = "TerrainView"
private const val GL_TEXTURE_MAX_ANISOTROPY_EXT = 0x84FE
private const val GL_MAX_TEXTURE_MAX_ANISOTROPY_EXT = 0x84FF
private const val NOT_SHOWN = Long.MIN_VALUE

/** What the screen shows besides the picture: loading progress and the camera actually drawn. */
internal data class TerrainFrameInfo(
    val camera: TerrainCamera? = null,
    val widthPx: Int = 0,
    val heightPx: Int = 0,
    val loading: Int = 0,
    val failed: Int = 0,
    val drawnTiles: Int = 0,
    val wantedTiles: Int = 0,
    val noElevation: Boolean = false,
)

/**
 * Shared state between the screen (main thread), the GL thread and the tile downloads. The [frame] origin is fixed for
 * the screen's life so float precision stays good across a canton.
 */
internal class TerrainScene(context: Context, val frame: WorldFrame, lowMemory: Boolean) {
    @Volatile
    var lowMemory = lowMemory
        private set

    @Volatile
    var closed = false
        private set

    /** The detail this device can afford (TerrainTier); LOW from the first memory pressure on. */
    @Volatile
    var tier: TerrainTier = deviceTier(context, lowMemory)
        private set

    @Volatile var camera: TerrainCamera = TerrainCamera(0.0, 0.0, 0.0, 12.0, 60.0, 0.0)
    @Volatile var satellite = false
    @Volatile var national = true
    @Volatile var dark = false
    @Volatile var density = 1f
    @Volatile
    var paths: List<TerrainPath> = emptyList()
        set(value) {
            field = value
            pathsVersion.incrementAndGet()
        }

    @Volatile var requestRender: () -> Unit = {}
    @Volatile var requestMotionFrame: () -> Unit = {}
    @Volatile var traffic: VehiclesResponse? = null
    /** The vehicle somebody sits in, where their phone has it (docs/own-vehicle.md); null: it goes by its times. */
    @Volatile var own: OwnInTerrain.Frame? = null
    /** Optional rail/road tunnel index from the main map for fading underground rail cars and badges. */
    @Volatile var tunnels: TunnelNetwork? = null
    /** Optional point tunnel predicate when no [TunnelNetwork] is attached. */
    @Volatile var underground: ((lon: Double, lat: Double) -> Boolean)? = null
    /** Optional focused/selected trip ID so its mode+line pill always wins priority in 3D terrain. */
    @Volatile var focusTripId: String? = null

    val pathsVersion = AtomicInteger()
    val demVersion = AtomicInteger()
    val retryVersion = AtomicInteger()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val net = TerrainNet(context.applicationContext.cacheDir, if (lowMemory) 16L shl 20 else 48L shl 20)

    val elevation =
        TileLoader(
            scope,
            parallel = 3,
            capacity = tier.elevationCapacity,
            fetch = net::fetch,
            decode = { key, bytes ->
                TerrainDecode.elevation(key, bytes, this.tier.demSize(key.tile.z)).also {
                    HillLand.remember(key, bytes)
                }
            },
            onChange = {
                demVersion.incrementAndGet()
                requestRender()
            },
        )
    val imagery =
        TileLoader<Bitmap>(
            scope,
            parallel = 5,
            capacity = tier.imageryCapacity,
            fetch = net::fetch,
            decode = { _, bytes -> TerrainDecode.imagery(bytes, this.tier.trueColour) },
            onEvict = { it.recycle() },
            onChange = { requestRender() },
        )
    val heights = HeightField(frame) { elevation.get(TileKey(TerrainLayer.ELEVATION, it)) }

    /** swissBUILDINGS3D in close, tilted views (BuildingLayer.kt); on by default, as on the web. */
    @Volatile var buildings = true
    /** Fewer building cells (the web app's data saver: 300 m round the middle). */
    @Volatile var buildingsSaver = false
    val bridges =
        BridgeLayer(
            scope,
            BridgeSource(BridgeSource.assets(context.assets)),
            frame,
            { x, y, zoom -> heights.metres(x, y, zoom) },
            { requestRender() },
        )
    val buildingSource =
        BuildingSource(
            scope,
            net::fetchBuildings,
            frame,
            { this.lowMemory },
            { requestRender() },
            cpuContext = Dispatchers.Default,
            onPressure = ::reduce,
        )

    private val _info = MutableStateFlow(TerrainFrameInfo())
    val info: StateFlow<TerrainFrameInfo> = _info

    fun publish(value: TerrainFrameInfo) {
        _info.value = value
    }

    /** Imagery tiles drawn at most (of mixed levels, ViewCoverage.lod): 25 and 49 as always, more on a HIGH device. */
    val tileBudget
        get() = tier.tileBudget

    val grid
        get() = tier.grid

    val imageryMaxZoom
        get() = tier.imageryMaxZoom

    val gpuTileCap
        get() = tier.gpuTileCap

    /** Multisampling for TerrainEglConfigChooser, fixed when the view is made. */
    val msaaSamples: Int = tier.msaaSamples

    /** On memory pressure: fewer, coarser tiles from now on. */
    fun reduce() {
        lowMemory = true
        tier = TerrainTier.LOW
        try {
            VehicleGlyphCache.configure(lowMemory = true)
        } catch (_: RuntimeException) {}
        elevation.resize(16)
        imagery.resize(8)
        buildingSource.trim()
        requestRender()
    }

    fun retry() {
        retryVersion.incrementAndGet()
        elevation.retryFailed()
        imagery.retryFailed()
        buildingSource.retryFailed()
    }

    fun close() {
        closed = true
        requestRender = {}
        requestMotionFrame = {}
        traffic = null
        own = null
        tunnels = null
        underground = null
        focusTripId = null
        elevation.close()
        imagery.close()
        buildingSource.close()
        scope.cancel()
    }
}

internal object AndroidShaderApi : ShaderApi {
    override fun createShader(type: Int) = GLES20.glCreateShader(type)

    override fun shaderSource(shader: Int, source: String) = GLES20.glShaderSource(shader, source)

    override fun compileShader(shader: Int) = GLES20.glCompileShader(shader)

    override fun compiled(shader: Int): Boolean {
        val s = IntArray(1)
        GLES20.glGetShaderiv(shader, GLES20.GL_COMPILE_STATUS, s, 0)
        return s[0] != 0
    }

    override fun shaderLog(shader: Int): String = GLES20.glGetShaderInfoLog(shader).orEmpty()

    override fun deleteShader(shader: Int) = GLES20.glDeleteShader(shader)

    override fun createProgram() = GLES20.glCreateProgram()

    override fun attachShader(program: Int, shader: Int) = GLES20.glAttachShader(program, shader)

    override fun bindAttribute(program: Int, index: Int, name: String) =
        GLES20.glBindAttribLocation(program, index, name)

    override fun linkProgram(program: Int) = GLES20.glLinkProgram(program)

    override fun linked(program: Int): Boolean {
        val s = IntArray(1)
        GLES20.glGetProgramiv(program, GLES20.GL_LINK_STATUS, s, 0)
        return s[0] != 0
    }

    override fun programLog(program: Int): String = GLES20.glGetProgramInfoLog(program).orEmpty()

    override fun deleteProgram(program: Int) = GLES20.glDeleteProgram(program)
}

private fun deviceTier(context: Context, lowMemory: Boolean): TerrainTier =
    try {
        val am = context.getSystemService(ActivityManager::class.java)
        if (am == null) TerrainTier.of(lowMemory, 0, 0L)
        else
            TerrainTier.of(
                lowMemory,
                am.memoryClass,
                ActivityManager.MemoryInfo().also { am.getMemoryInfo(it) }.totalMem,
            )
    } catch (_: RuntimeException) {
        TerrainTier.of(lowMemory, 0, 0L)
    }

private class GpuImage(val key: TileKey) {
    var texture = 0
    var gray = false
    var shownAt = NOT_SHOWN
    var lastUsed = 0L
}

/** A tile's geometry, shared by both layers. */
private class GpuMesh(val tile: TileXY) {
    var vbo = 0
    var grid = 0
    var demZoom = -1
    var lastUsed = 0L
}

private class LineDraw(val first: Int, val count: Int, val color: Int, val dashed: Boolean, val widthDp: Float)

/** Draws the scene with OpenGL ES 2. Runs on the GL thread; [onError] is called from it. */
internal class TerrainRenderer(private val scene: TerrainScene, private val onError: (String) -> Unit) :
    GLSurfaceView.Renderer {
    private var terrainProgram = 0
    private var lineProgram = 0
    private var skyProgram = 0
    private var skyVbo = 0
    private var anisotropy = 1f
    private var failed = false
    private var width = 1
    private var height = 1
    private val images = HashMap<TileKey, GpuImage>()
    private val meshes = HashMap<TileXY, GpuMesh>()
    private var grayTexture = 0
    private var ibo = 0
    private var iboGrid = -1
    private var iboCount = 0
    private var lineVbo = 0
    private var lines: List<LineDraw> = emptyList()
    private var linePaths = -1
    private var lineDem = -1
    private var lineBuiltAt = 0L
    private var groundZ = Double.NaN
    private var frameCount = 0L
    private var retrySeen = 0
    private val matrix = FloatArray(16)
    private var uTerrain = IntArray(0)
    private var uLine = IntArray(0)
    private var uSky = -1
    private var uSkyNight = -1
    private var priorLayer: TerrainLayer? = null
    private var fallbackLayer: TerrainLayer? = null
    private val buildingDraw = BuildingDraw()
    private val fleet = TerrainFleet()
    private var buildingTrim = false
    private val buildingView = BuildingView()
    private var loadingBuildings = false
    private val msaa = MsaaFramebuffer(needStencil = false)
    private var lastMsaaCamera: TerrainCamera? = null

    /** Effective hardware MSAA sample count (window surface samples or active ES 3.0 FBO samples). */
    val activeMsaaSamples: Int
        get() = msaa.activeSamples

    override fun onSurfaceCreated(gl: GL10?, config: EGLConfig?) {
        // A new context: every handle of the old one is gone. CPU-side data stays.
        msaa.onSurfaceCreated()
        lastMsaaCamera = null
        images.clear()
        meshes.clear()
        buildingDraw.onSurfaceCreated()
        fleet.onSurfaceCreated()
        grayTexture = 0
        ibo = 0
        iboGrid = -1
        lineVbo = 0
        linePaths = -1
        lineDem = -1
        skyVbo = 0
        failed = false
        terrainProgram =
            program(TerrainShaders.TERRAIN_VERTEX, TerrainShaders.TERRAIN_FRAGMENT, listOf("aPos", "aUv", "aNormal"))
        lineProgram =
            program(TerrainShaders.LINE_VERTEX, TerrainShaders.LINE_FRAGMENT, listOf("aPos", "aDir", "aSide", "aDist"))
        skyProgram = program(TerrainShaders.SKY_VERTEX, TerrainShaders.SKY_FRAGMENT, listOf("aPos"))
        if (failed) return
        uTerrain =
            intArrayOf(
                loc(terrainProgram, "uMvp"),
                loc(terrainProgram, "uFogCenter"),
                loc(terrainProgram, "uFogRange"),
                loc(terrainProgram, "uLight"),
                loc(terrainProgram, "uShade"),
                loc(terrainProgram, "uTex"),
                loc(terrainProgram, "uView"),
                loc(terrainProgram, "uUnder"),
                loc(terrainProgram, "uFade"),
                loc(terrainProgram, "uUv"),
                loc(terrainProgram, "uUv2"),
                loc(terrainProgram, "uNight"),
                loc(terrainProgram, "uMapStyle"),
            )
        uLine =
            intArrayOf(
                loc(lineProgram, "uMvp"),
                loc(lineProgram, "uHalfWidth"),
                loc(lineProgram, "uLift"),
                loc(lineProgram, "uColor"),
                loc(lineProgram, "uDash"),
                loc(lineProgram, "uFogCenter"),
                loc(lineProgram, "uFogRange"),
            )
        uSky = loc(skyProgram, "uView")
        uSkyNight = loc(skyProgram, "uNight")
        skyVbo = buffer(0, TerrainShaders.SKY_QUAD)
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, 0)
        // Tilted ground is seen at a slant; without anisotropic filtering its imagery and labels go soft.
        anisotropy = 1f
        if (GLES20.glGetString(GLES20.GL_EXTENSIONS).orEmpty().contains("GL_EXT_texture_filter_anisotropic")) {
            val m = FloatArray(1)
            GLES20.glGetFloatv(GL_MAX_TEXTURE_MAX_ANISOTROPY_EXT, m, 0)
            anisotropy = m[0].coerceIn(1f, scene.tier.maxAnisotropy)
        }
        // Land without imagery (outside the map's coverage, or failed): plain, hill-shaded and pale, never a flat grey
        // slab.
        grayTexture = solidTexture(0xFFE4E5DF.toInt())
    }

    private fun loc(program: Int, name: String) = GLES20.glGetUniformLocation(program, name)

    private fun program(vs: String, fs: String, attrs: List<String>): Int {
        if (failed) return 0
        return when (val r = ProgramBuilder.build(AndroidShaderApi, vs, fs, attrs)) {
            is ProgramResult.Ok -> r.program
            is ProgramResult.Error -> {
                failed = true
                Log.w(TAG, "Shader ${r.stage}: ${r.log}")
                onError("3D view unavailable on this device (${r.stage} shader: ${r.log})")
                0
            }
        }
    }

    override fun onSurfaceChanged(gl: GL10?, w: Int, h: Int) {
        width = max(1, w)
        height = max(1, h)
        msaa.onSurfaceChanged(width, height)
        GLES20.glViewport(0, 0, width, height)
    }

    override fun onDrawFrame(gl: GL10?) {
        if (failed || scene.closed) {
            msaa.release()
            GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, 0)
            GLES20.glViewport(0, 0, width, height)
            GLES20.glClearColor(0.86f, 0.89f, 0.92f, 1f)
            GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT or GLES20.GL_DEPTH_BUFFER_BIT)
            return
        }
        val tier = scene.tier
        val lowMem = scene.lowMemory || tier == TerrainTier.LOW
        val requestedCam = scene.camera
        val cameraMoving = lastMsaaCamera != null && lastMsaaCamera != requestedCam
        lastMsaaCamera = requestedCam
        val bypassForMotion =
            MsaaFallbackPolicy.shouldBypassForMotion(
                moving = cameraMoving,
                highTier = tier == TerrainTier.HIGH,
            )
        val needSettleFrame =
            bypassForMotion &&
                msaa.wouldUseFallback(
                    width = width,
                    height = height,
                    targetSamples = tier.msaaSamples,
                    lowMemory = lowMem,
                )
        val fboActive =
            msaa.beginFrame(
                width = width,
                height = height,
                targetSamples = tier.msaaSamples,
                lowMemory = lowMem,
                bypass = bypassForMotion,
            )
        var drew = false
        try {
            GLES20.glViewport(0, 0, width, height)
            // Close to the haze at the horizon, for the moment before the sky is drawn or if it cannot be.
            GLES20.glClearColor(0.86f, 0.89f, 0.92f, 1f)
            GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT or GLES20.GL_DEPTH_BUFFER_BIT)
            draw()
            drew = true
        } catch (e: RuntimeException) {
            failed = true
            Log.w(TAG, "Terrain frame failed", e)
            onError("3D view stopped: ${e.message ?: e.javaClass.simpleName}")
        } finally {
            if (fboActive) {
                if (drew) msaa.resolveAndUnbind() else msaa.unbindOnly()
            }
            if (failed || scene.lowMemory || scene.tier == TerrainTier.LOW || scene.closed) {
                msaa.release()
            }
        }
        if (drew && needSettleFrame && !failed && !scene.lowMemory && !scene.closed) {
            scene.requestMotionFrame()
        }
    }

    /** Releases optional multisampling FBO resources on the GL thread (e.g. background or memory trim). */
    fun trim() {
        msaa.release()
    }

    /** Releases optional GL resources on the GL thread during teardown. */
    fun release() {
        msaa.release()
        lastMsaaCamera = null
    }

    private fun draw() {
        frameCount++
        val now = SystemClock.uptimeMillis()
        val retry = scene.retryVersion.get()
        if (retry != retrySeen) {
            retrySeen = retry
            images.values.forEach {
                if (it.gray) {
                    it.texture = 0
                    it.gray = false
                    it.shownAt = NOT_SHOWN
                }
            }
        }
        val tier = scene.tier
        val density = scene.density
        val hDp = height / density.toDouble()
        val map = if (scene.national) TerrainLayer.MAP else TerrainLayer.RELIEF
        val layer = if (scene.satellite) TerrainLayer.PHOTO else map
        if (layer != priorLayer) {
            fallbackLayer = priorLayer
            priorLayer = layer
        }
        val other = fallbackLayer ?: if (layer == TerrainLayer.PHOTO) map else TerrainLayer.PHOTO
        val night = if (scene.dark) 1f else 0f
        val requested = scene.camera
        val zi = tier.targetImageryZoom(requested.zoom, density)
        val zd = TerrainScale.demZoom(zi)
        val heights = scene.heights
        val frame = scene.frame

        // Orbit around the real ground under the target, easing so the view does not jump as finer heights arrive.
        val ground = heights.worldZ(requested.targetX, requested.targetY, zd)
        var animating = false
        if (ground != null) {
            groundZ = if (groundZ.isNaN()) ground else TerrainScale.ease(groundZ, ground, 0.35)
            if (abs(groundZ - ground) > 0.5) animating = true else groundZ = ground
        }
        val cam =
            requested.copy(targetZ = if (groundZ.isNaN()) 0.0 else groundZ).clearOfGround(hDp) { x, y ->
                heights.worldZ(x, y, zd)
            }

        // Tiles of mixed levels: sharp where the ground is near, coarse far off, the whole view within the budget.
        val coverage =
            ViewCoverage.lod(
                frame,
                cam,
                width,
                height,
                density,
                tier.tileBudget,
                tier.splitPx(density),
                tier.imageryMaxZoom,
            )
        val wantedTiles = coverage.tiles
        val keys = wantedTiles.map { TileKey(layer, it) }
        // Buildings, bridges, vehicles and draped routes follow the finest land in use around the target.
        val zdNear = max(zd, TerrainScale.demZoom(wantedTiles.maxOfOrNull { it.z } ?: zi))
        val coarse = wantedTiles.map {
            TileKey(TerrainLayer.ELEVATION, it.parent(max(0, TerrainScale.demZoom(it.z) - 3)))
        }
        val fine = wantedTiles.map { TileKey(TerrainLayer.ELEVATION, it.parent(TerrainScale.demZoom(it.z))) }
        // Never more than the cache holds, or wanted tiles would push each other out and load again and again.
        scene.elevation.want((coarse + fine).distinct().take(tier.elevationCapacity))
        val previews =
            TileFallback.previews(
                    wantedTiles,
                    tier.previews,
                    unavailable = { t ->
                        val key = TileKey(layer, t)
                        images[key]?.gray ?: (scene.imagery.isAbsent(key) || scene.imagery.isFailed(key))
                    },
                ) { t ->
                    images[TileKey(layer, t)]?.let { it.texture != 0 && !it.gray } == true
                }
                .map { TileKey(layer, it) }
        scene.imagery.want(previews + keys.filter { (images[it]?.texture ?: 0) == 0 })

        // Uploads and mesh builds are budgeted per frame to keep gestures smooth.
        var uploads = tier.uploadsPerFrame
        var meshBudget = tier.meshesPerFrame
        var pending = false
        val grid = tier.grid
        // Before any mesh is built: meshes of another grid size are freed and rebuilt cleanly.
        ensureIndices(grid)
        for (key in previews + keys) {
            val img = images.getOrPut(key) { GpuImage(key) }
            img.lastUsed = frameCount
            if (img.texture != 0) continue
            if (uploads > 0) {
                val bitmap = scene.imagery.take(key)
                if (bitmap != null) {
                    val tex = upload(bitmap)
                    if (tex != 0) {
                        img.texture = tex
                        img.gray = false
                        img.shownAt = NOT_SHOWN
                        uploads--
                    }
                    continue
                }
            } else if (scene.imagery.get(key) != null) {
                pending = true
            }
            if (scene.imagery.isAbsent(key) || scene.imagery.isFailed(key)) {
                img.texture = grayTexture
                img.gray = true
                // Re-evaluate the parent request even if the camera and fleet are still.
                pending = true
            }
        }
        for (t in wantedTiles) {
            val m = meshes.getOrPut(t) { GpuMesh(t) }
            m.lastUsed = frameCount
            val dz = TerrainScale.demZoom(t.z)
            val best =
                (dz downTo max(0, dz - 5)).firstOrNull { z ->
                    scene.elevation.get(TileKey(TerrainLayer.ELEVATION, t.parent(z))) != null
                } ?: continue
            if (best <= m.demZoom && m.grid == grid) continue
            if (meshBudget <= 0) {
                pending = true
                continue
            }
            meshBudget--
            val data = TileMesh.build(frame, t, grid) { x, y -> heights.metres(x, y, best) } ?: continue
            m.vbo = buffer(m.vbo, data)
            m.demZoom = best
            m.grid = grid
        }
        // Parents stay while there is room: a zoom in shows them at once, cut to the new tiles, until those come.
        var room = scene.gpuTileCap - keys.size - previews.size
        for (t in wantedTiles) {
            if (room <= 0) break
            for (a in TileFallback.ancestors(t, 2)) {
                val img = images[TileKey(layer, a)]?.takeIf { it.texture != 0 && !it.gray } ?: continue
                if (img.lastUsed != frameCount && room > 0) {
                    img.lastUsed = frameCount
                    meshes[a]?.lastUsed = frameCount
                    room--
                }
            }
        }

        val state =
            object : TileState {
                override fun hasMesh(t: TileXY) = meshes[t]?.let { it.vbo != 0 && it.grid == grid } == true

                override fun hasImage(layer: TerrainLayer, t: TileXY) =
                    images[TileKey(layer, t)]?.let { it.texture != 0 && !it.gray } == true
            }
        val plan = TileFallback.plan(wantedTiles, layer, other, state)

        val mvp = cam.viewProjection(width, height, density)
        for (i in 0..15) matrix[i] = mvp[i].toFloat()
        val view = TerrainShaders.view(cam.pitchDeg, height)
        drawSky(view, night)
        GLES20.glEnable(GLES20.GL_DEPTH_TEST)
        GLES20.glDepthFunc(GLES20.GL_LEQUAL)
        GLES20.glDepthMask(true)
        GLES20.glDisable(GLES20.GL_BLEND)
        GLES20.glUseProgram(terrainProgram)
        GLES20.glUniformMatrix4fv(uTerrain[0], 1, false, matrix, 0)
        GLES20.glUniform2f(uTerrain[1], coverage.centerX.toFloat(), coverage.centerY.toFloat())
        GLES20.glUniform2f(uTerrain[2], coverage.hazeStart.toFloat(), coverage.hazeEnd.toFloat())
        GLES20.glUniform3f(uTerrain[3], -0.45f, 0.55f, 0.70f)
        GLES20.glUniform1i(uTerrain[5], 0)
        GLES20.glUniform4f(uTerrain[6], view[0], view[1], view[2], view[3])
        GLES20.glUniform1i(uTerrain[7], 1)
        GLES20.glUniform1f(uTerrain[11], night)
        GLES20.glBindBuffer(GLES20.GL_ELEMENT_ARRAY_BUFFER, ibo)
        val stride = TileMesh.STRIDE * 4
        for (d in plan.draws) {
            val mesh = meshes[d.mesh] ?: continue
            if (mesh.vbo == 0 || mesh.grid != grid) continue
            mesh.lastUsed = frameCount
            val top = d.top?.let { images[it] }?.takeIf { it.texture != 0 && !it.gray }
            top?.lastUsed = frameCount
            val topTexture = top?.texture ?: grayTexture
            val topUv = if (top != null) TileFallback.uv(d.mesh, top.key.tile) else TileFallback.IDENTITY
            var fade = 1f
            var under: GpuImage? = null
            var underTexture = topTexture
            var underUv = topUv
            if (top != null) {
                if (top.shownAt == NOT_SHOWN) {
                    top.shownAt = if (d.fadeIn) now else now - TileFallback.FADE_MS
                }
                if (d.fadeIn) {
                    fade = TileFallback.fade(now - top.shownAt)
                    if (fade < 1f) {
                        pending = true
                        under = d.under?.let { images[it] }?.takeIf { it.texture != 0 && !it.gray }
                        under?.lastUsed = frameCount
                        underTexture = under?.texture ?: grayTexture
                        underUv = if (under != null) TileFallback.uv(d.mesh, under.key.tile) else TileFallback.IDENTITY
                    }
                }
            }
            // Imagery carries its own shading; plain land needs the full hill shade to read as relief.
            GLES20.glUniform1f(uTerrain[4], TileFallback.blendShade(top?.key?.layer, under?.key?.layer, fade))
            GLES20.glUniform1f(uTerrain[8], fade)
            GLES20.glUniform4f(uTerrain[9], topUv[0], topUv[1], topUv[2], topUv[3])
            GLES20.glUniform4f(uTerrain[10], underUv[0], underUv[1], underUv[2], underUv[3])
            GLES20.glUniform2f(uTerrain[12], tileColorStyle(top?.key?.layer), tileColorStyle(under?.key?.layer))
            GLES20.glActiveTexture(GLES20.GL_TEXTURE1)
            GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, underTexture)
            GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
            GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, topTexture)
            GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, mesh.vbo)
            GLES20.glEnableVertexAttribArray(0)
            GLES20.glVertexAttribPointer(0, 3, GLES20.GL_FLOAT, false, stride, 0)
            GLES20.glEnableVertexAttribArray(1)
            GLES20.glVertexAttribPointer(1, 2, GLES20.GL_FLOAT, false, stride, 12)
            GLES20.glEnableVertexAttribArray(2)
            GLES20.glVertexAttribPointer(2, 3, GLES20.GL_FLOAT, false, stride, 20)
            GLES20.glDrawElements(GLES20.GL_TRIANGLES, iboCount, GLES20.GL_UNSIGNED_SHORT, 0)
        }
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
        GLES20.glDisableVertexAttribArray(1)
        GLES20.glDisableVertexAttribArray(2)
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, 0)
        GLES20.glBindBuffer(GLES20.GL_ELEMENT_ARRAY_BUFFER, 0)
        val drawn = keys.size - plan.holes

        if (drawBuildings(cam, zdNear, coverage, view, layer)) pending = true
        var fleetMoving = false
        scene.traffic?.let { traffic ->
            fleetMoving =
                fleet.draw(
                    traffic.vehiclesList,
                    traffic.t,
                    frame,
                    cam,
                    matrix,
                    height = { lon, lat, _ -> scene.heights.metres(frame.x(lon), frame.y(lat), zdNear) },
                    nowMs = SystemClock.elapsedRealtime(),
                    lowMemory = scene.lowMemory,
                    underground = scene.underground,
                    decks = scene.bridges.decks,
                    tunnels = scene.tunnels,
                    widthPx = width,
                    heightPx = height,
                    density = density,
                    focusTripId = scene.focusTripId,
                    deferBadges = true,
                    own = scene.own,
                )
        }
        drawLines(cam, zdNear, coverage)
        if (fleet.drawBadges()) fleetMoving = true
        if (fleetMoving && !pending && !animating) scene.requestMotionFrame()
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, 0)
        evict()
        if (GLES20.glGetError() == GLES20.GL_OUT_OF_MEMORY) {
            scene.reduce()
            buildingTrim = true
        }

        val st = scene.imagery.status()
        val ds = scene.elevation.status()
        scene.publish(
            TerrainFrameInfo(
                camera = cam,
                widthPx = width,
                heightPx = height,
                loading = st.loading + ds.loading,
                failed = st.failed + ds.failed,
                drawnTiles = drawn,
                wantedTiles = keys.size,
                noElevation = ds.loading == 0 && drawn == 0 && ground == null,
            ),
        )
        if (pending || animating) scene.requestRender()
    }

    /**
     * swissBUILDINGS3D round the middle of the view, after the land (depth on) and before the lines. A building stands
     * only once its cell is decoded and the land under it loaded; until then the land alone is drawn.
     */
    private fun drawBuildings(
        cam: TerrainCamera,
        zd: Int,
        coverage: Coverage,
        view: FloatArray,
        layer: TerrainLayer,
    ): Boolean {
        val source = scene.buildingSource
        if (buildingTrim) {
            buildingTrim = false
            buildingDraw.trim()
            fleet.trim()
        }
        val visibility =
            if (scene.buildings) {
                BuildingRules.terrainVisibility(cam.zoom, cam.pitchDeg, baseHasBuildings = layer != TerrainLayer.RELIEF)
            } else 0f
        val frame = scene.frame
        val now = SystemClock.uptimeMillis()
        val saver = scene.buildingsSaver || scene.lowMemory
        val radius = BuildingCells.radius(cam.zoom, saver)
        val cells =
            if (visibility > 0f) {
                loadingBuildings = true
                buildingView.update(frame, cam, width, height, scene.density, radius)
                source.want(buildingView, saver)
            } else {
                if (loadingBuildings) source.idle()
                loadingBuildings = false
                emptyList()
            }
        val radiusWorld = frame.z(radius, cam.targetY).toFloat()
        val dem = scene.demVersion.get()
        val heights = scene.heights
        for (i in 0 until cells.size) {
            val d = cells[i]
            // Again when finer land arrives, but not more than every 1.5 s a cell.
            if (d.demVersion != dem && !d.grounding && (d.vertices == null || now - d.groundedAt > 1500)) {
                source.ground(d, dem) { x, y -> heights.metres(x, y, zd) }
            }
        }
        val solids = scene.bridges.want(cam, zd, dem, scene.lowMemory)
        if (cells.isEmpty() && solids.isEmpty()) {
            buildingDraw.idle()
            return false
        }
        GLES20.glEnable(GLES20.GL_DEPTH_TEST)
        GLES20.glDepthMask(true)
        return buildingDraw.draw(
            cells,
            solids,
            matrix,
            view,
            coverage.centerX.toFloat(),
            coverage.centerY.toFloat(),
            coverage.hazeStart.toFloat(),
            coverage.hazeEnd.toFloat(),
            cam.targetX.toFloat(),
            cam.targetY.toFloat(),
            radiusWorld,
            visibility,
            scene.satellite,
            BuildingRules.maxTriangles(scene.lowMemory),
            BuildingRules.gpuBudget(scene.lowMemory),
            now,
            dark = scene.dark,
            budgetCutoff = buildingView.cutoffWorld,
        )
    }

    /** The sky and haze behind everything; it writes no depth. */
    private fun drawSky(view: FloatArray, night: Float) {
        if (skyVbo == 0) return
        GLES20.glDisable(GLES20.GL_DEPTH_TEST)
        GLES20.glDepthMask(false)
        GLES20.glDisable(GLES20.GL_BLEND)
        // Arrays left on by the line pass would otherwise still point into another buffer.
        for (i in 1..3) GLES20.glDisableVertexAttribArray(i)
        GLES20.glUseProgram(skyProgram)
        GLES20.glUniform4f(uSky, view[0], view[1], view[2], view[3])
        GLES20.glUniform1f(uSkyNight, night)
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, skyVbo)
        GLES20.glEnableVertexAttribArray(0)
        GLES20.glVertexAttribPointer(0, 2, GLES20.GL_FLOAT, false, 8, 0)
        GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, 0)
        GLES20.glDepthMask(true)
    }

    private fun drawLines(cam: TerrainCamera, zd: Int, coverage: Coverage) {
        val paths = scene.paths
        val pv = scene.pathsVersion.get()
        val dv = scene.demVersion.get()
        val now = SystemClock.uptimeMillis()
        if (pv != linePaths || (dv != lineDem && now - lineBuiltAt > 400)) {
            rebuildLines(paths, zd)
            linePaths = pv
            lineDem = dv
            lineBuiltAt = now
        } else if (dv != lineDem) scene.requestRender()
        if (lines.isEmpty() || lineVbo == 0) return
        GLES20.glUseProgram(lineProgram)
        GLES20.glUniformMatrix4fv(uLine[0], 1, false, matrix, 0)
        GLES20.glUniform2f(uLine[5], coverage.centerX.toFloat(), coverage.centerY.toFloat())
        GLES20.glUniform2f(uLine[6], coverage.hazeStart.toFloat(), coverage.hazeEnd.toFloat())
        val perDp = cam.unitsPerDp
        GLES20.glUniform1f(uLine[2], (perDp * 1.5 + 1.0).toFloat())
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, lineVbo)
        val stride = RIBBON_STRIDE * 4
        GLES20.glEnableVertexAttribArray(0)
        GLES20.glVertexAttribPointer(0, 3, GLES20.GL_FLOAT, false, stride, 0)
        GLES20.glEnableVertexAttribArray(1)
        GLES20.glVertexAttribPointer(1, 2, GLES20.GL_FLOAT, false, stride, 12)
        GLES20.glEnableVertexAttribArray(2)
        GLES20.glVertexAttribPointer(2, 1, GLES20.GL_FLOAT, false, stride, 20)
        GLES20.glEnableVertexAttribArray(3)
        GLES20.glVertexAttribPointer(3, 1, GLES20.GL_FLOAT, false, stride, 24)
        GLES20.glEnable(GLES20.GL_BLEND)
        GLES20.glBlendFunc(GLES20.GL_SRC_ALPHA, GLES20.GL_ONE_MINUS_SRC_ALPHA)
        GLES20.glDepthMask(false)
        // Hidden behind a ridge: faint. In sight: a white casing, then the colour.
        for (pass in 0..2) {
            GLES20.glDepthFunc(if (pass == 0) GLES20.GL_GREATER else GLES20.GL_LEQUAL)
            for (l in lines) {
                val casing = pass == 1
                val width = if (casing) l.widthDp + 3f else l.widthDp
                GLES20.glUniform1f(uLine[1], (width / 2.0 * perDp).toFloat())
                val c = l.color
                val alpha =
                    when (pass) {
                        0 -> 0.3f
                        1 -> 0.9f
                        else -> ((c ushr 24) and 255) / 255f
                    }
                if (casing) GLES20.glUniform4f(uLine[3], 1f, 1f, 1f, alpha)
                else
                    GLES20.glUniform4f(
                        uLine[3],
                        ((c shr 16) and 255) / 255f,
                        ((c shr 8) and 255) / 255f,
                        (c and 255) / 255f,
                        alpha,
                    )
                GLES20.glUniform1f(uLine[4], if (l.dashed && !casing) (perDp * 14).toFloat() else 0f)
                GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, l.first, l.count)
            }
        }
        GLES20.glDepthMask(true)
        GLES20.glDepthFunc(GLES20.GL_LEQUAL)
        GLES20.glDisable(GLES20.GL_BLEND)
        GLES20.glDisableVertexAttribArray(2)
        GLES20.glDisableVertexAttribArray(3)
    }

    private fun rebuildLines(paths: List<TerrainPath>, zd: Int) {
        val frame = scene.frame
        val heights = scene.heights
        // About two elevation pixels a step, so a line bends with the valleys it crosses.
        val step = TileMath.size(zd) / 256.0 * 2.0
        val budgets = Drape.budgets(paths.map { TerrainRoutes.length(it) * Mercator.stretch(it.lats[0]) / step })
        val chunks = ArrayList<FloatArray>()
        val draws = ArrayList<LineDraw>()
        var offset = 0
        paths.forEachIndexed { i, p ->
            val world = Drape.densify(frame, p, step, budgets[i].coerceAtMost(MAX_DRAPED_POINTS))
            val (data, strips) =
                Drape.ribbon(world) { x, y -> heights.metres(x, y, 13, 13)?.let { h -> frame.z(h, y) } }
            if (strips.isEmpty()) return@forEachIndexed
            chunks += data
            for (s in strips) draws += LineDraw(offset + s[0], s[1], p.color, p.dashed, p.widthDp)
            offset += data.size / RIBBON_STRIDE
        }
        // Walks first, then rides and trails on top.
        lines = draws.sortedBy { if (it.widthDp < 5f) 0 else 1 }
        if (offset == 0) {
            lines = emptyList()
            return
        }
        val all = FloatArray(offset * RIBBON_STRIDE)
        var o = 0
        for (c in chunks) {
            c.copyInto(all, o)
            o += c.size
        }
        lineVbo = buffer(lineVbo, all)
    }

    private fun evict() {
        val cap = scene.gpuTileCap
        if (images.size > cap) {
            for (key in TileFallback.evictOldest(images.mapValues { it.value.lastUsed }, cap, frameCount)) {
                val img = images.remove(key) ?: continue
                if (img.texture != 0 && !img.gray) GLES20.glDeleteTextures(1, intArrayOf(img.texture), 0)
            }
        }
        if (meshes.size > cap) {
            for (tile in TileFallback.evictOldest(meshes.mapValues { it.value.lastUsed }, cap, frameCount)) {
                val mesh = meshes.remove(tile) ?: continue
                if (mesh.vbo != 0) GLES20.glDeleteBuffers(1, intArrayOf(mesh.vbo), 0)
            }
        }
    }

    private fun ensureIndices(grid: Int) {
        if (iboGrid == grid && ibo != 0) return
        val idx = TileMesh.indices(grid)
        val buf = ByteBuffer.allocateDirect(idx.size * 2).order(ByteOrder.nativeOrder()).asShortBuffer().put(idx)
        buf.position(0)
        if (ibo == 0) ibo = gen { GLES20.glGenBuffers(1, it, 0) }
        GLES20.glBindBuffer(GLES20.GL_ELEMENT_ARRAY_BUFFER, ibo)
        GLES20.glBufferData(GLES20.GL_ELEMENT_ARRAY_BUFFER, idx.size * 2, buf, GLES20.GL_STATIC_DRAW)
        GLES20.glBindBuffer(GLES20.GL_ELEMENT_ARRAY_BUFFER, 0)
        // Meshes of the old grid size no longer match these indices; free their VBOs immediately.
        if (iboGrid != -1) {
            val it = meshes.values.iterator()
            while (it.hasNext()) {
                val m = it.next()
                if (m.grid != grid) {
                    if (m.vbo != 0) GLES20.glDeleteBuffers(1, intArrayOf(m.vbo), 0)
                    it.remove()
                }
            }
        }
        iboGrid = grid
        iboCount = idx.size
    }

    private fun buffer(existing: Int, data: FloatArray): Int {
        val fb: FloatBuffer =
            ByteBuffer.allocateDirect(data.size * 4).order(ByteOrder.nativeOrder()).asFloatBuffer().put(data)
        fb.position(0)
        val id = if (existing != 0) existing else gen { GLES20.glGenBuffers(1, it, 0) }
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, id)
        GLES20.glBufferData(GLES20.GL_ARRAY_BUFFER, data.size * 4, fb, GLES20.GL_STATIC_DRAW)
        return id
    }

    private fun upload(bitmap: Bitmap): Int {
        if (bitmap.isRecycled) return 0
        val id = gen { GLES20.glGenTextures(1, it, 0) }
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, id)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR_MIPMAP_LINEAR)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE)
        if (anisotropy > 1f) GLES20.glTexParameterf(GLES20.GL_TEXTURE_2D, GL_TEXTURE_MAX_ANISOTROPY_EXT, anisotropy)
        try {
            GLUtils.texImage2D(GLES20.GL_TEXTURE_2D, 0, bitmap, 0)
            GLES20.glGenerateMipmap(GLES20.GL_TEXTURE_2D)
        } finally {
            bitmap.recycle()
        }
        return id
    }

    private fun solidTexture(argb: Int): Int {
        val id = gen { GLES20.glGenTextures(1, it, 0) }
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, id)
        val px =
            ByteBuffer.allocateDirect(4)
                .put(byteArrayOf((argb shr 16).toByte(), (argb shr 8).toByte(), argb.toByte(), -1))
        px.position(0)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_NEAREST)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_NEAREST)
        GLES20.glTexImage2D(
            GLES20.GL_TEXTURE_2D,
            0,
            GLES20.GL_RGBA,
            1,
            1,
            0,
            GLES20.GL_RGBA,
            GLES20.GL_UNSIGNED_BYTE,
            px,
        )
        return id
    }

    private inline fun gen(block: (IntArray) -> Unit): Int {
        val a = IntArray(1)
        block(a)
        return a[0]
    }
}
