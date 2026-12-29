package app.omniroute.santiago.map.glass

import android.graphics.Path
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import android.view.Choreographer
import app.omniroute.santiago.rendering.GlassGround
import app.omniroute.santiago.rendering.MapLayerBridge
import app.omniroute.santiago.rendering.MapReplay
import app.omniroute.santiago.rendering.glass.GlassBackdropTouch
import app.omniroute.santiago.rendering.glass.GlassRegion
import app.omniroute.santiago.rendering.glass.GlassRenderer
import app.omniroute.santiago.ui.glass.GlassEntry
import app.omniroute.santiago.ui.glass.GlassRegistry
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference
import java.util.function.LongSupplier
import org.maplibre.android.maps.Style

private const val TAG = "GlassLayer"

/** The style layer of the glass: the last one, over every overlay and custom layer. */
internal const val GLASS_LAYER = "santiago-liquid-glass"

/**
 * The liquid glass of one MapSurface: hands the renderer an immutable snapshot of the surfaces over the map and tells
 * the UI which of them are glass on screen. Everything but [readRegions] runs on the main thread.
 *
 * Nothing exists while glass is off ([bind] with null): no renderer, no layer, no listener, no repaint. A surface is
 * live only while the layer is in the loaded style, the map is resumed, the renderer says it draws, and its last frame
 * composited that surface ([GlassDrawLedger]). Style reloads, pauses, context loss and a renderer failure all turn
 * every surface frosted at once; a failed renderer is removed with its GL objects and not tried again on this map.
 *
 * The look ([MapGlass.style]) travels in the snapshot, so a frame is drawn wholly in one look. Retuning it keeps the
 * surfaces live; a tone flip voids what was drawn before, as a style reload does.
 *
 * Pacing ([GlassPacing]): when the frames of a moving camera keep coming slowly, the live surfaces are veiled while GL
 * still draws under them ([GlassWithdrawal]), and only then GL stops drawing them and they turn frosted (one clear
 * frame takes the glass out of the map, while the renderer keeps its targets). Once the camera rests, GL gets them back
 * and each turns live as soon as the ledger saw it drawn, as after any other pause of the glass; a camera that rests
 * while GL still has them just loses the veil. The frames are timed against the map's gesture input ([inputMoved]) and
 * its animations, never against onCameraMove, which MapLibre sends after the frame.
 *
 * A surface turns live only after GL swapped the frame that drew it ([GlassSwapRelay]) and one more UI frame
 * ([GlassReveal]), so the fallback never leaves before the glass is on screen. A live surface that changes so that its
 * glass no longer stands in for it is covered in the frame that shows the change ([serves]), not after the next
 * [flush].
 *
 * A surface that leaves is flushed at once, but its glass stays on screen until the map's next frame is, which under
 * load is many UI frames later. [GlassExits] tells whoever stands in for it until then ([GlassEntry.exitGroup]): it
 * hears of the same swaps, and asks for no frame of the map. A busy map's next frame can also be on screen before the
 * UI's, so whoever stands in may have the glass drawn on until it is ready ([GlassRegistry.keep]).
 */
internal class GlassLayer(
    /** System.nanoTime, which times frames and input; a primitive supplier, so no frame boxes a Long. */
    private val nanoTime: LongSupplier = LongSupplier { System.nanoTime() },
) : GlassRegistry.Listener {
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
    private val withdrawal = GlassWithdrawal { postWithdrawalFrame() }
    private val withdrawalCallback = Choreographer.FrameCallback { now -> withdrawalFrame(now) }
    private val reveal = GlassReveal { postReveal() }
    private val revealFrame = Choreographer.FrameCallback {
        if (reveal.frame()) {
            refreshLive()
            reveal.done()
        }
    }
    private val exits = GlassExits { postExits() }
    private val exitFrame = Choreographer.FrameCallback { exits.frame() }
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

    /** Asks for a frame with the glass as it is now (null: no map is connected, and nothing can be live). */
    var repaint: (() -> Unit)? = null

    /** Draws the glass again over a still map, without the map being drawn (null: always with the map). */
    var replay: MapReplay? = null
        set(value) {
            field = value
            value?.let(::showIn)
        }

    private fun showIn(replay: MapReplay) {
        val now = installed
        replay.ground = now?.ground
        replay.glass = now?.bridge
    }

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
        /** Main thread only: frosted for pacing, while GL still draws the glass under the veil. */
        val veiled
            get() = pacing.frosted && !withheld

        /** Withheld only for a while: the renderer keeps its targets through the frames without glass. */
        @Volatile var holdTargets = false
        val slowFrames = Runnable { slow(this@Installed) }
        val relay = GlassSwapRelay { snapshot, mask, epoch ->
            commitDrawn(this, snapshot, mask, epoch)
        }
            .also { it.queue = renderQueue }
        val renderer =
            GlassRenderer(
                regions = { readRegions(this) },
                onLive = { on ->
                    if (!on) lost(this)
                    main.post { rendererLive(this, on) }
                },
                style = { reading.style },
                onDrawn = { mask -> frameDrawn(this, mask) },
                onFailure = { main.post { failed(this) } },
                holdTargets = { holdTargets },
            )
        val bridge = MapLayerBridge(renderer) { main.post { failed(this) } }
        val ground =
            object : GlassGround {
                override fun tell(copy: Int, moved: Boolean, touched: GlassBackdropTouch) =
                    renderer.hintReplay(copy, moved, touched)

                // (what the renderer reported for that frame must not count as shown)
                override fun missed() = relay.forget()
            }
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
        } else if (owner.meter.frame(nanoTime.getAsLong(), demandAt) && !owner.pacing.frosted) {
            main.post(owner.slowFrames)
        }
    }

    /** Render thread, after the frame drew and before its swap: what it composited, relayed after the swap. */
    private fun frameDrawn(owner: Installed, mask: Long) {
        if (installed !== owner) return
        owner.relay.drawn(owner.reading, mask, owner.readingEpoch)
    }

    /**
     * Render thread: the context or the renderer went away, and with it everything drawn so far. Forgotten here, not on
     * the main thread: the first frame of a new context must be swapped before anything turns live again, and by the
     * time the main thread hears of the loss ([rendererLive]) that frame may be on screen.
     *
     * So are the frame times and a verdict still on its way to the main thread: this thread makes both, so none of the
     * new context's can be among them. Input waiting for a frame goes too; the first frame has nothing to time it by.
     */
    private fun lost(owner: Installed) {
        if (installed !== owner) return
        owner.relay.forget()
        ledger.forget()
        owner.meter.clear()
        owner.demand.set(NO_DEMAND)
        main.removeCallbacks(owner.slowFrames)
    }

    /** Render thread, after the swap. The main thread hears of changes only, coalesced. */
    private fun commitDrawn(owner: Installed, snapshot: GlassSnapshot, mask: Long, epoch: Int) {
        if (installed !== owner) return
        if (ledger.record(snapshot, mask, epoch) && drawnPosted.compareAndSet(false, true)) main.post(drawnChanged)
    }

    /** The map's glass link from this frame on (null: liquid glass is off or not allowed). */
    fun bind(next: MapGlass?) {
        if (released || next === link) return
        installed?.let { calm(it) }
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
        // A new style compiles and loads for a while: frames from before or during it say nothing about the pace, and
        // a veil or a withheld episode of the old one ends here.
        installed?.let {
            calm(it)
            forgetMotion(it)
        }
        voidDraws()
        // Before the flush: glass that was only kept went with the old style, and the new one must not draw it again.
        dropExits()
        flush()
        if (loaded != null) addToStyle()
    }

    fun resume() {
        if (released || running) return
        running = true
        installed?.let { forgetMotion(it) }
        voidDraws()
        flush()
        if (inStyle) repaint?.invoke()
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
        voidDraws()
        refreshLive()
    }

    /**
     * The camera moved (main thread, onCameraMove). MapLibre sends it after the frame that drew the change, so it only
     * keeps the surfaces frosted through motion and dates the rest; frame timing comes from [inputMoved].
     */
    fun cameraMoved() {
        val owner = installed ?: return
        if (!running) return
        if (owner.pacing.moved(SystemClock.uptimeMillis())) frost(owner) else if (withdrawal.moved()) withdraw(owner)
    }

    /**
     * A gesture moved the camera (main thread, a move, scale, rotate or shove callback, which MapLibre calls right
     * after it changed the camera and before any frame drew that). One atomic read while a frame is already asked for.
     */
    fun inputMoved() {
        val owner = installed ?: return
        // A held veil lets the glass go before the frame that draws this change.
        if (withdrawal.moved()) withdraw(owner)
        if (owner.demand.get() == NO_DEMAND) owner.demand.compareAndSet(NO_DEMAND, nanoTime.getAsLong())
    }

    /** A finger touches the map (down) or left it (up, cancel). */
    fun touch(down: Boolean) {
        if (fingerDown == down) return
        fingerDown = down
        updateAnimating()
        // The glass waits for the finger to leave the map ([settle]).
        if (!down) installed?.let { if (it.pacing.frosted) settleLater(it) }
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
        if (inStyle && running && published.get().ids.isEmpty()) repaint?.invoke()
    }

    fun release() {
        if (released) return
        link?.registry?.detach(this)
        link = null
        installed = null
        replay?.glass = null
        replay?.ground = null
        released = true
        running = false
        style = null
        inStyle = false
        repaint = null
        main.removeCallbacks(flushNow)
        main.removeCallbacks(drawnChanged)
        cancelPacing()
        published.set(GlassSnapshot.EMPTY)
        voidDraws()
        setLive(emptySet())
        dropExits()
    }

    /** For clipping overlay Views drawn over the map, or null while no glass is live. */
    fun overlayClip(): Path? {
        val regions = liveRegions
        if (regions.isEmpty()) return null
        return clip
            ?: Path().also { path ->
                for (r in regions) {
                    path.addRoundRect(
                        r.left,
                        r.top,
                        r.left + r.width,
                        r.top + r.height,
                        r.radius,
                        r.radius,
                        Path.Direction.CW,
                    )
                }
                clip = path
            }
    }

    /** A few comparisons for one surface, with no layout of the others, no snapshot and no repaint. */
    override fun serves(entry: GlassEntry): Boolean {
        val glass = link ?: return false
        return ledger.serves(entry.id, entry.kind, entry.right - entry.left, entry.bottom - entry.top) &&
            glass.covers(entry)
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
        val placed =
            if (glass == null || owner == null || withheld) emptyList()
            else layoutGlass(glass.specs(), glass.bounds, glass.screen)
        val previous = published.get()
        val look = glass?.style ?: previous.style
        if (!previous.sameAs(placed, look)) {
            published.set(GlassSnapshot.of(++version, placed, look))
            // Published before the ledger's epoch moves on: a frame that reads the new epoch reads the new tone.
            if (previous.style.light != look.light) voidDraws()
            // Withholding asks for one frame too, which takes GL's glass out from under the fallback (no double
            // shadow on a map that stops after a nudge); later changes while withheld publish nothing new.
            if (inStyle && running) repaint?.invoke()
        }
        refreshLive()
    }

    private fun install() {
        if (!supported || installed != null) return
        installed = Installed()
        replay?.let(::showIn)
        updateAnimating()
        voidDraws()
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
            // MapLibre has to give the new layer its first turn itself.
            replay?.forget()
            if (running) repaint?.invoke()
            followExits()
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
        replay?.glass = null
        replay?.ground = null
        replay?.forget()
        main.removeCallbacks(flushNow)
        cancelPacing()
        flushPending = false
        published.set(GlassSnapshot.EMPTY)
        voidDraws()
        refreshLive()
    }

    private fun rendererLive(owner: Installed, on: Boolean) {
        if (released || installed !== owner) return
        owner.drawing = on
        if (on) {
            refreshLive()
            return
        }
        // A reveal, a veil or a withdrawal still running belongs to the glass of the context that is gone. Surfaces
        // withheld from it go back to GL now, or the new one would have nothing to draw until the map rests. The ledger
        // and the frame times are not touched: [lost] cleared them, and they may be the new context's already.
        cancelReveal()
        exits.doubt()
        calm(owner)
        flush()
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
        val drawing =
            owner != null && owner.drawing && !owner.withheld && inStyle && running && link != null && repaint != null
        var next = ledger.live(published.get(), drawing)
        if (flushPending && next.isNotEmpty()) next = stillServed(next)
        // Under a veil surfaces keep their glass but none gains it: a newcomer would be clear and unveiled.
        if (owner != null && owner.pacing.frosted) next = next.filterTo(LinkedHashSet()) { it in liveIds }
        setLive(reveal.gate(liveIds, next))
        followExits()
    }

    /** What GL may show, as long as this map draws: without a frame to come there is nothing to wait for. */
    private fun followExits() {
        val glass = link
        if (glass != null && installed != null && inStyle && running && repaint != null) {
            exits.follow(published.get(), glass.registry.registered, ledger.swapped)
        } else {
            dropExits()
        }
    }

    private fun postExits() {
        Choreographer.getInstance().postFrameCallback(exitFrame)
    }

    private fun dropExits() {
        if (exits.pending) Choreographer.getInstance().removeFrameCallback(exitFrame)
        exits.clear()
    }

    /**
     * [ids] without the surfaces that changed too much since the snapshot was published: until the pending [flush] it
     * knows nothing of that, and must not uncover them again.
     */
    private fun stillServed(ids: Set<Long>): Set<Long> {
        var served = ids
        for (entry in link?.registry?.registered.orEmpty()) {
            if (entry.id in served && !serves(entry)) served = served - entry.id
        }
        return served
    }

    /** Nothing GL drew so far counts any more: it must be drawn, swapped and revealed again. */
    private fun voidDraws() {
        ledger.invalidate()
        cancelReveal()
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

    /** The UI first: the live surfaces are veiled from the next frame on, and GL keeps drawing under the veil. */
    private fun frost(owner: Installed) {
        withdrawal.start(live = liveIds.isNotEmpty())
        refreshLive()
        settleLater(owner)
    }

    private fun postWithdrawalFrame() {
        Choreographer.getInstance().postFrameCallback(withdrawalCallback)
    }

    private fun withdrawalFrame(now: Long) {
        val owner = installed
        if (released || owner == null || !owner.veiled) {
            withdrawal.cancel()
            return
        }
        if (withdrawal.frame(now, moving = fingerDown || cameraMoving)) withdraw(owner)
    }

    /** The veil is up: GL stops drawing the surfaces (one clear frame), and they turn frosted under it. */
    private fun withdraw(owner: Installed) {
        owner.withheld = true
        owner.holdTargets = true
        voidDraws()
        flush()
    }

    private fun settleLater(owner: Installed) {
        main.removeCallbacks(settleCheck)
        main.postDelayed(settleCheck, owner.pacing.restIn(SystemClock.uptimeMillis()))
    }

    private fun settle() {
        val owner = installed ?: return
        // A finger still on the map may move it at any moment; its lift asks again ([touch]).
        if (released || !owner.pacing.frosted || fingerDown) return
        val wait = owner.pacing.restIn(SystemClock.uptimeMillis())
        if (wait > 0) {
            main.postDelayed(settleCheck, wait)
            return
        }
        if (calm(owner)) Log.d(TAG, "Glass live again: the map rests")
        // Withheld surfaces go back to GL and stay frosted until a frame drew them again (the removal voided the
        // ledger). Ones GL never lost are live as they were: only their veil lifts.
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
        if (withdrawal.pending) Choreographer.getInstance().removeFrameCallback(withdrawalCallback)
        withdrawal.cancel()
    }

    private fun setLive(ids: Set<Long>) {
        liveIds = ids
        link?.registry?.showLive(ids, veiled = installed?.veiled == true)
        val regions = published.get().regionsOf(ids)
        if (regions != liveRegions) {
            liveRegions = regions
            clip = null
            onLiveRegionsChanged()
        }
    }
}
