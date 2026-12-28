package app.omniroute.santiago.camera

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class CameraSourceThrottleTest {
    @Test
    fun jitteredCameraPoseEventsDoNotDropToHalfRate() {
        // 10 s of 75 ms sensor deliveries with realistic jitter (71..79 ms).
        val intervalsMs = longArrayOf(72, 74, 77, 71, 78, 73, 74, 76, 72, 79)
        var nowMs = 1_000L
        var strictPublished = 0
        var lastStrict: Long? = null
        var tolerantPublished = 0
        var lastTolerant: Long? = null

        var i = 0
        while (nowMs < 11_000L) {
            if (lastStrict == null || nowMs - lastStrict >= 75L) {
                strictPublished++
                lastStrict = nowMs
            }
            if (!shouldThrottleCameraPose(nowMs, lastTolerant)) {
                tolerantPublished++
                lastTolerant = nowMs
            }
            nowMs += intervalsMs[i++ % intervalsMs.size]
        }

        // Exact 75 ms throttle drops jittered 71..74 ms events (~7.9/s instead of ~13.3/s).
        assertTrue("expected strict 75 ms throttle to drop events, got $strictPublished", strictPublished <= 90)
        // 60 ms tolerance (20 %) preserves the full ~13.4 events/s rate with 0 batching lag.
        assertEquals(i, tolerantPublished)
        assertTrue(tolerantPublished >= 130)
    }

    @Test
    fun fastHardwareEventsStillThrottleToAtMostSixteenHz() {
        // Even if another app forces 20 ms (50 Hz) sensor delivery, 60 ms throttle caps rate.
        var published = 0
        var last: Long? = null
        for (t in 0L until 10_000L step 20L) {
            if (!shouldThrottleCameraPose(t, last)) {
                published++
                last = t
            }
        }
        // Every 3rd 20 ms event (60 ms) passes -> 167 events in 10 s (~16.7/s vs 50/s raw).
        assertEquals(167, published)
    }
}
