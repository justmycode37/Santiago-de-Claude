package app.omniroute.santiago.terrain

import android.opengl.GLES20
import android.util.Log
import app.omniroute.santiago.kante.EngineClock
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer

private const val TAG = "TerrainFleet"

/** GLSL ES 1.00: world position and a lit vertex colour; no texture, no fog (bodies are near). */
internal object TerrainFleetShaders {
    const val VERTEX = """
uniform mat4 uMvp;
attribute vec3 aPos;
attribute vec4 aColor;
varying vec4 vColor;
void main() {
    vColor = aColor;
    gl_Position = uMvp * vec4(aPos, 1.0);
}
"""

    const val FRAGMENT = """
precision mediump float;
varying vec4 vColor;
void main() {
    gl_FragColor = vColor;
}
"""
}

/**
 * Live vehicle bodies in the tilted terrain view, the 3D twin of the main map's VehicleRenderer3d.
 * Owned by the GL thread: call [onSurfaceCreated] for every new context, [draw] each frame after the
 * buildings (depth test on). Bounded buffers; nothing is fetched or stored.
 */
internal class TerrainFleet(
    private val engineNow: () -> Double = EngineClock::engineNow,
) {
    private val motions = TerrainFleetMotions()
    private var geometry: TerrainFleetGeometry? = null
    private var staging: FloatBuffer? = null
    private var program = 0
    private var failed = false
    private var uMvp = -1
    private var triangleVbo = 0
    private var lineVbo = 0

    /** A new GL context: every handle of the old one is gone. */
    fun onSurfaceCreated() {
        program = 0
        failed = false
        triangleVbo = 0
        lineVbo = 0
    }

    private fun ensureGl(): Boolean {
        if (failed) return false
        if (program == 0) {
            when (val r = ProgramBuilder.build(AndroidShaderApi, TerrainFleetShaders.VERTEX, TerrainFleetShaders.FRAGMENT,
                listOf("aPos", "aColor"))) {
                is ProgramResult.Ok -> program = r.program
                is ProgramResult.Error -> { failed = true; Log.w(TAG, "Fleet shader ${r.stage}: ${r.log}"); return false }
            }
            uMvp = GLES20.glGetUniformLocation(program, "uMvp")
        }
        if (triangleVbo == 0 || lineVbo == 0) {
            val ids = IntArray(2)
            GLES20.glGenBuffers(2, ids, 0)
            triangleVbo = ids[0]
            lineVbo = ids[1]
            if (triangleVbo == 0 || lineVbo == 0) { failed = true; return false }
        }
        return true
    }

    /**
     * Draws [vehicles] near the camera. [height] gives physical metres at a point (bridge decks included) or null;
     * [nowMs] is SystemClock.elapsedRealtime(); [underground], if given, marks tunnel points (rail cars there are
     * drawn at half opacity). Returns true while a drawn body moves, so the caller schedules a frame.
     */
    fun draw(
        vehicles: List<kante.v1.Vehicle>, engineTime: Int?, frame: WorldFrame, camera: TerrainCamera, matrix: FloatArray,
        height: (lon: Double, lat: Double, rail: Boolean) -> Double?, nowMs: Long, lowMemory: Boolean,
        underground: ((lon: Double, lat: Double) -> Boolean)? = null,
        decks: app.omniroute.santiago.bridges.DeckIndex? = null,
    ): Boolean {
        if (vehicles.isEmpty() || !TerrainFleetRules.visible(camera)) return false
        return try {
            val lat = frame.lat(camera.targetY)
            val lon = frame.lon(camera.targetX)
            val entries = motions.update(vehicles, engineTime, lat, lon, TerrainFleetRules.radius(camera.zoom),
                TerrainFleetRules.maxVehicles(lowMemory), nowMs)
            if (entries.isEmpty()) return false
            val cap = TerrainFleetRules.maxCars(lowMemory)
            val mesh = geometry?.takeIf { it.maxCars == cap } ?: TerrainFleetGeometry(cap).also { geometry = it }
            val animating = mesh.build(entries, frame, camera, matrix, height, engineNow(), nowMs,
                underground = underground, decks = decks)
            if (mesh.triangleVertices == 0) return animating
            if (!ensureGl()) return false
            render(mesh, matrix)
            animating
        } catch (e: RuntimeException) {
            // A bad vehicle or a driver hiccup costs the bodies of one frame, never the map.
            Log.w(TAG, "Fleet frame skipped", e)
            false
        }
    }

    private fun buffer(floats: Int): FloatBuffer {
        val have = staging
        if (have != null && have.capacity() >= floats) return have
        val size = maxOf(floats, have?.capacity() ?: 0)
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

    private fun render(mesh: TerrainFleetGeometry, matrix: FloatArray) {
        GLES20.glUseProgram(program)
        GLES20.glUniformMatrix4fv(uMvp, 1, false, matrix, 0)
        GLES20.glEnable(GLES20.GL_DEPTH_TEST)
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
            GLES20.glLineWidth(1f)
            bindAndDraw(GLES20.GL_LINES, mesh.lineVertices)
        }
        GLES20.glDisableVertexAttribArray(1)
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, 0)
        GLES20.glDisable(GLES20.GL_BLEND)
    }
}
