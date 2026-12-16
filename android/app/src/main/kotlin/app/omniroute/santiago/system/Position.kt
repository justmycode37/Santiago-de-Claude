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
import app.omniroute.santiago.kante.coord
import kante.v1.Coord
import kotlin.math.abs

internal data class Fix(
    val point: Coord,
    val accuracy: Float,
    val elapsed: Long,
    val course: Float?,
    val speed: Float?,
) {
    val ageMillis get() = (SystemClock.elapsedRealtime() - elapsed).coerceAtLeast(0L)
    val current get() = ageMillis < 120_000L
}

internal fun Context.hasLocation(): Boolean = listOf(
    Manifest.permission.ACCESS_FINE_LOCATION,
    Manifest.permission.ACCESS_COARSE_LOCATION,
).any { ContextCompat.checkSelfPermission(this, it) == PackageManager.PERMISSION_GRANTED }

private fun Location.toMapFix(): Fix? {
    if (latitude !in -90.0..90.0 || longitude !in -180.0..180.0) return null
    val elapsed = elapsedRealtimeNanos / 1_000_000L
    if (elapsed <= 0 || elapsed > SystemClock.elapsedRealtime() + 5_000L) return null
    val metres = if (hasAccuracy() && accuracy.isFinite() && accuracy > 0) accuracy.coerceAtLeast(1f) else 500f
    val motion = speed.takeIf { hasSpeed() && it in 0f..120f }
    return Fix(coord(latitude, longitude), metres, elapsed,
        bearing.takeIf { hasBearing() && it in 0f..360f && motion != null && motion >= 1.3f },
        motion).takeIf { it.current }
}

private fun Fix.preferTo(old: Fix?): Boolean {
    if (old == null) return true
    val gap = elapsed - old.elapsed
    if (gap < 0 || (gap == 0L && accuracy >= old.accuracy)) return false
    return gap >= 12_000L || accuracy <= old.accuracy * 2 + 30
}

/** UI position source. The foreground service owns its fixes when following.
 * Don't depend on Play services, and accept approximate permission. */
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
    private var lastHeading: Float? = null
    private var lastEvent = 0L
    private val rotation = FloatArray(9)
    private val mapped = FloatArray(9)
    private val axes = FloatArray(3)

    @android.annotation.SuppressLint("MissingPermission")
    fun start(): Boolean {
        if (listening || !context.hasLocation()) return listening
        val lm = manager ?: return false
        val fine = ContextCompat.checkSelfPermission(context, Manifest.permission.ACCESS_FINE_LOCATION) ==
            PackageManager.PERMISSION_GRANTED
        val sources = lm.subscribePosition(context, this, 1_000L, fine) ?: return false
        listening = true
        // Seed from the best usable fix once. A coarse network sample shouldn't move
        // the map before a recent, more accurate GPS fix gets a chance to arrive.
        sources.cached.mapNotNull { provider ->
            runCatching { lm.getLastKnownLocation(provider) }.getOrNull()
        }.sortedBy { it.elapsedRealtimeNanos }
            .mapNotNull { location -> location.toMapFix()?.let { location to it } }
            .fold(null as Pair<Location, Fix>?) { best, next ->
                if (next.second.preferTo(best?.second)) next else best
            }?.first?.let(::onLocationChanged)
        val sensor = sensors?.getDefaultSensor(Sensor.TYPE_ROTATION_VECTOR)
            ?: sensors?.getDefaultSensor(Sensor.TYPE_GEOMAGNETIC_ROTATION_VECTOR)
        if (sensor != null) sensors?.registerListener(this, sensor, SensorManager.SENSOR_DELAY_UI)
        return true
    }

    fun stop() {
        listening = false
        runCatching { manager?.removeUpdates(this) }
        sensors?.unregisterListener(this)
    }

    override fun onLocationChanged(location: Location) {
        if (!listening) return
        val next = location.toMapFix() ?: return
        if (!next.preferTo(fix)) return
        fix = next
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
        if (!listening || event.timestamp - lastEvent < 100_000_000L) return
        lastEvent = event.timestamp
        SensorManager.getRotationMatrixFromVector(rotation, event.values)
        val (x, y) = when (screen?.defaultDisplay?.rotation) {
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
        onHeading(heading)
    }
}
