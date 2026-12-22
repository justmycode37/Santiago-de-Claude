package app.omniroute.santiago.rendering

import android.opengl.EGL14
import android.opengl.GLES20
import android.opengl.GLES30
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.os.Trace
import android.util.Log
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

private const val TAG = "MapReplay"

/** The picture of the still map, kept on the GPU. Everything is called on MapLibre's render thread. */
internal interface StillPicture {
    /** Copies the framebuffer MapLibre draws into, as it is now. False: it cannot be kept on this device. */
    fun take(): Boolean
    /** Starts a frame of our own and fills it with the picture. False: the surface is not the one it was taken from. */
    fun begin(): Boolean
    /** Puts MapLibre's GL state back and shows the frame. False: the surface or context is gone. */
    fun show(): Boolean
    /** MapLibre drew a frame: whatever was read of its GL state no longer holds. */
    fun mapDrew()
    fun contextCreated()
    fun contextLost()
    fun release()
}

/**
 * Shows moving markers and glass over a map that stands still without having MapLibre draw the map again.
 *
 * MapLibre can only draw whole frames: a vehicle that moves by a pixel, or a glass surface that swells under a finger,
 * costs every tile, line and label once more, many times a second. Here the map is copied once, right before the first
 * of the app's own moving layers draws ([layer]), and as long as MapLibre has nothing new to show, a request for a
 * frame becomes that copy, the marker layers and the glass again, drawn and swapped on MapLibre's render thread between
 * its own frames ([queue], MapView.queueEvent, whose events run with the context current and never during a frame).
 *
 * The copy counts only until MapLibre draws again, whatever the reason: a camera move, a tile, a fading label, a new
 * style. So nothing here has to know what the map shows. It is taken only in a frame this class asked for and only once
 * the map draws none of its own accord for [SETTLE_MS], so a moving or loading map pays nothing for it.
 *
 * What the style draws over the markers ([overlaid]: trip and search pins) is not in that copy. While such pins show,
 * the markers need whole frames as before, and glass alone uses a copy taken right before the glass ([beforeGlass]).
 *
 * Requests, [moving], [running] and the wiring belong to the main thread.
 */
internal class MapReplay(
    private val picture: StillPicture = GlStillPicture(),
    private val uptime: () -> Long = SystemClock::uptimeMillis,
    private val postMain: (Runnable) -> Unit = Handler(Looper.getMainLooper()).let { main -> { main.post(it) } },
) {
    /** MapLibreMap.triggerRepaint: a whole frame (null: no map). */
    var repaintMap: (() -> Unit)? = null
    /** MapView.queueEvent (null: every request is a whole frame). */
    var queue: ((Runnable) -> Unit)? = null
    /** The style shows something above the marker layers. */
    var overlaid: () -> Boolean = { false }
    /** The marker layers in drawing order, and the glass above them. */
    @Volatile var markers: List<MapLayerBridge> = emptyList()
    @Volatile var glass: MapLayerBridge? = null
    /** The camera moves, by a finger or by itself: every frame is MapLibre's. */
    @Volatile var moving = false
    /** The map is resumed. */
    @Volatile var running = false

    /** What the copy holds: [NONE], [UNDER] the markers, or everything [OVER] them but the glass. */
    @Volatile private var held = NONE
    /** The copy the next whole frame shall take. */
    private val wanted = AtomicInteger(NONE)
    /** The next whole frame was asked for here, so it says nothing about whether the map rests. */
    private val asked = AtomicBoolean()
    @Volatile private var lastOwnFrame = Long.MIN_VALUE / 2
    @Volatile private var refused = false
    private val queued = AtomicBoolean()

    /** Render thread only. */
    private var frame = DoubleArray(MapLayerFrame.SIZE)
    private var overDue = false

    private val replayNow = Runnable {
        queued.set(false)
        if (!replay()) postMain(wholeFrame)
    }
    private val wholeFrame = Runnable { whole(if (overlaid()) OVER else UNDER) }

    private val bridge = MapLayerBridge(object : MapLayerRenderer {
        override fun contextCreated() {
            held = NONE
            refused = false
            picture.contextCreated()
        }

        override fun render(frame: MapLayerFrame) = mapDraws(frame)

        override fun contextLost() {
            held = NONE
            picture.contextLost()
        }

        override fun contextDestroyed() {
            held = NONE
            picture.release()
        }
    }) { refused = true; held = NONE }

    /** The style layer that marks the place right under the first marker layer; null without the native library. */
    fun layer() = bridge.layer(LAYER)

    /** A marker layer has a new picture. */
    fun markersChanged() = request(markers = true)

    /** Only the glass draws differently. */
    fun glassChanged() = request(markers = false)

    /** The next request is a whole frame again (another style, the map paused). */
    fun forget() {
        held = NONE
        wanted.set(NONE)
    }

    /** Memory is short: the copy goes, and comes back with the next request that can use one. */
    fun trim() {
        forget()
        queue?.invoke(Runnable { if (EGL14.eglGetCurrentContext() != EGL14.EGL_NO_CONTEXT) picture.release() })
    }

    private fun request(markers: Boolean) {
        val post = queue
        val over = overlaid()
        if (post == null || refused || !running || moving || (markers && over)) {
            repaintMap?.invoke()
            return
        }
        val needed = if (over) OVER else UNDER
        if (held != needed) {
            whole(needed)
        } else if (queued.compareAndSet(false, true)) {
            post(replayNow)
        }
    }

    private fun whole(copy: Int) {
        if (!moving) {
            asked.set(true)
            if (uptime() - lastOwnFrame >= SETTLE_MS) wanted.set(copy)
        }
        repaintMap?.invoke()
    }

    /** MapLibre draws a frame and has come to the first marker layer. */
    private fun mapDraws(now: MapLayerFrame) {
        held = NONE
        picture.mapDrew()
        if (!asked.getAndSet(false)) lastOwnFrame = uptime()
        val copy = wanted.getAndSet(NONE)
        overDue = copy == OVER
        now.values.copyInto(frame)
        if (copy == UNDER) take(UNDER)
    }

    /** MapLibre draws a frame and has come to the glass: everything else is in the framebuffer. */
    fun beforeGlass() {
        if (!overDue) return
        overDue = false
        take(OVER)
    }

    private fun take(what: Int) {
        if (refused || moving) return
        if (picture.take()) held = what else refused = true
    }

    /** False when only a whole frame will do. */
    private fun replay(): Boolean {
        val copy = held
        if (!running) return true
        if (copy == NONE || moving) return false
        Trace.beginSection("Santiago.replay")
        try {
            if (!picture.begin()) {
                held = NONE
                return false
            }
            if (copy == UNDER) for (layer in markers) layer.replay(frame)
            glass?.replay(frame)
            if (picture.show()) return true
            held = NONE
            return false
        } finally {
            Trace.endSection()
        }
    }

    internal companion object {
        const val LAYER = "santiago-still-map"
        const val NONE = 0
        const val UNDER = 1
        const val OVER = 2
        /** MapLibre draws no frame of its own accord for this long: the map rests. */
        const val SETTLE_MS = 120L
    }
}

/** [StillPicture] as a texture the size of the map's surface. */
internal class GlStillPicture : StillPicture {
    private val state = MapLayerState()
    private var stateKnown = false
    private val ids = IntArray(1)
    private val size = IntArray(2)
    private var texture = 0
    private var framebuffer = 0
    private var width = 0
    private var height = 0
    private var mapFramebuffer = 0
    private var program = 0
    private var vertexArray = 0

    private fun int(name: Int): Int { GLES20.glGetIntegerv(name, ids, 0); return ids[0] }

    /** The size of the surface in pixels into [size]; false without one. */
    private fun surface(): Boolean {
        val display = EGL14.eglGetCurrentDisplay()
        val surface = EGL14.eglGetCurrentSurface(EGL14.EGL_DRAW)
        return display != EGL14.EGL_NO_DISPLAY && surface != EGL14.EGL_NO_SURFACE &&
            EGL14.eglQuerySurface(display, surface, EGL14.EGL_WIDTH, size, 0) &&
            EGL14.eglQuerySurface(display, surface, EGL14.EGL_HEIGHT, size, 1) && size[0] > 0 && size[1] > 0
    }

    override fun take(): Boolean {
        if (!surface()) return false
        mapFramebuffer = int(GLES30.GL_DRAW_FRAMEBUFFER_BINDING)
        val readFramebuffer = int(GLES30.GL_READ_FRAMEBUFFER_BINDING)
        val fresh = texture == 0 || width != size[0] || height != size[1]
        var ok = true
        if (fresh) {
            // A multisampled framebuffer could only be copied into its own format; MapLibre asks EGL for none.
            if (int(GLES20.GL_SAMPLE_BUFFERS) > 0) return false
            MapLayerTargetPolicy.drainErrors { GLES20.glGetError() }
            ok = build(size[0], size[1])
        }
        if (ok) {
            GLES20.glDisable(GLES20.GL_SCISSOR_TEST)
            GLES30.glBindFramebuffer(GLES30.GL_READ_FRAMEBUFFER, mapFramebuffer)
            GLES30.glBindFramebuffer(GLES30.GL_DRAW_FRAMEBUFFER, framebuffer)
            GLES30.glInvalidateFramebuffer(GLES30.GL_DRAW_FRAMEBUFFER, 1, COLOR, 0)
            GLES30.glBlitFramebuffer(0, 0, width, height, 0, 0, width, height, GLES20.GL_COLOR_BUFFER_BIT, GLES20.GL_NEAREST)
        }
        GLES30.glBindFramebuffer(GLES30.GL_DRAW_FRAMEBUFFER, mapFramebuffer)
        GLES30.glBindFramebuffer(GLES30.GL_READ_FRAMEBUFFER, readFramebuffer)
        if (fresh && (!ok || GLES20.glGetError() != GLES20.GL_NO_ERROR)) {
            Log.w(TAG, "The map's picture cannot be kept: whole frames only")
            deleteTarget()
            return false
        }
        return true
    }

    private fun build(w: Int, h: Int): Boolean {
        deleteTarget()
        if (program == 0) {
            program = MapLayerPrograms.build(TAG, VERTEX, FRAGMENT, emptyList())
            if (program == 0) return false
            GLES30.glGenVertexArrays(1, ids, 0)
            vertexArray = ids[0]
        }
        GLES20.glGenTextures(1, ids, 0)
        texture = ids[0]
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, texture)
        GLES30.glTexStorage2D(GLES20.GL_TEXTURE_2D, 1, GLES30.GL_RGBA8, w, h)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_NEAREST)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_NEAREST)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE)
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, 0)
        GLES20.glGenFramebuffers(1, ids, 0)
        framebuffer = ids[0]
        GLES30.glBindFramebuffer(GLES30.GL_DRAW_FRAMEBUFFER, framebuffer)
        GLES20.glFramebufferTexture2D(
            GLES30.GL_DRAW_FRAMEBUFFER, GLES20.GL_COLOR_ATTACHMENT0, GLES20.GL_TEXTURE_2D, texture, 0,
        )
        width = w
        height = h
        return GLES20.glCheckFramebufferStatus(GLES30.GL_DRAW_FRAMEBUFFER) == GLES20.GL_FRAMEBUFFER_COMPLETE
    }

    override fun begin(): Boolean {
        if (texture == 0 || !surface() || size[0] != width || size[1] != height) return false
        // MapLibre keeps its own record of the state between its frames. One reading serves every frame until it draws
        // again: each of ours ends with exactly that state.
        if (!stateKnown) {
            state.save()
            stateKnown = true
        }
        GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, mapFramebuffer)
        GLES20.glViewport(0, 0, width, height)
        GLES20.glDisable(GLES20.GL_SCISSOR_TEST)
        // Nothing of the buffer's last content is read, so a tiled GPU need not load it.
        if (mapFramebuffer == 0) GLES30.glInvalidateFramebuffer(GLES20.GL_FRAMEBUFFER, 3, SURFACE, 0)
        GLES20.glDisable(GLES20.GL_DEPTH_TEST)
        GLES20.glDisable(GLES20.GL_STENCIL_TEST)
        GLES20.glDisable(GLES20.GL_CULL_FACE)
        GLES20.glDisable(GLES20.GL_BLEND)
        GLES20.glDepthMask(false)
        GLES20.glColorMask(true, true, true, true)
        GLES20.glUseProgram(program)
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, texture)
        GLES30.glBindVertexArray(vertexArray)
        GLES20.glDrawArrays(GLES20.GL_TRIANGLES, 0, 3)
        return true
    }

    override fun show(): Boolean {
        if (mapFramebuffer == 0) GLES30.glInvalidateFramebuffer(GLES20.GL_FRAMEBUFFER, 2, SURFACE_DEPTH, 0)
        state.restore()
        return EGL14.eglSwapBuffers(EGL14.eglGetCurrentDisplay(), EGL14.eglGetCurrentSurface(EGL14.EGL_DRAW))
    }

    override fun mapDrew() {
        stateKnown = false
    }

    override fun contextCreated() = forget()
    override fun contextLost() = forget()

    private fun forget() {
        texture = 0; framebuffer = 0; program = 0; vertexArray = 0
        width = 0; height = 0
        stateKnown = false
    }

    private fun deleteTarget() {
        if (texture != 0) { ids[0] = texture; GLES20.glDeleteTextures(1, ids, 0) }
        if (framebuffer != 0) { ids[0] = framebuffer; GLES20.glDeleteFramebuffers(1, ids, 0) }
        texture = 0; framebuffer = 0; width = 0; height = 0
    }

    override fun release() {
        deleteTarget()
        if (program != 0) GLES20.glDeleteProgram(program)
        if (vertexArray != 0) { ids[0] = vertexArray; GLES30.glDeleteVertexArrays(1, ids, 0) }
        forget()
    }

    private companion object {
        val COLOR = intArrayOf(GLES20.GL_COLOR_ATTACHMENT0)
        val SURFACE = intArrayOf(GLES30.GL_COLOR, GLES30.GL_DEPTH, GLES30.GL_STENCIL)
        val SURFACE_DEPTH = intArrayOf(GLES30.GL_DEPTH, GLES30.GL_STENCIL)
        const val VERTEX = """#version 300 es
void main() {
    gl_Position = vec4(float((gl_VertexID << 1) & 2) * 2.0 - 1.0, float(gl_VertexID & 2) * 2.0 - 1.0, 0.0, 1.0);
}
"""
        // Texel for pixel: what MapLibre drew comes back bit for bit.
        const val FRAGMENT = """#version 300 es
precision highp float;
precision highp int;
uniform highp sampler2D uMap;
out vec4 fragColor;
void main() { fragColor = texelFetch(uMap, ivec2(gl_FragCoord.xy), 0); }
"""
    }
}
