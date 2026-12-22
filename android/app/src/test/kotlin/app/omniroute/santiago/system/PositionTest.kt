package app.omniroute.santiago.system

import android.Manifest
import android.app.Application
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorManager
import android.location.Location
import android.location.LocationManager
import android.location.LocationRequest
import android.os.SystemClock
import androidx.test.core.app.ApplicationProvider
import java.util.concurrent.TimeUnit
import kotlin.math.sin
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.SensorEventBuilder
import org.robolectric.shadows.ShadowSensor

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class PositionTest {
    private val app: Application get() = ApplicationProvider.getApplicationContext()
    private val manager get() = app.getSystemService(LocationManager::class.java)!!
    private val shadow get() = shadowOf(manager)
    private val fixes = mutableListOf<Fix>()
    private val raw = mutableListOf<Location>()
    private val headings = mutableListOf<Float>()
    private val position by lazy { Position(app, { fixes += it }, { raw += it }, { headings += it }) }

    @Before fun setup() {
        org.robolectric.shadows.ShadowSystemClock.advanceBy(java.time.Duration.ofMinutes(3))
        shadowOf(app).grantPermissions(Manifest.permission.ACCESS_COARSE_LOCATION, Manifest.permission.ACCESS_FINE_LOCATION)
        shadow.setLocationEnabled(true)
        for (p in listOf("fused", "gps", "network")) shadow.setProviderEnabled(p, true)
    }

    private fun sample(provider: String, metres: Float = 5f, age: Long = 0) = Location(provider).apply {
        latitude = 46.94877
        longitude = 7.43931
        accuracy = metres
        elapsedRealtimeNanos = TimeUnit.MILLISECONDS.toNanos(SystemClock.elapsedRealtime() - age)
        time = System.currentTimeMillis() - age
    }

    @Test fun fineUsesHighAccuracyAndGpsCacheEvenIfFusedHasNoSample() {
        shadow.setLastKnownLocation("gps", sample("gps", age = 2_000))
        shadow.setLastKnownLocation("network", sample("network", 500f))
        assertTrue(position.start())
        assertTrue(position.start())
        assertEquals(LocationRequest.QUALITY_HIGH_ACCURACY, shadow.getLocationRequests("fused").single().quality)
        assertTrue(shadow.getLocationRequests("gps").isEmpty())
        assertEquals(5f, fixes.single().accuracy)
        assertEquals("gps", raw.single().provider)
        position.stop()
        assertTrue(shadow.getLocationRequests("fused").isEmpty())
        position.onLocationChanged(sample("fused", 3f))
        assertEquals(1, fixes.size)
    }

    @Test fun coarseDoesNotReadTheGpsCacheOrRequestHighAccuracy() {
        shadowOf(app).denyPermissions(Manifest.permission.ACCESS_FINE_LOCATION)
        shadow.setLastKnownLocation("gps", sample("gps"))
        shadow.setLastKnownLocation("network", sample("network", 800f))
        assertTrue(position.start())
        assertEquals(LocationRequest.QUALITY_BALANCED_POWER_ACCURACY, shadow.getLocationRequests("fused").single().quality)
        assertTrue(shadow.getLocationRequests("gps").isEmpty())
        assertEquals("network", raw.single().provider)
        position.stop()
    }

    @Test fun staleInvalidAndDuplicateFixesAreDiscarded() {
        shadow.setLastKnownLocation("fused", sample("fused", age = 121_000L))
        assertTrue(position.start())
        position.onLocationChanged(sample("gps").apply { latitude = Double.NaN })
        position.onLocationChanged(sample("gps").apply { elapsedRealtimeNanos = 0L })
        assertTrue(fixes.isEmpty())
        position.onLocationChanged(sample("gps", age = 5_000L))
        position.onLocationChanged(sample("gps", age = 5_000L))
        position.onLocationChanged(sample("network", 450f))
        position.onLocationChanged(sample("gps", age = 7_000L))
        assertEquals(1, fixes.size)
        position.onLocationChanged(sample("gps", 3f))
        assertEquals(2, fixes.size)
        assertEquals(2, raw.size)
        position.stop()
    }

    @Test fun deniedPermissionRegistersNothing() {
        shadowOf(app).denyPermissions(Manifest.permission.ACCESS_COARSE_LOCATION, Manifest.permission.ACCESS_FINE_LOCATION)
        assertFalse(position.start())
        assertTrue(shadow.locationUpdateListeners.isEmpty())
    }

    @Test fun noFusedServiceUsesGpsAndNetwork() {
        shadow.setProviderEnabled("fused", false)
        assertTrue(position.start())
        assertEquals(1, shadow.getLocationRequests("gps").size)
        assertEquals(5_000L, shadow.getLocationRequests("network").single().intervalMillis)
        position.stop()
        assertTrue(shadow.locationUpdateListeners.isEmpty())
    }

    @Test fun passiveDotUsesBalancedPowerAndUpgradesCleanlyToHighAccuracy() {
        assertTrue(position.configure(highAccuracy = false, compass = false))
        val passive = shadow.getLocationRequests("fused").single()
        assertEquals(LocationRequest.QUALITY_BALANCED_POWER_ACCURACY, passive.quality)
        assertEquals(Position.PASSIVE_INTERVAL_MS, passive.intervalMillis)
        assertEquals(Position.PASSIVE_MIN_DISTANCE_M, passive.minUpdateDistanceMeters)

        // Upgrading to high accuracy replaces the single request without leaking listeners.
        assertTrue(position.configure(highAccuracy = true, compass = true))
        val active = shadow.getLocationRequests("fused").single()
        assertEquals(LocationRequest.QUALITY_HIGH_ACCURACY, active.quality)
        assertEquals(Position.HIGH_ACCURACY_INTERVAL_MS, active.intervalMillis)
        assertEquals(0f, active.minUpdateDistanceMeters)

        position.stop()
        assertTrue(shadow.getLocationRequests("fused").isEmpty())
    }

    @Test fun compassTogglesIndependentlyAndIgnoresRestingSubThresholdNoise() {
        val sensorManager = app.getSystemService(SensorManager::class.java)!!
        val shadowSensors = shadowOf(sensorManager)
        val rotationSensor = ShadowSensor.newInstance(Sensor.TYPE_ROTATION_VECTOR)
        shadowSensors.addSensor(rotationSensor)

        assertTrue(position.configure(highAccuracy = false, compass = false))
        assertFalse(shadowSensors.hasListener(position))

        assertTrue(position.configure(highAccuracy = false, compass = true))
        assertTrue(shadowSensors.hasListener(position))

        // Simulate 1 minute of 10 Hz rotation vector events on a resting phone with +/- 1.0 deg noise.
        fun rotationVectorForYawDeg(deg: Float): FloatArray {
            val halfRad = Math.toRadians(deg.toDouble()) * 0.5
            return floatArrayOf(0f, 0f, sin(halfRad).toFloat(), kotlin.math.cos(halfRad).toFloat())
        }
        var ts = 1_000_000_000L
        for (i in 0 until 600) {
            val jitterDeg = if (i % 2 == 0) 1.0f else -1.0f
            val event: SensorEvent = SensorEventBuilder.newBuilder()
                .setSensor(rotationSensor)
                .setTimestamp(ts)
                .setValues(rotationVectorForYawDeg(90f + jitterDeg))
                .build()
            position.onSensorChanged(event)
            ts += 100_000_000L
        }
        // Only the initial heading publishes; 599 resting jitter events produce 0 callbacks.
        assertEquals(1, headings.size)

        // A real turn above threshold still publishes promptly.
        position.onSensorChanged(
            SensorEventBuilder.newBuilder()
                .setSensor(rotationSensor)
                .setTimestamp(ts)
                .setValues(rotationVectorForYawDeg(105f))
                .build(),
        )
        assertEquals(2, headings.size)

        // Turning off compass unregisters the sensor while keeping location active.
        assertTrue(position.configure(highAccuracy = false, compass = false))
        assertFalse(shadowSensors.hasListener(position))
        assertEquals(1, shadow.getLocationRequests("fused").size)
        position.stop()
    }
}
