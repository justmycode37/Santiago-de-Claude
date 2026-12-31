package app.omniroute.santiago.terrain

import android.opengl.GLES20
import android.util.Log
import app.omniroute.santiago.bridges.DeckIndex
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.map.OwnInTerrain
import app.omniroute.santiago.map.TunnelNetwork
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer

private const val TAG = "TerrainFleet"

/** GLSL ES 1.00: world position and a lit vertex colour; no texture, no fog (bodies are near). */
internal object TerrainFleetShaders {
    const val VERTEX =
        """
uniform mat4 uMvp;
attribute vec3 aPos;
attribute vec4 aColor;
varying vec4 vColor;
void main() {
    vColor = aColor;
    gl_Position = uMvp * vec4(aPos, 1.0);
}
"""

    const val FRAGMENT =
        """
precision mediump float;
varying vec4 vColor;
void main() {
    gl_FragColor = vColor;
}
"""
}

/**
 * Live vehicle bodies and sparse GL mode/line badges in the tilted terrain view, the 3D twin of the main map's
 * VehicleRenderer3d + VehicleDrawing badges. Owned by the GL thread: call [onSurfaceCreated] for every new context,
 * [draw] each frame after buildings (depth test on), and [drawBadges] after draped route lines when [deferBadges] is
 * used. Bounded buffers and texture cache; no per-frame allocations.
 */
internal class TerrainFleet(
    private val engineNow: () -> Double = EngineClock::engineNow,
) {
    private val motions = TerrainFleetMotions()
    private val badgePlanner = TerrainFleetBadgePlanner()
    private val badgeGl = TerrainFleetBadgeGl()
    private var geometry: TerrainFleetGeometry? = null
    private var staging: FloatBuffer? = null
    private var program = 0
    private var failed = false
    private var uMvp = -1
    private var triangleVbo = 0
    private var lineVbo = 0
    private var maxLineWidth = 1f
    private var frameSequence = 0L
    private val glRange = FloatArray(2)
    private val glIds = IntArray(2)

    private var hasDeferredBadges = false
    private var deferredWidthPx = 0
    private var deferredHeightPx = 0
    private var deferredDensity = 1f
    private var deferredLowMemory = false

    private var activeFrame: WorldFrame? = null
    private var activeHeight: ((Double, Double, Boolean) -> Double?)? = null
    private val groundWorldZLookup: (Double, Double) -> Double? = { wx, wy ->
        val f = activeFrame
        val h = activeHeight
        if (f == null || h == null) {
            null
        } else {
            h(f.lon(wx), f.lat(wy), false)?.takeIf { it.isFinite() }?.let { metres -> f.z(metres, wy) }
        }
    }

    /** A new GL context: every handle of the old one is gone. */
    fun onSurfaceCreated() {
        program = 0
        failed = false
        triangleVbo = 0
        lineVbo = 0
        maxLineWidth = 1f
        hasDeferredBadges = false
        badgePlanner.clear()
        badgeGl.onSurfaceCreated()
    }

    /** Frees cached GL badge textures not drawn in the active frame on memory pressure. */
    fun trim() {
        badgeGl.trim()
    }

    private fun ensureGl(): Boolean {
        if (failed) return false
        if (program == 0) {
            when (
                val r =
                    ProgramBuilder.build(
                        AndroidShaderApi,
                        TerrainFleetShaders.VERTEX,
                        TerrainFleetShaders.FRAGMENT,
                        ATTRS,
                    )
            ) {
                is ProgramResult.Ok -> program = r.program
                is ProgramResult.Error -> {
                    failed = true
                    Log.w(TAG, "Fleet shader ${r.stage}: ${r.log}")
                    return false
                }
            }
            uMvp = GLES20.glGetUniformLocation(program, "uMvp")
            GLES20.glGetFloatv(GLES20.GL_ALIASED_LINE_WIDTH_RANGE, glRange, 0)
            maxLineWidth = glRange[1].takeIf { it.isFinite() && it >= 1f } ?: 1f
        }
        if (triangleVbo == 0 && lineVbo == 0) {
            GLES20.glGenBuffers(2, glIds, 0)
            triangleVbo = glIds[0]
            lineVbo = glIds[1]
            if (triangleVbo == 0 || lineVbo == 0) {
                failed = true
                return false
            }
        } else if (triangleVbo == 0) {
            GLES20.glGenBuffers(1, glIds, 0)
            triangleVbo = glIds[0]
            if (triangleVbo == 0) {
                failed = true
                return false
            }
        } else if (lineVbo == 0) {
            GLES20.glGenBuffers(1, glIds, 0)
            lineVbo = glIds[0]
            if (lineVbo == 0) {
                failed = true
                return false
            }
        }
        return true
    }

    /**
     * Draws [vehicles] near the camera. [height] gives physical metres at a point (bridge decks included) or null;
     * [nowMs] is SystemClock.elapsedRealtime(); [underground] or [tunnels], if given, marks tunnel rail cars (drawn at
     * half opacity with faded/deprioritized badges). Returns true while a drawn body moves or a winning badge still
     * awaits its budgeted raster/upload frame.
     */
    fun draw(
        vehicles: List<kante.v1.Vehicle>,
        engineTime: Int?,
        frame: WorldFrame,
        camera: TerrainCamera,
        matrix: FloatArray,
        height: (lon: Double, lat: Double, rail: Boolean) -> Double?,
        nowMs: Long,
        lowMemory: Boolean,
        underground: ((lon: Double, lat: Double) -> Boolean)? = null,
        decks: DeckIndex? = null,
        tunnels: TunnelNetwork? = null,
        widthPx: Int = 0,
        heightPx: Int = 0,
        density: Float = 1f,
        focusTripId: String? = null,
        deferBadges: Boolean = false,
        own: OwnInTerrain.Frame? = null,
    ): Boolean {
        hasDeferredBadges = false
        badgePlanner.clear()
        if (vehicles.isEmpty() || !TerrainFleetRules.visible(camera)) {
            TerrainOverlaySync.clearBadges(frame, nowMs)
            return false
        }
        return try {
            frameSequence++
            val lat = frame.lat(camera.targetY)
            val lon = frame.lon(camera.targetX)
            val entries =
                motions.update(
                    vehicles,
                    engineTime,
                    lat,
                    lon,
                    TerrainFleetRules.radius(camera.zoom),
                    TerrainFleetRules.maxVehicles(lowMemory),
                    nowMs,
                )
            if (entries.isEmpty()) {
                TerrainOverlaySync.clearBadges(frame, nowMs)
                return false
            }
            val cap = TerrainFleetRules.maxCars(lowMemory)
            val mesh = geometry?.takeIf { it.maxCars == cap } ?: TerrainFleetGeometry(cap).also { geometry = it }
            val animating =
                mesh.build(
                    entries,
                    frame,
                    camera,
                    matrix,
                    height,
                    engineNow(),
                    nowMs,
                    underground = underground,
                    decks = decks,
                    tunnels = tunnels,
                    own = own,
                )
            if (mesh.triangleVertices == 0) {
                TerrainOverlaySync.clearBadges(frame, nowMs)
                return animating
            }
            if (!ensureGl()) {
                TerrainOverlaySync.clearBadges(frame, nowMs)
                return false
            }
            render(mesh, matrix, density)
            if (widthPx > 0 && heightPx > 0) {
                val hudKeepouts = TerrainOverlaySync.hardKeepoutsFor(frame, widthPx, heightPx, density)
                val majorStops = TerrainOverlaySync.majorStopKeepoutsFor(frame, widthPx, heightPx)
                activeFrame = frame
                activeHeight = height
                val planned =
                    try {
                        badgePlanner.plan(
                            geometry = mesh,
                            cam = camera,
                            matrix = matrix,
                            widthPx = widthPx,
                            heightPx = heightPx,
                            density = density,
                            lowMemory = lowMemory,
                            frameNumber = frameSequence,
                            focusTripId = focusTripId,
                            dimensions = badgeGl.dimensionLookup(density),
                            hudKeepouts = hudKeepouts,
                            majorStopKeepouts = majorStops,
                            groundWorldZ = groundWorldZLookup,
                        )
                    } finally {
                        activeFrame = null
                        activeHeight = null
                    }
                if (planned > 0) {
                    TerrainOverlaySync.publishPlacedBadges(
                        frame,
                        badgePlanner,
                        camera,
                        widthPx,
                        heightPx,
                        density,
                        nowMs,
                    )
                    deferredWidthPx = widthPx
                    deferredHeightPx = heightPx
                    deferredDensity = density
                    deferredLowMemory = lowMemory
                    hasDeferredBadges = true
                    if (!deferBadges) {
                        val moreBadges = drawBadges()
                        return animating || moreBadges
                    }
                } else {
                    TerrainOverlaySync.clearBadges(frame, nowMs)
                }
            } else {
                TerrainOverlaySync.clearBadges(frame, nowMs)
            }
            animating
        } catch (e: RuntimeException) {
            // A bad vehicle or a driver hiccup costs the bodies of one frame, never the map.
            hasDeferredBadges = false
            badgePlanner.clear()
            TerrainOverlaySync.clearBadges(frame, nowMs)
            Log.w(TAG, "Fleet frame skipped", e)
            false
        }
    }

    /**
     * Renders the badges planned during [draw] when [deferBadges] was true (so floating badges sit unbroken over 3D
     * buildings, terrain, and draped route ribbons, matching web live-vehicles.ts). Returns true when a winning badge
     * still awaits its next budgeted raster/upload frame.
     */
    fun drawBadges(): Boolean {
        if (!hasDeferredBadges) return false
        hasDeferredBadges = false
        return try {
            badgeGl.render(badgePlanner, deferredWidthPx, deferredHeightPx, deferredDensity, deferredLowMemory)
            badgeGl.pending
        } catch (e: RuntimeException) {
            Log.w(TAG, "Fleet badges skipped", e)
            false
        } finally {
            badgePlanner.clear()
        }
    }

    private fun buffer(floats: Int): FloatBuffer {
        val have = staging
        if (have != null && have.capacity() >= floats) return have
        val size = maxOf(floats, (have?.capacity() ?: 0) * 2, 4096)
        return ByteBuffer.allocateDirect(size * 4).order(ByteOrder.nativeOrder()).asFloatBuffer().also { staging = it }
    }

    private fun upload(vbo: Int, data: FloatArray, vertices: Int) {
        val floats = vertices * TerrainFleetGeometry.STRIDE
        val b = buffer(floats)
        b.clear()
        b.put(data, 0, floats)
        b.position(0)
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, vbo)
        // Orphan each frame: the driver never waits for last frame's draw.
        GLES20.glBufferData(GLES20.GL_ARRAY_BUFFER, floats * 4, b, GLES20.GL_STREAM_DRAW)
    }

    private fun bindAndDraw(mode: Int, vertices: Int) {
        val stride = TerrainFleetGeometry.STRIDE * 4
        GLES20.glEnableVertexAttribArray(0)
        GLES20.glVertexAttribPointer(0, 3, GLES20.GL_FLOAT, false, stride, 0)
        GLES20.glEnableVertexAttribArray(1)
        GLES20.glVertexAttribPointer(1, 4, GLES20.GL_FLOAT, false, stride, 12)
        GLES20.glDrawArrays(mode, 0, vertices)
    }

    private fun render(mesh: TerrainFleetGeometry, matrix: FloatArray, density: Float) {
        GLES20.glUseProgram(program)
        GLES20.glUniformMatrix4fv(uMvp, 1, false, matrix, 0)
        GLES20.glEnable(GLES20.GL_DEPTH_TEST)
        GLES20.glDepthFunc(GLES20.GL_LEQUAL)
        GLES20.glDepthMask(true)
        GLES20.glDisable(GLES20.GL_CULL_FACE)
        GLES20.glEnable(GLES20.GL_BLEND)
        GLES20.glBlendFunc(GLES20.GL_SRC_ALPHA, GLES20.GL_ONE_MINUS_SRC_ALPHA)
        // Faces pushed back a little so the outlines on their edges win the depth test.
        GLES20.glEnable(GLES20.GL_POLYGON_OFFSET_FILL)
        GLES20.glPolygonOffset(1f, 1f)
        for (i in 2..3) GLES20.glDisableVertexAttribArray(i)
        upload(triangleVbo, mesh.triangles, mesh.triangleVertices)
        bindAndDraw(GLES20.GL_TRIANGLES, mesh.triangleVertices)
        GLES20.glDisable(GLES20.GL_POLYGON_OFFSET_FILL)
        if (mesh.lineVertices > 0) {
            upload(lineVbo, mesh.lines, mesh.lineVertices)
            val lineW = (1.15f * density.coerceAtLeast(1f)).coerceIn(1f, minOf(maxLineWidth, 2.5f))
            GLES20.glLineWidth(lineW)
            bindAndDraw(GLES20.GL_LINES, mesh.lineVertices)
            if (lineW != 1f) GLES20.glLineWidth(1f)
        }
        GLES20.glDisableVertexAttribArray(1)
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, 0)
        GLES20.glDisable(GLES20.GL_BLEND)
    }

    companion object {
        private val ATTRS = listOf("aPos", "aColor")
    }
}
