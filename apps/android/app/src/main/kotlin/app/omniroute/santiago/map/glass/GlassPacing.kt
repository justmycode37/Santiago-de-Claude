package app.omniroute.santiago.map.glass

import app.omniroute.santiago.ui.glass.VEIL_RISE_MS
import kotlin.math.max
import kotlin.math.min

/*
 * Pacing of live glass on a GPU that cannot keep up. The glass passes add a share to every map frame; where that
 * share turns a pan or pinch into a slideshow, the surfaces are veiled into their matching frosted look while the
 * camera moves and go back to live glass once the map rests. Nothing here knows the device: only frame intervals
 * measured during motion decide, so a GPU that keeps up never leaves live glass.
 */

/** A motion frame this long or longer is slow: three vsyncs at 60 Hz, about 20 fps or less at any refresh rate. */
internal const val SLOW_FRAME_NS = 48_000_000L
/**
 * A frame only counts when input moved the camera again at most this long after the previous frame read its regions.
 * Later input means the renderer sat waiting for the finger (a pause, a slow drag), not that it was slow.
 */
internal const val DEMAND_WAIT_NS = 40_000_000L
/**
 * Input that comes later than [DEMAND_WAIT_NS] but within this long of the previous read neither counts nor ends the
 * run: quick swipes with short pauses between them are one motion, as they are one frosted episode ([SETTLE_MS]).
 */
internal const val RUN_GAP_NS = 200_000_000L
/** A frame interval longer than this is a stall or a rest (shaders, a style, the app away), never the pace. */
internal const val MAX_MOTION_FRAME_NS = 500_000_000L
/** This many slow frames among the last [PACING_WINDOW] motion frames of one run make the motion slow. */
internal const val SLOW_FRAMES = 3
internal const val PACING_WINDOW = 4
/** Once the camera has rested this long, the glass goes live again. */
internal const val SETTLE_MS = 200L
/** The same for a repeat swipe during the cooldown: quick swipes in a row share one veil. */
internal const val REPEAT_SETTLE_MS = 400L
/** UI frames after the veil is complete for it to reach the screen, before GL stops drawing under it. */
internal const val VEIL_SETTLE_FRAMES = 2
/** After a slow verdict, motion within this long turns frosted at once. Doubled per verdict, up to the cap. */
internal const val COOLDOWN_MS = 4_000L
internal const val MAX_COOLDOWN_MS = 60_000L
/** No input moved the camera since the last frame read. */
internal const val NO_DEMAND = Long.MIN_VALUE
/** The camera animates on its own (a fling, an ease): it wants every frame, so the renderer sets the pace. */
internal const val CONTINUOUS_DEMAND = Long.MIN_VALUE + 1

private const val NO_FRAME = Long.MIN_VALUE
private const val WINDOW_MASK = (1 shl PACING_WINDOW) - 1
private const val NEVER = Long.MIN_VALUE
/** 4 s doubled four times is past the cap. */
private const val MAX_STRIKES = 5

/**
 * Render thread only: whether frames keep coming slowly while the camera moves. Fed once a frame that draws glass, with
 * when it read its regions and when input first moved the camera after the previous read ([NO_DEMAND]: none,
 * [CONTINUOUS_DEMAND]: an animation), both in System.nanoTime. The stamp must come from the input itself (a gesture
 * callback runs right after MapLibre moved the camera, before any frame drew it), never from onCameraMove, which
 * MapLibre sends after the frame that drew the change and so would date every frame's demand to its predecessor.
 *
 * A motion frame is one input asked for within [DEMAND_WAIT_NS] of the previous read, so its interval is the renderer's
 * own pace. A frame on a still map (vehicles, tiles), the first frame after a rest or a stall ([MAX_MOTION_FRAME_NS])
 * and the frame after a pause longer than [RUN_GAP_NS] never count, and each ends the run. Allocates nothing.
 */
internal class GlassFrameMeter {
    private var lastRead = NO_FRAME
    /** Bit i: the i-th latest motion frame of this run was slow. */
    private var slow = 0

    /** True when [SLOW_FRAMES] of the last [PACING_WINDOW] motion frames were slow. The run then starts over. */
    fun frame(now: Long, demandAt: Long): Boolean {
        val previous = lastRead
        lastRead = now
        if (previous == NO_FRAME || demandAt == NO_DEMAND || now - previous > MAX_MOTION_FRAME_NS) {
            slow = 0
            return false
        }
        if (demandAt != CONTINUOUS_DEMAND) {
            val wait = demandAt - previous
            if (wait > DEMAND_WAIT_NS) {
                if (wait > RUN_GAP_NS) slow = 0
                return false
            }
        }
        slow = ((slow shl 1) or (if (now - previous >= SLOW_FRAME_NS) 1 else 0)) and WINDOW_MASK
        if (Integer.bitCount(slow) < SLOW_FRAMES) return false
        slow = 0
        return true
    }

    /**
     * A frame without glass, or the measure no longer holds (pause, style, context): nothing to pace, and the next
     * frame with glass has nothing to compare with.
     */
    fun clear() {
        lastRead = NO_FRAME
        slow = 0
    }
}

/**
 * Main thread only (the render thread may read [frosted]): whether a map's surfaces show their frosted look instead of
 * live glass because motion is slow. Times are monotonic milliseconds.
 *
 * A slow verdict ([slow]) turns them [frosted]. So does any camera change during the cooldown after a slow episode
 * ([moved]), so repeated swipes on a slow GPU never start on slow glass. They go live again once the camera has rested
 * [SETTLE_MS] ([settleIn], then [settled]; [restIn] waits longer for a repeat swipe), never in the middle of motion.
 * The cooldown starts when a slow episode ends, doubles with each verdict up to [MAX_COOLDOWN_MS], and goes back to
 * [COOLDOWN_MS] after a whole [MAX_COOLDOWN_MS] without one. Episodes the cooldown frosts never extend it: the first
 * motion after it runs on live glass and is measured again, so a GPU that recovered keeps its glass.
 */
internal class GlassPacing {
    @Volatile
    var frosted = false
        private set

    private var measured = false
    private var lastMove = 0L
    private var coolUntil = NEVER
    private var strikes = 0

    /** The cooldown the latest verdict set, in milliseconds. */
    val cooldownMs: Long
        get() = min(COOLDOWN_MS shl max(strikes - 1, 0), MAX_COOLDOWN_MS)

    /** The camera moved. True when the surfaces must turn frosted now (motion during the cooldown). */
    fun moved(now: Long): Boolean {
        lastMove = now
        if (frosted || coolUntil == NEVER || now >= coolUntil) return false
        frosted = true
        measured = false
        return true
    }

    /** Motion was measured slow. True when the surfaces must turn frosted now; ignored while they already are. */
    fun slow(now: Long): Boolean {
        if (frosted) return false
        if (coolUntil == NEVER || now - coolUntil > MAX_COOLDOWN_MS) strikes = 0
        strikes = min(strikes + 1, MAX_STRIKES)
        frosted = true
        measured = true
        lastMove = max(lastMove, now)
        return true
    }

    /** Milliseconds the camera must still rest before the glass may go live again (0 or less: now). */
    fun settleIn(now: Long): Long = lastMove + SETTLE_MS - now

    /**
     * [settleIn] as the layer waits it: a swipe the cooldown frosted waits until [REPEAT_SETTLE_MS] of rest, so swipes
     * one after another do not blink the glass between them.
     */
    fun restIn(now: Long): Long = settleIn(now) + if (measured) 0L else REPEAT_SETTLE_MS - SETTLE_MS

    /**
     * The map rests, or stops drawing (pause): live glass again. The end of a measured episode starts the cooldown.
     * True when that episode was measured.
     */
    fun settled(now: Long): Boolean {
        if (!frosted) return false
        frosted = false
        val wasMeasured = measured
        measured = false
        if (wasMeasured) coolUntil = now + cooldownMs
        return wasMeasured
    }
}

/**
 * Render thread only: holds what a frame composited until that frame is on its way to the screen. The renderer reports
 * a frame from inside MapLibre's onDrawFrame, before eglSwapBuffers, and on a slow GPU the swap takes another frame's
 * time; claiming the glass live there would let the UI drop its fallback over a buffer that still shows the previous
 * frame. With a [queue] (MapView.queueEvent: MapLibre's GL thread runs queued events only at the top of its loop, after
 * the swap of the frame that queued them, and asks for no frame), the record waits for that; without one it goes on at
 * once. Only changes are relayed, so steady frames queue nothing. Events always run before the next frame, so one still
 * staged at the next frame was dropped (the GL thread ended) and is queued again.
 */
internal class GlassSwapRelay(private val commit: (GlassSnapshot, Long, Int) -> Unit) {
    /** Set by the main thread: hands a Runnable to the GL thread for after this frame's swap (null: none). */
    @Volatile var queue: ((Runnable) -> Unit)? = null
    private var snapshot = GlassSnapshot.EMPTY
    private var mask = 0L
    private var epoch = Int.MIN_VALUE
    private var staged = false
    private val afterSwap = Runnable { swapped() }

    fun drawn(drawnSnapshot: GlassSnapshot, drawnMask: Long, drawnEpoch: Int) {
        if (!staged && drawnSnapshot === snapshot && drawnMask == mask && drawnEpoch == epoch) return
        snapshot = drawnSnapshot
        mask = drawnMask
        epoch = drawnEpoch
        val post = queue
        if (post != null) {
            staged = true
            try {
                post(afterSwap)
                return
            } catch (e: RuntimeException) {
                staged = false // no GL thread to take it: relay at once
            }
        }
        commit(drawnSnapshot, drawnMask, drawnEpoch)
    }

    private fun swapped() {
        if (!staged) return
        staged = false
        commit(snapshot, mask, epoch)
    }

    /** The context is gone: nothing staged or relayed before is on screen, and the same frame again is news. */
    fun forget() {
        staged = false
        snapshot = GlassSnapshot.EMPTY
        mask = 0L
        epoch = Int.MIN_VALUE
    }
}

/**
 * Main thread only: the time between pacing's verdict and GL losing the glass. The UI veils the live surfaces over
 * [VEIL_RISE_MS] from its next frame while GL keeps drawing under the veil; [VEIL_SETTLE_FRAMES] frames after that the
 * veil is on screen and the glass can go without a visible step. A camera that rests by then keeps it ([held]): an idle
 * map draws nothing, so the glass costs nothing there, and the settle check lifts the veil with no redraw, unless the
 * camera moves again first ([moved]). [postFrame] asks for one UI frame, at most one at a time, then [frame] decides.
 */
internal class GlassWithdrawal(private val postFrame: () -> Unit) {
    /** A UI frame is asked for. */
    var pending = false
        private set

    /** The veil is complete and GL still has the glass, because the camera rests. */
    var held = false
        private set

    private var from = NO_FRAME
    private var duration = 0L
    private var framesLeft = 0

    /** Begins the veil. With nothing [live] on screen there is nothing to veil: only the fallback needs its frames. */
    fun start(live: Boolean) {
        held = false
        from = NO_FRAME
        duration = if (live) VEIL_RISE_MS * 1_000_000L else 0L
        framesLeft = VEIL_SETTLE_FRAMES
        if (!pending) {
            pending = true
            postFrame()
        }
    }

    /**
     * The UI frame at [now] (nanoseconds); [moving]: a finger is on the map or the camera still moves. True when GL
     * must stop drawing the glass now.
     */
    fun frame(now: Long, moving: Boolean): Boolean {
        if (!pending) return false
        if (from == NO_FRAME) from = now
        if (now - from < duration || framesLeft-- > 0) {
            postFrame()
            return false
        }
        pending = false
        held = !moving
        return moving
    }

    /** The camera moves: true when a held veil must take the glass away now. */
    fun moved(): Boolean {
        if (!held) return false
        held = false
        return true
    }

    /** No veil any more (the caller removes its frame callback). */
    fun cancel() {
        pending = false
        held = false
    }
}

/**
 * Main thread only: a surface that turns live shows its glass one UI frame after the main thread heard that GL drew and
 * swapped it, so the SurfaceView's buffer with the glass is latched no later than the UI frame without the fallback.
 * Surfaces that stop being live leave at once. [postFrame] asks for one UI frame, at most one at a time; then [frame]
 * and a new [gate] release what was waiting when it was asked. No frame is asked for otherwise.
 */
internal class GlassReveal(private val postFrame: () -> Unit) {
    private var waiting: Set<Long>? = null
    private var ready: Set<Long> = emptySet()

    val pending: Boolean
        get() = waiting != null

    /** What to show, given what is [shown] now and what may be [next]. */
    fun gate(shown: Set<Long>, next: Set<Long>): Set<Long> {
        if (shown.containsAll(next)) return next
        var allowed: LinkedHashSet<Long>? = null
        var held = false
        for (id in next) {
            if (id in shown || id in ready) (allowed ?: LinkedHashSet<Long>().also { allowed = it }).add(id)
            else held = true
        }
        if (held && waiting == null) {
            waiting = next
            postFrame()
        }
        return allowed ?: emptySet()
    }

    /** The UI frame came: true when the caller must [gate] again now, then call [done]. */
    fun frame(): Boolean {
        val w = waiting ?: return false
        waiting = null
        ready = w
        return true
    }

    fun done() {
        ready = emptySet()
    }

    /** Nothing waiting counts any more (the caller removed its frame callback). */
    fun cancel() {
        waiting = null
        ready = emptySet()
    }
}
