package app.omniroute.santiago.ui

import androidx.compose.runtime.Immutable
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.max
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Job
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch

/** No spring runs longer than this, whatever is left of its motion. */
private const val MAX_LIFETIME_SEC = 1.6f

/** Where a spring is: position, speed per second, and whether it has come to rest. */
@Immutable
internal data class SpringSample(
    val value: Float,
    val velocity: Float,
    val settled: Boolean,
)

/**
 * A critically damped spring of [omega] rad/s after [elapsedSec], in closed form: it arrives without overshoot, takes
 * on any speed it starts with, and rests after 1.6 s at the latest.
 */
internal fun sampleSpring(
    initialOffset: Float,
    initialVelocity: Float,
    target: Float,
    elapsedSec: Float,
    omega: Float,
): SpringSample {
    if (!target.isFinite() || !initialOffset.isFinite() || !initialVelocity.isFinite() || !elapsedSec.isFinite()) {
        val safeTarget = if (target.isFinite()) target else 0f
        return SpringSample(value = safeTarget, velocity = 0f, settled = true)
    }
    val t = elapsedSec.coerceAtLeast(0f).toDouble()
    val x0 = initialOffset.toDouble()
    val v0 = initialVelocity.toDouble()
    val decay = exp(-omega * t)
    val c2 = v0 + omega * x0
    val x = (x0 + c2 * t) * decay
    val v = (v0 - omega * c2 * t) * decay

    val scaleRef = max(abs(x0), abs(v0) / omega)
    val eps = (scaleRef * 0.004).coerceIn(0.0005, 0.08)
    val vEps = eps * omega
    val settled = elapsedSec >= MAX_LIFETIME_SEC || (abs(x) <= eps && abs(v) <= vEps)
    return if (settled) {
        SpringSample(value = target, velocity = 0f, settled = true)
    } else {
        SpringSample(value = (target.toDouble() + x).toFloat(), velocity = v.toFloat(), settled = false)
    }
}

/** Samples a spring by elapsed time, so 60 Hz and 120 Hz displays show the same motion. */
internal suspend fun runSpring(
    from: Float,
    target: Float,
    velocity: Float,
    omega: Float,
    onFrame: (SpringSample) -> Unit,
) {
    val startNanos = withFrameNanos { it }
    while (true) {
        val frameNanos = withFrameNanos { it }
        val sample =
            sampleSpring(
                initialOffset = from - target,
                initialVelocity = velocity,
                target = target,
                elapsedSec = (frameNanos - startNanos).coerceAtLeast(0L) / 1_000_000_000f,
                omega = omega,
            )
        onFrame(sample)
        if (sample.settled) return
    }
}

/** A value on a critically damped spring of [omega] rad/s. It asks for frames only while it moves. */
@Stable
internal class SpringValue(initialValue: Float, private val omega: Float) {
    var value by mutableFloatStateOf(initialValue)
        private set

    var velocity by mutableFloatStateOf(0f)
        private set

    var target by mutableFloatStateOf(initialValue)
        private set

    var running by mutableStateOf(false)
        private set

    private var job: Job? = null

    private fun cancelJob() {
        val old = job
        job = null
        running = false
        old?.cancel()
    }

    fun snap(newTarget: Float) {
        cancelJob()
        value = newTarget
        target = newTarget
        velocity = 0f
    }

    fun retarget(
        newTarget: Float,
        reducedMotion: Boolean,
        scope: CoroutineScope,
    ) {
        if (reducedMotion || !scope.isActive) {
            snap(newTarget)
            return
        }
        if (running && target == newTarget) return
        val startValue = value
        val startVelocity = velocity
        cancelJob()
        if (abs(newTarget - startValue) <= 0.0005f && abs(startVelocity) <= 0.001f) {
            value = newTarget
            target = newTarget
            velocity = 0f
            return
        }
        target = newTarget
        velocity = startVelocity
        running = true
        var launched: Job? = null
        launched =
            scope.launch(start = CoroutineStart.LAZY) {
                try {
                    runSpring(startValue, newTarget, startVelocity, omega) { sample ->
                        value = sample.value
                        velocity = sample.velocity
                    }
                } finally {
                    if (job === launched) {
                        job = null
                        running = false
                    }
                }
            }
        job = launched
        launched.start()
    }
}

/** Clamped cubic smoothstep `t^2 (3 - 2t)`. */
internal fun smoothstep(edge0: Float, edge1: Float, x: Float): Float {
    if (edge1 == edge0) return if (x >= edge1) 1f else 0f
    val t = ((x - edge0) / (edge1 - edge0)).coerceIn(0f, 1f)
    return t * t * (3f - 2f * t)
}
