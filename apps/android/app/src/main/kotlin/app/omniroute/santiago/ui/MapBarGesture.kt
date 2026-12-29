package app.omniroute.santiago.ui

import androidx.compose.runtime.Immutable
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sign

/** What the finger on the bottom bar is doing right now. It can change until the finger lifts. */
internal enum class BarDragAxis {
    Pending,
    Across,
    Up,
    Ignore,
}

/** Bar gesture distances in pixels (velocities in pixels per second) for one screen density. */
@Immutable
internal class BarGestureMetrics(density: Float) {
    val slop = 8f * density

    /** Travel after the slop over which a drag catches up with the finger, so taking hold never jumps. */
    val slopCatchUp = 24f * density

    /** Length of the recent stretch of travel that decides which way the finger is heading. */
    val turnTravel = 10f * density
    val pullRange = 64f * density

    /** Pull past fully open that must be given back before the panel follows the finger down again. */
    val pullOverrun = 40f * density

    /** A pull this small can still turn into a drag along the bar. */
    val pullUnlock = 22f * density
    val holdUp = 14f * density
    val holdSide = 38f * density
    val holdDown = 20f * density
    val flickVelocity = 350f * density
}

/** A pull that starts on Maps may lean up to about 60 degrees from vertical, as a thumb does. */
private const val PULL_CONE = 0.6f

/** Leaving a pull for a drag along the bar needs a clearly sideways stretch. */
private const val ACROSS_CONE = 1.75f
private const val FLICK_MIN_PROGRESS = 0.15f

/**
 * Finger travel with the touch slop taken out at first and handed back over the next [catchUp] pixels: 0 at the slop,
 * exactly [travel] from `slop + catchUp` on, continuous in between.
 */
internal fun absorbDragSlop(travel: Float, slop: Float, catchUp: Float): Float {
    val distance = abs(travel)
    if (slop <= 0f || catchUp <= 0f || distance >= slop + catchUp) return travel
    if (distance <= slop) return 0f
    return sign(travel) * (distance - slop) * (slop + catchUp) / catchUp
}

/** Release rule for a Map layers pull: a real flick wins, otherwise the nearer end does. */
internal fun barPullOpens(progress: Float, upwardVelocity: Float, flickVelocity: Float): Boolean =
    when {
        upwardVelocity >= flickVelocity && progress >= FLICK_MIN_PROGRESS -> true
        upwardVelocity <= -flickVelocity && progress <= 1f - FLICK_MIN_PROGRESS -> false
        else -> progress >= 0.5f
    }

/** How far the finger pushed outward past an end tab, not counting where it already was at [originX]. */
internal fun barOutwardOvershoot(overshoot: Float, originOvershoot: Float): Float =
    when {
        originOvershoot < 0f -> min(0f, overshoot - originOvershoot)
        originOvershoot > 0f -> max(0f, overshoot - originOvershoot)
        else -> overshoot
    }

/**
 * Follows one finger on the bar and says whether it is dragging along the bar or pulling Map layers up. Nothing is
 * latched: a drag that reaches Maps from either side and turns upward becomes a pull, and a pull that is still short
 * can become a drag again. Direction is read from a short leash trailing the finger, so jitter and earlier travel don't
 * count.
 *
 * An outer tab alone never starts a pull; the finger has to travel along the bar into Maps.
 */
internal class BarGestureTracker(
    private val metrics: BarGestureMetrics,
    val downX: Float,
    val downY: Float,
    private val barWidth: Float,
    rtl: Boolean = false,
) {
    val startTab: MapBarTab = barTargetTab(barDragPosition(downX, barWidth, rtl))
    var axis = BarDragAxis.Pending
        private set

    var held = false
        private set

    /** True once the finger has dragged along the bar, so the release acts on the tab it reached. */
    var crossed = false
        private set

    /** Where the current axis took hold, and how much of the travel from there was spent deciding. */
    var originX = downX
        private set

    var originY = downY
        private set

    var originSlop = 0f
        private set

    /** Farthest the finger has been from where it landed. */
    var maxTravel = 0f
        private set

    private var lastX = downX
    private var lastY = downY
    private var leashX = downX
    private var leashY = downY

    /** The finger rested on Maps long enough to open the layers for aiming. */
    fun hold() {
        if (axis == BarDragAxis.Pending) held = true
    }

    /** After a hold, whether the finger is up far enough for the pull itself to mean "open". */
    fun heldPullOpens(y: Float): Boolean = held && axis == BarDragAxis.Up && downY - y >= metrics.pullRange * 0.5f

    fun moveTo(x: Float, y: Float, panelShowing: Boolean): BarDragAxis {
        val dx = x - downX
        val dy = y - downY
        maxTravel = max(maxTravel, hypot(dx, dy))
        if (inMaps(x) && !inMaps(lastX)) leashFromMapsEdge(x, y)
        val before = axis
        when {
            // Once the panel is showing for aiming, a diagonal reach into it must not be read as
            // a drag along the bar: the switch in the closest row is farther sideways than up.
            held && axis != BarDragAxis.Up && -dy > metrics.holdUp -> pullFrom(downY, 0f)
            axis == BarDragAxis.Pending -> decide(dx, dy)
            else -> reconsider(x, y, dx, dy, panelShowing)
        }
        if (
            axis == BarDragAxis.Ignore &&
                before == BarDragAxis.Pending &&
                panelShowing &&
                !held &&
                startTab == MapBarTab.Maps &&
                dy > 0f
        ) {
            // An open panel can be pushed back down from the tab it came out of.
            pullFrom(downY, min(dy, metrics.slop))
        }
        if (axis != before) {
            leashX = x
            leashY = y
        } else {
            shortenLeash(x, y)
        }
        lastX = x
        lastY = y
        return axis
    }

    private fun decide(dx: Float, dy: Float) {
        if (held && abs(dx) < metrics.holdSide && dy < metrics.holdDown) return
        if (hypot(dx, dy) < metrics.slop) return
        when {
            startTab == MapBarTab.Maps && !held && -dy >= abs(dx) * PULL_CONE -> pullFrom(downY, min(-dy, metrics.slop))
            abs(dx) > abs(dy) -> dragFrom(downX, min(abs(dx), metrics.slop))
            else -> axis = BarDragAxis.Ignore
        }
    }

    private fun reconsider(x: Float, y: Float, dx: Float, dy: Float, panelShowing: Boolean) {
        val alongX = x - leashX
        val alongY = y - leashY
        val decided = hypot(alongX, alongY) >= metrics.turnTravel
        if (axis == BarDragAxis.Up) {
            if (
                !held && decided && abs(originY - y) <= metrics.pullUnlock && abs(alongX) >= abs(alongY) * ACROSS_CONE
            ) {
                dragFrom(x, 0f)
            }
            return
        }
        val reachedMaps = axis == BarDragAxis.Across || startTab == MapBarTab.Maps
        when {
            reachedMaps && inMaps(x) && decided && -alongY >= abs(alongX) ->
                pullFrom(leashY, min(-alongY, metrics.turnTravel))
            axis == BarDragAxis.Ignore && abs(dx) >= metrics.slop * 2f && abs(dx) > abs(dy) ->
                dragFrom(downX, min(abs(dx), metrics.slop * 2f))
        }
    }

    private fun pullFrom(y: Float, slop: Float) {
        axis = BarDragAxis.Up
        originY = y
        originSlop = slop
    }

    private fun dragFrom(x: Float, slop: Float) {
        axis = BarDragAxis.Across
        crossed = true
        originX = x
        originSlop = slop
    }

    private fun inMaps(x: Float): Boolean = x in barWidth / 3f..barWidth * 2f / 3f

    /** Travel over a neighbouring tab must not count as a pull, so the leash restarts at Maps' edge. */
    private fun leashFromMapsEdge(x: Float, y: Float) {
        val edge = if (lastX < barWidth / 3f) barWidth / 3f else barWidth * 2f / 3f
        val share = if (x == lastX) 1f else ((edge - lastX) / (x - lastX)).coerceIn(0f, 1f)
        leashX = edge
        leashY = lastY + (y - lastY) * share
    }

    private fun shortenLeash(x: Float, y: Float) {
        val alongX = x - leashX
        val alongY = y - leashY
        val length = hypot(alongX, alongY)
        if (length <= metrics.turnTravel) return
        val keep = metrics.turnTravel / length
        leashX = x - alongX * keep
        leashY = y - alongY * keep
    }
}

/**
 * Turns finger height into panel progress for one pull. It starts from [baseProgress], wherever the panel was when the
 * finger took hold, so grabbing it mid-flight continues from there.
 */
internal class BarPull(
    val baseProgress: Float,
    private var originY: Float,
    private var slop: Float,
    private val metrics: BarGestureMetrics,
) {
    var progress = baseProgress.coerceIn(0f, 1f)
        private set

    fun moveTo(y: Float): Float {
        val raw = baseProgress + absorbDragSlop(originY - y, slop, metrics.slopCatchUp) / metrics.pullRange
        val limit = 1f + metrics.pullOverrun / metrics.pullRange
        // Travel past either end is dropped so a reversal answers soon, not after retracing it all.
        if (raw > limit || raw < 0f) {
            originY = y + (raw.coerceIn(0f, limit) - baseProgress) * metrics.pullRange
            slop = 0f
        }
        progress = raw.coerceIn(0f, 1f)
        return progress
    }
}

/** Settings slides away in step with the layers panel opening over it, from wherever it was. */
internal fun settingsRevealDuringPull(startReveal: Float, baseProgress: Float, progress: Float): Float {
    val room = 1f - baseProgress
    if (room <= 0.001f) return startReveal
    return startReveal * (1f - ((progress - baseProgress) / room).coerceIn(0f, 1f))
}
