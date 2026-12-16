package app.omniroute.santiago.terrain

import android.opengl.GLES20
import android.util.Log
import java.nio.ByteBuffer
import java.nio.ByteOrder

private const val TAG = "TerrainBuildings"

// ---------- swissBUILDINGS3D in the tilted terrain view (docs/map-terrain.md, "Buildings in 3D") ----------
// BuildingSource fetches and decodes the cells round the view (off the GL thread) and puts them on the land as the
// terrain draws it; BuildingDraw uploads and draws them on the GL thread. Cells come from the web app's public tiles
// only; a cell that cannot be read, or whose land is not loaded yet, is not drawn (never a guessed building).

/** When buildings stand, and how many: the web app's rules, smaller budgets on a phone low on memory. */
internal object BuildingRules {
    /** Same two smooth ramps as risen() and ramp() in src/app/{buildings,terrain}.ts. */
    fun visibility(zoom: Double, pitchDeg: Double): Float {
        fun ramp(value: Double): Double {
            val t = value.coerceIn(0.0, 1.0)
            return t * t * (3 - 2 * t)
        }
        return (ramp(zoom - 14.5) * ramp((pitchDeg - 3.0) / 13.0)).toFloat()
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

/** Bundled bridge decks and cables share the building shader and depth buffer. */
internal class TerrainSolid(
    /** BuildingMesh layout: x, y, foot z, lift, shade; three vertices a triangle, world units of the scene's frame. */
    val vertices: FloatArray,
    /** Changes whenever [vertices] do, so the GPU copy is renewed. */
    val version: Int,
    val lines: Boolean = false,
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

/** Only one partially uploaded object lives on the GPU at a time. No reference to its input array is kept. */
internal class SolidUpload(val key: Any, val version: Int, val id: Int, val total: Int) {
    var sent = 0
        private set

    val done get() = sent == total
    fun matches(key: Any, version: Int, total: Int) =
        this.key == key && this.version == version && this.total == total

    fun next(): Int {
        val size = minOf(total - sent, CHUNK)
        sent += size
        return size
    }
    companion object {
        const val CHUNK = 100_000 // 400 kB per frame, like the web viewer
    }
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
    private var uploading: SolidUpload? = null
    private val transfer by lazy {
        ByteBuffer.allocateDirect(SolidUpload.CHUNK * 4).order(ByteOrder.nativeOrder()).asFloatBuffer()
    }
    var drawnCells = 0
        private set
    var drawnTriangles = 0
        private set

    fun onSurfaceCreated() {
        gpu.clear()
        uploading = null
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
        fun one(key: Any, vertices: FloatArray?, version: Int, rise: Float, budgeted: Boolean, lines: Boolean = false): Boolean {
            if (vertices == null || vertices.isEmpty()) return false
            val count = vertices.size / BuildingMesh.STRIDE
            if (budgeted && drawnTriangles + count / 3 > maxTriangles) return false
            var g = gpu[key]
            if (g?.version != version) {
                if (uploads > 0) {
                    uploads--
                    val id = upload(key, version, vertices)
                    if (id != 0) {
                        val shown = g?.shownAt ?: now
                        g?.let { release(it.vbo) }
                        g = GpuSolid(id, count, version, vertices.size * 4L, frame, shown)
                        gpu[key] = g
                    } else pending = true
                } else pending = true
            }
            if (g == null || (!budgeted && g.version != version)) return false
            g.lastUsed = frame
            val arrival = if (budgeted) ((now - g.shownAt).toFloat() / BuildingRules.RISE_MS).coerceIn(0f, 1f) else 1f
            if (arrival < 1f) pending = true
            GLES20.glUniform1f(u[3], rise * arrival * (2f - arrival))
            GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, g.vbo)
            val stride = BuildingMesh.STRIDE * 4
            GLES20.glVertexAttribPointer(0, 3, GLES20.GL_FLOAT, false, stride, 0)
            GLES20.glVertexAttribPointer(1, 1, GLES20.GL_FLOAT, false, stride, 12)
            GLES20.glVertexAttribPointer(2, 1, GLES20.GL_FLOAT, false, stride, 16)
            GLES20.glDrawArrays(if (lines) GLES20.GL_LINES else GLES20.GL_TRIANGLES, 0, g.count)
            if (budgeted) drawnTriangles += g.count / 3
            return true
        }
        // Faces are drawn from both sides (the data has some open ones); depth sorts them against the land.
        GLES20.glDisable(GLES20.GL_CULL_FACE)
        if (extra.isNotEmpty()) {
            // Exactly two buffer keys, even after a long pan through multiple bridge tiles.
            GLES20.glUniform3f(u[6], edgeX, edgeY, 1e9f)
            for (s in extra) one(s.lines, s.vertices, s.version, 1f, false, s.lines)
            GLES20.glUniform3f(u[6], edgeX, edgeY, edgeRadius)
        }
        if (visibility > 0f) for (d in cells) {
            val version = d.version
            if (one(d.cell, d.vertices, version, visibility, true)) drawnCells++
        }
        if (uploads != 0) idle()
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
    fun trim() {
        idle()
        evict(0)
    }

    private fun release(id: Int) {
        if (id != 0) GLES20.glDeleteBuffers(1, intArrayOf(id), 0)
    }

    fun idle() {
        uploading?.let { release(it.id) }
        uploading = null
    }

    /** Keep the last complete version visible during an elevation update. */
    private fun upload(key: Any, version: Int, data: FloatArray): Int {
        val previous = uploading
        val upload = if (previous != null && previous.matches(key, version, data.size)) previous else {
            idle()
            val id = IntArray(1).also { GLES20.glGenBuffers(1, it, 0) }[0]
            if (id == 0) return 0
            GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, id)
            GLES20.glBufferData(GLES20.GL_ARRAY_BUFFER, data.size * 4, null, GLES20.GL_STATIC_DRAW)
            SolidUpload(key, version, id, data.size).also { uploading = it }
        }
        val offset = upload.sent
        val size = upload.next()
        transfer.clear()
        transfer.put(data, offset, size)
        transfer.flip()
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, upload.id)
        GLES20.glBufferSubData(GLES20.GL_ARRAY_BUFFER, 4 * offset, 4 * size, transfer)
        if (!upload.done) return 0
        uploading = null
        return upload.id
    }
}
