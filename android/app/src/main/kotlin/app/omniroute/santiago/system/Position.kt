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
import android.os.Looper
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
        listening = true
        val providers = buildList {
            if (android.os.Build.VERSION.SDK_INT >= 31) add(LocationManager.FUSED_PROVIDER)
            add(LocationManager.GPS_PROVIDER)
            add(LocationManager.NETWORK_PROVIDER)
        }
        var subscribed = false
        for (provider in providers) {
            if (provider !in lm.allProviders) continue
            val ok = runCatching {
                if (!lm.isProviderEnabled(provider)) return@runCatching false
                lm.requestLocationUpdates(provider, 1000L, 0f, this, Looper.getMainLooper())
                lm.getLastKnownLocation(provider)?.let(::onLocationChanged)
                true
            }.getOrDefault(false)
            subscribed = subscribed || ok
            if (ok && provider == "fused") break
        }
        if (!subscribed) { listening = false; return false }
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
        if (!listening || location.latitude !in -90.0..90.0 || location.longitude !in -180.0..180.0) return
        val next = Fix(coord(location.latitude, location.longitude),
            if (location.hasAccuracy()) location.accuracy.coerceAtLeast(1f) else 500f,
            location.elapsedRealtimeNanos / 1_000_000,
            location.bearing.takeIf { location.hasBearing() && location.speed >= 1.3f },
            location.speed.takeIf { location.hasSpeed() })
        if (!next.current) return
        val prev = fix
        if (prev != null && (next.elapsed <= prev.elapsed ||
                (next.elapsed - prev.elapsed < 12_000 && next.accuracy > prev.accuracy * 2 + 30))) return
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
