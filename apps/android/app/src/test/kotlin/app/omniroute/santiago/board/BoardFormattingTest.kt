package app.omniroute.santiago.board

import kante.v1.Basis
import kante.v1.Line
import kante.v1.LiveInfo
import kante.v1.LiveState
import kante.v1.Mode
import kante.v1.Position
import kante.v1.PositionState
import kante.v1.Quay
import kante.v1.QuayAccess
import kante.v1.QuayNoun
import kante.v1.StopCall
import kante.v1.Trip
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class BoardFormattingTest {
    @get:org.junit.Rule val rules = app.omniroute.santiago.kante.SharedRules.use()

    @Test
    fun platformKeyNormalizesSwissLabels() {
        for (label in listOf("Platform 7", "Track 7", "Binario 7A-D", "Voie 7 secteur B")) {
            assertEquals("7", platformKey(label))
            assertEquals("7", app.omniroute.santiago.stations.StationRouter.platformKey(label))
            assertFalse(isPlatformChanged(label, "7C"))
        }
        assertEquals("STEG", platformKey("Steg"))
        assertEquals("QUAI", platformKey("Quai"))
        assertEquals("7", platformKey("7A-D"))
        assertEquals("H", platformKey("Kante H"))
        assertEquals("12", platformKey("Gleis 12"))
        assertEquals("3", platformKey("Voie 3"))
        assertEquals("K1", platformKey("K1"))
        assertEquals("", platformKey("–"))
        assertEquals("", platformKey(null))
    }

    @Test
    fun platformChangedIgnoresSectorOnlyChanges() {
        assertFalse(isPlatformChanged("12 A-C", "12 D-F"))
        assertFalse(isPlatformChanged("7", "7"))
        assertFalse(isPlatformChanged("7", null))
        assertTrue(isPlatformChanged("12", "7"))
        assertTrue(isPlatformChanged("B", "A"))
        assertTrue(isPlatformChanged("41", "41/42"))
        assertEquals("B–C", app.omniroute.santiago.kante.StationIdentity.sectors("Voie 7A", "BC"))
    }

    @Test
    fun naturalPlatformSortOrdersNumbersBeforeLetters() {
        val quays = listOf("10", "B", "2", "1", "A", "12", "H", "2CD").map { Quay.newBuilder().setLabel(it).build() }
        val sorted = buildPlatformFilterOptions(quays, emptyList()).map { it.key }
        assertEquals(listOf("1", "2", "10", "12", "A", "B", "H"), sorted)
    }

    @Test
    fun uicOfExtractsSwissStationNumbers() {
        assertEquals("8507000", uicOf("st:Parentch:1:sloid:7000"))
        assertEquals("8507000", uicOf("st:ch:1:sloid:7000"))
        assertEquals("8503000", uicOf("8503000"))
        assertEquals("8507000", uicOf("unknown", "ch:1:sloid:7000:0:12"))
        assertEquals("8507000", uicOf("unknown", null, "8507000:0:12"))
        assertNull(uicOf("st:de:12345"))
    }

    @Test
    fun formatLineLabelMatchesSwissConventions() {
        val s7 = Line.newBuilder().setCategory("S").setName("S7").setMode(Mode.MODE_RAIL).build()
        assertEquals("S7", formatLineLabel(s7))

        val ic61 = Line.newBuilder().setCategory("IC").setName("IC61").setMode(Mode.MODE_RAIL).build()
        assertEquals("IC 61", formatLineLabel(ic61))

        val icNumberFallback = Line.newBuilder().setCategory("IC").setName("IC").setMode(Mode.MODE_RAIL).build()
        assertEquals("IC 1083", formatLineLabel(icNumberFallback, "1083"))

        val bus = Line.newBuilder().setCategory("B").setName("000063").setMode(Mode.MODE_BUS).build()
        assertEquals("63", formatLineLabel(bus))

        val tram = Line.newBuilder().setCategory("T").setName("9").setMode(Mode.MODE_TRAM).build()
        assertEquals("9", formatLineLabel(tram))
    }

    @Test
    fun liveDelayCountsDisplayedMinutesOnlyWhenBothTimesAreKnown() {
        val start = (7 * 60 + 12) * 60L // 08:12 in Zurich
        assertEquals(2, liveDelayMinutes(start + 50, start + 130, live = true))
        assertEquals(-2, liveDelayMinutes(start + 130, start + 50, live = true))
        assertEquals(0, liveDelayMinutes(start, start + 59, live = true))
        assertEquals(1, liveDelayMinutes(start + 59, start + 60, live = true))
        assertEquals(0, liveDelayMinutes(start, start + 120, live = false))
        assertEquals(0, liveDelayMinutes(null, start, live = true))
        assertEquals(0, liveDelayMinutes(start, null, live = true))
    }

    @Test
    fun countdownFormattingCoversNowMinutesHoursAndPassed() {
        assertEquals(CountdownDisplay.Now, computeCountdown(1020L, 1000L))
        assertEquals(CountdownDisplay.Now, computeCountdown(980L, 1000L))
        assertEquals(CountdownDisplay.Passed, computeCountdown(950L, 1000L))
        assertEquals(CountdownDisplay.Minutes(5), computeCountdown(1310L, 1000L))
        assertEquals(CountdownDisplay.HoursMinutes(1, 15), computeCountdown(5500L, 1000L))
    }

    @Test
    fun swissTimeFormatsInZurichTimezone() {
        // 2026-12-16T12:00:00Z is 13:00 in Europe/Zurich (CET = UTC+1)
        assertEquals("13:00", formatSwissTime(1797422400L))
    }

    @Test
    fun advancePositionMovesBetweenStopsAndStepsPastDeparture() {
        val calls =
            listOf(
                StopCall.newBuilder().setSeq(1).setDep(1000).build(),
                StopCall.newBuilder().setSeq(2).setArr(1200).setDep(1260).build(),
                StopCall.newBuilder().setSeq(3).setArr(1500).build(),
            )
        val between =
            Position.newBuilder()
                .setState(PositionState.POSITION_STATE_BETWEEN)
                .setSeq(1)
                .setNextSeq(2)
                .setDep(1000)
                .setArr(1200)
                .setFrac(0.25f)
                .setT(1050)
                .setBasis(Basis.BASIS_OBSERVED_STOP)
                .build()

        val advanced = advancePosition(between, calls, nowSec = 1100L)
        assertNotNull(advanced)
        assertEquals(PositionState.POSITION_STATE_BETWEEN, advanced!!.state)
        assertEquals(0.5f, advanced.frac, 0.01f)

        val atStop =
            Position.newBuilder()
                .setState(PositionState.POSITION_STATE_AT)
                .setSeq(2)
                .setDep(1260)
                .setBasis(Basis.BASIS_FORECAST)
                .build()
        val stepped = advancePosition(atStop, calls, nowSec = 1380L)
        assertNotNull(stepped)
        assertEquals(PositionState.POSITION_STATE_BETWEEN, stepped!!.state)
        assertEquals(3, stepped.nextSeq)
        assertTrue(stepped.stepped)
        assertEquals(0.5f, stepped.frac, 0.01f)
    }

    @Test
    fun buildOnboardRefUsesLiveNextStopAndSkipsSkippedStops() {
        val trip =
            Trip.newBuilder()
                .setTripId("trip-1")
                .setServiceDate("2026-12-16")
                .addCalls(
                    StopCall.newBuilder()
                        .setSeq(1)
                        .setDep(1000)
                        .setQuay(Quay.newBuilder().setStationName("Bern"))
                        .build(),
                )
                .addCalls(
                    StopCall.newBuilder()
                        .setSeq(2)
                        .setArr(1200)
                        .setDep(1220)
                        .setSkipped(true)
                        .setQuay(Quay.newBuilder().setStationName("Olten"))
                        .build(),
                )
                .addCalls(
                    StopCall.newBuilder()
                        .setSeq(3)
                        .setArr(1500)
                        .setQuay(Quay.newBuilder().setStationName("Zürich HB"))
                        .build(),
                )
                .setPosition(
                    Position.newBuilder()
                        .setState(PositionState.POSITION_STATE_BETWEEN)
                        .setSeq(1)
                        .setNextSeq(3)
                        .setDep(1000)
                        .setArr(1500)
                        .setFrac(0.4f)
                        .setT(1200)
                        .build(),
                )
                .build()

        val pos = advancePosition(trip.position, trip.callsList, 1250L)
        val onboard = buildOnboardRef(trip, pos, 1250L)
        assertEquals("trip-1", onboard.tripId)
        assertEquals("2026-12-16", onboard.serviceDate)
        assertTrue(onboard.hasNextSeq())
        assertEquals(3, onboard.nextSeq)
    }

    @Test
    fun tripStatusSummaryCapturesCancelledLiveAndFlags() {
        val trip =
            Trip.newBuilder()
                .setTripId("t2")
                .setServiceDate("2026-12-16")
                .setCancelled(false)
                .setLive(LiveState.LIVE_STATE_OBSERVED)
                .setLiveInfo(
                    LiveInfo.newBuilder()
                        .setState(LiveState.LIVE_STATE_OBSERVED)
                        .setInaccurate(true)
                        .setCongestion(true)
                        .build(),
                )
                .addCalls(
                    StopCall.newBuilder()
                        .setSeq(1)
                        .setDep(1000)
                        .setQuay(Quay.newBuilder().setStationName("Bern"))
                        .build(),
                )
                .addCalls(
                    StopCall.newBuilder()
                        .setSeq(2)
                        .setArr(1400)
                        .setQuay(Quay.newBuilder().setStationName("Thun"))
                        .build(),
                )
                .setPosition(
                    Position.newBuilder()
                        .setState(PositionState.POSITION_STATE_BETWEEN)
                        .setSeq(1)
                        .setNextSeq(2)
                        .setT(1100)
                        .setFrac(0.25f)
                        .setBasis(Basis.BASIS_OBSERVED_STOP)
                        .build(),
                )
                .build()

        val pos = advancePosition(trip.position, trip.callsList, 1150L)
        val summary = computeTripStatusSummary(trip, pos, 1150L)
        assertEquals(TripStatusKind.BETWEEN_STOPS, summary.kind)
        assertEquals("Thun", summary.primaryStopName)
        assertTrue(summary.isLive)
        assertTrue(summary.inaccurate)
        assertTrue(summary.congestion)
        assertEquals("Step-free boarding", quayAccessKey(QuayAccess.QUAY_ACCESS_AUTONOMOUS))
        assertEquals("Pier", quayNounKey(QuayNoun.QUAY_NOUN_PIER))
    }
}
