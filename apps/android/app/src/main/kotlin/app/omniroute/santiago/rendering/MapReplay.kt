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
import org.maplibre.android.style.layers.CustomLayer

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

/** Hears on the render thread, right before the glass is replayed, what is under it. */
internal fun interface GlassGround {
    /** [copy] stands for the picture of the map: it is another number whenever that is another picture. */
    fun tell(copy: Int)

    /** The frame the glass was just drawn into did not reach the screen. */
    fun missed() {}
}

/**
 * Shows signs and glass that change over a map that stands still without having MapLibre draw the map again.
 *
 * MapLibre can only draw whole frames: a vehicle that moves by a pixel, or a glass surface that swells under a finger,
 * costs everything it draws once more, buildings and all, many times a second. Here its picture is copied once, right
 * before the engine's signs (vehicles, names, pins) are laid over it ([layer]), and as long as MapLibre has nothing new
 * to show, a request for a frame becomes that copy, the signs and the glass again, drawn and swapped on MapLibre's
 * render thread between its own frames ([queue], MapView.queueEvent, whose events run with the context current and
 * never during a frame).
 *
 * The copy counts only until MapLibre draws again, whatever the reason: a camera move, a tile, a fading label, a new
 * style. So nothing here has to know what the map shows. Every frame MapLibre draws while the camera is still takes a
 * new one, if signs or glass asked for a frame within [WANTED_MS]; a moving map, or one nothing changes on, pays
 * nothing.
 *
 * It has to be every such frame, not just one once the map has come to rest. A frame drawn less than 300 ms after
 * MapLibre last placed its labels makes it ask for further frames until those 300 ms are over (its PlacementController,
 * "stale"). Vehicles that ask for whole frames until the map rests keep it from ever resting.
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
    /** What lies over the copy and under the glass, and a number that is another whenever it looks different. */
    @Volatile var signs: MapLayerBridge? = null
    @Volatile var signsPicture: () -> Int = { 0 }
    @Volatile var glass: MapLayerBridge? = null
    /** Told what the glass is about to be drawn over: it need not blur again what is as it was. */
    @Volatile var ground: GlassGround? = null
    /** The camera moves, by a finger or by itself: every frame is MapLibre's. */
    @Volatile var moving = false
    /** The map is resumed. */
    @Volatile var running = false

    /** The copy shows what MapLibre drew last. */
    @Volatile private var held = false
    /** Counts what made copies worthless, so that a frame already being drawn does not bring one back. */
    private val epoch = AtomicInteger()
    /** The uptime of the last request a copy can serve, or 0. */
    @Volatile private var wish = 0L
    @Volatile private var refused = false
    /** Something has changed that no frame has shown yet. */
    private val dirty = AtomicBoolean()
    /** [replayNow] is waiting or running. */
    private val queued = AtomicBoolean()

    /** Render thread only. */
    private var frame = DoubleArray(MapLayerFrame.SIZE)
    /** Counts what was under the glass, from 1. */
    private var pictures = 0
    private var lastSigns = 0

    private val replayNow = Runnable {
        try {
            // (a frame of the map since the request showed what it was for)
            if (dirty.getAndSet(false) && !replay()) postMain(wholeFrame)
        } finally {
            queued.set(false)
            // MapLibre's render thread runs every waiting event before it looks whether a frame of the map is due.
            // What came up during this one therefore takes the way round the main thread, or replays that follow each
            // other closely would hold the map's own frames back.
            if (dirty.get()) postMain(again)
        }
    }
    private val again = Runnable { if (dirty.get()) queue?.let(::enqueue) }
    private val wholeFrame = Runnable {
        wish = if (moving) 0L else uptime()
        repaintMap?.invoke()
    }

    private val mark =
        MapLayerBridge(
            object : MapLayerRenderer {
                override fun contextCreated() {
                    held = false
                    refused = false
                    picture.contextCreated()
                }

                override fun render(frame: MapLayerFrame) = mapDrawn(frame)

                override fun contextLost() {
                    held = false
                    picture.contextLost()
                }

                override fun contextDestroyed() {
                    held = false
                    picture.release()
                }
            },
        ) {
            refused = true
            held = false
        }

    /**
     * The style layer that marks the place right over everything but the signs and the glass. Null without the native
     * library.
     */
    fun layer(): CustomLayer? = mark.layer(LAYER)

    /** The next request is a whole frame again (another style, the map paused). */
    fun forget() {
        // (first: a frame that reads the epoch after the drop must not find the old wish)
        wish = 0L
        drop()
    }

    private fun drop() =
        synchronized(epoch) {
            epoch.incrementAndGet()
            held = false
        }

    /**
     * Memory is short, or nobody sees the map: the copy goes, and comes back with the next request that can use one.
     */
    fun trim() {
        forget()
        queue?.invoke(
            Runnable {
                // (a frame since then may have taken a new one)
                drop()
                if (EGL14.eglGetCurrentContext() != EGL14.EGL_NO_CONTEXT) picture.release()
            },
        )
    }

    /** The glass draws differently. */
    fun glassChanged() = request()

    /** The signs do, and nothing under them. */
    fun signsChanged() = request()

    private fun request() {
        val post = queue?.takeIf { running && !moving && !refused }
        wish = if (post == null) 0L else uptime()
        if (post == null || !held) {
            repaintMap?.invoke()
        } else {
            dirty.set(true)
            enqueue(post)
        }
    }

    private fun enqueue(post: (Runnable) -> Unit) {
        if (queued.compareAndSet(false, true)) post(replayNow)
    }

    /** MapLibre draws a frame and has come to the signs: everything under them is in the framebuffer. */
    private fun mapDrawn(now: MapLayerFrame) {
        val drawn = epoch.get()
        held = false
        // (signs and glass draw next, as they are by now)
        dirty.set(false)
        picture.mapDrew()
        now.values.copyInto(frame)
        if (refused || moving || uptime() - wish > WANTED_MS) return
        if (!picture.take()) {
            refused = true
            return
        }
        another()
        synchronized(epoch) { if (epoch.get() == drawn) held = true }
    }

    private fun another() {
        pictures = if (pictures == Int.MAX_VALUE) 1 else pictures + 1
    }

    /** False when only a whole frame will do. */
    private fun replay(): Boolean {
        if (!running) return true
        if (!held || moving) return false
        Trace.beginSection("Santiago.replay")
        try {
            if (picture.begin()) {
                signs?.replay(frame)
                val now = signsPicture()
                if (now != lastSigns) another()
                lastSigns = now
                glass?.let {
                    ground?.tell(pictures)
                    it.replay(frame)
                }
                if (picture.show()) return true
                ground?.missed()
            }
            held = false
            return false
        } finally {
            Trace.endSection()
        }
    }

    internal companion object {
        const val LAYER = "santiago-still-map"
        /** A frame of the map takes a copy when one was asked for this long ago at most. */
        const val WANTED_MS = 1_000L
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

    private fun int(name: Int): Int {
        GLES20.glGetIntegerv(name, ids, 0)
        return ids[0]
    }

    /** The size of the surface in pixels into [size]; false without one. */
    private fun surface(): Boolean {
        val display = EGL14.eglGetCurrentDisplay()
        val surface = EGL14.eglGetCurrentSurface(EGL14.EGL_DRAW)
        return display != EGL14.EGL_NO_DISPLAY &&
            surface != EGL14.EGL_NO_SURFACE &&
            EGL14.eglQuerySurface(display, surface, EGL14.EGL_WIDTH, size, 0) &&
            EGL14.eglQuerySurface(display, surface, EGL14.EGL_HEIGHT, size, 1) &&
            size[0] > 0 &&
            size[1] > 0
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
            // (a copy should not mind the mask, but there are drivers where it does)
            GLES20.glColorMask(true, true, true, true)
            GLES30.glBindFramebuffer(GLES30.GL_READ_FRAMEBUFFER, mapFramebuffer)
            GLES30.glBindFramebuffer(GLES30.GL_DRAW_FRAMEBUFFER, framebuffer)
            GLES30.glInvalidateFramebuffer(GLES30.GL_DRAW_FRAMEBUFFER, 1, COLOR, 0)
            GLES30.glBlitFramebuffer(
                0,
                0,
                width,
                height,
                0,
                0,
                width,
                height,
                GLES20.GL_COLOR_BUFFER_BIT,
                GLES20.GL_NEAREST,
            )
        }
        GLES30.glBindFramebuffer(GLES30.GL_DRAW_FRAMEBUFFER, mapFramebuffer)
        GLES30.glBindFramebuffer(GLES30.GL_READ_FRAMEBUFFER, readFramebuffer)
        if (fresh && (!ok || GLES20.glGetError() != GLES20.GL_NO_ERROR)) {
            Log.w(TAG, "The map's picture cannot be kept: whole frames only")
            deleteTargets()
            return false
        }
        return true
    }

    /** Ready to draw and [w] by [h], all earlier pictures gone. */
    private fun build(w: Int, h: Int): Boolean {
        deleteTargets()
        if (program == 0) {
            program = MapLayerPrograms.build(TAG, VERTEX, FRAGMENT, emptyList())
            if (program == 0) return false
            GLES30.glGenVertexArrays(1, ids, 0)
            vertexArray = ids[0]
        }
        width = w
        height = h
        texture = texture()
        framebuffer = framebuffer(texture)
        return framebuffer != 0
    }

    private fun texture(): Int {
        GLES20.glGenTextures(1, ids, 0)
        val name = ids[0]
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, name)
        GLES30.glTexStorage2D(GLES20.GL_TEXTURE_2D, 1, GLES30.GL_RGBA8, width, height)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_NEAREST)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_NEAREST)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE)
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, 0)
        return name
    }

    /** A framebuffer that draws into [texture], left bound; 0 where that does not work. */
    private fun framebuffer(texture: Int): Int {
        GLES20.glGenFramebuffers(1, ids, 0)
        val name = ids[0]
        GLES30.glBindFramebuffer(GLES30.GL_DRAW_FRAMEBUFFER, name)
        GLES20.glFramebufferTexture2D(
            GLES30.GL_DRAW_FRAMEBUFFER,
            GLES20.GL_COLOR_ATTACHMENT0,
            GLES20.GL_TEXTURE_2D,
            texture,
            0,
        )
        if (GLES20.glCheckFramebufferStatus(GLES30.GL_DRAW_FRAMEBUFFER) == GLES20.GL_FRAMEBUFFER_COMPLETE) return name
        ids[0] = name
        GLES20.glDeleteFramebuffers(1, ids, 0)
        return 0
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
        // Nothing of the buffer's last content is read, so a tiled GPU need not load it.
        if (mapFramebuffer == 0) GLES30.glInvalidateFramebuffer(GLES20.GL_FRAMEBUFFER, 3, SURFACE, 0)
        GLES20.glDisable(GLES20.GL_BLEND)
        GLES20.glDisable(GLES20.GL_SCISSOR_TEST)
        GLES20.glDisable(GLES20.GL_DEPTH_TEST)
        GLES20.glDisable(GLES20.GL_STENCIL_TEST)
        GLES20.glDisable(GLES20.GL_CULL_FACE)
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
        texture = 0
        framebuffer = 0
        program = 0
        vertexArray = 0
        width = 0
        height = 0
        stateKnown = false
    }

    private fun deleteTargets() {
        if (texture != 0) {
            ids[0] = texture
            GLES20.glDeleteTextures(1, ids, 0)
        }
        if (framebuffer != 0) {
            ids[0] = framebuffer
            GLES20.glDeleteFramebuffers(1, ids, 0)
        }
        texture = 0
        framebuffer = 0
        width = 0
        height = 0
    }

    override fun release() {
        deleteTargets()
        if (program != 0) GLES20.glDeleteProgram(program)
        if (vertexArray != 0) {
            ids[0] = vertexArray
            GLES30.glDeleteVertexArrays(1, ids, 0)
        }
        forget()
    }

    private companion object {
        val COLOR = intArrayOf(GLES20.GL_COLOR_ATTACHMENT0)
        val SURFACE = intArrayOf(GLES30.GL_COLOR, GLES30.GL_DEPTH, GLES30.GL_STENCIL)
        val SURFACE_DEPTH = intArrayOf(GLES30.GL_DEPTH, GLES30.GL_STENCIL)
        const val VERTEX =
            """#version 300 es
void main() {
    gl_Position = vec4(float((gl_VertexID << 1) & 2) * 2.0 - 1.0, float(gl_VertexID & 2) * 2.0 - 1.0, 0.0, 1.0);
}
"""
        // Texel for pixel: what MapLibre drew comes back bit for bit.
        const val FRAGMENT =
            """#version 300 es
precision highp float;
precision highp int;
uniform highp sampler2D uMap;
out vec4 fragColor;
void main() { fragColor = texelFetch(uMap, ivec2(gl_FragCoord.xy), 0); }
"""
    }
}
