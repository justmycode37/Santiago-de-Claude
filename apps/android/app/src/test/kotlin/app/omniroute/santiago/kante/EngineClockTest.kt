package app.omniroute.santiago.kante

import java.net.URI
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class EngineClockTest {
    private val epoch = 1_800_000_000_000L
    private var wall = epoch
    private var elapsed = 123_000L
    private val clock = ClockEstimate({ wall }, { elapsed })

    @Test
    fun onlyTheBuiltInTrustedClientMayCorrectTransitTime() {
        val url = ENGINE
        val host = URI(ENGINE).host
        assertTrue(usesEngineClock(url, false))
        assertTrue(usesEngineClock(url + "/", false))
        assertFalse(usesEngineClock(url, true))
        for (other in
            listOf(
                url.replace("https:", "http:"),
                "https://$host.evil.test",
                "https://$host@localhost",
                "https://example.invalid",
                url + "/proxy",
                "https://$host:8481",
                url + "?q=1",
            )) assertFalse(usesEngineClock(other, false))
    }

    @Test
    fun closePhoneTimeAvoidsVisibleCountdownJitter() {
        assertEquals(epoch, clock.nowMs())
        assertEquals(epoch / 1000.0, clock.engineNow(), 0.0)
        clock.note(wall + 20_000, elapsed)
        assertEquals(0L, clock.offsetMs.value)
        clock.note(wall + 21_000, elapsed)
        assertEquals(21_000L, clock.offsetMs.value)
        clock.note(wall + 26_000, elapsed)
        assertEquals(21_000L, clock.offsetMs.value)
        clock.note(wall + 27_000, elapsed)
        assertEquals(27_000L, clock.offsetMs.value)
        assertEquals(epoch + 27_000, clock.nowMs())
    }

    @Test
    fun leastDelayTracksMonotonicTimeEvenWithAFastPhone() {
        wall += 123_000
        clock.note(epoch - 3_000, elapsed)
        clock.note(epoch, elapsed)
        assertEquals(-126_000L, clock.offsetMs.value) // 3 s refinement is below hysteresis.
        assertEquals(epoch / 1000.0, clock.engineNow(), 0.0)
        elapsed += 500
        wall += 500
        assertEquals(epoch / 1000.0 + 0.5, clock.engineNow(), 0.0)
        clock.note(epoch - 20_000, elapsed)
        assertEquals(epoch / 1000.0 + 0.5, clock.engineNow(), 0.0)
    }

    @Test
    fun lastTwentySamplesExpireAndVehicleTimeNeverRunsBackwards() {
        clock.note(epoch + 120_000, elapsed)
        assertEquals((epoch + 120_000) / 1000.0, clock.engineNow(), 0.0)
        repeat(19) { clock.note(epoch, elapsed) }
        assertEquals(120_000L, clock.offsetMs.value)
        clock.note(epoch, elapsed)
        assertEquals(0L, clock.offsetMs.value)
        assertEquals((epoch + 120_000) / 1000.0, clock.engineNow(), 0.0)
        elapsed += 121_000
        assertEquals((epoch + 121_000) / 1000.0, clock.engineNow(), 0.0)
    }

    @Test
    fun failedOrExpiredSamplesDoNotSetTheClock() {
        clock.note(0, elapsed)
        clock.note(10_000, elapsed)
        clock.note(Long.MAX_VALUE, elapsed)
        clock.note(epoch + 60_000, elapsed - 30_001)
        clock.note(epoch + 60_000, elapsed + 1)
        assertEquals(0L, clock.offsetMs.value)
        assertEquals(epoch, clock.nowMs())
    }
}
