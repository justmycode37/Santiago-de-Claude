package app.omniroute.santiago.map

import android.graphics.Color
import android.graphics.SurfaceTexture
import android.opengl.EGL14
import android.opengl.EGLContext
import android.opengl.GLES11Ext
import android.opengl.GLES20
import android.opengl.GLES30
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.Surface
import app.omniroute.santiago.rendering.MapLayerBridge
import app.omniroute.santiago.rendering.MapLayerFrame
import app.omniroute.santiago.rendering.MapLayerPrograms
import app.omniroute.santiago.rendering.MapLayerRenderer
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.atomic.AtomicInteger
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.pow
import org.maplibre.android.maps.Style

private const val TAG = "EnginePictures"

/**
 * Which picture of the engine's may be laid into which frame of MapLibre's. The engine has one on its way at most
 * ([MapEngineView.taken]), so this is all there is to know about it.
 *
 * One with another ground may only be seen together with the camera it was drawn for, or what MapLibre builds on the
 * ground would swim over it. It is offered on MapLibre's render thread, between two frames, once the camera is set. One
 * whose signs alone are new has the camera of the last, and goes into any frame, MapLibre's or a replayed one.
 */
internal class PictureTurn {
    private val state = AtomicInteger(NONE)

    fun offer(ground: Boolean) = state.set(if (ground) WHOLE else SIGNS)

    fun forget() = state.set(NONE)

    /** At the start of a frame of MapLibre's. */
    fun takeWhole() = state.compareAndSet(WHOLE, NONE)

    /** Later in it, or in a frame that keeps what lies under the signs. */
    fun takeSigns() = state.compareAndSet(SIGNS, NONE)

    private companion object {
        const val NONE = 0
        const val SIGNS = 1
        const val WHOLE = 2
    }
}

/**
 * The map's engine in MapLibre's frame: the engine draws its ground and its signs off the screen, and three layers of
 * the style lay them where they belong, so there is one surface on the screen, one order of all that is drawn, and one
 * whole picture for the glass to bend. From the lowest: [GROUND], what MapLibre has on it (relief, a station's floors,
 * blocks, hiking routes), [ROUTE], what stands in 3D, [SIGNS], the glass.
 *
 * The journey's line lies on the engine's ground. [ROUTE] lays the ground once more along it, so that nothing flat and
 * no block hides it. The buildings in detail are see-through there by themselves ([CityLayer.setRoute]).
 *
 * The surfaces outlive a change of style and MapLibre's GL context ([rest]), with their last picture.
 */
internal class EnginePictures(private val density: Float, private val onFailed: () -> Unit) {
    /** An image the engine draws and MapLibre's context reads. */
    private class Image {
        val texture = SurfaceTexture(false)
        val surface = Surface(texture)
        val matrix = FloatArray(16)
        /** The texture's name in the context, or 0. */
        var name = 0

        fun release() {
            surface.release()
            texture.release()
        }
    }

    private class Images {
        val ground = Image()
        val signs = Image()
        val both = arrayOf(ground, signs)

        fun release() = both.forEach(Image::release)
    }

    /** Set by the main thread. */
    @Volatile var engine: MapEngineView? = null
    private var width = 0
    private var height = 0
    private var released = false

    /** What is seen until there is a picture (ARGB). */
    @Volatile var background = 0
    val turn = PictureTurn()

    /** Set by the main thread, or by the render thread after a loss. */
    @Volatile private var images = Images()

    private val main = Handler(Looper.getMainLooper())

    /** Render thread only, from here on. */
    private var context: EGLContext = EGL14.EGL_NO_CONTEXT
    private var hasPicture = false
    private val ids = IntArray(1)
    private val viewport = IntArray(4)
    /** Counts the pictures laid so far: whoever keeps something of one sees by it that there is another. */
    var count = 0
        private set

    // ---- Main thread ----

    /** The map's size in pixels. The engine draws from now on. */
    fun size(w: Int, h: Int) {
        if (released || w <= 0 || h <= 0 || (w == width && h == height)) return
        width = w
        height = h
        show(images) {}
    }

    private fun show(now: Images, then: () -> Unit) {
        val to = engine
        if (to == null || width == 0) return then()
        for (image in now.both) image.texture.setDefaultBufferSize(width, height)
        to.show(now.ground.surface, now.signs.surface, width, height, then)
    }

    /** Where the journey lies open on the ground: longitude, latitude… of each line, [points] wide at most. */
    fun route(open: List<DoubleArray>, points: Double) {
        band.route = BandRoute(open, points.toFloat())
    }

    /** The map ends; what is on the GPU goes with MapLibre's context. */
    fun release() {
        released = true
        turn.forget()
        val last = images
        val to = engine
        engine = null
        if (to == null) last.release() else to.close(last::release)
    }

    // ---- Render thread ----

    /** Before the context goes with a map that is not seen: the pictures stay, and the next context gets them. */
    fun rest() {
        if (context == EGL14.EGL_NO_CONTEXT || context != EGL14.eglGetCurrentContext()) return
        try {
            for (image in images.both) {
                image.texture.detachFromGLContext()
                image.name = 0
            }
            context = EGL14.EGL_NO_CONTEXT
        } catch (e: RuntimeException) {
            replace(e)
        }
    }

    /** The images can be read in the context that draws now. */
    private fun ready(): Boolean {
        val now = EGL14.eglGetCurrentContext()
        if (context != EGL14.EGL_NO_CONTEXT && context == now) return true
        // (a texture that went with its context cannot be told so: there have to be others)
        if (images.both.any { it.name != 0 }) replace(null)
        return try {
            for (image in images.both) {
                GLES20.glGenTextures(1, ids, 0)
                image.texture.attachToGLContext(ids[0])
                image.name = ids[0]
                GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, image.name)
                // Pixel for pixel: what the engine drew stays as sharp as it is.
                for (filter in intArrayOf(GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_TEXTURE_MAG_FILTER)) GLES20
                    .glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, filter, GLES20.GL_NEAREST)
                image.texture.getTransformMatrix(image.matrix)
            }
            context = now
            true
        } catch (e: RuntimeException) {
            replace(e)
            false
        } finally {
            GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, 0)
        }
    }

    private fun replace(why: RuntimeException?) {
        Log.i(TAG, "The engine gets other surfaces", why)
        val old = images
        val next = Images()
        images = next
        context = EGL14.EGL_NO_CONTEXT
        hasPicture = false
        turn.forget()
        main.post { if (released) next.release() else show(next, old::release) }
    }

    /** Puts the picture that is on its way in the place of the last. */
    private fun latch() {
        // (MapLibre keeps its own record of which unit is active)
        GLES20.glGetIntegerv(GLES20.GL_ACTIVE_TEXTURE, ids, 0)
        val unit = ids[0]
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
        try {
            val from = images
            // (else the picture went with the surfaces, and another one comes)
            if (ready() && images === from) {
                for (image in from.both) {
                    image.texture.updateTexImage()
                    image.texture.getTransformMatrix(image.matrix)
                }
                hasPicture = true
                count++
            }
        } catch (e: RuntimeException) {
            replace(e)
        } finally {
            GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, 0)
            GLES20.glActiveTexture(unit)
        }
        engine?.taken()
    }

    /** A program of one of the layers, and its corners. */
    private inner class Pen(private val vertex: String, private val fragment: String, private val names: List<String>) {
        var program = 0
            private set

        var at = IntArray(0)
            private set

        private var vertexArray = 0
        private val buffers = IntArray(2)

        fun init(attributes: List<String>) {
            program = MapLayerPrograms.build(TAG, vertex, fragment, attributes)
            check(program != 0) { "the engine's pictures cannot be drawn" }
            at = MapLayerPrograms.uniforms(program, names)
            GLES30.glGenVertexArrays(1, ids, 0)
            vertexArray = ids[0]
            GLES20.glGenBuffers(2, buffers, 0)
        }

        /** Binds its corners and indices, for [begin] or for filling them. */
        fun bind() {
            GLES30.glBindVertexArray(vertexArray)
            GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, buffers[0])
            GLES20.glBindBuffer(GLES20.GL_ELEMENT_ARRAY_BUFFER, buffers[1])
        }

        fun begin(image: Image) {
            GLES20.glDisable(GLES20.GL_SCISSOR_TEST)
            GLES20.glDisable(GLES20.GL_STENCIL_TEST)
            GLES20.glDisable(GLES20.GL_CULL_FACE)
            GLES20.glDepthMask(false)
            GLES20.glColorMask(true, true, true, true)
            GLES20.glUseProgram(program)
            GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
            GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, image.name)
            GLES20.glUniformMatrix4fv(at[0], 1, false, image.matrix, 0)
            bind()
        }

        fun end() {
            GLES30.glBindVertexArray(0)
            GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, 0)
            GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, 0)
        }

        fun delete() {
            GLES20.glDeleteProgram(program)
            GLES20.glDeleteBuffers(2, buffers, 0)
            ids[0] = vertexArray
            GLES30.glDeleteVertexArrays(1, ids, 0)
        }
    }

    private abstract inner class Layer : MapLayerRenderer {
        override fun contextCreated() {
            // (another context can have the handle of one that is gone)
            val name = images.ground.name
            if (name != 0 && !GLES20.glIsTexture(name)) context = EGL14.EGL_NO_CONTEXT
        }

        // (its own context is gone, and with it the one of the images)
        override fun contextLost() {
            context = EGL14.EGL_NO_CONTEXT
        }
    }

    /** One image over the whole screen. */
    private abstract inner class Sheet : Layer() {
        private val pen = Pen(SHEET_VERTEX, SHEET_FRAGMENT, listOf("uImage"))

        override fun contextCreated() {
            super.contextCreated()
            pen.init(listOf("aPlace"))
            pen.bind()
            uploadFloats(floatArrayOf(-1f, -1f, 3f, -1f, -1f, 3f))
            GLES20.glEnableVertexAttribArray(0)
            GLES20.glVertexAttribPointer(0, 2, GLES20.GL_FLOAT, false, 0, 0)
            GLES30.glBindVertexArray(0)
            GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, 0)
        }

        override fun contextDestroyed() = pen.delete()

        protected fun lay(image: Image) {
            pen.begin(image)
            GLES20.glDrawArrays(GLES20.GL_TRIANGLES, 0, 3)
            pen.end()
        }
    }

    private val groundSheet =
        object : Sheet() {
            override fun prepare(frame: MapLayerFrame) {
                if (turn.takeWhole()) latch()
            }

            override fun render(frame: MapLayerFrame) {
                GLES20.glDisable(GLES20.GL_BLEND)
                if (!hasPicture || !readyToDraw()) {
                    val c = background
                    GLES20.glDisable(GLES20.GL_SCISSOR_TEST)
                    GLES20.glColorMask(true, true, true, true)
                    GLES20.glClearColor(Color.red(c) / 255f, Color.green(c) / 255f, Color.blue(c) / 255f, 1f)
                    GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT)
                    return
                }
                // MapLibre draws what is opaque before all else, whatever its place in the style, and says so in the
                // depth. The ground is behind everything, so it only fills what is still free.
                GLES20.glEnable(GLES20.GL_DEPTH_TEST)
                GLES20.glDepthFunc(GLES20.GL_LEQUAL)
                GLES20.glDepthRangef(0f, 1f)
                lay(images.ground)
            }
        }

    private val signSheet =
        object : Sheet() {
            override fun render(frame: MapLayerFrame) {
                if (turn.takeSigns()) latch()
                if (!hasPicture || !readyToDraw()) return
                GLES20.glDisable(GLES20.GL_DEPTH_TEST)
                over()
                lay(images.signs)
            }
        }

    private fun readyToDraw(): Boolean {
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
        return ready() && hasPicture
    }

    /** The engine's colours are multiplied with their alpha. */
    private fun over() {
        GLES20.glEnable(GLES20.GL_BLEND)
        GLES20.glBlendEquation(GLES20.GL_FUNC_ADD)
        GLES20.glBlendFunc(GLES20.GL_ONE, GLES20.GL_ONE_MINUS_SRC_ALPHA)
    }

    private class BandRoute(val lines: List<DoubleArray>, val points: Float)

    private inner class Band : Layer() {
        @Volatile var route = BandRoute(emptyList(), 0f)
        private val pen = Pen(BAND_VERTEX, BAND_FRAGMENT, listOf("uImage", "uMatrix", "uHalf", "uWidth", "uNear"))
        private val view = CityView()
        private val matrix = FloatArray(16)
        private var laid: BandRoute? = null
        private var cut: RouteCut? = null
        private var quads = 0

        override fun contextCreated() {
            super.contextCreated()
            pen.init(listOf("aSeg", "aCorner"))
            pen.bind()
            GLES20.glEnableVertexAttribArray(0)
            GLES20.glEnableVertexAttribArray(1)
            GLES20.glVertexAttribPointer(0, 4, GLES20.GL_FLOAT, false, CityMaskMesh.ROUTE_STRIDE * 4, 0)
            GLES20.glVertexAttribPointer(1, 2, GLES20.GL_FLOAT, false, CityMaskMesh.ROUTE_STRIDE * 4, 16)
            GLES30.glBindVertexArray(0)
            GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, 0)
            laid = null
        }

        override fun contextDestroyed() = pen.delete()

        override fun render(frame: MapLayerFrame) {
            val now = route
            if (now.lines.isEmpty() || !hasPicture || !readyToDraw()) return
            view.set(
                frame.values,
                8,
                frame.longitude,
                frame.latitude,
                frame.zoom,
                frame.pitch,
                frame.height,
                frame.fieldOfView,
            )
            val old = cut
            val fits =
                old != null && old.serves(frame.longitude, frame.latitude, frame.zoom, max(frame.width, frame.height))
            if (!fits || laid !== now) {
                val next =
                    if (fits) old!!
                    else RouteCut.at(frame.longitude, frame.latitude, frame.zoom, max(frame.width, frame.height))
                cut = next
                laid = now
                val segments = next.segments(now.lines)
                quads = segments.size / 4
                if (quads > 0) {
                    pen.bind()
                    uploadFloats(CityMaskMesh.route(segments))
                    uploadShorts(CityMaskMesh.indices(quads))
                    GLES30.glBindVertexArray(0)
                    GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, 0)
                }
            }
            if (quads == 0) return
            GLES20.glGetIntegerv(GLES20.GL_VIEWPORT, viewport, 0)
            val origin = cut!!.origin
            view.matrix(origin.longitude, origin.latitude, 1.0, view.near, view.near * 4000, matrix)
            GLES20.glDisable(GLES20.GL_DEPTH_TEST)
            over()
            pen.begin(images.ground)
            GLES20.glUniformMatrix4fv(pen.at[1], 1, false, matrix, 0)
            GLES20.glUniform2f(pen.at[2], viewport[2] / 2f, viewport[3] / 2f)
            // (and a pixel on each side, over which it fades)
            GLES20.glUniform1f(pen.at[3], now.points * density + 2f)
            GLES20.glUniform1f(pen.at[4], view.near.toFloat())
            GLES20.glDrawElements(GLES20.GL_TRIANGLES, quads * 6, GLES20.GL_UNSIGNED_SHORT, 0)
            pen.end()
        }
    }

    private val band = Band()

    private fun failed() {
        main.post { if (!released) onFailed() }
    }

    private val groundBridge = MapLayerBridge(groundSheet) { failed() }
    private val bandBridge = MapLayerBridge(band) { failed() }

    /** The signs' layer, to draw them again over a map that stands still. */
    val signs = MapLayerBridge(signSheet) { failed() }

    /** Main thread. Lays the ground under all of [style] and the journey over what lies flat on it. */
    fun install(style: Style) {
        val floor = groundBridge.layer(GROUND)
        val journey = bandBridge.layer(ROUTE)
        if (floor == null || journey == null) return failed()
        style.addLayerAt(floor, 0)
        // (over the last thing on the ground, which are the mouths of road tunnels)
        if (style.getLayer(GROUND_TOP) == null) style.addLayer(journey) else style.addLayerAbove(journey, GROUND_TOP)
    }

    /** Main thread. Lays the signs over all that [style] has by now. */
    fun installSigns(style: Style) {
        signs.layer(SIGNS)?.let(style::addLayer) ?: failed()
    }

    private fun uploadFloats(data: FloatArray) {
        val buffer = ByteBuffer.allocateDirect(data.size * 4).order(ByteOrder.nativeOrder())
        buffer.asFloatBuffer().put(data)
        GLES20.glBufferData(GLES20.GL_ARRAY_BUFFER, data.size * 4, buffer, GLES20.GL_STATIC_DRAW)
    }

    private fun uploadShorts(data: ShortArray) {
        val buffer = ByteBuffer.allocateDirect(data.size * 2).order(ByteOrder.nativeOrder())
        buffer.asShortBuffer().put(data)
        GLES20.glBufferData(GLES20.GL_ELEMENT_ARRAY_BUFFER, data.size * 2, buffer, GLES20.GL_STATIC_DRAW)
    }

    companion object {
        const val GROUND = "santiago-engine-ground"
        const val ROUTE = "santiago-engine-route"
        const val SIGNS = "santiago-engine-signs"
        /** The uppermost of what MapStyles lays flat on the ground. */
        const val GROUND_TOP = "road-portal"

        // External images are read in the first version of the language: not every device takes them in the third.
        private const val EXTERNAL = "#extension GL_OES_EGL_image_external : require\nprecision highp float;\n"
        private const val SHEET_VERTEX =
            """uniform highp mat4 uImage;
attribute vec2 aPlace;
varying highp vec2 vAt;
void main() {
    vAt = (uImage * vec4(aPlace * 0.5 + 0.5, 0.0, 1.0)).xy;
    gl_Position = vec4(aPlace, 1.0, 1.0);
}
"""
        private const val SHEET_FRAGMENT =
            EXTERNAL +
                """uniform samplerExternalOES uPicture;
varying highp vec2 vAt;
void main() { gl_FragColor = texture2D(uPicture, vAt); }
"""
        // As the buildings' mask of the route (CityShaders.ROUTE_VERTEX), in the plane of the screen.
        private const val BAND_VERTEX =
            """uniform highp mat4 uMatrix;
uniform highp vec2 uHalf;
uniform highp float uWidth;
uniform highp float uNear;
attribute vec4 aSeg;
attribute vec2 aCorner;
varying highp float vAcross;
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
    vec2 at = (atA ? sa : sb) + (across * aCorner.y + dir * (atA ? -1.0 : 1.0)) * uWidth * 0.5;
    gl_Position = vec4(at / uHalf, 0.0, 1.0);
}
"""
        // The very pixel of the ground that belongs here: where nothing hides it, nothing changes.
        private const val BAND_FRAGMENT =
            EXTERNAL +
                """uniform samplerExternalOES uPicture;
uniform highp mat4 uImage;
uniform highp vec2 uHalf;
uniform highp float uWidth;
varying highp float vAcross;
void main() {
    float a = clamp((1.0 - abs(vAcross)) * uWidth * 0.5, 0.0, 1.0);
    vec2 at = (uImage * vec4(gl_FragCoord.xy * 0.5 / uHalf, 0.0, 1.0)).xy;
    gl_FragColor = vec4(texture2D(uPicture, at).rgb * a, a);
}
"""
    }
}

/** The part of a journey's lines that a screen can show round a place, with no more corners than it can tell apart. */
internal class RouteCut
private constructor(
    val origin: CityOrigin,
    private val zoom: Double,
    private val reach: Double,
    private val step: Double,
) {
    /** Still enough for another camera; [points]: the longer side of the screen. */
    fun serves(longitude: Double, latitude: Double, zoom: Double, points: Double): Boolean {
        if (abs(zoom - this.zoom) > 1) return false
        val away = hypot(origin.x(longitude), origin.y(latitude))
        return away + sight(latitude, zoom, points) <= reach
    }

    fun segments(lines: List<DoubleArray>): FloatArray = CityRoute.segments(lines.map(::thin), origin, reach, MOST)

    /** Without the corners that lie within [step] of the one before. */
    private fun thin(line: DoubleArray): DoubleArray {
        val out = DoubleArray(line.size)
        var n = 0
        var i = 0
        while (i + 1 < line.size) {
            val last = i + 3 >= line.size
            val far =
                n == 0 ||
                    hypot(origin.x(line[i]) - origin.x(out[n - 2]), origin.y(line[i + 1]) - origin.y(out[n - 1])) >=
                        step
            if (far || last) {
                out[n++] = line[i]
                out[n++] = line[i + 1]
            }
            i += 2
        }
        return out.copyOf(n)
    }

    companion object {
        /** Quads that indices of 16 bits can tell apart. */
        private const val MOST = 16_383

        private fun point(latitude: Double, zoom: Double) =
            40_075_016.7 * cos(Math.toRadians(latitude)) / (512 * 2.0.pow(zoom))

        /** Metres to the farthest ground in sight: at 60° some seven times the screen's height. */
        private fun sight(latitude: Double, zoom: Double, points: Double) = 8 * points * point(latitude, zoom)

        fun at(longitude: Double, latitude: Double, zoom: Double, points: Double): RouteCut {
            // (room to move, and to go out by half a zoom, before the lines are cut anew)
            val reach = 1.5 * sight(latitude, zoom, points)
            return RouteCut(CityOrigin(longitude, latitude), zoom, reach, point(latitude, zoom) / 2)
        }
    }
}
