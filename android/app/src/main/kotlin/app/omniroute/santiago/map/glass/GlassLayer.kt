package app.omniroute.santiago.map.glass

import android.graphics.Path
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import android.view.Choreographer
import app.omniroute.santiago.rendering.MapLayerBridge
import app.omniroute.santiago.rendering.glass.GlassRegion
import app.omniroute.santiago.rendering.glass.GlassRenderer
import app.omniroute.santiago.ui.glass.GlassRegistry
import org.maplibre.android.maps.MapLibreMap
import org.maplibre.android.maps.Style
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference

private const val TAG = "GlassLayer"

/** The style layer of the glass: the last one, over every overlay and custom layer. */
internal const val GLASS_LAYER = "santiago-liquid-glass"
/** UI frames the frosted fallback gets to reach the screen before GL stops drawing the glass under it. */
private const val HANDOFF_FRAMES = 3

/**
 * The liquid glass of one MapSurface: hands the renderer an immutable snapshot of the surfaces over the map and tells
 * the UI which of them are glass on screen. Everything but [readRegions] runs on the main thread.
 *
 * Nothing exists while glass is off ([bind] with null): no renderer, no layer, no listener, no repaint. A surface is
 * live only while the layer is in the loaded style, the map is resumed, the renderer says it draws, and its last frame
 * composited that surface ([GlassDrawLedger]). Style reloads, pauses, context loss and a renderer failure all turn
 * every surface frosted first; a failed renderer is removed with its GL objects and not tried again on this map.
 *
 * Pacing ([GlassPacing]): when the frames of a moving camera keep coming slowly, the surfaces turn frosted first,
 * and GL stops drawing them [HANDOFF_FRAMES] UI frames later (one clear frame takes the glass out of the map, while the
 * renderer keeps its targets). Once the camera rests, GL gets them back and each turns live as soon as the ledger saw
 * it drawn, as after any other pause of the glass. The frames are timed against the map's gesture input
 * ([inputMoved]) and its animations, never against onCameraMove, which MapLibre sends after the frame.
 *
 * A surface turns live only after GL swapped the frame that drew it ([GlassSwapRelay]) and one more UI frame
 * ([GlassReveal]), so the fallback never leaves before the glass is on screen.
 */
internal class GlassLayer : GlassRegistry.Listener {
    private val main = Handler(Looper.getMainLooper())
    private var link: MapGlass? = null
    private var style: Style? = null
    private var inStyle = false
    private var running = false
    private var supported = true
    private var released = false
    @Volatile private var installed: Installed? = null

    private val published = AtomicReference(GlassSnapshot.EMPTY)
    private val ledger = GlassDrawLedger()
    private val drawnPosted = AtomicBoolean(false)
    private var version = 0L
    private var flushPending = false
    private val flushNow = Runnable { flush() }
    private val drawnChanged = Runnable {
        drawnPosted.set(false)
        refreshLive()
    }
    private val settleCheck = Runnable { settle() }
    private var handoffFrames = 0
    private val handoff = Choreographer.FrameCallback { handoffFrame() }
    private val reveal = GlassReveal { postReveal() }
    private val revealFrame = Choreographer.FrameCallback {
        if (reveal.frame()) {
            refreshLive()
            reveal.done()
        }
    }
    private var liveIds: Set<Long> = emptySet()
    /** Main thread: a finger is on the map, and the camera moves between its move-start and its idle. */
    private var fingerDown = false
    private var cameraMoving = false

    /** MapView.queueEvent, for what must wait until GL swapped its frame (null: no such wait). */
    var renderQueue: ((Runnable) -> Unit)? = null
        set(value) {
            field = value
            installed?.relay?.queue = value
        }

    var map: MapLibreMap? = null

    /** The glass on screen now, in MapView pixels (empty while nothing is live). */
    var liveRegions: List<GlassRegion> = emptyList()
        private set
    private var clip: Path? = null
    /** [liveRegions] changed: overlays drawn over the map must keep clear of the glass. */
    var onLiveRegionsChanged: () -> Unit = {}

    private inner class Installed {
        @Volatile var drawing = false
        /** Render thread only: the snapshot and ledger epoch the current frame read. */
        var reading = GlassSnapshot.EMPTY
        var readingEpoch = -1
        /** When input first moved the camera since the last frame read: set by the main thread, taken by the frame. */
        val demand = AtomicLong(NO_DEMAND)
        /** The camera animates without a finger on the map (fling, ease): every frame is wanted. */
        @Volatile var animating = false
        /** Set by the main thread when the timing so far no longer holds; the next frame clears the meter. */
        val resetMeter = AtomicBoolean(false)
        /** Render thread only. */
        val meter = GlassFrameMeter()
        val pacing = GlassPacing()
        /** Main thread only: frosted for pacing, and GL no longer gets the surfaces. */
        var withheld = false
        /** Withheld only for a while: the renderer keeps its targets through the frames without glass. */
        @Volatile var holdTargets = false
        val slowFrames = Runnable { slow(this@Installed) }
        val relay = GlassSwapRelay { snapshot, mask, epoch -> commitDrawn(this, snapshot, mask, epoch) }
            .also { it.queue = renderQueue }
        val renderer = GlassRenderer(
            regions = { readRegions(this) },
            onLive = { on -> main.post { rendererLive(this, on) } },
            onDrawn = { mask -> frameDrawn(this, mask) },
            onFailure = { main.post { failed(this) } },
            holdTargets = { holdTargets },
        )
        val bridge = MapLayerBridge(renderer) { main.post { failed(this) } }
    }

    /** Render thread: the regions of this frame. Nothing counts as drawn until the renderer says what it drew. */
    private fun readRegions(owner: Installed): List<GlassRegion> {
        owner.readingEpoch = ledger.epoch
        val snapshot = if (installed === owner) published.get() else GlassSnapshot.EMPTY
        owner.reading = snapshot
        pace(owner, snapshot)
        return snapshot.regions
    }

    /** Render thread: one clock read and one atomic swap a frame; a slow verdict reaches the main thread once a run. */
    private fun pace(owner: Installed, snapshot: GlassSnapshot) {
        if (owner.resetMeter.get() && owner.resetMeter.compareAndSet(true, false)) owner.meter.clear()
        val input = owner.demand.getAndSet(NO_DEMAND)
        val demandAt = if (input == NO_DEMAND && owner.animating) CONTINUOUS_DEMAND else input
        if (snapshot.ids.isEmpty()) {
            owner.meter.clear()
        } else if (owner.meter.frame(System.nanoTime(), demandAt) && !owner.pacing.frosted) {
            main.post(owner.slowFrames)
        }
    }

    /** Render thread, after the frame drew and before its swap: what it composited, relayed after the swap. */
    private fun frameDrawn(owner: Installed, mask: Long) {
        if (installed !== owner) return
        owner.relay.drawn(owner.reading, mask, owner.readingEpoch)
    }

    /** Render thread, after the swap. The main thread hears of changes only, coalesced. */
    private fun commitDrawn(owner: Installed, snapshot: GlassSnapshot, mask: Long, epoch: Int) {
        if (installed !== owner) return
        if (ledger.record(snapshot, mask, epoch) && drawnPosted.compareAndSet(false, true)) main.post(drawnChanged)
    }

    /** The map's glass link from this frame on (null: liquid glass is off or not allowed). */
    fun bind(next: MapGlass?) {
        if (released || next === link) return
        link?.registry?.detach(this)
        link = next
        if (next == null) {
            uninstall()
            return
        }
        install()
        next.registry.attach(this)
    }

    /** A style was loaded (null: it is being replaced and takes the layer with it). */
    fun styleLoaded(loaded: Style?) {
        if (released) return
        style = loaded
        inStyle = false
        // A new style compiles and loads for a while: frames from before or during it say nothing about the pace.
        installed?.let { forgetMotion(it) }
        ledger.invalidate()
        refreshLive()
        if (loaded != null) addToStyle()
    }

    fun resume() {
        if (released || running) return
        running = true
        installed?.let { forgetMotion(it) }
        ledger.invalidate()
        flush()
        if (inStyle) map?.triggerRepaint()
    }

    /** The map stops drawing (app left, panel over it): the UI shows its fallback until GL draws again. */
    fun pause() {
        if (!running) return
        running = false
        // Pacing starts over on resume, which hands GL the surfaces again; no finger or animation outlives a pause.
        fingerDown = false
        cameraMoving = false
        installed?.let {
            calm(it)
            forgetMotion(it)
        }
        ledger.invalidate()
        refreshLive()
    }

    /**
     * The camera moved (main thread, onCameraMove). MapLibre sends it after the frame that drew the change, so it only
     * keeps the surfaces frosted through motion and dates the rest; frame timing comes from [inputMoved].
     */
    fun cameraMoved() {
        val owner = installed ?: return
        if (running && owner.pacing.moved(SystemClock.uptimeMillis())) frost(owner)
    }

    /**
     * A gesture moved the camera (main thread, a move, scale, rotate or shove callback, which MapLibre calls right
     * after it changed the camera and before any frame drew that). One atomic read while a frame is already asked for.
     */
    fun inputMoved() {
        val owner = installed ?: return
        if (owner.demand.get() == NO_DEMAND) owner.demand.compareAndSet(NO_DEMAND, System.nanoTime())
    }

    /** A finger touches the map (down) or left it (up, cancel). */
    fun touch(down: Boolean) {
        if (fingerDown == down) return
        fingerDown = down
        updateAnimating()
    }

    /** The camera started moving (any reason) or came to rest (onCameraIdle). */
    fun cameraMotion(moving: Boolean) {
        if (cameraMoving == moving) return
        cameraMoving = moving
        updateAnimating()
    }

    private fun updateAnimating() {
        installed?.animating = cameraMoving && !fingerDown && running
    }

    /**
     * Memory is short: the renderer frees its offscreen targets at the next frame without glass (never under glass on
     * screen), and such a frame is asked for when no surface wants glass now.
     */
    fun trimMemory() {
        if (released) return
        val owner = installed ?: return
        owner.renderer.trim()
        if (inStyle && running && published.get().ids.isEmpty()) map?.triggerRepaint()
    }

    fun release() {
        if (released) return
        link?.registry?.detach(this)
        link = null
        installed = null
        released = true
        running = false
        style = null
        inStyle = false
        map = null
        main.removeCallbacks(flushNow)
        main.removeCallbacks(drawnChanged)
        cancelPacing()
        cancelReveal()
        published.set(GlassSnapshot.EMPTY)
        ledger.invalidate()
        setLive(emptySet())
    }

    /** For clipping overlay Views drawn over the map, or null while no glass is live. */
    fun overlayClip(): Path? {
        val regions = liveRegions
        if (regions.isEmpty()) return null
        return clip ?: Path().also { path ->
            for (r in regions) {
                path.addRoundRect(r.left, r.top, r.left + r.width, r.top + r.height, r.radius, r.radius, Path.Direction.CW)
            }
            clip = path
        }
    }

    override fun glassChanged(urgent: Boolean) {
        if (released) return
        if (urgent) {
            flush()
        } else if (!flushPending) {
            // Many surfaces move in one layout pass: one snapshot and one repaint for all of them.
            flushPending = true
            main.post(flushNow)
        }
    }

    private fun flush() {
        main.removeCallbacks(flushNow)
        flushPending = false
        if (released) return
        val glass = link
        val owner = installed
        val withheld = owner != null && owner.withheld
        val placed = if (glass == null || owner == null || withheld) emptyList()
            else layoutGlass(glass.specs(), glass.bounds, glass.screen)
        if (!published.get().sameAs(placed)) {
            published.set(GlassSnapshot.of(++version, placed))
            // Withholding asks for one frame too, which takes GL's glass out from under the fallback (no double
            // shadow on a map that stops after a nudge); later changes while withheld publish nothing new.
            if (inStyle && running) map?.triggerRepaint()
        }
        refreshLive()
    }

    private fun install() {
        if (!supported || installed != null) return
        installed = Installed()
        updateAnimating()
        ledger.invalidate()
        addToStyle()
    }

    private fun addToStyle() {
        val loaded = style ?: return
        val owner = installed ?: return
        if (inStyle) return
        try {
            if (loaded.getLayer(GLASS_LAYER) == null) {
                val layer = owner.bridge.layer(GLASS_LAYER)
                if (layer == null) {
                    unsupported()
                    return
                }
                loaded.addLayer(layer)
            }
            inStyle = true
            if (running) map?.triggerRepaint()
        } catch (e: RuntimeException) {
            Log.w(TAG, "The glass layer could not be added", e)
            unsupported()
        }
    }

    /** Glass was switched off: the layer leaves the style, so MapLibre frees the renderer's GL objects. */
    private fun uninstall() {
        val loaded = style
        if (inStyle && loaded != null) {
            try {
                loaded.removeLayer(GLASS_LAYER)
            } catch (e: RuntimeException) {
                Log.w(TAG, "The glass layer could not be removed", e)
            }
        }
        inStyle = false
        installed = null
        main.removeCallbacks(flushNow)
        cancelPacing()
        cancelReveal()
        flushPending = false
        published.set(GlassSnapshot.EMPTY)
        ledger.invalidate()
        refreshLive()
    }

    private fun rendererLive(owner: Installed, on: Boolean) {
        if (released || installed !== owner) return
        owner.drawing = on
        refreshLive()
    }

    private fun failed(owner: Installed) {
        if (released || installed !== owner) return
        Log.w(TAG, "Glass renderer failed; surfaces stay frosted")
        unsupported()
    }

    private fun unsupported() {
        supported = false
        uninstall()
    }

    private fun refreshLive() {
        if (released) return
        val owner = installed
        val drawing = owner != null && owner.drawing && !owner.pacing.frosted && inStyle && running &&
            link != null && map != null
        setLive(reveal.gate(liveIds, ledger.live(published.get(), drawing)))
    }

    private fun postReveal() {
        Choreographer.getInstance().postFrameCallback(revealFrame)
    }

    private fun cancelReveal() {
        if (!reveal.pending) return
        reveal.cancel()
        Choreographer.getInstance().removeFrameCallback(revealFrame)
    }

    // --- Pacing ----------------------------------------------------------------------------------------------------

    private fun slow(owner: Installed) {
        if (released || installed !== owner || !running) return
        if (!owner.pacing.slow(SystemClock.uptimeMillis())) return
        Log.d(TAG, "Glass frosted while the map moves: motion frames too slow (cooldown ${owner.pacing.cooldownMs} ms)")
        frost(owner)
    }

    /** The UI first: every surface paints its fallback from the next frame on, and GL keeps drawing under it a while. */
    private fun frost(owner: Installed) {
        refreshLive()
        val choreographer = Choreographer.getInstance()
        choreographer.removeFrameCallback(handoff)
        handoffFrames = HANDOFF_FRAMES
        choreographer.postFrameCallback(handoff)
        main.removeCallbacks(settleCheck)
        main.postDelayed(settleCheck, SETTLE_MS)
    }

    /** The fallback has had its frames to reach the screen: GL stops drawing the surfaces (no new frame for it). */
    private fun handoffFrame() {
        val owner = installed
        if (released || owner == null || !owner.pacing.frosted || owner.withheld) {
            handoffFrames = 0
            return
        }
        if (--handoffFrames > 0) {
            Choreographer.getInstance().postFrameCallback(handoff)
            return
        }
        owner.withheld = true
        owner.holdTargets = true
        ledger.invalidate()
        flush()
    }

    private fun settle() {
        val owner = installed ?: return
        if (released || !owner.pacing.frosted) return
        val wait = owner.pacing.settleIn(SystemClock.uptimeMillis())
        if (wait > 0) {
            main.postDelayed(settleCheck, wait)
            return
        }
        if (calm(owner)) Log.d(TAG, "Glass live again: the map rests")
        // GL gets the surfaces back. Withheld ones stay frosted until a frame drew them again (the handoff invalidated
        // the ledger); if the handoff never came, GL drew them all along and they are live at once.
        flush()
    }

    /** Ends a frosted episode without asking GL for anything. True when it was a measured one. */
    private fun calm(owner: Installed): Boolean {
        cancelPacing()
        owner.withheld = false
        owner.holdTargets = false
        return owner.pacing.settled(SystemClock.uptimeMillis())
    }

    /** The timing so far no longer holds (pause, resume, style): no stale input, run or verdict carries over. */
    private fun forgetMotion(owner: Installed) {
        owner.demand.set(NO_DEMAND)
        owner.resetMeter.set(true)
        main.removeCallbacks(owner.slowFrames)
        updateAnimating()
    }

    private fun cancelPacing() {
        main.removeCallbacks(settleCheck)
        if (handoffFrames > 0) {
            handoffFrames = 0
            Choreographer.getInstance().removeFrameCallback(handoff)
        }
    }

    private fun setLive(ids: Set<Long>) {
        liveIds = ids
        link?.registry?.showLive(ids)
        val regions = published.get().regionsOf(ids)
        if (regions != liveRegions) {
            liveRegions = regions
            clip = null
            onLiveRegionsChanged()
        }
    }
}
