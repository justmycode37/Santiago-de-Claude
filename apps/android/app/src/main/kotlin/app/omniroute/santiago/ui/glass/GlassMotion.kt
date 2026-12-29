package app.omniroute.santiago.ui.glass

import androidx.compose.runtime.Immutable
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.sqrt
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Job
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch

/** Angular frequency (`omega` rad/s) and damping ratio (`zeta`) for an analytical spring. */
@Immutable
internal data class SpringSpecConfig(
    val omega: Float,
    val zeta: Float,
)

/**
 * Exact spring & interaction constants from the BetterTaskbar Liquid Glass spec (`SPEC.md`). Springs are sampled
 * analytically from the last retarget timestamp and sleep completely at rest.
 */
internal object GlassSprings {
    const val MAX_LIFETIME_SEC = 1.6f
    const val RUBBER_BAND_COEFF = 0.55f
    const val LENS_OPEN_THRESHOLD = 0.06f
    const val LENS_SWELL_W = 0.12f
    const val LENS_SWELL_H = 0.35f
    const val LENS_ICON_MAG = 0.12f
    const val PRESS_SCALE_BOOST = 0.08f
    const val PRESS_MAX_GROW_DP = 12.0f

    val BarHoverX = SpringSpecConfig(omega = 17.0f, zeta = 0.42f)
    val BarHoverY = SpringSpecConfig(omega = 12.0f, zeta = 0.34f)
    val BarPressScale = SpringSpecConfig(omega = 16.0f, zeta = 0.60f)
    val BarPullRelease = SpringSpecConfig(omega = 12.566371f, zeta = 0.58f)
    val BarSelectionLensX = SpringSpecConfig(omega = 14.0f, zeta = 0.75f)
    val BarSelectionLensOpen = SpringSpecConfig(omega = 16.0f, zeta = 0.60f)

    val PopupOpenSpan = SpringSpecConfig(omega = 25.0f, zeta = 0.74f)
    val PopupOpenLift = SpringSpecConfig(omega = 29.0f, zeta = 0.82f)
    val PopupOpenFocus = SpringSpecConfig(omega = 22.0f, zeta = 0.94f)
    val PopupCloseSpan = SpringSpecConfig(omega = 36.0f, zeta = 1.0f)
    val PopupCloseLift = SpringSpecConfig(omega = 39.0f, zeta = 1.0f)
    val PopupCloseFocus = SpringSpecConfig(omega = 43.0f, zeta = 1.0f)

    val PopupRowLensBounds = SpringSpecConfig(omega = 24.0f, zeta = 0.78f)
    val PopupRowLensStrength = SpringSpecConfig(omega = 24.0f, zeta = 0.80f)
    val PopupRowLensPressure = SpringSpecConfig(omega = 29.0f, zeta = 0.68f)
}

/** Single analytical spring sample containing position, velocity (units/s), and rest state. */
@Immutable
internal data class GlassSpringSample(
    val value: Float,
    val velocity: Float,
    val settled: Boolean,
)

/**
 * Closed-form damped harmonic oscillator matching `SPEC.md` (`anim.rs`). Preserves position and velocity across
 * arbitrary mid-flight reversals and caps lifetime at 1.6 s.
 */
internal fun sampleAnalyticalSpring(
    initialOffset: Float,
    initialVelocity: Float,
    target: Float,
    elapsedSec: Float,
    spec: SpringSpecConfig,
): GlassSpringSample {
    if (!target.isFinite() || !initialOffset.isFinite() || !initialVelocity.isFinite() || !elapsedSec.isFinite()) {
        val safeTarget = if (target.isFinite()) target else 0f
        return GlassSpringSample(value = safeTarget, velocity = 0f, settled = true)
    }
    val omega = spec.omega.coerceAtLeast(0.01f).toDouble()
    val damping = if (spec.zeta >= 0.9995f) 1.0 else spec.zeta.coerceAtLeast(0.001f).toDouble()
    val t = elapsedSec.coerceAtLeast(0f).toDouble()
    val x0 = initialOffset.toDouble()
    val v0 = initialVelocity.toDouble()
    val decay = omega * damping
    val expTerm = exp(-decay * t)

    val x: Double
    val v: Double
    if (damping >= 0.9995) {
        val c2 = v0 + decay * x0
        x = (x0 + c2 * t) * expTerm
        v = (v0 - decay * c2 * t) * expTerm
    } else {
        val freq = omega * sqrt(max(0.0, 1.0 - damping * damping))
        val c2 = (v0 + decay * x0) / freq
        val cosT = cos(freq * t)
        val sinT = sin(freq * t)
        val inner = x0 * cosT + c2 * sinT
        x = inner * expTerm
        v = ((-x0 * freq * sinT + c2 * freq * cosT) - decay * inner) * expTerm
    }

    val scaleRef = max(abs(x0), abs(v0) / max(omega, 1.0))
    val eps = (scaleRef * 0.004).coerceIn(0.0005, 0.08)
    val vEps = eps * max(omega, 1.0)
    val settled = elapsedSec >= GlassSprings.MAX_LIFETIME_SEC || (abs(x) <= eps && abs(v) <= vEps)
    return if (settled) {
        GlassSpringSample(value = target, velocity = 0f, settled = true)
    } else {
        GlassSpringSample(value = (target.toDouble() + x).toFloat(), velocity = v.toFloat(), settled = false)
    }
}

/**
 * Zero-poll Compose state holder backed by [sampleAnalyticalSpring]. Launches a `withFrameNanos` coroutine only while
 * actively moving; runs at 0 Hz at rest.
 */
@Stable
internal class AnalyticalSpring(
    initialValue: Float,
    val spec: SpringSpecConfig,
) {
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

    fun setDirect(newValue: Float, instantVelocity: Float = 0f) {
        cancelJob()
        value = newValue
        target = newValue
        velocity = instantVelocity
    }

    fun retarget(
        newTarget: Float,
        reducedMotion: Boolean,
        scope: CoroutineScope,
        initialVelocityOverride: Float? = null,
    ) {
        if (reducedMotion || !scope.isActive) {
            snap(newTarget)
            return
        }
        if (running && target == newTarget && initialVelocityOverride == null) return
        val startValue = value
        val startVelocity = initialVelocityOverride ?: velocity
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
        val initialOffset = startValue - newTarget
        var launched: Job? = null
        launched =
            scope.launch(start = CoroutineStart.LAZY) {
                var settled = false
                try {
                    var startNanos = Long.MIN_VALUE
                    while (isActive) {
                        val frameNanos = withFrameNanos { it }
                        if (startNanos == Long.MIN_VALUE) {
                            startNanos = frameNanos
                            continue
                        }
                        val elapsedSec = ((frameNanos - startNanos).coerceAtLeast(0L)) / 1_000_000_000f
                        val sample =
                            sampleAnalyticalSpring(
                                initialOffset = initialOffset,
                                initialVelocity = startVelocity,
                                target = newTarget,
                                elapsedSec = elapsedSec,
                                spec = spec,
                            )
                        value = sample.value
                        velocity = sample.velocity
                        if (sample.settled) {
                            settled = true
                            break
                        }
                    }
                } finally {
                    if (job === launched) {
                        job = null
                        running = false
                        if (settled) {
                            value = newTarget
                            velocity = 0f
                        }
                    }
                }
            }
        job = launched
        launched.start()
    }
}

/** Clamped cubic smoothstep `t^2 (3 - 2t)`. */
internal fun glassSmoothstep(edge0: Float, edge1: Float, x: Float): Float {
    if (edge1 == edge0) return if (x >= edge1) 1f else 0f
    val t = ((x - edge0) / (edge1 - edge0)).coerceIn(0f, 1f)
    return t * t * (3f - 2f * t)
}

/** Hyperbolic rubber-band pull matching `SPEC.md` Section 5. */
internal fun rubberBandPull(
    delta: Float,
    elementSize: Float,
    largeElement: Boolean = false,
): Float {
    if (delta == 0f || !delta.isFinite()) return 0f
    val safeSize = elementSize.coerceAtLeast(0f)
    val limit =
        if (largeElement) {
            (4f + 0.15f * safeSize).coerceAtMost(72f)
        } else {
            (3f + 0.04f * safeSize).coerceAtMost(10f)
        }
    val travel = GlassSprings.RUBBER_BAND_COEFF * delta
    return travel * limit / (limit + abs(travel))
}

/**
 * Signed horizontal overshoot in pixels when dragging outside the first/last tab centers of a 3-tab bar. Mirrors
 * automatically in RTL so pulling past either end leans toward the thumb.
 */
internal fun barOvershootPx(pointerX: Float, barWidthPx: Float, rtl: Boolean): Float {
    if (barWidthPx <= 0f) return 0f
    val step = barWidthPx / 3f
    val localX = if (rtl) barWidthPx - pointerX else pointerX
    val minCenter = step * 0.5f
    val maxCenter = step * 2.5f
    val logical =
        when {
            localX < minCenter -> localX - minCenter
            localX > maxCenter -> localX - maxCenter
            else -> 0f
        }
    return if (rtl) -logical else logical
}

/** Travelling selection lens horizontal swell (`+12% W` at full open). */
internal fun selectionLensScaleX(openProgress: Float): Float =
    1f + GlassSprings.LENS_SWELL_W * openProgress.coerceIn(0f, 1f)

/**
 * Travelling selection lens vertical swell (`+35% H` from spec, optionally capped by [maxScaleY] so a pill nestled
 * inside a 60dp capsule never gets flat-clipped).
 */
internal fun selectionLensScaleY(openProgress: Float, maxScaleY: Float = 1f + GlassSprings.LENS_SWELL_H): Float {
    val maxBoost = (maxScaleY - 1f).coerceAtLeast(0f)
    val boost = min(GlassSprings.LENS_SWELL_H, maxBoost)
    return 1f + boost * openProgress.coerceIn(0f, 1f)
}

/** Icon magnification (`1.0 .. 1.12x`) as the travelling selection lens glides across a tab. */
internal fun lensIconMagnification(
    iconIndex: Float,
    cursorPosition: Float,
    openProgress: Float,
): Float {
    val open = openProgress.coerceIn(0f, 1f)
    if (open <= 0f) return 1f
    val dist = abs(iconIndex - cursorPosition)
    val falloff = (1f - dist / 0.85f).coerceIn(0f, 1f)
    val smooth = falloff * falloff * (3f - 2f * falloff)
    return 1f + GlassSprings.LENS_ICON_MAG * smooth * open
}

/**
 * Uniform press scale boost matching `SPEC.md` (`+8%` press, capped at `12 dp / widthDp` on wide elements so large
 * tiles never balloon excessively).
 */
internal fun glassPressScale(
    press: Float,
    widthDp: Float,
    maxBoost: Float = GlassSprings.PRESS_SCALE_BOOST,
    maxGrowDp: Float = GlassSprings.PRESS_MAX_GROW_DP,
): Float {
    val p = press.coerceIn(0f, 1f)
    if (p <= 0f) return 1f
    val widthCap = if (widthDp > 0f) maxGrowDp / widthDp else maxBoost
    return 1f + min(maxBoost, widthCap) * p
}

/**
 * Critical-envelope press contact light `(1 + x) * e^(-x)` matching `SPEC.md` Section 5. Rises swiftly while held,
 * plateaus for [holdSec], then decays smoothly without polling at rest.
 */
internal fun pressContactEnvelope(
    elapsedSec: Float,
    holdSec: Float = 0.2f,
    rise: Float = 60f,
    fade: Float = 5.5f,
): Float {
    if (elapsedSec <= 0f || !elapsedSec.isFinite()) return 0f
    val attack = 1f - exp(-rise * elapsedSec)
    if (elapsedSec <= holdSec) return attack.coerceIn(0f, 1f)
    val x = (elapsedSec - holdSec) * fade
    val tail = (1f + x) * exp(-x)
    return (attack * tail).coerceIn(0f, 1f)
}
