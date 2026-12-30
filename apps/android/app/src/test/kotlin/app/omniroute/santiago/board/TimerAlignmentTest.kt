package app.omniroute.santiago.board

import app.omniroute.santiago.journeys.journeyTickDelayMs
import kante.v1.Basis
import kante.v1.Departure
import kante.v1.Position
import kante.v1.PositionState
import kante.v1.StopCall
import kante.v1.Trip
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class TimerAlignmentTest {
    @get:org.junit.Rule val rules = app.omniroute.santiago.kante.SharedRules.use()

    private fun depRow(depSec: Long, id: String) =
        toBoardRow(
            Departure.newBuilder().setTripId(id).setServiceDate("2026-12-22").setSeq(1).setDep(depSec.toInt()).build(),
            null,
        )

    @Test
    fun boardTickerWakesOnlyOnCountdownFlipOrExpiryInsteadOfTwelvePerMinute() = runTest {
        val baseSec = 1_800_000_000L // divisible by 60
        val rows = listOf(depRow(baseSec + 180, "a"), depRow(baseSec + 300, "b"))
        var wakes = 0
        val job = launch {
            while (true) {
                val nowMs = baseSec * 1_000L + testScheduler.currentTime
                val wait =
                    nextBoardTickDelayMs(rows, BOARD_INITIAL_LIMIT, baseSec * 1_000L, nowMs, nowMs / 1_000L) ?: break
                delay(wait)
                wakes++
            }
        }
        // Over 1 simulated minute (60 s): only 1 countdown rollover wake at +1 s (then sleeps 60 s -> +61 s),
        // compared to 12 wakes/min under fixed 5 s BOARD_EXPIRE_TICK_MS.
        advanceTimeBy(60_000L)
        runCurrent()
        assertEquals(1, wakes)
        job.cancel()
    }

    @Test
    fun boardTickerStopsCompletelyWhenEmptyAndAlreadyPastStale() {
        assertNull(nextBoardTickDelayMs(emptyList(), BOARD_INITIAL_LIMIT, null, 1_800_000_000_000L, 1_800_000_000L))
    }

    @Test
    fun tripTickerStopsOnEndedTripAndSleepsUntilMinuteWhenWaitingBeforeDeparture() = runTest {
        val baseSec = 1_800_000_000L
        val endedTrip =
            Trip.newBuilder()
                .setTripId("t1")
                .setServiceDate("2026-12-22")
                .setPosition(Position.newBuilder().setState(PositionState.POSITION_STATE_ENDED))
                .build()
        val endedPos =
            AdvancedPosition(PositionState.POSITION_STATE_ENDED, 2, null, 1f, Basis.BASIS_FORECAST, null, null)
        assertNull(nextTripTickDelayMs(endedTrip, endedPos, baseSec * 1_000L, baseSec * 1_000L, baseSec))

        val futureTrip =
            Trip.newBuilder()
                .setTripId("t2")
                .setServiceDate("2026-12-22")
                .addCalls(StopCall.newBuilder().setSeq(1).setDep((baseSec + 600).toInt()))
                .build()
        val beforePos =
            AdvancedPosition(
                PositionState.POSITION_STATE_BEFORE_START,
                1,
                null,
                0f,
                Basis.BASIS_TIMETABLE,
                baseSec + 600,
                null,
            )
        var wakes = 0
        val job = launch {
            while (true) {
                val nowMs = baseSec * 1_000L + testScheduler.currentTime
                val wait = nextTripTickDelayMs(futureTrip, beforePos, baseSec * 1_000L, nowMs, nowMs / 1_000L) ?: break
                delay(wait)
                wakes++
            }
        }
        // Over 1 simulated minute before departure: 1 wake (vs 12 wakes/min at 5 s).
        advanceTimeBy(60_000L)
        runCurrent()
        assertEquals(1, wakes)
        job.cancel()

        // Active vehicle between stops keeps the exact 5 s progress cadence.
        val movingPos =
            AdvancedPosition(
                PositionState.POSITION_STATE_BETWEEN,
                1,
                2,
                0.4f,
                Basis.BASIS_FORECAST,
                baseSec,
                baseSec + 300,
            )
        assertEquals(
            TRIP_TICK_MS,
            nextTripTickDelayMs(futureTrip, movingPos, baseSec * 1_000L, baseSec * 1_000L, baseSec),
        )
    }

    @Test
    fun tripTickerSeesTheVehicleLeaveRightAfterItsDeparture() {
        val baseSec = 1_800_000_000L // on the minute
        val leave = baseSec + 10
        val trip =
            Trip.newBuilder()
                .setTripId("t3")
                .setServiceDate("2026-12-22")
                .setPosition(Position.newBuilder().setState(PositionState.POSITION_STATE_AT).setSeq(1))
                .addCalls(StopCall.newBuilder().setSeq(1).setDep(leave.toInt()))
                .addCalls(StopCall.newBuilder().setSeq(2).setArr((leave + 300).toInt()))
                .build()
        var nowMs = baseSec * 1_000L + 400L
        var wakes = 0
        while (true) {
            val sec = nowMs / 1_000L
            val pos = advancePosition(trip.position, trip.callsList, sec)!!
            if (pos.state == PositionState.POSITION_STATE_BETWEEN) break
            nowMs += nextTripTickDelayMs(trip, pos, baseSec * 1_000L, nowMs, sec)!!
            assertTrue("$wakes wakes", ++wakes < 5)
        }
        // As with the 5 s tick: on its way a moment after the departure, not at the next minute.
        assertTrue("shown leaving ${nowMs - leave * 1_000L} ms late", nowMs <= (leave + 2) * 1_000L)
    }

    @Test
    fun journeyNowTicksEveryQuarterOfAMinuteAndOnTheMinute() = runTest {
        val startMs = 1_800_000_017_000L // :17 past the minute
        var wakes = 0
        val job = launch {
            while (true) {
                val nowMs = startMs + testScheduler.currentTime
                delay(journeyTickDelayMs(nowMs))
                wakes++
            }
        }
        // First at :30, then :45 and right after the minute.
        advanceTimeBy(13_019L)
        runCurrent()
        assertEquals(0, wakes)
        advanceTimeBy(1L)
        runCurrent()
        assertEquals(1, wakes)
        advanceTimeBy(29_999L)
        runCurrent()
        assertEquals(2, wakes)
        advanceTimeBy(1L)
        runCurrent()
        assertEquals(3, wakes)
        assertEquals(20L, (startMs + testScheduler.currentTime) % 60_000L)
        // A timer that fires a millisecond early waits just past the second it was meant for.
        assertEquals(21L, journeyTickDelayMs(1_800_000_059_999L))
        job.cancel()
    }
}
