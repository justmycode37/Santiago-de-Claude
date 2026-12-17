package app.omniroute.santiago.stations

import android.opengl.GLES20
import android.opengl.GLSurfaceView
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.atomic.AtomicInteger
import javax.microedition.khronos.egl.EGL10
import javax.microedition.khronos.egl.EGLConfig
import javax.microedition.khronos.egl.EGLDisplay
import javax.microedition.khronos.opengles.GL10

/** What one frame shows; the UI hands a new one to [StationRenderer.frame] and asks the view to draw. */
internal data class StationFrame(
    val camera: StationCamera,
    /** Floors stretched upwards so they read (×2.2), or 1 for true heights. */
    val stretch: Float = 2.2f,
    /** Levels in focus: everything above [focusHi] is lifted away, everything below [focusLo] is faint. */
    val focusLo: Float = -10000f,
    val focusHi: Float = 10000f,
    val buildings: Boolean = false,
    /** Where the walker stands (model x, y, height in metres), or null. */
    val walker: DoubleArray? = null,
    val background: Int = 0xFFF3F1EC.toInt(),
    /** Fog from [fogNear] to [fogFar] metres from the eye, in the background's colour (first person); 0 = none. */
    val fogNear: Float = 0f,
    val fogFar: Float = 0f,
    /**
     * A see-through hole: whatever stands more than 1.5 m above [xray] (world, stretched) on the eye side within
     * [xrayRadius] of the line from the eye to it is not drawn, so no floor or shop hides the step at hand; 0 = none.
     */
    val xray: FloatArray? = null,
    val xrayRadius: Float = 0f,
    /** Where you are (model x, y, height in metres), or null. */
    val here: DoubleArray? = null,
    /** The walker's heading in plan (radians from east, counter-clockwise). */
    val walkerHeading: Float = 0f,
) {
    override fun equals(other: Any?): Boolean = other is StationFrame && camera == other.camera && stretch == other.stretch &&
        focusLo == other.focusLo && focusHi == other.focusHi && buildings == other.buildings && walker.contentEq(other.walker) &&
        background == other.background && fogNear == other.fogNear && fogFar == other.fogFar &&
        (xray?.contentEquals(other.xray) ?: (other.xray == null)) && xrayRadius == other.xrayRadius &&
        here.contentEq(other.here) && walkerHeading == other.walkerHeading

    override fun hashCode(): Int {
        var h = camera.hashCode()
        h = 31 * h + stretch.toBits()
        h = 31 * h + focusLo.toBits()
        h = 31 * h + focusHi.toBits()
        h = 31 * h + buildings.hashCode()
        h = 31 * h + (walker?.contentHashCode() ?: 0)
        h = 31 * h + background
        h = 31 * h + fogNear.toBits()
        h = 31 * h + fogFar.toBits()
        h = 31 * h + (xray?.contentHashCode() ?: 0)
        h = 31 * h + xrayRadius.toBits()
        h = 31 * h + (here?.contentHashCode() ?: 0)
        h = 31 * h + walkerHeading.toBits()
        return h
    }

    private fun DoubleArray?.contentEq(o: DoubleArray?) = if (this == null) o == null else o != null && contentEquals(o)
}

/**
 * Draws a [StationScene] with OpenGL ES 2.0, lit as the web view's three.js scene is (a hemisphere light and a sun,
 * Lambert, in linear light): floors as stencil fills (wells stay open, first person's floors and ceilings with their
 * openings for stairs), the rest as lit triangles in two passes (opaque, then translucent without depth writes), from
 * above the outlines, rails and handrails as lines, the way on top with a faint x-ray where the building hides it, and
 * the walker. At eye height ([StationCamera.firstPerson]) it draws first person's dress instead of the low walls and
 * blocks seen from above; the shader gives its floors tiles, its walls panels, its ceilings light strips and its shops
 * their fronts. Meshes arrive from any thread through the volatile fields; GPU buffers are (re)made on the GL thread,
 * also after the context was lost.
 */
internal class StationRenderer : GLSurfaceView.Renderer {
    @Volatile var scene: StationScene? = null
        set(v) { field = v; sceneVersion.incrementAndGet() }
    @Volatile var route: MeshData? = null
        set(v) { field = v; routeVersion.incrementAndGet() }
    @Volatile var walker: MeshData? = null
        set(v) { field = v; walkerVersion.incrementAndGet() }
    @Volatile var here: MeshData? = null
        set(v) { field = v; hereVersion.incrementAndGet() }
    /** The train at its platform (StationTrain), drawn opaque with the floors; null: none. */
    @Volatile var train: MeshData? = null
        set(v) { field = v; trainVersion.incrementAndGet() }
    @Volatile var frame: StationFrame = StationFrame(StationCamera())
    /** Called on the GL thread with the drawing size. */
    @Volatile var onSize: ((Int, Int) -> Unit)? = null
    /** Called on the GL thread when the device cannot compile or link the view's shaders (the view then stays empty). */
    @Volatile var onError: ((String) -> Unit)? = null
    /** Called on the GL thread after each frame drawn (first frame: the loading card can go). */
    @Volatile var onDrawn: (() -> Unit)? = null

    private val sceneVersion = AtomicInteger(0)
    private val routeVersion = AtomicInteger(0)
    private val walkerVersion = AtomicInteger(0)
    private val hereVersion = AtomicInteger(0)
    private val trainVersion = AtomicInteger(0)

    private var program = 0
    private var aPos = -1; private var aNor = -1; private var aCol = -1; private var aLv = -1; private var aMat = -1; private var aAux = -1
    private var uMVP = -1; private var uStretch = -1; private var uOffset = -1; private var uFocus = -1; private var uPass = -1; private var uAlpha = -1
    private var uEye = -1; private var uFog = -1; private var uFogColor = -1; private var uXray = -1; private var uXrayR = -1; private var uRot = -1
    private var uHemi = -1; private var uSun = -1

    private class Buf(var id: Int = 0, var count: Int = 0, var version: Int = -1)
    private val mainBuf = Buf(); private val overBuf = Buf(); private val povBuf = Buf(); private val linesBuf = Buf(); private val shellBuf = Buf()
    private val fillBuf = Buf(); private val routeBuf = Buf(); private val walkerBuf = Buf(); private val hereBuf = Buf(); private val trainBuf = Buf()
    private val bufs = listOf(mainBuf, overBuf, povBuf, linesBuf, shellBuf, fillBuf, routeBuf, walkerBuf, hereBuf, trainBuf)
    private var fills: List<Fill> = emptyList()
    private var width = 1; private var height = 1
    /** One direct buffer for the uploads, grown as needed (a station is uploaded in several pieces at once). */
    private var staging: java.nio.FloatBuffer? = null

    override fun onSurfaceCreated(gl: GL10?, config: EGLConfig?) {
        program = try {
            link(VERTEX, FRAGMENT)
        } catch (e: RuntimeException) {
            onError?.invoke(e.message ?: "shader")
            0
        }
        if (program == 0) return
        aPos = GLES20.glGetAttribLocation(program, "aPos"); aNor = GLES20.glGetAttribLocation(program, "aNor")
        aCol = GLES20.glGetAttribLocation(program, "aCol"); aLv = GLES20.glGetAttribLocation(program, "aLv")
        aMat = GLES20.glGetAttribLocation(program, "aMat"); aAux = GLES20.glGetAttribLocation(program, "aAux")
        uMVP = GLES20.glGetUniformLocation(program, "uMVP"); uStretch = GLES20.glGetUniformLocation(program, "uStretch")
        uOffset = GLES20.glGetUniformLocation(program, "uOffset"); uFocus = GLES20.glGetUniformLocation(program, "uFocus")
        uPass = GLES20.glGetUniformLocation(program, "uPass"); uAlpha = GLES20.glGetUniformLocation(program, "uAlpha")
        uEye = GLES20.glGetUniformLocation(program, "uEye"); uFog = GLES20.glGetUniformLocation(program, "uFog")
        uFogColor = GLES20.glGetUniformLocation(program, "uFogColor"); uXray = GLES20.glGetUniformLocation(program, "uXray")
        uXrayR = GLES20.glGetUniformLocation(program, "uXrayR"); uRot = GLES20.glGetUniformLocation(program, "uRot")
        uHemi = GLES20.glGetUniformLocation(program, "uHemi"); uSun = GLES20.glGetUniformLocation(program, "uSun")
        // a new context: every buffer has to be made again
        for (b in bufs) { b.id = 0; b.version = -1; b.count = 0 }
    }

    override fun onSurfaceChanged(gl: GL10?, w: Int, h: Int) {
        width = maxOf(1, w); height = maxOf(1, h)
        GLES20.glViewport(0, 0, width, height)
        onSize?.invoke(width, height)
    }

    override fun onDrawFrame(gl: GL10?) {
        val f = frame
        val pov = f.camera.firstPerson
        val e = f.camera.eye()
        val eyeX = e[0].toFloat(); val eyeY = e[1].toFloat(); val eyeZ = e[2].toFloat()
        val bg = f.background
        var br = ((bg shr 16) and 0xFF) / 255f
        var bgG = ((bg shr 8) and 0xFF) / 255f
        var bb = (bg and 0xFF) / 255f
        val dark = 0.2126f * br + 0.7152f * bgG + 0.0722f * bb < 0.4f
        if (pov) {
            // Below ground the distance is dark (a tunnel, a hall's far end); at street level it stays the sky/surface background.
            val z = (eyeY - StationFirstPerson.EYE.toFloat()) / f.stretch.coerceAtLeast(0.1f)
            val k = ((0.8f - z) / 2.6f).coerceIn(0f, 1f)
            val ur = if (dark) 0x1D / 255f else 0x3B / 255f
            val ug = if (dark) 0x1C / 255f else 0x39 / 255f
            val ub = if (dark) 0x1A / 255f else 0x34 / 255f
            br += (ur - br) * k; bgG += (ug - bgG) * k; bb += (ub - bb) * k
        }
        GLES20.glClearColor(br, bgG, bb, 1f)
        GLES20.glClearStencil(0)
        GLES20.glStencilMask(0xFF)
        GLES20.glDepthMask(true)
        GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT or GLES20.GL_DEPTH_BUFFER_BIT or GLES20.GL_STENCIL_BUFFER_BIT)
        if (program == 0) return
        upload()
        // First person stands inside the full enclosure (wells, atria and stairs connect floors): floor cutaway is off there.
        val focusLo = if (pov) -10000f else f.focusLo
        val focusHi = if (pov) 10000f else f.focusHi
        GLES20.glUseProgram(program)
        GLES20.glDisable(GLES20.GL_CULL_FACE)
        val mvp = f.camera.viewProjection(width.toFloat(), height.toFloat())
        GLES20.glUniformMatrix4fv(uMVP, 1, false, mvp, 0)
        GLES20.glUniform1f(uStretch, f.stretch)
        GLES20.glUniform3f(uOffset, 0f, 0f, 0f)
        GLES20.glUniform2f(uFocus, focusLo, focusHi)
        GLES20.glUniform1f(uAlpha, 1f)
        GLES20.glUniform1f(uRot, 0f)
        GLES20.glUniform3f(uEye, eyeX, eyeY, eyeZ)
        GLES20.glUniform2f(uFog, f.fogNear, f.fogFar)
        GLES20.glUniform3f(uFogColor, br, bgG, bb)
        // the web's lights: from above a grey-blue ground; at eye height a hall lit from all round (the ground warm stone)
        when {
            !pov -> { GLES20.glUniform4f(uHemi, 0.254f, 0.274f, 0.319f, 2.2f); GLES20.glUniform1f(uSun, 1.4f) }
            dark -> { GLES20.glUniform4f(uHemi, 0.144f, 0.133f, 0.115f, 2.3f); GLES20.glUniform1f(uSun, 0.55f) }
            else -> { GLES20.glUniform4f(uHemi, 0.672f, 0.631f, 0.565f, 2.3f); GLES20.glUniform1f(uSun, 0.55f) }
        }
        val xr = f.xray
        val cutaway = !pov && xr != null && xr.size >= 3 && f.xrayRadius > 0f
        if (cutaway) {
            GLES20.glUniform3f(uXray, xr[0], xr[1], xr[2])
            GLES20.glUniform1f(uXrayR, f.xrayRadius)
        } else {
            GLES20.glUniform1f(uXrayR, 0f)
        }
        val layer = if (pov) povBuf else overBuf

        // 1. opaque
        GLES20.glEnable(GLES20.GL_DEPTH_TEST)
        GLES20.glDepthFunc(GLES20.GL_LEQUAL)
        GLES20.glDisable(GLES20.GL_BLEND)
        drawFills(f, translucent = false, pov = pov, focusLo = focusLo, focusHi = focusHi, eyeY = eyeY)
        GLES20.glUniform1f(uPass, 0f)
        draw(mainBuf)
        draw(layer)
        if (!pov) draw(linesBuf, GLES20.GL_LINES)
        drawTrain(cutaway, f.xrayRadius)
        // 2. the way and the walker
        GLES20.glUniform1f(uPass, 2f)
        draw(routeBuf)
        f.walker?.takeIf { it.size >= 3 }?.let { w ->
            GLES20.glUniform3f(uOffset, w[0].toFloat(), w[2].toFloat(), (-w[1]).toFloat())
            GLES20.glUniform1f(uRot, f.walkerHeading)
            draw(walkerBuf)
            GLES20.glUniform1f(uRot, 0f)
            GLES20.glUniform3f(uOffset, 0f, 0f, 0f)
        }
        f.here?.takeIf { it.size >= 3 }?.let { w ->
            GLES20.glUniform3f(uOffset, w[0].toFloat(), w[2].toFloat(), (-w[1]).toFloat())
            draw(hereBuf)
            GLES20.glUniform3f(uOffset, 0f, 0f, 0f)
        }
        // 3. translucent: glass, railings, faint floors and trains below focus, outlines, surrounding buildings
        GLES20.glEnable(GLES20.GL_BLEND)
        GLES20.glBlendFunc(GLES20.GL_SRC_ALPHA, GLES20.GL_ONE_MINUS_SRC_ALPHA)
        GLES20.glDepthMask(false)
        drawFills(f, translucent = true, pov = pov, focusLo = focusLo, focusHi = focusHi, eyeY = eyeY)
        GLES20.glUniform1f(uPass, 1f)
        draw(mainBuf)
        draw(layer)
        if (!pov) draw(linesBuf, GLES20.GL_LINES)
        drawTrain(cutaway, f.xrayRadius)
        if (f.buildings) draw(shellBuf)
        // 4. from above: the way's core where the building hides it, faintly (single-sided, without dark casing or arrowheads)
        if (!pov) {
            GLES20.glDepthFunc(GLES20.GL_GREATER)
            GLES20.glUniform1f(uPass, 5f)
            GLES20.glUniform1f(uAlpha, 0.38f)
            draw(routeBuf)
            GLES20.glUniform1f(uAlpha, 1f)
            GLES20.glDepthFunc(GLES20.GL_LEQUAL)
        }
        GLES20.glDepthMask(true)
        GLES20.glDisable(GLES20.GL_BLEND)
        onDrawn?.invoke()
    }

    private fun upload() {
        val sv = sceneVersion.get()
        val s = scene
        if (s != null && mainBuf.version != sv) {
            val sceneBufs = listOf(
                Triple(mainBuf, s.main.data, s.main.vertexCount),
                Triple(overBuf, s.over.data, s.over.vertexCount),
                Triple(povBuf, s.pov.data, s.pov.vertexCount),
                Triple(linesBuf, s.lines.data, s.lines.vertexCount),
                Triple(shellBuf, s.shell.data, s.shell.vertexCount),
                Triple(fillBuf, s.fillData, s.fillData.size / MeshData.STRIDE),
            )
            var allOk = true
            for ((b, data, count) in sceneBufs) if (!put(b, data, count)) allOk = false
            fills = s.fills
            if (allOk) for ((b, _, _) in sceneBufs) b.version = sv
        } else if (s == null && mainBuf.version != sv) {
            for (b in listOf(mainBuf, overBuf, povBuf, linesBuf, shellBuf, fillBuf)) {
                clearBuf(b)
                b.version = sv
            }
            fills = emptyList()
        }
        sync(routeBuf, routeVersion.get()) { route }
        sync(walkerBuf, walkerVersion.get()) { walker }
        sync(trainBuf, trainVersion.get()) { train }
        sync(hereBuf, hereVersion.get()) { here }
    }

    private inline fun sync(b: Buf, version: Int, mesh: () -> MeshData?) {
        if (b.version == version) return
        val m = mesh()
        val ok = if (m != null) put(b, m.data, m.vertexCount) else { clearBuf(b); true }
        if (ok) b.version = version
    }

    private fun clearBuf(b: Buf) {
        if (b.id != 0) {
            GLES20.glDeleteBuffers(1, intArrayOf(b.id), 0)
            b.id = 0
        }
        b.count = 0
    }

    private fun put(b: Buf, data: FloatArray, count: Int): Boolean {
        val safeCount = minOf(maxOf(0, count), data.size / MeshData.STRIDE)
        if (safeCount == 0) {
            clearBuf(b)
            return true
        }
        if (b.id == 0) {
            val ids = IntArray(1)
            GLES20.glGenBuffers(1, ids, 0)
            b.id = ids[0]
            if (b.id == 0) {
                b.count = 0
                return false
            }
        }
        b.count = safeCount
        val floats = safeCount * MeshData.STRIDE
        var fb = staging
        if (fb == null || fb.capacity() < floats) {
            fb = ByteBuffer.allocateDirect(maxOf(floats, 1 shl 16) * 4).order(ByteOrder.nativeOrder()).asFloatBuffer()
            staging = fb
        }
        fb!!.clear()
        fb.put(data, 0, floats).position(0)
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, b.id)
        GLES20.glBufferData(GLES20.GL_ARRAY_BUFFER, floats * 4, fb, GLES20.GL_STATIC_DRAW)
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, 0)
        // a big station's staging buffer is not kept past its upload
        if (fb.capacity() > (1 shl 22)) staging = null
        return true
    }

    /** Frees GPU buffers and program on the GL thread. */
    fun release() {
        for (b in bufs) { clearBuf(b); b.version = -1 }
        if (program != 0) { GLES20.glDeleteProgram(program); program = 0 }
        staging = null
        fills = emptyList()
    }

    private fun bind(b: Buf): Boolean {
        if (b.id == 0 || b.count == 0) return false
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, b.id)
        val stride = MeshData.STRIDE * 4
        if (aPos >= 0) { GLES20.glEnableVertexAttribArray(aPos); GLES20.glVertexAttribPointer(aPos, 3, GLES20.GL_FLOAT, false, stride, 0) }
        if (aNor >= 0) { GLES20.glEnableVertexAttribArray(aNor); GLES20.glVertexAttribPointer(aNor, 3, GLES20.GL_FLOAT, false, stride, 12) }
        if (aCol >= 0) { GLES20.glEnableVertexAttribArray(aCol); GLES20.glVertexAttribPointer(aCol, 4, GLES20.GL_FLOAT, false, stride, 24) }
        if (aLv >= 0) { GLES20.glEnableVertexAttribArray(aLv); GLES20.glVertexAttribPointer(aLv, 2, GLES20.GL_FLOAT, false, stride, 40) }
        if (aMat >= 0) { GLES20.glEnableVertexAttribArray(aMat); GLES20.glVertexAttribPointer(aMat, 1, GLES20.GL_FLOAT, false, stride, 48) }
        if (aAux >= 0) { GLES20.glEnableVertexAttribArray(aAux); GLES20.glVertexAttribPointer(aAux, 1, GLES20.GL_FLOAT, false, stride, 52) }
        return true
    }

    /** Cut the concourse above a walk, but keep the coach you're boarding intact. */
    private fun drawTrain(cutaway: Boolean, radius: Float) {
        if (trainBuf.count == 0) return
        if (cutaway) GLES20.glUniform1f(uXrayR, 0f)
        draw(trainBuf)
        if (cutaway) GLES20.glUniform1f(uXrayR, radius)
    }

    private fun draw(b: Buf, mode: Int = GLES20.GL_TRIANGLES) {
        if (!bind(b)) return
        GLES20.glDrawArrays(mode, 0, b.count)
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, 0)
    }

    /**
     * The stencil fills of this view whose floor is in focus (opaque) or below it (faint); those above are lifted away.
     * Bit 0 of the stencil marks the polygon (even-odd), bit 1 its openings; the cover paints where only bit 0 is set and
     * clears both as it goes (with a fast stencil scrub whenever x-ray or ceiling culling can discard cover fragments).
     */
    private fun drawFills(f: StationFrame, translucent: Boolean, pov: Boolean, focusLo: Float, focusHi: Float, eyeY: Float) {
        if (fills.isEmpty() || !bind(fillBuf)) return
        GLES20.glEnable(GLES20.GL_STENCIL_TEST)
        val skip = if (pov) Fill.OVERHEAD else Fill.FIRST_PERSON
        val xr = f.xray
        val hasXray = !pov && xr != null && xr.size >= 3 && f.xrayRadius > 0f
        for (fl in fills) {
            if (fl.mode == skip || fl.alpha < 0.004f) continue
            if (fl.mat == StationMat.CEIL && eyeY > fl.y * f.stretch + 0.01f) continue
            if (fl.levelLo > focusHi + 0.01f) continue
            val faint = fl.levelHi < focusLo - 0.01f || fl.alpha < 0.985f
            if (faint != translucent) continue
            // mark the polygon (even-odd) in the stencil, and its openings (uPass = 3: stencil-only fragment shader)
            GLES20.glUniform1f(uPass, 3f)
            GLES20.glColorMask(false, false, false, false)
            GLES20.glDepthMask(false)
            GLES20.glDisable(GLES20.GL_DEPTH_TEST)
            GLES20.glStencilMask(0x01)
            GLES20.glStencilFunc(GLES20.GL_ALWAYS, 0, 0xFF)
            GLES20.glStencilOp(GLES20.GL_KEEP, GLES20.GL_KEEP, GLES20.GL_INVERT)
            GLES20.glDrawArrays(GLES20.GL_TRIANGLES, fl.fanFirst, fl.fanCount)
            if (fl.holeCount > 0) {
                GLES20.glStencilMask(0x02)
                GLES20.glStencilFunc(GLES20.GL_ALWAYS, 0x02, 0xFF)
                GLES20.glStencilOp(GLES20.GL_KEEP, GLES20.GL_KEEP, GLES20.GL_REPLACE)
                GLES20.glDrawArrays(GLES20.GL_TRIANGLES, fl.holeFirst, fl.holeCount)
            }
            // paint the cover where it is marked (and not opened), and clear the marks as it goes
            GLES20.glUniform1f(uPass, 4f)
            GLES20.glStencilMask(0xFF)
            GLES20.glColorMask(true, true, true, true)
            GLES20.glDepthMask(!translucent)
            GLES20.glEnable(GLES20.GL_DEPTH_TEST)
            GLES20.glStencilFunc(GLES20.GL_EQUAL, 0x01, 0x03)
            GLES20.glStencilOp(GLES20.GL_ZERO, GLES20.GL_ZERO, GLES20.GL_ZERO)
            if (fl.pushedBack) { GLES20.glEnable(GLES20.GL_POLYGON_OFFSET_FILL); GLES20.glPolygonOffset(1.5f, 2f) }
            GLES20.glDrawArrays(GLES20.GL_TRIANGLES, fl.coverFirst, 6)
            if (fl.pushedBack) GLES20.glDisable(GLES20.GL_POLYGON_OFFSET_FILL)
            if ((hasXray && fl.y * f.stretch > xr[1] + 1.5f) || fl.mat == StationMat.CEIL) {
                GLES20.glUniform1f(uPass, 3f)
                GLES20.glColorMask(false, false, false, false)
                GLES20.glDepthMask(false)
                GLES20.glDisable(GLES20.GL_DEPTH_TEST)
                GLES20.glStencilFunc(GLES20.GL_NOTEQUAL, 0, 0xFF)
                GLES20.glStencilOp(GLES20.GL_ZERO, GLES20.GL_ZERO, GLES20.GL_ZERO)
                GLES20.glDrawArrays(GLES20.GL_TRIANGLES, fl.coverFirst, 6)
            }
        }
        GLES20.glDisable(GLES20.GL_STENCIL_TEST)
        GLES20.glColorMask(true, true, true, true)
        GLES20.glDepthMask(!translucent)
        GLES20.glEnable(GLES20.GL_DEPTH_TEST)
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, 0)
    }

    private fun compile(type: Int, src: String): Int {
        val s = GLES20.glCreateShader(type)
        if (s == 0) throw IllegalStateException("shader: create failed")
        GLES20.glShaderSource(s, src)
        GLES20.glCompileShader(s)
        val ok = IntArray(1)
        GLES20.glGetShaderiv(s, GLES20.GL_COMPILE_STATUS, ok, 0)
        if (ok[0] == 0) { val log = GLES20.glGetShaderInfoLog(s); GLES20.glDeleteShader(s); throw IllegalStateException("shader: $log") }
        return s
    }

    private fun link(vs: String, fs: String): Int {
        val p = GLES20.glCreateProgram()
        if (p == 0) throw IllegalStateException("program: create failed")
        var vsId = 0
        var fsId = 0
        try {
            vsId = compile(GLES20.GL_VERTEX_SHADER, vs)
            fsId = compile(GLES20.GL_FRAGMENT_SHADER, fs)
            GLES20.glAttachShader(p, vsId)
            GLES20.glAttachShader(p, fsId)
            GLES20.glLinkProgram(p)
            val ok = IntArray(1)
            GLES20.glGetProgramiv(p, GLES20.GL_LINK_STATUS, ok, 0)
            if (ok[0] == 0) {
                val log = GLES20.glGetProgramInfoLog(p)
                GLES20.glDeleteProgram(p)
                throw IllegalStateException("program: $log")
            }
            return p
        } catch (e: RuntimeException) {
            if (p != 0) GLES20.glDeleteProgram(p)
            throw e
        } finally {
            if (vsId != 0) { GLES20.glDetachShader(p, vsId); GLES20.glDeleteShader(vsId) }
            if (fsId != 0) { GLES20.glDetachShader(p, fsId); GLES20.glDeleteShader(fsId) }
        }
    }

    companion object {
        internal const val VERTEX = """
uniform mat4 uMVP;
uniform float uStretch;
uniform vec3 uOffset;
uniform vec2 uFocus;
uniform float uRot;
attribute vec3 aPos;
attribute vec3 aNor;
attribute vec4 aCol;
attribute vec2 aLv;
attribute float aMat;
attribute float aAux;
varying vec4 vCol;
varying vec3 vNor;
varying vec3 vWorld;
varying float vMat;
varying float vAux;
void main() {
  float cr = cos(uRot); float sr = sin(uRot);
  // turned round the vertical (world z is south, so a heading from east counter-clockwise turns x towards -z)
  vec3 q = vec3(aPos.x * cr + aPos.z * sr, aPos.y, -aPos.x * sr + aPos.z * cr);
  vec3 p = q + uOffset;
  p.y *= uStretch;
  vWorld = p;
  gl_Position = uMVP * vec4(p, 1.0);
  vec3 nr = vec3(aNor.x * cr + aNor.z * sr, aNor.y, -aNor.x * sr + aNor.z * cr);
  vNor = vec3(nr.x, nr.y / uStretch, nr.z);
  float a = aCol.a;
  if (aLv.x > uFocus.y + 0.01) a = 0.0;
  else if (aLv.y < uFocus.x - 0.01) a = a * 0.2;
  vCol = vec4(aCol.rgb, a);
  vMat = aMat;
  vAux = aAux;
}
"""
        /**
         * Lambert under a hemisphere light (sky white, [uHemi] its ground colour in linear light and its intensity) and a
         * sun from the south-west ([uSun]), as three.js computes it: diffuse + emissive composed in linear light, encoded
         * back to sRGB. Lit from the side it is seen from. The materials ([StationMat]) dress first person's surfaces from
         * their world position, so no textures are needed.
         *
         * `uPass`: 0 = opaque geometry, 1 = translucent geometry, 2 = visible route/markers, 3 = stencil-only fill mark/scrub,
         * 4 = stencil fill cover (with x-ray hole), 5 = occluded route x-ray core (front faces of core/caps only).
         */
        internal const val FRAGMENT = """
#ifdef GL_FRAGMENT_PRECISION_HIGH
precision highp float;
#else
precision mediump float;
#endif
uniform float uPass;
uniform float uAlpha;
uniform vec3 uEye;
uniform vec2 uFog;
uniform vec3 uFogColor;
uniform vec3 uXray;
uniform float uXrayR;
uniform vec4 uHemi;
uniform float uSun;
varying vec4 vCol;
varying vec3 vNor;
varying vec3 vWorld;
varying float vMat;
varying float vAux;
float hash(vec2 p) { return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453); }
void main() {
  if (uPass > 2.5 && uPass < 3.5) { gl_FragColor = vec4(1.0); return; }
  float a = vCol.a * uAlpha;
  if (a < 0.004) discard;
  if (uPass < 0.5 && a < 0.985) discard;
  if (uPass > 0.5 && uPass < 1.5 && a >= 0.985) discard;
  float id = floor(vMat + 0.01);
  if (uPass > 4.5) {
    if ((id > 6.5 && id < 8.5) || !gl_FrontFacing) discard;
    gl_FragColor = vec4(vCol.rgb, a);
    return;
  }
  if (uXrayR > 0.0 && (uPass < 1.5 || (uPass > 3.5 && uPass < 4.5)) && vWorld.y > uXray.y + 1.5) {
    vec3 ab = uEye - uXray;
    float ab2 = dot(ab, ab);
    float rawT = dot(vWorld - uXray, ab);
    if (ab2 > 1e-4 && rawT > 0.0) {
      float t = clamp(rawT / ab2, 0.0, 1.0);
      if (length(vWorld - (uXray + ab * t)) < uXrayR) discard;
    }
  }
  float h = max((vMat - id) * 10.0, 0.1);
  vec3 c = vCol.rgb;
  vec3 glow = vec3(0.0);
  float selfGlow = 0.0;
  float lit = 1.0;
  vec3 toEye = uEye - vWorld;
  float dist = length(toEye);
  float nearF = clamp(1.0 - dist / 32.0, 0.0, 1.0);
  if (id < 0.5) {
  } else if (id < 1.5) {
    // stone tiles of 60 cm, each subtly varied, anti-aliased grout joints between them
    vec2 t = vWorld.xz / 0.6;
    vec2 f = fract(t);
    vec2 cell = floor(t);
    c *= 0.972 + 0.038 * hash(cell) + 0.010 * (hash(floor(vWorld.xz / 0.09)) - 0.5) * nearF;
    float edge = min(min(f.x, 1.0 - f.x), min(f.y, 1.0 - f.y));
    float g = 1.0 - smoothstep(0.007, 0.018, edge);
    c *= 1.0 - 0.14 * g * nearF;
  } else if (id < 2.5) {
    // architectural wall panels 1.2 m wide: vertical joint, dark skirting, soft contact shade at foot and ceiling
    vec2 tn = vec2(-vNor.z, vNor.x);
    float u = dot(vWorld.xz, tn / max(length(tn), 1e-4)) / 1.2;
    float fu = fract(u);
    float v = clamp(vAux / h, 0.0, 1.0);
    c *= 1.0 - 0.28 * (1.0 - smoothstep(0.0, 0.26, v));
    c *= 1.0 - 0.22 * smoothstep(0.86, 1.0, v);
    float j = 1.0 - smoothstep(0.005, 0.013, min(fu, 1.0 - fu));
    if (h > 2.7) j = max(j, (1.0 - smoothstep(0.004, 0.012, abs(vAux - 2.4))) * 0.65);
    c *= 1.0 - 0.28 * j * nearF;
    c = mix(vCol.rgb * 0.55, c, smoothstep(0.11, 0.13, vAux));
  } else if (id < 3.5) {
    // ceiling seen from below only: 60 cm acoustic panels and a 1.8 m warm LED light strip in each 2.4 m bay
    if (uEye.y > vWorld.y + 0.01) discard;
    vec2 g = fract(vWorld.xz / 0.6);
    float gEdge = min(min(g.x, 1.0 - g.x), min(g.y, 1.0 - g.y));
    c *= 1.0 - 0.19 * (1.0 - smoothstep(0.005, 0.014, gEdge)) * nearF;
    vec2 f = fract(vWorld.xz / 2.4);
    float dx = max(0.125 - f.x, f.x - 0.875);
    float dy = abs(f.y - 0.5) - 0.03;
    float d = max(dx, dy);
    if (d < 0.0) {
      c = vec3(1.0, 0.985, 0.95);
      lit = 0.0;
    } else {
      c *= 1.0 - 0.20 * (1.0 - smoothstep(0.0, 0.008, d)) * nearF;
      glow = vec3(1.0, 0.89, 0.72) * (0.16 * clamp(1.0 - d * 14.0, 0.0, 1.0));
    }
  } else if (id < 5.5) {
    // shop front, 2 m bays: dark plinth, warm-lit glazing (or service panels), mullions, transom and coloured fascia
    vec2 tn = vec2(-vNor.z, vNor.x);
    float u = fract(dot(vWorld.xz, tn / max(length(tn), 1e-4)) / 2.0);
    float v = clamp(vAux / h, 0.0, 1.0);
    c = vec3(0.937, 0.933, 0.918);
    if (v < 0.05) {
      c = vec3(0.337, 0.322, 0.298);
    } else if (v < 0.72) {
      if (id < 4.5) {
        float k = (v - 0.05) / 0.67;
        c = mix(vec3(0.624, 0.714, 0.776), vec3(0.851, 0.902, 0.933), k);
        // linear-space warm interior illumination (#6b5a40 -> #3a3226 * 0.9) so mullions and reflections stay crisp
        glow = mix(vec3(0.148, 0.101, 0.048), vec3(0.038, 0.028, 0.015), k) * 0.9;
        float s = u - 0.16 - k * 0.35;
        float refl = smoothstep(0.0, 0.025, s) * (1.0 - smoothstep(0.245, 0.27, s));
        c += 0.26 * refl * (vec3(1.0) - c);
        float mul = 1.0 - smoothstep(0.013, 0.020, min(u, 1.0 - u));
        c = mix(c, vec3(0.208, 0.220, 0.239), mul);
        glow *= 1.0 - mul;
      } else {
        c = vec3(0.871, 0.859, 0.835);
        float pj = 1.0 - smoothstep(0.004, 0.010, min(u, 1.0 - u));
        c *= 1.0 - 0.16 * pj * nearF;
      }
    } else if (v < 0.75) {
      c = id < 4.5 ? vec3(0.208, 0.220, 0.239) : vec3(0.871, 0.859, 0.835);
    } else if (v < 0.88) {
      c = vCol.rgb;
      float bar = 1.0 - smoothstep(0.004, 0.009, abs(v - 0.815));
      c = mix(c, vec3(1.0), 0.75 * bar);
      glow = vec3(0.014);
    }
    c *= 1.0 - 0.26 * (1.0 - smoothstep(0.0, 0.16, v));
  } else if (id < 6.5) {
    // cast concrete: fine aggregate + subtle 1.2 m formwork variation
    float n0 = hash(floor(vWorld.xz / 0.25) + floor(vWorld.y / 0.25));
    float n1 = hash(floor(vWorld.xz / 1.20) + floor(vWorld.y / 0.60));
    c *= 1.0 - 0.10 * n0 * n0 - 0.04 * n1;
  } else if (id < 7.5) {
    lit = 0.0;
  } else if (id < 8.5) {
    if (gl_FrontFacing) discard;
    lit = 0.0;
  } else {
    selfGlow = 0.35;
  }
  vec3 cLin = pow(max(c, vec3(0.0)), vec3(2.2));
  vec3 lin = cLin + glow;
  if (lit > 0.5) {
    float nl = length(vNor);
    vec3 n = nl > 1e-5 ? vNor / nl : vec3(0.0, 1.0, 0.0);
    if (dot(n, toEye) < 0.0) n = -n;
    vec3 hemi = mix(uHemi.rgb, vec3(1.0), 0.5 + 0.5 * n.y) * uHemi.a;
    float sun = max(dot(n, vec3(-0.384, 0.768, 0.512)), 0.0) * uSun;
    lin = cLin * ((hemi + vec3(sun)) / 3.14159) + glow + cLin * selfGlow;
  }
  vec3 col = pow(clamp(lin, 0.0, 1.0), vec3(0.4545));
  if (uFog.y > 0.0) {
    float k = clamp((dist - uFog.x) / max(uFog.y - uFog.x, 0.01), 0.0, 1.0);
    col = mix(col, uFogColor, k);
  }
  gl_FragColor = vec4(col, a);
}
"""
    }
}

/** An EGL config with depth and stencil, 4× multisampled where the device has it. */
internal class StationConfigChooser : GLSurfaceView.EGLConfigChooser {
    override fun chooseConfig(egl: EGL10, display: EGLDisplay): EGLConfig {
        val tries = listOf(
            intArrayOf(EGL10.EGL_RED_SIZE, 8, EGL10.EGL_GREEN_SIZE, 8, EGL10.EGL_BLUE_SIZE, 8, EGL10.EGL_DEPTH_SIZE, 24, EGL10.EGL_STENCIL_SIZE, 8,
                EGL10.EGL_RENDERABLE_TYPE, 4, EGL10.EGL_SAMPLE_BUFFERS, 1, EGL10.EGL_SAMPLES, 4, EGL10.EGL_NONE),
            intArrayOf(EGL10.EGL_RED_SIZE, 8, EGL10.EGL_GREEN_SIZE, 8, EGL10.EGL_BLUE_SIZE, 8, EGL10.EGL_DEPTH_SIZE, 24, EGL10.EGL_STENCIL_SIZE, 8,
                EGL10.EGL_RENDERABLE_TYPE, 4, EGL10.EGL_NONE),
            intArrayOf(EGL10.EGL_RED_SIZE, 8, EGL10.EGL_GREEN_SIZE, 8, EGL10.EGL_BLUE_SIZE, 8, EGL10.EGL_DEPTH_SIZE, 16, EGL10.EGL_STENCIL_SIZE, 8,
                EGL10.EGL_RENDERABLE_TYPE, 4, EGL10.EGL_NONE),
            intArrayOf(EGL10.EGL_DEPTH_SIZE, 16, EGL10.EGL_STENCIL_SIZE, 8, EGL10.EGL_RENDERABLE_TYPE, 4, EGL10.EGL_NONE),
        )
        for (attrs in tries) {
            val n = IntArray(1)
            val configs = arrayOfNulls<EGLConfig>(1)
            if (egl.eglChooseConfig(display, attrs, configs, 1, n) && n[0] > 0 && configs[0] != null) return configs[0]!!
        }
        throw IllegalArgumentException("No EGL config with depth and stencil")
    }
}
