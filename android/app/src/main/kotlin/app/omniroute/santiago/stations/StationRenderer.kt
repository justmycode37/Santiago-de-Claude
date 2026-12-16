package app.omniroute.santiago.stations

import android.opengl.GLES20
import android.opengl.GLSurfaceView
import java.nio.ByteBuffer
import java.nio.ByteOrder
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
     * A see-through hole: whatever stands more than half a metre above [xray] (world, stretched) within [xrayRadius] of
     * the line from the eye to it is not drawn, so no floor or shop hides the step at hand; 0 = none.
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

    override fun hashCode(): Int = camera.hashCode() * 31 + (walker?.contentHashCode() ?: 0)

    private fun DoubleArray?.contentEq(o: DoubleArray?) = if (this == null) o == null else o != null && contentEquals(o)
}

/**
 * Draws a [StationScene] with OpenGL ES 2.0: floors as stencil fills (wells stay open), the rest as lit triangles in
 * two passes (opaque, then translucent without depth writes), the way on top with a faint x-ray where the building
 * hides it, and the walker. Meshes arrive from any thread through the volatile fields; GPU buffers are (re)made on the
 * GL thread, also after the context was lost.
 */
internal class StationRenderer : GLSurfaceView.Renderer {
    @Volatile var scene: StationScene? = null
        set(v) { field = v; sceneVersion++ }
    @Volatile var route: MeshData? = null
        set(v) { field = v; routeVersion++ }
    @Volatile var walker: MeshData? = null
        set(v) { field = v; walkerVersion++ }
    @Volatile var here: MeshData? = null
        set(v) { field = v; hereVersion++ }
    /** The train at its platform (StationTrain), drawn opaque with the floors; null: none. */
    @Volatile var train: MeshData? = null
        set(v) { field = v; trainVersion++ }
    @Volatile var frame: StationFrame = StationFrame(StationCamera())
    /** Called on the GL thread with the drawing size. */
    @Volatile var onSize: ((Int, Int) -> Unit)? = null
    /** Called on the GL thread when the device cannot compile or link the view's shaders (the view then stays empty). */
    @Volatile var onError: ((String) -> Unit)? = null
    /** Called on the GL thread after each frame drawn (first frame: the loading card can go). */
    @Volatile var onDrawn: (() -> Unit)? = null

    @Volatile private var sceneVersion = 0
    @Volatile private var routeVersion = 0
    @Volatile private var walkerVersion = 0
    @Volatile private var hereVersion = 0
    @Volatile private var trainVersion = 0

    private var program = 0
    private var aPos = 0; private var aNor = 0; private var aCol = 0; private var aLv = 0
    private var uMVP = 0; private var uStretch = 0; private var uOffset = 0; private var uFocus = 0; private var uPass = 0; private var uAlpha = 0
    private var uEye = 0; private var uFog = 0; private var uFogColor = 0; private var uXray = 0; private var uXrayR = 0; private var uRot = 0

    private class Buf(var id: Int = 0, var count: Int = 0, var version: Int = -1)
    private val mainBuf = Buf(); private val shellBuf = Buf(); private val fillBuf = Buf(); private val routeBuf = Buf(); private val walkerBuf = Buf(); private val hereBuf = Buf(); private val trainBuf = Buf()
    private var fills: List<Fill> = emptyList()
    private var width = 1; private var height = 1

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
        uMVP = GLES20.glGetUniformLocation(program, "uMVP"); uStretch = GLES20.glGetUniformLocation(program, "uStretch")
        uOffset = GLES20.glGetUniformLocation(program, "uOffset"); uFocus = GLES20.glGetUniformLocation(program, "uFocus")
        uPass = GLES20.glGetUniformLocation(program, "uPass"); uAlpha = GLES20.glGetUniformLocation(program, "uAlpha")
        uEye = GLES20.glGetUniformLocation(program, "uEye"); uFog = GLES20.glGetUniformLocation(program, "uFog")
        uFogColor = GLES20.glGetUniformLocation(program, "uFogColor"); uXray = GLES20.glGetUniformLocation(program, "uXray")
        uXrayR = GLES20.glGetUniformLocation(program, "uXrayR"); uRot = GLES20.glGetUniformLocation(program, "uRot")
        // a new context: every buffer has to be made again
        for (b in listOf(mainBuf, shellBuf, fillBuf, routeBuf, walkerBuf, hereBuf, trainBuf)) { b.id = 0; b.version = -1; b.count = 0 }
    }

    override fun onSurfaceChanged(gl: GL10?, w: Int, h: Int) {
        width = maxOf(1, w); height = maxOf(1, h)
        GLES20.glViewport(0, 0, width, height)
        onSize?.invoke(width, height)
    }

    override fun onDrawFrame(gl: GL10?) {
        val f = frame
        val bg = f.background
        GLES20.glClearColor(((bg shr 16) and 0xFF) / 255f, ((bg shr 8) and 0xFF) / 255f, (bg and 0xFF) / 255f, 1f)
        GLES20.glClearStencil(0)
        GLES20.glStencilMask(0xFF)
        GLES20.glDepthMask(true)
        GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT or GLES20.GL_DEPTH_BUFFER_BIT or GLES20.GL_STENCIL_BUFFER_BIT)
        if (program == 0) return
        upload()
        GLES20.glUseProgram(program)
        GLES20.glDisable(GLES20.GL_CULL_FACE)
        val mvp = f.camera.viewProjection(width.toFloat(), height.toFloat())
        GLES20.glUniformMatrix4fv(uMVP, 1, false, mvp, 0)
        GLES20.glUniform1f(uStretch, f.stretch)
        GLES20.glUniform3f(uOffset, 0f, 0f, 0f)
        GLES20.glUniform2f(uFocus, f.focusLo, f.focusHi)
        GLES20.glUniform1f(uAlpha, 1f)
        GLES20.glUniform1f(uRot, 0f)
        val e = f.camera.eye()
        GLES20.glUniform3f(uEye, e[0].toFloat(), e[1].toFloat(), e[2].toFloat())
        GLES20.glUniform2f(uFog, f.fogNear, f.fogFar)
        GLES20.glUniform3f(uFogColor, ((bg shr 16) and 0xFF) / 255f, ((bg shr 8) and 0xFF) / 255f, (bg and 0xFF) / 255f)
        val xr = f.xray
        if (xr != null && f.xrayRadius > 0f) { GLES20.glUniform3f(uXray, xr[0], xr[1], xr[2]); GLES20.glUniform1f(uXrayR, f.xrayRadius) }
        else GLES20.glUniform1f(uXrayR, 0f)

        // 1. opaque
        GLES20.glEnable(GLES20.GL_DEPTH_TEST)
        GLES20.glDepthFunc(GLES20.GL_LEQUAL)
        GLES20.glDisable(GLES20.GL_BLEND)
        drawFills(f, translucent = false)
        GLES20.glUniform1f(uPass, 0f)
        draw(mainBuf)
        draw(trainBuf)
        // 2. the way and the walker
        GLES20.glUniform1f(uPass, 2f)
        draw(routeBuf)
        f.walker?.let { w ->
            GLES20.glUniform3f(uOffset, w[0].toFloat(), w[2].toFloat(), (-w[1]).toFloat())
            GLES20.glUniform1f(uRot, f.walkerHeading)
            draw(walkerBuf)
            GLES20.glUniform1f(uRot, 0f)
            GLES20.glUniform3f(uOffset, 0f, 0f, 0f)
        }
        f.here?.let { w ->
            GLES20.glUniform3f(uOffset, w[0].toFloat(), w[2].toFloat(), (-w[1]).toFloat())
            draw(hereBuf)
            GLES20.glUniform3f(uOffset, 0f, 0f, 0f)
        }
        // 3. translucent: walls, glass, shops, faint floors, the buildings round it
        GLES20.glEnable(GLES20.GL_BLEND)
        GLES20.glBlendFunc(GLES20.GL_SRC_ALPHA, GLES20.GL_ONE_MINUS_SRC_ALPHA)
        GLES20.glDepthMask(false)
        drawFills(f, translucent = true)
        GLES20.glUniform1f(uPass, 1f)
        draw(mainBuf)
        if (f.buildings) draw(shellBuf)
        // 4. the way where the building hides it, faintly
        GLES20.glDepthFunc(GLES20.GL_GREATER)
        GLES20.glUniform1f(uPass, 2f)
        GLES20.glUniform1f(uAlpha, 0.35f)
        draw(routeBuf)
        GLES20.glUniform1f(uAlpha, 1f)
        GLES20.glDepthFunc(GLES20.GL_LEQUAL)
        GLES20.glDepthMask(true)
        GLES20.glDisable(GLES20.GL_BLEND)
        onDrawn?.invoke()
    }

    private fun upload() {
        val s = scene
        if (s != null && mainBuf.version != sceneVersion) {
            val v = sceneVersion
            put(mainBuf, s.main.data, s.main.vertexCount)
            put(shellBuf, s.shell.data, s.shell.vertexCount)
            put(fillBuf, s.fillData, s.fillData.size / MeshData.STRIDE)
            fills = s.fills
            mainBuf.version = v; shellBuf.version = v; fillBuf.version = v
        } else if (s == null && mainBuf.count != 0) {
            mainBuf.count = 0; shellBuf.count = 0; fillBuf.count = 0; fills = emptyList()
        }
        if (routeBuf.version != routeVersion) {
            val v = routeVersion
            val r = route
            if (r != null) put(routeBuf, r.data, r.vertexCount) else routeBuf.count = 0
            routeBuf.version = v
        }
        if (walkerBuf.version != walkerVersion) {
            val v = walkerVersion
            val w = walker
            if (w != null) put(walkerBuf, w.data, w.vertexCount) else walkerBuf.count = 0
            walkerBuf.version = v
        }
        if (trainBuf.version != trainVersion) {
            val v = trainVersion
            val t = train
            if (t != null) put(trainBuf, t.data, t.vertexCount) else trainBuf.count = 0
            trainBuf.version = v
        }
        if (hereBuf.version != hereVersion) {
            val v = hereVersion
            val w = here
            if (w != null) put(hereBuf, w.data, w.vertexCount) else hereBuf.count = 0
            hereBuf.version = v
        }
    }

    private fun put(b: Buf, data: FloatArray, count: Int) {
        if (b.id == 0) {
            val ids = IntArray(1)
            GLES20.glGenBuffers(1, ids, 0)
            b.id = ids[0]
        }
        b.count = count
        if (count == 0) return
        val fb = ByteBuffer.allocateDirect(data.size * 4).order(ByteOrder.nativeOrder()).asFloatBuffer()
        fb.put(data).position(0)
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, b.id)
        GLES20.glBufferData(GLES20.GL_ARRAY_BUFFER, data.size * 4, fb, GLES20.GL_STATIC_DRAW)
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, 0)
    }

    private fun bind(b: Buf): Boolean {
        if (b.id == 0 || b.count == 0) return false
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, b.id)
        val stride = MeshData.STRIDE * 4
        GLES20.glEnableVertexAttribArray(aPos); GLES20.glVertexAttribPointer(aPos, 3, GLES20.GL_FLOAT, false, stride, 0)
        GLES20.glEnableVertexAttribArray(aNor); GLES20.glVertexAttribPointer(aNor, 3, GLES20.GL_FLOAT, false, stride, 12)
        GLES20.glEnableVertexAttribArray(aCol); GLES20.glVertexAttribPointer(aCol, 4, GLES20.GL_FLOAT, false, stride, 24)
        GLES20.glEnableVertexAttribArray(aLv); GLES20.glVertexAttribPointer(aLv, 2, GLES20.GL_FLOAT, false, stride, 40)
        return true
    }

    private fun draw(b: Buf) {
        if (!bind(b)) return
        GLES20.glDrawArrays(GLES20.GL_TRIANGLES, 0, b.count)
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, 0)
    }

    /** The stencil fills whose floor is in focus (opaque) or below it (faint); those above are lifted away. */
    private fun drawFills(f: StationFrame, translucent: Boolean) {
        if (fills.isEmpty() || !bind(fillBuf)) return
        GLES20.glEnable(GLES20.GL_STENCIL_TEST)
        GLES20.glUniform1f(uPass, 2f)
        for (fl in fills) {
            if (fl.levelLo > f.focusHi + 0.01f) continue
            val faint = fl.levelHi < f.focusLo - 0.01f || fl.alpha < 0.985f
            if (faint != translucent) continue
            // mark the polygon (even-odd) in the stencil
            GLES20.glColorMask(false, false, false, false)
            GLES20.glDepthMask(false)
            GLES20.glDisable(GLES20.GL_DEPTH_TEST)
            GLES20.glStencilFunc(GLES20.GL_ALWAYS, 0, 0xFF)
            GLES20.glStencilOp(GLES20.GL_KEEP, GLES20.GL_KEEP, GLES20.GL_INVERT)
            GLES20.glDrawArrays(GLES20.GL_TRIANGLES, fl.fanFirst, fl.fanCount)
            // paint the cover where it is marked, and clear the mark as it goes
            GLES20.glColorMask(true, true, true, true)
            GLES20.glDepthMask(!translucent)
            GLES20.glEnable(GLES20.GL_DEPTH_TEST)
            GLES20.glStencilFunc(GLES20.GL_NOTEQUAL, 0, 0xFF)
            GLES20.glStencilOp(GLES20.GL_ZERO, GLES20.GL_ZERO, GLES20.GL_ZERO)
            if (fl.pushedBack) { GLES20.glEnable(GLES20.GL_POLYGON_OFFSET_FILL); GLES20.glPolygonOffset(1.5f, 2f) }
            GLES20.glDrawArrays(GLES20.GL_TRIANGLES, fl.coverFirst, 6)
            if (fl.pushedBack) GLES20.glDisable(GLES20.GL_POLYGON_OFFSET_FILL)
        }
        GLES20.glDisable(GLES20.GL_STENCIL_TEST)
        GLES20.glDepthMask(!translucent)
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, 0)
    }

    private fun compile(type: Int, src: String): Int {
        val s = GLES20.glCreateShader(type)
        GLES20.glShaderSource(s, src)
        GLES20.glCompileShader(s)
        val ok = IntArray(1)
        GLES20.glGetShaderiv(s, GLES20.GL_COMPILE_STATUS, ok, 0)
        if (ok[0] == 0) { val log = GLES20.glGetShaderInfoLog(s); GLES20.glDeleteShader(s); throw IllegalStateException("shader: $log") }
        return s
    }

    private fun link(vs: String, fs: String): Int {
        val p = GLES20.glCreateProgram()
        GLES20.glAttachShader(p, compile(GLES20.GL_VERTEX_SHADER, vs))
        GLES20.glAttachShader(p, compile(GLES20.GL_FRAGMENT_SHADER, fs))
        GLES20.glLinkProgram(p)
        val ok = IntArray(1)
        GLES20.glGetProgramiv(p, GLES20.GL_LINK_STATUS, ok, 0)
        if (ok[0] == 0) { val log = GLES20.glGetProgramInfoLog(p); GLES20.glDeleteProgram(p); throw IllegalStateException("program: $log") }
        return p
    }

    companion object {
        private const val VERTEX = """
uniform mat4 uMVP;
uniform float uStretch;
uniform vec3 uOffset;
uniform vec2 uFocus;
uniform float uRot;
attribute vec3 aPos;
attribute vec3 aNor;
attribute vec4 aCol;
attribute vec2 aLv;
varying vec4 vCol;
varying float vShade;
varying vec3 vWorld;
void main() {
  float cr = cos(uRot); float sr = sin(uRot);
  // turned round the vertical (world z is south, so a heading from east counter-clockwise turns x towards −z)
  vec3 q = vec3(aPos.x * cr + aPos.z * sr, aPos.y, -aPos.x * sr + aPos.z * cr);
  vec3 p = q + uOffset;
  p.y *= uStretch;
  vWorld = p;
  gl_Position = uMVP * vec4(p, 1.0);
  vec3 nr = vec3(aNor.x * cr + aNor.z * sr, aNor.y, -aNor.x * sr + aNor.z * cr);
  vec3 n = normalize(vec3(nr.x, nr.y / uStretch, nr.z));
  float l = abs(dot(n, normalize(vec3(0.35, 0.85, 0.4))));
  vShade = 0.6 + 0.4 * l;
  float a = aCol.a;
  if (aLv.x > uFocus.y + 0.01) a = 0.0;
  else if (aLv.y < uFocus.x - 0.01) a = a * 0.2;
  vCol = vec4(aCol.rgb, a);
}
"""
        private const val FRAGMENT = """
precision mediump float;
uniform float uPass;
uniform float uAlpha;
uniform vec3 uEye;
uniform vec2 uFog;
uniform vec3 uFogColor;
uniform vec3 uXray;
uniform float uXrayR;
varying vec4 vCol;
varying float vShade;
varying vec3 vWorld;
void main() {
  float a = vCol.a * uAlpha;
  if (a < 0.004) discard;
  if (uPass < 0.5 && a < 0.985) discard;
  if (uPass > 0.5 && uPass < 1.5 && a >= 0.985) discard;
  if (uXrayR > 0.0 && uPass < 1.5 && vWorld.y > uXray.y + 0.5) {
    vec3 ab = uEye - uXray;
    float t = clamp(dot(vWorld - uXray, ab) / max(dot(ab, ab), 1e-4), 0.0, 1.0);
    if (length(vWorld - (uXray + ab * t)) < uXrayR) discard;
  }
  vec3 c = vCol.rgb * vShade;
  if (uFog.y > 0.0) {
    float k = clamp((distance(vWorld, uEye) - uFog.x) / max(uFog.y - uFog.x, 0.01), 0.0, 1.0);
    c = mix(c, uFogColor, k);
  }
  gl_FragColor = vec4(c, a);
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
