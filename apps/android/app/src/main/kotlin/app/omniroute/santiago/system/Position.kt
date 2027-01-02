package app.omniroute.santiago.system

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Bundle
import android.os.SystemClock
import android.view.Surface
import android.view.WindowManager
import androidx.core.content.ContextCompat
import app.omniroute.santiago.PositionMode
import app.omniroute.santiago.kante.AppWire
import app.omniroute.santiago.kante.StartupPolicy
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.map.UNSURE
import app.omniroute.santiago.storage.metres
import kante.v1.Coord
import kotlin.math.abs
import kotlin.math.ceil

internal data class Fix(
    val point: Coord,
    val accuracy: Float,
    val elapsed: Long,
    val course: Float?,
    val speed: Float?,
) {
    val ageMillis
        get() = (SystemClock.elapsedRealtime() - elapsed).coerceAtLeast(0L)

    val current
        get() = ageMillis < StartupPolicy.positionFreshMs
}

internal fun Context.hasLocation(): Boolean =
    listOf(
            Manifest.permission.ACCESS_FINE_LOCATION,
            Manifest.permission.ACCESS_COARSE_LOCATION,
        )
        .any { ContextCompat.checkSelfPermission(this, it) == PackageManager.PERMISSION_GRANTED }

private fun Location.toMapFix(): Fix? {
    if (latitude !in -90.0..90.0 || longitude !in -180.0..180.0) return null
    val elapsed = elapsedRealtimeNanos / 1_000_000L
    if (elapsed <= 0 || elapsed > SystemClock.elapsedRealtime() + 5_000L) return null
    val metres = if (hasAccuracy() && accuracy.isFinite() && accuracy > 0) accuracy.coerceAtLeast(1f) else 500f
    val motion = speed.takeIf { hasSpeed() && it in 0f..120f }
    return Fix(
            coord(latitude, longitude),
            metres,
            elapsed,
            bearing.takeIf { hasBearing() && it in 0f..360f && motion != null && motion >= 1.3f },
            motion,
        )
        .takeIf { it.current }
}

private fun Fix.observation(old: Fix) =
    AppWire.observation(
        AppWire.Observation(
            gapMs = (elapsed - old.elapsed).toDouble(),
            accuracy = accuracy.toDouble(),
            oldAccuracy = old.accuracy.toDouble(),
            distance = metres(old.point, point).toDouble(),
        ),
    )

internal fun Fix.follows(old: Fix?): Boolean = old == null || observation(old).follows

internal fun Fix.preferTo(old: Fix?): Boolean = old == null || observation(old).display

/**
 * UI position source. The foreground service owns its fixes when following. Don't depend on Play services, and accept
 * approximate permission.
 */
internal class Position(
    private val context: Context,
    private val onFix: (Fix) -> Unit,
    private val onRaw: (Location) -> Unit,
    private val onHeading: (Float) -> Unit,
) : LocationListener, SensorEventListener {
    private val manager = context.getSystemService(LocationManager::class.java)
    private val sensors = context.getSystemService(SensorManager::class.java)
    private val screen = context.getSystemService(WindowManager::class.java)
    private var fix: Fix? = null
    private var listening = false
    private var requestedMode = PositionMode.HIGH_ACCURACY_FAST
    private var activeIntervalMs = 0L
    private var compassListening = false
    private val stillness = StillnessDetector()
    private var lastHeading: Float? = null
    /** Half the angle that the heading may be off, in steps of 5°. */
    var headingSpread = UNSURE
        private set

    private var lastEvent = 0L
    private val rotation = FloatArray(9)
    private val mapped = FloatArray(9)
    private val axes = FloatArray(3)

    fun start(): Boolean = configure(PositionMode.HIGH_ACCURACY_FAST, compass = true)

    fun configure(highAccuracy: Boolean, compass: Boolean): Boolean =
        configure(
            mode = if (highAccuracy) PositionMode.HIGH_ACCURACY_FAST else PositionMode.BACKGROUND_DOT,
            compass = compass,
        )

    @android.annotation.SuppressLint("MissingPermission")
    fun configure(mode: PositionMode, compass: Boolean): Boolean {
        if (mode == PositionMode.OFF || !context.hasLocation()) {
            stop()
            return false
        }
        val wasListening = listening
        val previousMode = requestedMode
        requestedMode = mode
        if (!wasListening || mode != PositionMode.HIGH_ACCURACY_AUTO || previousMode == PositionMode.BACKGROUND_DOT) {
            stillness.reset()
        }
        if (!applyLocationSubscription(seedCache = !wasListening)) return false

        if (compass && !compassListening) {
            val sensor =
                sensors?.getDefaultSensor(Sensor.TYPE_ROTATION_VECTOR)
                    ?: sensors?.getDefaultSensor(Sensor.TYPE_GEOMAGNETIC_ROTATION_VECTOR)
            if (sensor != null) {
                lastEvent = 0L
                // No batching latency while the CPU is awake; throttle uses 20 % jitter tolerance.
                compassListening = sensors.registerListener(this, sensor, COMPASS_SAMPLING_US)
            }
        } else if (!compass && compassListening) {
            sensors?.unregisterListener(this)
            compassListening = false
        }
        return true
    }

    @android.annotation.SuppressLint("MissingPermission")
    private fun applyLocationSubscription(seedCache: Boolean): Boolean {
        val lm = manager ?: return false
        val fine =
            ContextCompat.checkSelfPermission(context, Manifest.permission.ACCESS_FINE_LOCATION) ==
                PackageManager.PERMISSION_GRANTED
        val interval =
            when (requestedMode) {
                PositionMode.OFF -> return false
                PositionMode.HIGH_ACCURACY_FAST -> HIGH_ACCURACY_INTERVAL_MS
                PositionMode.HIGH_ACCURACY_AUTO ->
                    if (stillness.isStill) STILL_INTERVAL_MS else HIGH_ACCURACY_INTERVAL_MS
                // (no least distance: a phone that lies still would get no fix, and the one it has would grow too old
                // to use)
                PositionMode.BACKGROUND_DOT -> BACKGROUND_INTERVAL_MS
            }
        if (listening && activeIntervalMs == interval) return true
        if (listening) runCatching { lm.removeUpdates(this) }
        val sources =
            lm.subscribePosition(context, this, interval, fine)
                ?: run {
                    stop()
                    return false
                }
        listening = true
        activeIntervalMs = interval
        // Seed from the best usable fix once. A coarse network sample shouldn't move
        // the map before a recent, more accurate GPS fix gets a chance to arrive.
        if (seedCache) {
            sources.cached
                .mapNotNull { provider ->
                    runCatching { lm.getLastKnownLocation(provider) }.getOrNull()
                }
                .sortedBy { it.elapsedRealtimeNanos }
                .mapNotNull { location -> location.toMapFix()?.let { location to it } }
                .fold(null as Pair<Location, Fix>?) { best, next ->
                    if (next.second.preferTo(best?.second)) next else best
                }
                ?.first
                ?.let(::onLocationChanged)
        }
        return true
    }

    fun stop() {
        listening = false
        activeIntervalMs = 0L
        compassListening = false
        stillness.reset()
        runCatching { manager?.removeUpdates(this) }
        sensors?.unregisterListener(this)
    }

    companion object {
        internal const val HIGH_ACCURACY_INTERVAL_MS = 1_000L
        internal const val STILL_INTERVAL_MS = 5_000L
        internal const val BACKGROUND_INTERVAL_MS = 10_000L
        internal const val COMPASS_SAMPLING_US = 100_000
        internal const val COMPASS_MIN_INTERVAL_NS = 80_000_000L
        /** Where a rotation vector says how far its heading may be off (radians; less than 0: unknown). */
        private const val SPREAD = 4
    }

    override fun onLocationChanged(location: Location) {
        if (!listening) return
        val next = location.toMapFix() ?: return
        if (!next.preferTo(fix)) {
            // Only the dot waits for something better. A trip being followed has rules of its own for coarse fixes.
            if (next.follows(fix)) onRaw(location)
            return
        }
        fix = next
        if (requestedMode == PositionMode.HIGH_ACCURACY_AUTO) {
            val wasStill = stillness.isStill
            val nowStill = stillness.record(next)
            if (wasStill != nowStill) applyLocationSubscription(seedCache = false)
        }
        onFix(next)
        onRaw(location)
    }

    override fun onProviderEnabled(provider: String) = Unit

    override fun onProviderDisabled(provider: String) = Unit

    @Deprecated("Legacy LocationListener callback")
    override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) = Unit

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) = Unit

    @Suppress("DEPRECATION")
    override fun onSensorChanged(event: SensorEvent) {
        if (!listening || (lastEvent != 0L && event.timestamp - lastEvent < COMPASS_MIN_INTERVAL_NS)) return
        lastEvent = event.timestamp
        SensorManager.getRotationMatrixFromVector(rotation, event.values)
        val (x, y) =
            when (screen?.defaultDisplay?.rotation) {
                Surface.ROTATION_90 -> SensorManager.AXIS_Y to SensorManager.AXIS_MINUS_X
                Surface.ROTATION_180 -> SensorManager.AXIS_MINUS_X to SensorManager.AXIS_MINUS_Y
                Surface.ROTATION_270 -> SensorManager.AXIS_MINUS_Y to SensorManager.AXIS_X
                else -> SensorManager.AXIS_X to SensorManager.AXIS_Y
            }
        SensorManager.remapCoordinateSystem(rotation, x, y, mapped)
        SensorManager.getOrientation(mapped, axes)
        val azimuth = Math.toDegrees(axes[0].toDouble()).toFloat()
        if (!azimuth.isFinite()) return
        val previous = lastHeading
        val delta = (azimuth - (previous ?: azimuth) + 540f) % 360f - 180f
        if (previous != null && abs(delta) < 2.5f) return
        val heading = ((previous?.plus(delta * 0.4f) ?: azimuth) + 360f) % 360f
        lastHeading = heading
        headingSpread =
            event.values
                .getOrNull(SPREAD)
                ?.takeIf { it.isFinite() && it >= 0f }
                ?.let {
                    ceil(Math.toDegrees(it.toDouble()) / 5).toInt() * 5
                } ?: UNSURE
        onHeading(heading)
    }
}
