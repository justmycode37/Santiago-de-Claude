package app.omniroute.santiago.stations

import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.ln
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sqrt

/**
 * Short, smooth camera framing transitions for the 3D station view, with strict reduced-motion respect (0 ms snap) and
 * train/coach framing helpers. Keeps durations tight (260..460 ms) with logarithmic zoom and a gentle lateral arc hop
 * when gliding along a platform from coach to coach.
 */
object StationFly {
    const val MIN_DURATION_MS = 260
    const val MAX_DURATION_MS = 460
    private const val DEFAULT_MARGIN = 0.14

    data class Transition(
        val from: StationCamera,
        val to: StationCamera,
        val durationMs: Int,
        val arcHop: Double = 0.0,
    ) {
        val isInstant: Boolean
            get() = durationMs <= 0

        /** Camera pose at normalized time [fraction] in 0..1. */
        fun at(fraction: Double): StationCamera {
            if (durationMs <= 0 || fraction >= 1.0) return to
            if (fraction <= 0.0) return from
            val e = ease(fraction.coerceIn(0.0, 1.0))
            return StationCamera.lerp(from, to, e, arcHop).clamped()
        }

        /** Camera pose at [elapsedMs] milliseconds since the transition began. */
        fun atElapsedMs(elapsedMs: Double): StationCamera {
            if (durationMs <= 0 || elapsedMs >= durationMs) return to
            if (elapsedMs <= 0.0) return from
            return at(elapsedMs / durationMs)
        }

        fun isDone(elapsedMs: Double): Boolean = durationMs <= 0 || elapsedMs >= durationMs
    }

    /**
     * Smooth monotonic ease curve: gentle initial acceleration, swift glide, and soft cubic settle with zero overshoot.
     */
    fun ease(t: Double): Double {
        val x = t.coerceIn(0.0, 1.0)
        val smooth = x * x * (3.0 - 2.0 * x)
        val cubicOut = 1.0 - (1.0 - x) * (1.0 - x) * (1.0 - x)
        return 0.35 * smooth + 0.65 * cubicOut
    }

    /**
     * Plans a short smooth framing transition from [from] to [to]. When [reduceMotion] is true, returns an instant 0 ms
     * transition that snaps directly to [to].
     */
    @JvmOverloads
    fun plan(from: StationCamera, to: StationCamera, reduceMotion: Boolean = false): Transition {
        val target = to.clamped()
        if (reduceMotion || target.firstPerson) return Transition(target, target, durationMs = 0)
        val start =
            if (from.firstPerson) {
                from.copy(firstPerson = false, distance = 40.0, pitch = 0.9).clamped()
            } else {
                from.clamped()
            }
        val dx = target.targetX - start.targetX
        val dy = target.targetY - start.targetY
        val dz = target.targetZ - start.targetZ
        val panM = sqrt(dx * dx + dy * dy + dz * dz)
        val zoomDelta = abs(ln(target.distance.coerceAtLeast(1.0) / start.distance.coerceAtLeast(1.0)))
        val yawDelta = abs(wrapAngle(target.yaw - start.yaw))
        val pitchDelta = abs(target.pitch - start.pitch)
        val turn = yawDelta + pitchDelta

        if (panM < 0.05 && zoomDelta < 0.005 && turn < 0.003) {
            return Transition(target, target, durationMs = 0)
        }

        val meanDist = max(20.0, (start.distance + target.distance) * 0.5)
        val relPan = panM / meanDist
        // Subtle distance arc only when panning laterally at similar zoom (e.g. coach to coach along a platform).
        val arcHop = if (zoomDelta < 0.6) (relPan * 0.14).coerceIn(0.0, 0.18) else 0.0
        val effort = (relPan * 0.55 + zoomDelta * 0.45 + turn * 0.35).coerceIn(0.0, 1.5) / 1.5
        val duration =
            (MIN_DURATION_MS + (MAX_DURATION_MS - MIN_DURATION_MS) * effort)
                .roundToInt()
                .coerceIn(MIN_DURATION_MS, MAX_DURATION_MS)
        return Transition(start, target, duration, arcHop)
    }

    /**
     * Fitted camera framing the train, its walked-to [sector], or a chosen coach ([selectedCoach] when [frameOnTrain]).
     * Fits the oriented 3D coach and platform focus points directly inside [insets] (falling back to 0.30 bottom
     * clearance when a coach card is open without explicit screen insets) and preserves the current platform-side slant
     * when stepping between adjacent coaches near the middle of the platform.
     */
    @JvmOverloads
    fun trainCamera(
        model: Station3D.Model,
        train: StationTrain.Layout,
        aspect: Double,
        stretch: Double = 2.2,
        sector: String? = null,
        selectedCoach: Int? = null,
        frameOnTrain: Boolean = true,
        currentCamera: StationCamera? = null,
        margin: Double = DEFAULT_MARGIN,
        insets: StationViewportInsets? = null,
    ): StationCamera? {
        if (train.cars.isEmpty()) return null
        val coachFocus = selectedCoach.takeIf { frameOnTrain }
        val curLook = currentCamera?.takeIf { !it.firstPerson }?.planLookDirection()
        val f = StationTrain.focus(train, sector, coachFocus, curLook) ?: return null
        val h = model.z(train.level) * stretch
        val topClear = (if (train.narrow) 4.3 else 5.0) * stretch
        val pts = ArrayList<DoubleArray>(f.points.size * 2)
        for (p in f.points) {
            pts.add(doubleArrayOf(p.x, h, -p.y))
            pts.add(doubleArrayOf(p.x, h + topClear, -p.y))
        }
        val effectiveInsets = insets ?: StationViewportInsets(bottomShare = if (coachFocus != null) 0.30 else 0.0)
        val pitch = if (coachFocus != null) 0.56 else 0.62
        return StationCamera.fittingPoints(
            points = pts,
            aspect = aspect,
            yaw = atan2(-f.look.x, f.look.y),
            pitch = pitch,
            margin = margin,
            insets = effectiveInsets,
        )
    }

    internal fun wrapAngle(rad: Double): Double {
        var d = rad
        while (d > PI) d -= 2 * PI
        while (d < -PI) d += 2 * PI
        return d
    }
}
