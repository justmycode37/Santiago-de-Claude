package app.omniroute.santiago.kante

import java.net.URI
import kante.v1.DueRequest
import kante.v1.DueResponse
import kante.v1.IdentifyRequest
import kante.v1.IdentifyResponse
import kante.v1.Position
import kante.v1.StreamVehiclesRequest
import kante.v1.Trip
import kante.v1.TripRequest
import kante.v1.VehiclesRequest
import kante.v1.VehiclesResponse
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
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

    @Test
    fun explicitForecastTimesAreNeverLiveSamples() {
        val second = (epoch / 1000).toInt()
        val vehicles = VehiclesResponse.newBuilder().setT(second).build()
        val due = DueResponse.newBuilder().setT(second).build()
        val trip = Trip.newBuilder().setPosition(Position.newBuilder().setT(second)).build()
        val identify = IdentifyResponse.newBuilder().setT(second).build()
        assertEquals(epoch, liveTimestamp(VehiclesRequest.getDefaultInstance(), vehicles))
        assertEquals(epoch, liveTimestamp(StreamVehiclesRequest.getDefaultInstance(), vehicles))
        assertEquals(epoch, liveTimestamp(DueRequest.getDefaultInstance(), due))
        assertEquals(epoch, liveTimestamp(IdentifyRequest.getDefaultInstance(), identify))
        assertEquals(epoch, liveTimestamp(TripRequest.getDefaultInstance(), trip))
        assertNull(liveTimestamp(VehiclesRequest.newBuilder().setT(0).build(), vehicles))
        assertNull(liveTimestamp(DueRequest.newBuilder().setT(second).build(), due))
        assertNull(liveTimestamp(IdentifyRequest.newBuilder().setT(second).build(), identify))
        assertNull(liveTimestamp(TripRequest.newBuilder().setT(second).build(), trip))
        assertNull(liveTimestamp(TripRequest.getDefaultInstance(), Trip.getDefaultInstance()))
        assertNull(liveTimestamp(VehiclesRequest.getDefaultInstance(), VehiclesResponse.getDefaultInstance()))
    }
}
