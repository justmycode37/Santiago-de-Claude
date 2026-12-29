package app.omniroute.santiago.system

import app.omniroute.santiago.kante.coord
import kotlin.math.cos
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class StillnessDetectorTest {
    private val baseLat = 46.9480
    private val baseLon = 7.4474

    private fun offsetCoord(eastM: Double, northM: Double) =
        coord(
            baseLat + northM / 111_195.0,
            baseLon + eastM / (111_195.0 * cos(Math.toRadians(baseLat))),
        )

    private fun fix(
        tMs: Long,
        eastM: Double = 0.0,
        northM: Double = 0.0,
        accM: Float = 6f,
        speedMps: Float? = 0f,
    ) = Fix(offsetCoord(eastM, northM), accM, tMs, course = null, speed = speedMps)

    @Test
    fun walkingNeverEntersStillWithOrWithoutSpeed() {
        val withSpeed = StillnessDetector()
        val noSpeed = StillnessDetector()
        for (s in 0..90) {
            val distM = s * 1.3
            assertFalse(withSpeed.record(fix(s * 1_000L, eastM = distM, speedMps = 1.3f)))
            assertFalse(noSpeed.record(fix(s * 1_000L, eastM = distM, speedMps = null)))
        }
    }

    @Test
    fun standingWithGpsJitterEntersStillAt45sAndHysteresisPreventsOscillation() {
        val detector = StillnessDetector()
        // 6 m accuracy -> enterRadius = 9 m, exitRadius = 13 m.
        for (s in 0..44) {
            val jitter = if (s % 2 == 0) 4.0 else -4.0
            assertFalse(
                "too early at ${s}s",
                detector.record(fix(s * 1_000L, eastM = jitter, accM = 6f, speedMps = 0.1f)),
            )
        }
        assertTrue(detector.record(fix(45_000L, eastM = 3.0, accM = 6f, speedMps = 0.1f)))

        // Between enterRadius (9 m) and exitRadius (13 m), plus speed noise below 0.75 m/s: stays still, no
        // oscillation.
        for (step in 1..6) {
            val t = 45_000L + step * 5_000L
            val jitter = if (step % 2 == 0) 11.0 else -11.0
            assertTrue(detector.record(fix(t, eastM = jitter, accM = 6f, speedMps = 0.6f)))
        }

        // First fix outside exitRadius (14 m > 13 m) wakes to 1 s immediately.
        assertFalse(detector.record(fix(80_000L, eastM = 14.0, accM = 6f, speedMps = null)))
        assertFalse(detector.isStill)
    }

    @Test
    fun tramStartAfterStopWakesOnFirstSpeedFix() {
        val detector = StillnessDetector()
        for (s in 0..50) {
            detector.record(fix(s * 1_000L, eastM = 0.5 * (s % 2), accM = 5f, speedMps = 0f))
        }
        assertTrue(detector.isStill)

        // Tram accelerates after stop: speed 1.8 m/s even at 3 m displacement wakes immediately on first fix.
        assertFalse(detector.record(fix(55_000L, eastM = 3.0, accM = 5f, speedMps = 1.8f)))
        assertFalse(detector.isStill)
    }

    @Test
    fun missingSpeedStillDetectsStandingAndWalkingAway() {
        val detector = StillnessDetector()
        for (s in 0..45) {
            detector.record(fix(s * 1_000L, eastM = 1.0 * (s % 3), accM = 5f, speedMps = null))
        }
        assertTrue(detector.isStill)

        // Moving 15 m away with missing speed exits still immediately (exitRadius for 5 m acc is 12 m).
        assertFalse(detector.record(fix(50_000L, eastM = 15.0, accM = 5f, speedMps = null)))
        assertFalse(detector.isStill)
    }

    @Test
    fun badAccuracyIndoorsNeverEntersStillAndSustainedDegradationWakes() {
        val detector = StillnessDetector()
        for (s in 0..90) {
            assertFalse(detector.record(fix(s * 1_000L, eastM = 0.0, accM = 45f, speedMps = 0f)))
        }

        // Enter still outdoors with good GPS first.
        for (s in 100..150) {
            detector.record(fix(s * 1_000L, eastM = 0.0, accM = 6f, speedMps = 0f))
        }
        assertTrue(detector.isStill)

        // Brief indoor spike stays still; sustained > 20 s without good fixes drops back to 1 s.
        assertTrue(detector.record(fix(155_000L, eastM = 5.0, accM = 60f, speedMps = null)))
        assertTrue(detector.record(fix(165_000L, eastM = 5.0, accM = 60f, speedMps = null)))
        assertFalse(detector.record(fix(175_000L, eastM = 5.0, accM = 60f, speedMps = null)))
    }

    @Test
    fun clockGapsAndBackwardsJumpsResetStillness() {
        val detector = StillnessDetector()
        for (s in 0..45) {
            detector.record(fix(s * 1_000L, eastM = 0.0, accM = 5f, speedMps = 0f))
        }
        assertTrue(detector.isStill)

        // 25 s clock gap (> 20 s max gap) resets to 1 s moving.
        assertFalse(detector.record(fix(70_000L, eastM = 0.0, accM = 5f, speedMps = 0f)))

        // Re-establish stillness, then backwards clock jump resets immediately.
        for (s in 71..120) {
            detector.record(fix(s * 1_000L, eastM = 0.0, accM = 5f, speedMps = 0f))
        }
        assertTrue(detector.isStill)
        assertFalse(detector.record(fix(110_000L, eastM = 0.0, accM = 5f, speedMps = 0f)))
    }
}
