package app.omniroute.santiago.terrain

import android.opengl.GLES20
import android.util.Log
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.abs
import kotlin.math.roundToInt
import kotlin.math.sqrt

private const val TAG = "TerrainBuildings"

// ---------- swissBUILDINGS3D in the tilted terrain view (docs/map-terrain.md, "Buildings in 3D") ----------
// BuildingSource fetches and decodes the cells round the view (off the GL thread) and puts them on the land as the
// terrain draws it; BuildingDraw uploads and draws them on the GL thread. Cells come from the web app's public tiles
// only; a cell that cannot be read, or whose land is not loaded yet, is not drawn (never a guessed building).

/** When buildings stand, and how many: the web app's rules, smaller budgets on a phone low on memory. */
internal object BuildingRules {
    /** Same two smooth ramps as risen() and ramp() in apps/web/src/app/{buildings,terrain}.ts. */
    fun visibility(zoom: Double, pitchDeg: Double): Float {
        fun ramp(value: Double): Double {
            val t = value.coerceIn(0.0, 1.0)
            return t * t * (3 - 2 * t)
        }
        return (ramp(zoom - 14.5) * ramp((pitchDeg - 3.0) / 13.0)).toFloat()
    }

    /**
     * Visibility in the 3D terrain viewer: when the base map omits building roofs (swissTLM3D relief), keep buildings
     * standing across flat pitches so tilting down does not sink them into empty ground.
     */
    fun terrainVisibility(zoom: Double, pitchDeg: Double, baseHasBuildings: Boolean): Float =
        if (baseHasBuildings) visibility(zoom, pitchDeg) else visibility(zoom, 90.0)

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

internal class BuildingLook(
    val wall: FloatArray,
    val roof: FloatArray,
    val ground: FloatArray,
    val groundMix: Float,
)

internal object BuildingShaders {
    const val SKIRT_METRES = 6f

    const val VERTEX =
        """
uniform mat4 uMvp;
uniform vec2 uFogCenter;
uniform vec2 uFogRange;
uniform float uRise;
uniform vec3 uEdge;
uniform vec3 uEye;
uniform vec3 uGeom;
uniform vec2 uBudget;
attribute vec3 aPos;
attribute float aLift;
attribute vec4 aNormal;
varying vec3 vNormal;
varying vec3 vToEye;
varying float vHeight;
varying float vFar;
varying float vFog;
void main() {
    float edgeDist = length(aPos.xy - uEdge.xy);
    float budget = smoothstep(uBudget.x, uBudget.y, length(aPos.xy - uEye.xy));
    float baseFog = smoothstep(uFogRange.x, uFogRange.y, length(aPos.xy - uFogCenter));
    vFog = clamp(baseFog + 0.16 * budget * (1.0 - baseFog), 0.0, 1.0);
    // Towards the edge of the loading radius they sink into the land, so none pops in or out there.
    float edge = smoothstep(uEdge.z * 0.72, uEdge.z, edgeDist);
    vFar = max(smoothstep(uEdge.z * 0.58, uEdge.z * 0.96, edgeDist), budget * 1.45);
    float scale = uRise * (1.0 - edge);
    // The budget changes as tiles load. Soften colour only, or a new
    // neighbour could visibly change the height of an existing roof.
    float lift = aLift * scale;
    vec3 pos = vec3(aPos.xy, aPos.z + lift);
    vec3 toEye = uEye - pos;
    float nLen = length(aNormal.xyz);
    vec3 n = nLen > 0.5 ? aNormal.xyz / nLen : vec3(0.0, 0.0, 1.0);
    vNormal = n;
    vToEye = toEye;
    vHeight = uGeom.y > 0.0 ? lift * uGeom.x - uGeom.y : 18.0;
    vec4 clip = uMvp * vec4(pos, 1.0);
    // Push nearly edge-on interior party walls back by a couple of depth ULPs so row-house seams never stipple.
    float eyeLen = length(toEye);
    float facing = eyeLen > 0.001 ? abs(dot(n, toEye / eyeLen)) : 1.0;
    float grazeBias = 0.00006 * (1.0 - smoothstep(0.02, 0.25, facing)) * (1.0 - uGeom.z);
    clip.z = min(clip.z + grazeBias * clip.w, clip.w);
    gl_Position = clip;
}
"""
    const val FRAGMENT =
        "precision mediump float;\n" +
            TerrainShaders.HAZE +
            TerrainShaders.SOLID_LIGHT +
            """
uniform vec3 uWall;
uniform vec3 uRoof;
uniform vec4 uGround;
uniform float uLine;
varying vec3 vNormal;
varying vec3 vToEye;
varying float vHeight;
varying float vFar;
varying float vFog;
void main() {
    vec3 c;
    if (uLine > 0.5) {
        c = uWall * 0.56;
    } else {
        c = shadeSolid(vNormal, vToEye, vHeight, uWall, uRoof, uNight);
        c = mix(c, uGround.rgb, min(0.62, uGround.w * vFar));
    }
    gl_FragColor = vec4(mix(c, haze(), vFog), 1.0);
}
"""
    private val SATELLITE_LOOK =
        BuildingLook(
            wall = floatArrayOf(0.885f, 0.880f, 0.866f),
            roof = floatArrayOf(0.745f, 0.740f, 0.728f),
            ground = floatArrayOf(0.50f, 0.50f, 0.50f),
            groundMix = 0f,
        )
    private val DARK_LOOK =
        BuildingLook(
            wall = floatArrayOf(0.46f, 0.52f, 0.61f),
            roof = floatArrayOf(0.355f, 0.408f, 0.490f),
            ground = floatArrayOf(0.16f, 0.19f, 0.24f),
            groundMix = 0.38f,
        )
    private val LIGHT_LOOK =
        BuildingLook(
            wall = floatArrayOf(0.930f, 0.924f, 0.912f),
            roof = floatArrayOf(0.782f, 0.775f, 0.764f),
            ground = floatArrayOf(0.896f, 0.894f, 0.888f),
            groundMix = 0.32f,
        )

    /**
     * Matte and quiet: architectural limestone walls and darker slate-stone roofs that stand apart from the 3D base
     * map.
     */
    fun look(satellite: Boolean, dark: Boolean = false) =
        when {
            satellite -> SATELLITE_LOOK
            dark -> DARK_LOOK
            else -> LIGHT_LOOK
        }

    fun color(satellite: Boolean, dark: Boolean = false): FloatArray = look(satellite, dark).wall

    /** Recovers the world-space camera eye directly from [TerrainCamera.viewProjection]'s column-major matrix. */
    fun eyeFromMvp(
        mvp: FloatArray,
        fallbackX: Float = 0f,
        fallbackY: Float = 0f,
        out: FloatArray = FloatArray(3),
    ): FloatArray {
        fun fallback(): FloatArray {
            out[0] = fallbackX
            out[1] = fallbackY
            out[2] = 1000f
            return out
        }
        if (mvp.size < 16) return fallback()
        val r0x = mvp[0].toDouble()
        val r0y = mvp[4].toDouble()
        val r0z = mvp[8].toDouble()
        val r1x = mvp[1].toDouble()
        val r1y = mvp[5].toDouble()
        val r1z = mvp[9].toDouble()
        val r3x = mvp[3].toDouble()
        val r3y = mvp[7].toDouble()
        val r3z = mvp[11].toDouble()
        val n0 = r0x * r0x + r0y * r0y + r0z * r0z
        val n1 = r1x * r1x + r1y * r1y + r1z * r1z
        val n3 = r3x * r3x + r3y * r3y + r3z * r3z
        if (n0 < 1e-12 || n1 < 1e-12 || n3 < 1e-12) return fallback()
        val c0 = -mvp[12].toDouble() / n0
        val c1 = -mvp[13].toDouble() / n1
        val c3 = -mvp[15].toDouble() / n3
        val ex = (c0 * r0x + c1 * r1x + c3 * r3x).toFloat()
        val ey = (c0 * r0y + c1 * r1y + c3 * r3y).toFloat()
        val ez = (c0 * r0z + c1 * r1z + c3 * r3z).toFloat()
        return if (ex.isFinite() && ey.isFinite() && ez.isFinite()) {
            out[0] = ex
            out[1] = ey
            out[2] = ez
            out
        } else fallback()
    }

    /** CPU twin of [VERTEX]'s vHeight: real metres above the building's street contact (0 m at ground). */
    fun heightMetres(aLift: Float, scale: Float, invStretch: Float, skirtMetres: Float = SKIRT_METRES): Float {
        if (skirtMetres <= 0f) return 18f
        return aLift * scale * invStretch - skirtMetres
    }

    /**
     * Horizontal eye-distance band (world units) over which far buildings soften when cell, heap or triangle budgets
     * stop at [cutoff] before covering all visible cells in the radius; inactive (`1e7..1.1e7`) when unclipped.
     */
    fun budgetRange(nearEyeFlat: Float, cutoff: Float, out: FloatArray = FloatArray(2)): FloatArray {
        if (!cutoff.isFinite() || cutoff <= 0f || cutoff >= 1e7f) {
            out[0] = 1e7f
            out[1] = 1.1e7f
            return out
        }
        val near = nearEyeFlat.coerceAtLeast(0f)
        val span = (cutoff - near).coerceAtLeast(1f)
        val band = (span * 0.26f).coerceIn(180f, 480f)
        val end = maxOf(cutoff, near + 80f)
        val start = maxOf(near + span * 0.52f, end - band).coerceAtMost(end - 40f)
        out[0] = start
        out[1] = end
        return out
    }

    /** CPU twin of [VERTEX]'s grazing clip-space depth bias for edge-on interior party walls. */
    fun grazeDepthBias(facing: Double, isLine: Boolean = false): Double {
        if (isLine) return 0.0
        val t = ((facing - 0.02) / (0.25 - 0.02)).coerceIn(0.0, 1.0)
        val smooth = t * t * (3.0 - 2.0 * t)
        return 0.00006 * (1.0 - smooth)
    }
}

/**
 * Replaces [BuildingMesh]'s legacy scalar shade slot with the triangle's canonical 3D unit normal packed into four
 * signed bytes (offset 16, stride 20 bytes), preserving the exact VBO footprint and chunked upload budget.
 */
internal object SolidPacker {
    private val littleEndian = ByteOrder.nativeOrder() == ByteOrder.LITTLE_ENDIAN

    fun packBytes(nx: Int, ny: Int, nz: Int, w: Int, littleEndian: Boolean = this.littleEndian): Int {
        val b0 = nx and 0xFF
        val b1 = ny and 0xFF
        val b2 = nz and 0xFF
        val b3 = w and 0xFF
        return if (littleEndian) b0 or (b1 shl 8) or (b2 shl 16) or (b3 shl 24)
        else (b0 shl 24) or (b1 shl 16) or (b2 shl 8) or b3
    }

    fun unpackByte(packed: Int, lane: Int, littleEndian: Boolean = this.littleEndian): Int {
        val shift = if (littleEndian) lane * 8 else (3 - lane) * 8
        return ((packed ushr shift) and 0xFF).toByte().toInt()
    }

    fun packTriangleNormal(data: FloatArray, triBase: Int, kindByte: Int = 127): Int {
        if (triBase < 0 || triBase + 13 >= data.size) return packBytes(0, 0, 127, kindByte)
        val x0 = data[triBase].toDouble()
        val y0 = data[triBase + 1].toDouble()
        val z0 = data[triBase + 2].toDouble() + data[triBase + 3].toDouble()
        val ux = data[triBase + 5].toDouble() - x0
        val uy = data[triBase + 6].toDouble() - y0
        val uz = (data[triBase + 7].toDouble() + data[triBase + 8].toDouble()) - z0
        val vx = data[triBase + 10].toDouble() - x0
        val vy = data[triBase + 11].toDouble() - y0
        val vz = (data[triBase + 12].toDouble() + data[triBase + 13].toDouble()) - z0
        var nx = uy * vz - uz * vy
        var ny = uz * vx - ux * vz
        var nz = ux * vy - uy * vx
        val len = sqrt(nx * nx + ny * ny + nz * nz)
        if (!len.isFinite() || len <= 1e-9) return packBytes(0, 0, 127, kindByte)
        nx /= len
        ny /= len
        nz /= len
        // Canonicalize sign before 8-bit quantization so opposite-winding coplanar triangles get identical bytes.
        val flip =
            when {
                abs(nz) > 0.2 -> nz < 0.0
                abs(ny) > 0.2 -> ny < 0.0
                else -> nx < 0.0
            }
        if (flip) {
            nx = -nx
            ny = -ny
            nz = -nz
        }
        var qx = (nx * 127.0).roundToInt().coerceIn(-127, 127)
        var qy = (ny * 127.0).roundToInt().coerceIn(-127, 127)
        var qz = (nz * 127.0).roundToInt().coerceIn(-127, 127)
        if (qx == 0 && qy == 0 && qz == 0) qz = 127
        return packBytes(qx, qy, qz, kindByte)
    }

    fun packChunk(data: FloatArray, offset: Int, size: Int, lines: Boolean, kindByte: Int, out: IntArray) {
        val wireNormal = packBytes(0, 0, 0, -127)
        val triStride = BuildingMesh.STRIDE * 3
        var cachedTri = -1
        var cachedNormal = wireNormal
        var dst = 0
        var i = offset
        val end = offset + size
        while (i < end) {
            if (i % BuildingMesh.STRIDE == 4) {
                out[dst++] =
                    if (lines) wireNormal
                    else {
                        val tri = i / triStride
                        if (tri != cachedTri) {
                            cachedTri = tri
                            cachedNormal = packTriangleNormal(data, tri * triStride, kindByte)
                        }
                        cachedNormal
                    }
            } else {
                out[dst++] = java.lang.Float.floatToRawIntBits(data[i])
            }
            i++
        }
    }
}

/** Only one partially uploaded object lives on the GPU at a time. No reference to its input array is kept. */
internal class SolidUpload(val key: Any, val version: Int, val id: Int, val total: Int) {
    var sent = 0
        private set

    val done
        get() = sent == total

    fun matches(key: Any, version: Int, total: Int) = this.key == key && this.version == version && this.total == total

    fun next(): Int {
        val size = minOf(total - sent, CHUNK)
        sent += size
        return size
    }

    companion object {
        const val CHUNK = 100_000 // 400 kB per frame, like the web viewer
    }
}

private class GpuSolid(
    var vbo: Int = 0,
    var count: Int = 0,
    var version: Int = -1,
    var bytes: Long = 0,
    var lastUsed: Long = 0,
    var shownAt: Long = 0,
)

/**
 * The GL side, owned by TerrainRenderer: call [onSurfaceCreated] in its onSurfaceCreated (a new context: all GL handles
 * are gone, the decoded cells are not) and [draw] after the terrain, with depth on. One upload a frame at most.
 */
internal class BuildingDraw(private val api: ShaderApi = AndroidShaderApi) {
    private var program = 0
    private var failed = false
    private var u = IntArray(0)
    private val gpu = HashMap<Any, GpuSolid>()
    private var gpuBytes = 0L
    private var frame = 0L
    private var uploading: SolidUpload? = null
    private var scratch: IntArray? = null
    private val eyeBuf = FloatArray(3)
    private val budgetBuf = FloatArray(2)
    private val oneBuf = IntArray(1)
    private val transfer by lazy {
        ByteBuffer.allocateDirect(SolidUpload.CHUNK * 4).order(ByteOrder.nativeOrder()).asIntBuffer()
    }
    var drawnCells = 0
        private set

    var drawnTriangles = 0
        private set

    fun onSurfaceCreated() {
        gpu.clear()
        gpuBytes = 0L
        uploading = null
        scratch = null
        program = 0
        failed = false
    }

    private fun ensureProgram(): Boolean {
        if (program != 0) return true
        if (failed) return false
        when (
            val r =
                ProgramBuilder.build(
                    api,
                    BuildingShaders.VERTEX,
                    BuildingShaders.FRAGMENT,
                    listOf("aPos", "aLift", "aNormal"),
                )
        ) {
            is ProgramResult.Ok -> program = r.program
            is ProgramResult.Error -> {
                failed = true
                Log.w(TAG, "Building shader ${r.stage}: ${r.log}")
                return false
            }
        }
        u =
            intArrayOf(
                GLES20.glGetUniformLocation(program, "uMvp"),
                GLES20.glGetUniformLocation(program, "uFogCenter"),
                GLES20.glGetUniformLocation(program, "uFogRange"),
                GLES20.glGetUniformLocation(program, "uRise"),
                GLES20.glGetUniformLocation(program, "uEdge"),
                GLES20.glGetUniformLocation(program, "uEye"),
                GLES20.glGetUniformLocation(program, "uGeom"),
                GLES20.glGetUniformLocation(program, "uWall"),
                GLES20.glGetUniformLocation(program, "uRoof"),
                GLES20.glGetUniformLocation(program, "uGround"),
                GLES20.glGetUniformLocation(program, "uLine"),
                GLES20.glGetUniformLocation(program, "uView"),
                GLES20.glGetUniformLocation(program, "uNight"),
                GLES20.glGetUniformLocation(program, "uBudget"),
            )
        return true
    }

    /**
     * Draws [cells] (nearest first, within [maxTriangles]) and [extra] solids. Returns true while something still rises
     * or waits to upload, so the caller asks for another frame.
     */
    fun draw(
        cells: List<BuildingCellData>,
        extra: List<TerrainSolid>,
        mvp: FloatArray,
        view: FloatArray,
        fogCenterX: Float,
        fogCenterY: Float,
        fogStart: Float,
        fogEnd: Float,
        edgeX: Float,
        edgeY: Float,
        edgeRadius: Float,
        visibility: Float,
        satellite: Boolean,
        maxTriangles: Int,
        gpuBudget: Long,
        now: Long,
        dark: Boolean = false,
        budgetCutoff: Float = Float.POSITIVE_INFINITY,
    ): Boolean {
        frame++
        drawnCells = 0
        drawnTriangles = 0
        if ((cells.isEmpty() && extra.isEmpty()) || !ensureProgram()) {
            evict(gpuBudget)
            return false
        }
        var uploads = 1
        var pending = false
        val look = BuildingShaders.look(satellite, dark)
        val eye = BuildingShaders.eyeFromMvp(mvp, edgeX, edgeY, eyeBuf)
        var nearEye = Float.POSITIVE_INFINITY
        var effCutoff = budgetCutoff
        var farDrawn = 0f
        var simTris = 0
        for (i in 0 until cells.size) {
            val d = cells[i]
            val v = d.vertices ?: continue
            if (v.isEmpty()) continue
            val ef = d.eyeFlat(eye[0], eye[1])
            if (ef < nearEye) nearEye = ef
            val t = v.size / (BuildingMesh.STRIDE * 3)
            if (simTris + t > maxTriangles) {
                if (farDrawn > 0f) effCutoff = minOf(effCutoff, farDrawn)
                break
            }
            farDrawn = maxOf(farDrawn, ef + maxOf(d.maxX - d.minX, d.maxY - d.minY) * 0.5f)
            simTris += t
        }
        val budget = BuildingShaders.budgetRange(if (nearEye.isFinite()) nearEye else 0f, effCutoff, budgetBuf)
        val invStretch =
            cells.firstOrNull()?.cell?.let {
                (1.0 / Mercator.stretch((it.south + it.north) * 0.5)).toFloat()
            } ?: (1.0 / Mercator.stretch(46.8)).toFloat()
        GLES20.glUseProgram(program)
        GLES20.glUniformMatrix4fv(u[0], 1, false, mvp, 0)
        GLES20.glUniform2f(u[1], fogCenterX, fogCenterY)
        GLES20.glUniform2f(u[2], fogStart, fogEnd)
        GLES20.glUniform3f(u[4], edgeX, edgeY, edgeRadius)
        GLES20.glUniform3f(u[5], eye[0], eye[1], eye[2])
        GLES20.glUniform3f(u[7], look.wall[0], look.wall[1], look.wall[2])
        GLES20.glUniform3f(u[8], look.roof[0], look.roof[1], look.roof[2])
        GLES20.glUniform4f(u[9], look.ground[0], look.ground[1], look.ground[2], look.groundMix)
        GLES20.glUniform4f(u[11], view[0], view[1], view[2], view[3])
        GLES20.glUniform1f(u[12], if (dark) 1f else 0f)
        GLES20.glUniform2f(u[13], budget[0], budget[1])
        GLES20.glEnableVertexAttribArray(0)
        GLES20.glEnableVertexAttribArray(1)
        GLES20.glEnableVertexAttribArray(2)
        fun one(
            key: Any,
            vertices: FloatArray?,
            version: Int,
            rise: Float,
            budgeted: Boolean,
            lines: Boolean = false,
        ): Boolean {
            if (vertices == null || vertices.isEmpty()) return false
            val count = vertices.size / BuildingMesh.STRIDE
            if (budgeted && drawnTriangles + count / 3 > maxTriangles) return false
            var g = gpu[key]
            if (g?.version != version) {
                if (uploads > 0) {
                    uploads--
                    val kindByte =
                        when {
                            lines -> -127
                            budgeted -> 127
                            else -> 0
                        }
                    val id = upload(key, version, vertices, lines, kindByte)
                    if (id != 0) {
                        val shown = g?.shownAt ?: now
                        g?.let {
                            release(it.vbo)
                            gpuBytes -= it.bytes
                        }
                        val bytes = vertices.size * 4L
                        g = GpuSolid(id, count, version, bytes, frame, shown)
                        gpu[key] = g
                        gpuBytes += bytes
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
            GLES20.glVertexAttribPointer(2, 4, GLES20.GL_BYTE, false, stride, 16)
            GLES20.glDrawArrays(if (lines) GLES20.GL_LINES else GLES20.GL_TRIANGLES, 0, g.count)
            if (budgeted) drawnTriangles += g.count / 3
            return true
        }
        // Faces are drawn from both sides (the data has some open ones); strict GL_LESS prevents equal-depth party-wall
        // stipple.
        GLES20.glDisable(GLES20.GL_CULL_FACE)
        GLES20.glDepthFunc(GLES20.GL_LESS)
        if (extra.isNotEmpty()) {
            // Exactly two buffer keys, even after a long pan through multiple bridge tiles.
            GLES20.glUniform3f(u[4], edgeX, edgeY, 1e9f)
            GLES20.glUniform2f(u[13], 1e7f, 1.1e7f)
            for (i in 0 until extra.size) {
                val s = extra[i]
                val isLine = if (s.lines) 1f else 0f
                GLES20.glUniform3f(u[6], invStretch, 0f, isLine)
                GLES20.glUniform1f(u[10], isLine)
                one(s.lines, s.vertices, s.version, 1f, false, s.lines)
            }
            GLES20.glUniform3f(u[4], edgeX, edgeY, edgeRadius)
            GLES20.glUniform2f(u[13], budget[0], budget[1])
        }
        if (visibility > 0f) {
            GLES20.glUniform3f(u[6], invStretch, BuildingShaders.SKIRT_METRES, 0f)
            GLES20.glUniform1f(u[10], 0f)
            for (i in 0 until cells.size) {
                val d = cells[i]
                val version = d.version
                if (one(d.cell, d.vertices, version, visibility, true)) drawnCells++
            }
        }
        GLES20.glDepthFunc(GLES20.GL_LEQUAL)
        if (uploads != 0) idle()
        GLES20.glDisableVertexAttribArray(1)
        GLES20.glDisableVertexAttribArray(2)
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, 0)
        evict(gpuBudget)
        return pending
    }

    /** Lets go of GPU copies not drawn in this frame, oldest first, beyond [budget]. */
    private fun evict(budget: Long) {
        if (gpuBytes <= budget) return
        while (gpuBytes > budget) {
            var oldestKey: Any? = null
            var oldestFrame = frame
            for ((k, g) in gpu) {
                if (g.lastUsed < oldestFrame) {
                    oldestFrame = g.lastUsed
                    oldestKey = k
                }
            }
            val k = oldestKey ?: break
            val g = gpu.remove(k) ?: break
            release(g.vbo)
            gpuBytes -= g.bytes
        }
        if (gpu.isEmpty()) gpuBytes = 0L
    }

    /** On memory pressure: every GPU copy not drawn in the last frame. */
    fun trim() {
        idle()
        scratch = null
        evict(0)
    }

    private fun release(id: Int) {
        if (id != 0) {
            oneBuf[0] = id
            GLES20.glDeleteBuffers(1, oneBuf, 0)
        }
    }

    fun idle() {
        uploading?.let { release(it.id) }
        uploading = null
    }

    /** Keep the last complete version visible during an elevation update. */
    private fun upload(key: Any, version: Int, data: FloatArray, lines: Boolean, kindByte: Int): Int {
        val previous = uploading
        val upload =
            if (previous != null && previous.matches(key, version, data.size)) previous
            else {
                idle()
                val id =
                    oneBuf
                        .also {
                            it[0] = 0
                            GLES20.glGenBuffers(1, it, 0)
                        }[0]
                if (id == 0) return 0
                GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, id)
                GLES20.glBufferData(GLES20.GL_ARRAY_BUFFER, data.size * 4, null, GLES20.GL_STATIC_DRAW)
                SolidUpload(key, version, id, data.size).also { uploading = it }
            }
        val offset = upload.sent
        val size = upload.next()
        val staging = scratch ?: IntArray(SolidUpload.CHUNK).also { scratch = it }
        SolidPacker.packChunk(data, offset, size, lines, kindByte, staging)
        transfer.clear()
        transfer.put(staging, 0, size)
        transfer.flip()
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, upload.id)
        GLES20.glBufferSubData(GLES20.GL_ARRAY_BUFFER, 4 * offset, 4 * size, transfer)
        if (!upload.done) return 0
        uploading = null
        return upload.id
    }
}
