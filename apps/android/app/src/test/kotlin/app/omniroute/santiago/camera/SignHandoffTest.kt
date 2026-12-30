package app.omniroute.santiago.camera

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class SignHandoffTest {
    @get:org.junit.Rule val sharedRules = app.omniroute.santiago.kante.SharedRules.use()

    private fun frame(text: String, at: Long = 1_000L) = SignFrame(at, null, null, text, focused = true)

    @Test
    fun stationSignModeHasNoGallery() {
        assertFalse(galleryAllowed(stationSign = true))
        assertTrue(galleryAllowed(stationSign = false))
    }

    @Test
    fun useFollowsTheCallerAndStationWins() {
        assertEquals(SignUse.STATION, signUse(stationSign = true, general = true))
        assertEquals(SignUse.GENERAL, signUse(stationSign = false, general = true))
        assertNull(signUse(stationSign = false, general = false))
    }

    @Test
    fun onlyAFreshLiveFrameIsOffered() {
        val sign = frame("  Bern, Bahnhof  ")
        assertEquals(
            "Bern, Bahnhof",
            liveSignReading(sign, SignUse.GENERAL, live = true, still = false, readingVehicles = false, now = 2_000L),
        )
        assertEquals(
            "Bern, Bahnhof",
            liveSignReading(sign, SignUse.STATION, live = true, still = false, readingVehicles = false, now = 2_000L),
        )
    }

    @Test
    fun galleryPhotosNeverQualify() {
        val sign = frame("Bern, Bahnhof")
        for (use in SignUse.entries) {
            assertNull(liveSignReading(sign, use, live = false, still = true, readingVehicles = false, now = 2_000L))
            assertNull(liveSignReading(sign, use, live = true, still = true, readingVehicles = false, now = 2_000L))
        }
    }

    @Test
    fun vehicleTextNeverReachesTheGeneralScan() {
        assertNull(
            liveSignReading(
                frame("10 Saali"),
                SignUse.GENERAL,
                live = true,
                still = false,
                readingVehicles = true,
                now = 2_000L,
            ),
        )
    }

    @Test
    fun staleFutureBlankOrMissingReadingsAreDropped() {
        val stale = 9_001L
        assertNull(liveSignReading(frame("Bern"), SignUse.GENERAL, true, false, false, now = stale))
        assertNull(liveSignReading(frame("Bern", at = 5_000L), SignUse.GENERAL, true, false, false, now = 2_000L))
        assertNull(liveSignReading(frame(" · "), SignUse.GENERAL, true, false, false, now = 2_000L))
        assertNull(liveSignReading(null, SignUse.GENERAL, true, false, false, now = 2_000L))
        assertNull(liveSignReading(frame("Bern"), null, true, false, false, now = 2_000L))
    }

    @Test
    fun confirmationCallsOnlyTheMatchingCallbackWhileLive() {
        val station = mutableListOf<String>()
        val general = mutableListOf<String>()
        assertTrue(confirmSign(SignReview("Gleis 3", SignUse.STATION), true, { station += it }, { general += it }))
        assertTrue(confirmSign(SignReview("Bern", SignUse.GENERAL), true, { station += it }, { general += it }))
        assertEquals(listOf("Gleis 3"), station)
        assertEquals(listOf("Bern"), general)
    }

    @Test
    fun confirmationIsDroppedWhenNoLongerLiveOrUnwired() {
        val calls = mutableListOf<String>()
        assertFalse(confirmSign(SignReview("Bern", SignUse.GENERAL), false, { calls += it }, { calls += it }))
        assertFalse(confirmSign(SignReview("Bern", SignUse.GENERAL), true, { calls += it }, null))
        assertFalse(confirmSign(SignReview("Gleis 3", SignUse.STATION), true, null, { calls += it }))
        assertTrue(calls.isEmpty())
    }
}
