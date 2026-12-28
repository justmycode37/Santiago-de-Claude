package app.omniroute.santiago.rendering

import android.opengl.EGL14
import android.opengl.GLES20
import android.opengl.GLES30
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.os.Trace
import android.util.Log
import app.omniroute.santiago.rendering.glass.GlassBackdropTouch
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import org.maplibre.android.style.layers.CustomLayer

private const val TAG = "MapReplay"

/** The picture of the still map, kept on the GPU. Everything is called on MapLibre's render thread. */
internal interface StillPicture {
    /** Copies the framebuffer MapLibre draws into, as it is now. False: it cannot be kept on this device. */
    fun take(): Boolean

    /** Has MapLibre draw what follows onto an empty, transparent sheet instead of its framebuffer. False: it cannot. */
    fun lift(sheet: Int): Boolean

    /** MapLibre draws into its framebuffer again. False: it had left the sheet by itself, so the sheet is not whole. */
    fun ground(): Boolean

    /** Lays a sheet over what is drawn. */
    fun lay(sheet: Int)

    /** This sheet is not needed for now. */
    fun drop(sheet: Int)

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
    /**
     * [copy] stands for the picture of the map and its pins. [moved]: the markers over it are not the ones the glass
     * was last drawn over. [touched]: whether one of them reaches into a part of the screen.
     */
    fun tell(copy: Int, moved: Boolean, touched: GlassBackdropTouch)

    /** The frame the glass was just drawn into did not reach the screen. */
    fun missed() {}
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
 * style. So nothing here has to know what the map shows. Every frame MapLibre draws while the camera is still takes a
 * new one, if markers or glass asked for a frame within [WANTED_MS]; a moving map, or one nothing moves on, pays
 * nothing.
 *
 * It has to be every such frame, not just one once the map has come to rest. A frame drawn less than 300 ms after
 * MapLibre last placed its labels makes it ask for further frames until those 300 ms are over (its PlacementController,
 * "stale"). Markers that ask 30 times a second for whole frames until the map rests keep it from ever resting: after a
 * few frames of the map's own (3D buildings coming in) it would draw whole frames for good.
 *
 * What the style draws over the markers ([pins]: trip and search pins) is not in that copy. For the frame that takes
 * it, MapLibre draws those pins onto transparent sheets of their own, and every replay lays them back in their place:
 * [LOWER] between the marker layers, [UPPER] above both. Pins that hide behind the map's 3D blocks ([SOLID]) need
 * MapLibre's depth and cannot be lifted. The markers then need whole frames as before, and glass alone uses a copy of
 * everything under it ([OVER]).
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
    /** What the style shows above the marker layers: [LOWER], [UPPER] and [SOLID], or 0. */
    var pins: () -> Int = { 0 }
    /** The marker layers in drawing order, and the glass above them. */
    @Volatile
    var markers: List<MapLayerBridge> = emptyList()
        set(value) {
            field = value
            for (layer in value) layer.turn = { turn(layer) }
        }

    @Volatile var glass: MapLayerBridge? = null
    /** Told what the glass is about to be drawn over: it need not blur again what is as it was. */
    @Volatile var ground: GlassGround? = null
    /** The camera moves, by a finger or by itself: every frame is MapLibre's. */
    @Volatile var moving = false
    /** Told of every request on the main thread: true, only markers moved; false, glass did. */
    var onRequest: ((markersOnly: Boolean) -> Unit)? = null
    /** The map is resumed. */
    @Volatile var running = false

    /** What the copy holds: [NONE], [UNDER] the markers with the sheets of the pins, or everything [OVER] them. */
    @Volatile private var held = NONE
    /** Counts what made copies worthless, so that a frame already being drawn does not bring one back. */
    private val epoch = AtomicInteger()
    /** The copy that serves the last request, and when it was made: uptime * 32 + copy, read and written as one. */
    @Volatile private var wish = 0L
    @Volatile private var refused = false
    @Volatile private var sheetsRefused = false
    /** Something has changed that no frame has shown yet. */
    private val dirty = AtomicBoolean()
    /** [replayNow] is waiting or running. */
    private val queued = AtomicBoolean()

    /** Render thread only. */
    private var frame = DoubleArray(MapLayerFrame.SIZE)
    /** The copy this frame of MapLibre's is to end with. */
    private var due = NONE
    /** The pins of this frame go onto sheets, and the markers wait for [mapDrawn]. */
    private var apart = false
    /** The last marker layer had its turn in this frame. */
    private var turned = false
    /** MapLibre draws onto a sheet. */
    private var lifted = false
    private var whole = true
    private var frameEpoch = 0
    /** Counts the copies, from 1. */
    private var copies = 0
    /** Since the glass was last drawn the markers under it have changed. */
    private var moved = true
    /** The markers of this frame were drawn over the copy, not with it. */
    private var loose = false
    private val touched = GlassBackdropTouch { x0, y0, x1, y1 -> loose && markers.any { it.touches(x0, y0, x1, y1) } }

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
        want(if (moving) NONE else needed(markers = true) ?: NONE)
        repaintMap?.invoke()
    }

    private inner class Mark(private val draw: (MapLayerFrame) -> Unit) : MapLayerRenderer {
        override fun contextCreated() {
            held = NONE
            refused = false
            sheetsRefused = false
            picture.contextCreated()
        }

        override fun render(frame: MapLayerFrame) = draw(frame)

        override fun contextLost() {
            held = NONE
            picture.contextLost()
        }

        override fun contextDestroyed() {
            held = NONE
            picture.release()
        }
    }

    private val floor =
        MapLayerBridge(Mark(::mapDraws)) {
            refused = true
            held = NONE
        }
    private val ceiling =
        MapLayerBridge(Mark { mapDrawn() }) {
            refused = true
            held = NONE
        }

    /**
     * The style layers that mark the places right under the first marker layer and right over everything but the glass.
     * Both or neither belong in a style. Null without the native library.
     */
    fun layers(): Pair<CustomLayer, CustomLayer>? {
        val under = floor.layer(LAYER) ?: return null
        val over = ceiling.layer(TOP_LAYER) ?: return null
        return under to over
    }

    /** A marker layer has a new picture. */
    fun markersChanged() = request(markers = true)

    /** Only the glass draws differently. */
    fun glassChanged() = request(markers = false)

    /** The next request is a whole frame again (another style, the map paused). */
    fun forget() {
        drop()
        wish = 0L
    }

    private fun drop() =
        synchronized(epoch) {
            epoch.incrementAndGet()
            held = NONE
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

    /** The copy that serves a request; null: only a whole frame does. */
    private fun needed(markers: Boolean): Int? {
        val above = pins()
        return when {
            above == 0 -> UNDER
            above and SOLID == 0 && !sheetsRefused -> UNDER or above
            markers -> null
            else -> OVER
        }
    }

    private fun request(markers: Boolean) {
        onRequest?.invoke(markers && !moving)
        val post = queue
        val needed = if (post == null || refused || !running || moving) NONE else needed(markers) ?: NONE
        want(needed)
        // (the markers in a copy of everything are the old ones now)
        if (markers && held == OVER) drop()
        if (post == null || needed == NONE || held != needed) {
            repaintMap?.invoke()
        } else {
            dirty.set(true)
            enqueue(post)
        }
    }

    private fun enqueue(post: (Runnable) -> Unit) {
        if (queued.compareAndSet(false, true)) post(replayNow)
    }

    private fun want(copy: Int) {
        wish = uptime() * WISH + copy
    }

    /** MapLibre draws a frame and has come to the first marker layer. */
    private fun mapDraws(now: MapLayerFrame) {
        frameEpoch = epoch.get()
        held = NONE
        land()
        apart = false
        turned = false
        whole = true
        dirty.set(false)
        picture.mapDrew()
        now.values.copyInto(frame)
        val asked = wish
        due = if (refused || moving || uptime() - asked / WISH > WANTED_MS) NONE else (asked % WISH).toInt()
        if (due != NONE) {
            if (due and LOWER == 0) picture.drop(0)
            if (due and UPPER == 0) picture.drop(1)
        }
        if (due and UNDER == 0) return
        if (!picture.take()) {
            refused = true
            due = NONE
            return
        }
        apart = due != UNDER
        if (due and LOWER != 0) lift(0)
    }

    private fun lift(sheet: Int) {
        lifted = picture.lift(sheet)
        whole = lifted && whole
    }

    /** Whatever happened in between, MapLibre must never be left drawing onto a sheet: it would go on doing so. */
    private fun land() {
        if (!lifted) return
        lifted = false
        whole = picture.ground() && whole
    }

    /** MapLibre draws a frame and has come to a marker layer. False: its markers are drawn later in the frame. */
    private fun turn(layer: MapLayerBridge): Boolean {
        if (!apart) return true
        if (layer === markers.last()) {
            turned = true
            land()
            if (due and UPPER != 0) lift(1)
        }
        return false
    }

    /** MapLibre draws a frame and has come to the glass: everything else is in the framebuffer, or on the sheets. */
    private fun mapDrawn() {
        if (due == OVER) {
            if (!picture.take()) refused = true
        } else if (apart) {
            apart = false
            land()
            // (without its turn the pins of both sheets are on one)
            if (!turned) whole = false
            markersAndPins(due)
            if (!whole) {
                sheetsRefused = true
                picture.drop(0)
                picture.drop(1)
                postMain(wholeFrame)
            }
        }
        if (due != NONE && !refused && whole) {
            copies = if (copies == Int.MAX_VALUE) 1 else copies + 1
            synchronized(epoch) { if (epoch.get() == frameEpoch) held = due }
        }
        due = NONE
    }

    private fun markersAndPins(copy: Int) {
        val layers = markers
        for (i in layers.indices) {
            if (i == layers.lastIndex && copy and LOWER != 0) picture.lay(0)
            layers[i].replay(frame)
        }
        if (copy and UPPER != 0) picture.lay(1)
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
            loose = copy != OVER
            if (loose) {
                markersAndPins(copy)
                if (!moved) moved = markers.any { !it.repeats }
            }
            glass?.let {
                ground?.tell(copies, moved, touched)
                it.replay(frame)
                moved = false
            }
            if (picture.show()) return true
            ground?.missed()
            held = NONE
            return false
        } finally {
            Trace.endSection()
        }
    }

    internal companion object {
        const val LAYER = "santiago-still-map"
        const val TOP_LAYER = "santiago-still-map-top"
        const val NONE = 0
        const val UNDER = 1
        /** Pins between the marker layers. */
        const val LOWER = 2
        /** Pins above the marker layers. */
        const val UPPER = 4
        /** The pins stand among 3D blocks that can hide them. */
        const val SOLID = 8
        const val OVER = 16
        /** A frame of the map takes a copy when one was asked for this long ago at most. */
        const val WANTED_MS = 1_000L
        /** More than every copy. */
        private const val WISH = 32L
    }
}

/** [StillPicture] as textures the size of the map's surface. */
internal class GlStillPicture : StillPicture {
    private val state = MapLayerState()
    private var stateKnown = false
    private val ids = IntArray(1)
    private val size = IntArray(2)
    private var texture = 0
    private var framebuffer = 0
    private val sheetTexture = IntArray(SHEETS)
    private val sheetFramebuffer = IntArray(SHEETS)
    /** The framebuffer of the sheet MapLibre draws onto now, or 0. */
    private var lifted = 0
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

    override fun lift(sheet: Int): Boolean {
        val fresh = sheetTexture[sheet] == 0
        if (fresh) {
            MapLayerTargetPolicy.drainErrors { GLES20.glGetError() }
            sheetTexture[sheet] = texture()
            sheetFramebuffer[sheet] = framebuffer(sheetTexture[sheet])
            if (sheetFramebuffer[sheet] == 0 || GLES20.glGetError() != GLES20.GL_NO_ERROR) {
                Log.w(TAG, "No sheet for the pins: whole frames while they show")
                GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, mapFramebuffer)
                // (only this one: the other may hold pins of this very frame)
                drop(sheet)
                return false
            }
        }
        // MapLibre believes its own framebuffer still bound (its State keeps the last value it set) and sets it no
        // more within the frame, so its next layers draw here. [ground] checks that they did.
        lifted = sheetFramebuffer[sheet]
        GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, lifted)
        GLES20.glDisable(GLES20.GL_SCISSOR_TEST)
        GLES20.glColorMask(true, true, true, true)
        GLES20.glClearColor(0f, 0f, 0f, 0f)
        GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT)
        return true
    }

    override fun ground(): Boolean {
        val kept = lifted != 0 && int(GLES30.GL_DRAW_FRAMEBUFFER_BINDING) == lifted
        lifted = 0
        GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, mapFramebuffer)
        return kept
    }

    override fun lay(sheet: Int) {
        if (sheetTexture[sheet] == 0) return
        // (every colour on the sheet is multiplied by its alpha: MapLibre blends that way)
        GLES20.glEnable(GLES20.GL_BLEND)
        GLES20.glBlendEquation(GLES20.GL_FUNC_ADD)
        GLES20.glBlendFunc(GLES20.GL_ONE, GLES20.GL_ONE_MINUS_SRC_ALPHA)
        cover(sheetTexture[sheet])
    }

    /** Draws [source] over the whole framebuffer, blended as set. */
    private fun cover(source: Int) {
        GLES20.glDisable(GLES20.GL_SCISSOR_TEST)
        GLES20.glDisable(GLES20.GL_DEPTH_TEST)
        GLES20.glDisable(GLES20.GL_STENCIL_TEST)
        GLES20.glDisable(GLES20.GL_CULL_FACE)
        GLES20.glDepthMask(false)
        GLES20.glColorMask(true, true, true, true)
        GLES20.glUseProgram(program)
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, source)
        GLES30.glBindVertexArray(vertexArray)
        GLES20.glDrawArrays(GLES20.GL_TRIANGLES, 0, 3)
    }

    override fun drop(sheet: Int) {
        if (sheetTexture[sheet] == 0 && sheetFramebuffer[sheet] == 0) return
        delete(sheetTexture[sheet], sheetFramebuffer[sheet])
        sheetTexture[sheet] = 0
        sheetFramebuffer[sheet] = 0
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
        GLES20.glDisable(GLES20.GL_BLEND)
        cover(texture)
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
        sheetTexture.fill(0)
        sheetFramebuffer.fill(0)
        lifted = 0
        width = 0
        height = 0
        stateKnown = false
    }

    private fun delete(texture: Int, framebuffer: Int) {
        if (texture != 0) {
            ids[0] = texture
            GLES20.glDeleteTextures(1, ids, 0)
        }
        if (framebuffer != 0) {
            ids[0] = framebuffer
            GLES20.glDeleteFramebuffers(1, ids, 0)
        }
    }

    private fun deleteTargets() {
        for (sheet in 0 until SHEETS) drop(sheet)
        delete(texture, framebuffer)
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
        const val SHEETS = 2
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
