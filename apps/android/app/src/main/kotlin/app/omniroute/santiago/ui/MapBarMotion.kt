package app.omniroute.santiago.ui

import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlin.math.abs
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Job
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch

/** Bottom bar springs in rad/s, critically damped so controls arrive without wobbling. */
internal object BarSprings {
    const val PanelOpen = 24f
    const val PanelClose = 30f
    const val CatchUp = 26f
}

/**
 * Release speed that a spring can take on without shooting past its target. Speed away from the target is kept, so a
 * reversal still turns around smoothly.
 */
internal fun arrivingVelocity(velocity: Float, distance: Float, omega: Float): Float {
    if (!velocity.isFinite() || distance == 0f) return 0f
    val limit = omega * abs(distance)
    return if (distance > 0f) velocity.coerceAtMost(limit) else velocity.coerceAtLeast(-limit)
}

/**
 * Distance between something and the finger that just grabbed it. It closes quickly on its own, so the grabbed thing
 * glides to the finger instead of jumping there.
 */
internal class GrabOffset {
    var value = 0f
        private set

    private var job: Job? = null

    fun start(initial: Float, reducedMotion: Boolean, scope: CoroutineScope, onFrame: () -> Unit) {
        clear()
        if (reducedMotion || !scope.isActive || abs(initial) <= 0.0005f) return
        value = initial
        val launched =
            scope.launch(start = CoroutineStart.LAZY) {
                runSpring(from = initial, target = 0f, velocity = 0f, omega = BarSprings.CatchUp) { sample ->
                    value = sample.value
                    onFrame()
                }
            }
        job = launched
        launched.start()
    }

    fun clear() {
        val old = job
        job = null
        value = 0f
        old?.cancel()
    }
}

/**
 * The Map layers panel's single position (0 closed, 1 open). Finger, release, hold, tap, cancel and re-grab all move
 * this one value and the panel's look is only ever drawn from it, so no hand-over between them can jump or replay.
 */
@Stable
internal class LayersPanelState(initialOpen: Boolean = false) {
    var progress by mutableFloatStateOf(if (initialOpen) 1f else 0f)
        private set

    /** A finger owns the panel, by pulling it or by holding it open to aim. */
    var tracking by mutableStateOf(false)
        private set

    var settling by mutableStateOf(false)
        private set

    private var velocity = 0f
    private var target = progress
    private var job: Job? = null
    private var onHeldFrame: ((Float) -> Unit)? = null

    val visible: Boolean
        get() = tracking || settling || progress > 0f

    private fun stop() {
        val old = job
        job = null
        settling = false
        old?.cancel()
    }

    fun dragTo(value: Float) {
        stop()
        onHeldFrame = null
        tracking = true
        velocity = 0f
        progress = value.coerceIn(0f, 1f)
        target = progress
    }

    /** Opens under a resting finger, which keeps the panel until it lifts. [onFrame] sees every step. */
    fun holdOpen(reducedMotion: Boolean, scope: CoroutineScope, onFrame: (Float) -> Unit) {
        tracking = true
        onHeldFrame = onFrame
        animateTo(1f, null, reducedMotion, scope)
    }

    /**
     * Lets go of the panel. Repeating the current destination changes nothing, so the recomposition that follows a
     * release can't restart the motion. [releaseVelocity] is in full openings per second; without it the panel keeps
     * the speed it had. Release speed against the destination is dropped: a thumb rolling off the screen must not make
     * an opening panel dip first.
     */
    fun settleTo(open: Boolean, reducedMotion: Boolean, scope: CoroutineScope, releaseVelocity: Float? = null) {
        tracking = false
        onHeldFrame = null
        val end = if (open) 1f else 0f
        val towardEnd = releaseVelocity?.let { if (it * (end - progress) > 0f) it else 0f }
        animateTo(end, towardEnd, reducedMotion, scope)
    }

    private fun animateTo(end: Float, releaseVelocity: Float?, reducedMotion: Boolean, scope: CoroutineScope) {
        if (reducedMotion || !scope.isActive || (!settling && progress == end)) {
            stop()
            velocity = 0f
            target = end
            progress = end
            onHeldFrame?.invoke(end)
            return
        }
        if (settling && target == end) return
        val startVelocity = releaseVelocity ?: velocity
        stop()
        val from = progress
        val omega = if (end > from) BarSprings.PanelOpen else BarSprings.PanelClose
        target = end
        settling = true
        var launched: Job? = null
        launched =
            scope.launch(start = CoroutineStart.LAZY) {
                try {
                    runSpring(from, end, arrivingVelocity(startVelocity, end - from, omega), omega) { sample ->
                        velocity = sample.velocity
                        progress = sample.value.coerceIn(0f, 1f)
                        onHeldFrame?.invoke(progress)
                    }
                } finally {
                    if (job === launched) {
                        job = null
                        velocity = 0f
                        progress = end
                        settling = false
                    }
                }
            }
        job = launched
        launched.start()
    }
}

/** The panel's lift below its resting place, drawn from the same progress as its fade and scale. */
internal fun layersPanelShift(progress: Float, travelPx: Float): Float = (1f - progress) * travelPx

internal fun layersPanelScale(progress: Float): Float = 0.96f + 0.04f * progress
