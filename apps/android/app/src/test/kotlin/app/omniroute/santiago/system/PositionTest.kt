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
import app.omniroute.santiago.PositionMode
import app.omniroute.santiago.kante.SharedRules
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
    @get:org.junit.Rule val sharedRules = SharedRules.use()

    private val app: Application
        get() = ApplicationProvider.getApplicationContext()

    private val manager
        get() = app.getSystemService(LocationManager::class.java)!!

    private val shadow
        get() = shadowOf(manager)

    private val fixes = mutableListOf<Fix>()
    private val raw = mutableListOf<Location>()
    private val headings = mutableListOf<Float>()
    private val position by lazy { Position(app, { fixes += it }, { raw += it }, { headings += it }) }

    @Before
    fun setup() {
        org.robolectric.shadows.ShadowSystemClock.advanceBy(java.time.Duration.ofMinutes(3))
        shadowOf(app)
            .grantPermissions(Manifest.permission.ACCESS_COARSE_LOCATION, Manifest.permission.ACCESS_FINE_LOCATION)
        shadow.setLocationEnabled(true)
        for (p in listOf("fused", "gps", "network")) shadow.setProviderEnabled(p, true)
    }

    private fun sample(provider: String, metres: Float = 5f, age: Long = 0) =
        Location(provider).apply {
            latitude = 46.94877
            longitude = 7.43931
            accuracy = metres
            elapsedRealtimeNanos = TimeUnit.MILLISECONDS.toNanos(SystemClock.elapsedRealtime() - age)
            time = System.currentTimeMillis() - age
        }

    @Test
    fun fineUsesHighAccuracyAndGpsCacheEvenIfFusedHasNoSample() {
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

    @Test
    fun coarseDoesNotReadTheGpsCacheOrRequestHighAccuracy() {
        shadowOf(app).denyPermissions(Manifest.permission.ACCESS_FINE_LOCATION)
        shadow.setLastKnownLocation("gps", sample("gps"))
        shadow.setLastKnownLocation("network", sample("network", 800f))
        assertTrue(position.start())
        assertEquals(
            LocationRequest.QUALITY_BALANCED_POWER_ACCURACY,
            shadow.getLocationRequests("fused").single().quality,
        )
        assertTrue(shadow.getLocationRequests("gps").isEmpty())
        assertEquals("network", raw.single().provider)
        position.stop()
    }

    @Test
    fun staleInvalidAndDuplicateFixesAreDiscarded() {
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

    @Test
    fun deniedPermissionRegistersNothing() {
        shadowOf(app)
            .denyPermissions(Manifest.permission.ACCESS_COARSE_LOCATION, Manifest.permission.ACCESS_FINE_LOCATION)
        assertFalse(position.start())
        assertTrue(shadow.locationUpdateListeners.isEmpty())
    }

    @Test
    fun noFusedServiceUsesGpsAndNetwork() {
        shadow.setProviderEnabled("fused", false)
        assertTrue(position.start())
        assertEquals(1, shadow.getLocationRequests("gps").size)
        assertEquals(5_000L, shadow.getLocationRequests("network").single().intervalMillis)
        position.stop()
        assertTrue(shadow.locationUpdateListeners.isEmpty())
    }

    @Test
    fun backgroundDotUsesBalancedPowerWithoutJumpingRecentGpsAndAutoSlowsOnlyWhenStill() {
        // Visible dot starts at 1 s HIGH_ACCURACY with 0 m min distance.
        assertTrue(position.configure(PositionMode.HIGH_ACCURACY_AUTO, compass = false))
        val walkingReq = shadow.getLocationRequests("fused").single()
        assertEquals(LocationRequest.QUALITY_HIGH_ACCURACY, walkingReq.quality)
        assertEquals(Position.HIGH_ACCURACY_INTERVAL_MS, walkingReq.intervalMillis)
        assertEquals(0f, walkingReq.minUpdateDistanceMeters)

        // Feed 46 s of standing GPS fixes: drops to 5 s HIGH_ACCURACY (still 0 m min distance).
        for (s in 0..45) {
            org.robolectric.shadows.ShadowSystemClock.advanceBy(java.time.Duration.ofSeconds(1))
            val loc = sample("gps", metres = 5f, age = 0).apply { speed = 0f }
            position.onLocationChanged(loc)
        }
        val stillReq = shadow.getLocationRequests("fused").single()
        assertEquals(LocationRequest.QUALITY_HIGH_ACCURACY, stillReq.quality)
        assertEquals(Position.STILL_INTERVAL_MS, stillReq.intervalMillis)
        assertEquals(0f, stillReq.minUpdateDistanceMeters)

        // First moving fix brings back 1 s HIGH_ACCURACY immediately.
        org.robolectric.shadows.ShadowSystemClock.advanceBy(java.time.Duration.ofSeconds(5))
        position.onLocationChanged(sample("gps", metres = 5f, age = 0).apply { speed = 1.5f })
        assertEquals(Position.HIGH_ACCURACY_INTERVAL_MS, shadow.getLocationRequests("fused").single().intervalMillis)

        // Dot panned off-screen: drops to 10 s BALANCED_POWER_ACCURACY, also for a phone that lies still.
        assertTrue(position.configure(PositionMode.BACKGROUND_DOT, compass = false))
        val bgReq = shadow.getLocationRequests("fused").single()
        assertEquals(LocationRequest.QUALITY_BALANCED_POWER_ACCURACY, bgReq.quality)
        assertEquals(Position.BACKGROUND_INTERVAL_MS, bgReq.intervalMillis)
        assertEquals(0f, bgReq.minUpdateDistanceMeters)

        // A coarse 60 m network fix 20 s later whose circle still contains the 5 m GPS fix must NOT jump the dot.
        val countBeforeCoarse = fixes.size
        val rawBeforeCoarse = raw.size
        org.robolectric.shadows.ShadowSystemClock.advanceBy(java.time.Duration.ofSeconds(20))
        position.onLocationChanged(
            sample("network", metres = 60f, age = 0).apply {
                latitude = 46.9490 // ~25 m away, inside 60 + 5 m uncertainty
                longitude = 7.43931
            },
        )
        assertEquals(countBeforeCoarse, fixes.size)
        // A trip being followed judges coarse fixes for itself, so it still gets this one.
        assertEquals(rawBeforeCoarse + 1, raw.size)

        // A genuine 500 m move IS accepted even from a coarse fix.
        org.robolectric.shadows.ShadowSystemClock.advanceBy(java.time.Duration.ofSeconds(10))
        position.onLocationChanged(
            sample("network", metres = 60f, age = 0).apply {
                latitude = 46.9535 // ~525 m away
                longitude = 7.43931
            },
        )
        assertEquals(countBeforeCoarse + 1, fixes.size)

        // Returning dot to screen restores 1 s HIGH_ACCURACY immediately.
        assertTrue(position.configure(PositionMode.HIGH_ACCURACY_AUTO, compass = true))
        val backReq = shadow.getLocationRequests("fused").single()
        assertEquals(LocationRequest.QUALITY_HIGH_ACCURACY, backReq.quality)
        assertEquals(Position.HIGH_ACCURACY_INTERVAL_MS, backReq.intervalMillis)
        assertEquals(0f, backReq.minUpdateDistanceMeters)

        position.stop()
        assertTrue(shadow.getLocationRequests("fused").isEmpty())
    }

    @Test
    fun compassTogglesIndependentlyAndIgnoresRestingSubThresholdNoise() {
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
            val event: SensorEvent =
                SensorEventBuilder.newBuilder()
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

    @Test
    fun jitteredCompassEventsKeepFullTenHzRateWithoutHalving() {
        val sensorManager = app.getSystemService(SensorManager::class.java)!!
        val shadowSensors = shadowOf(sensorManager)
        val rotationSensor = ShadowSensor.newInstance(Sensor.TYPE_ROTATION_VECTOR)
        shadowSensors.addSensor(rotationSensor)
        assertTrue(position.configure(PositionMode.HIGH_ACCURACY_AUTO, compass = true))

        fun rotationVectorForYawDeg(deg: Float): FloatArray {
            val halfRad = Math.toRadians(deg.toDouble()) * 0.5
            return floatArrayOf(0f, 0f, sin(halfRad).toFloat(), kotlin.math.cos(halfRad).toFloat())
        }

        // 10 s of 100 ms sensor deliveries with realistic jitter (96..103 ms) while rotating continuously.
        val intervalsMs = longArrayOf(97, 98, 102, 96, 103, 99, 98, 101, 97, 104)
        var tsNs = 1_000_000_000L
        var strict100MsCount = 0
        var lastStrictNs = 0L
        for (i in 0 until 100) {
            if (lastStrictNs == 0L || tsNs - lastStrictNs >= 100_000_000L) {
                strict100MsCount++
                lastStrictNs = tsNs
            }
            val event =
                SensorEventBuilder.newBuilder()
                    .setSensor(rotationSensor)
                    .setTimestamp(tsNs)
                    .setValues(rotationVectorForYawDeg((i * 15f) % 360f))
                    .build()
            position.onSensorChanged(event)
            tsNs += intervalsMs[i % intervalsMs.size] * 1_000_000L
        }
        // Without tolerance, exact 100 ms throttle drops jittered 96..99 ms events (~6.0/s vs 10.0/s).
        assertTrue("expected strict 100 ms throttle to drop events, got $strict100MsCount", strict100MsCount <= 65)
        // With 80 ms jitter tolerance (20 %), all 100 events publish (~10.0/s).
        assertEquals(100, headings.size)
        position.stop()
    }
}
