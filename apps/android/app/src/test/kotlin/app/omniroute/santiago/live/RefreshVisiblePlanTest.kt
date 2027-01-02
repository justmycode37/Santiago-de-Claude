package app.omniroute.santiago.live

import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.TimelineWire
import app.omniroute.santiago.map.runExplorerTripPolling
import java.io.IOException
import kante.v1.Position
import kante.v1.PositionState
import kante.v1.Trip
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class RefreshVisiblePlanTest {
    @get:org.junit.Rule val rules = SharedRules.use()

    @Test
    fun visiblePlanSkipsOfflineMinuteAndBacksOffOnFailures() = runTest {
        val online = MutableStateFlow(false)
        val calls = mutableListOf<Boolean>()
        var succeed = true

        val job = launch {
            val next = { ok: Boolean ->
                TimelineWire.ask(TimelineWire.Ask(now = 100.0, start = 0.0, failed = !ok))?.delayMs()
            }
            runVisiblePlanRefresh(online, next) { force ->
                calls += force
                succeed
            }
        }

        // 1 simulated minute offline: 0 refreshes (was 2 cycles / up to 32 GetTrip RPCs per min).
        advanceTimeBy(60_000L)
        runCurrent()
        assertEquals(0, calls.size)

        // Reconnect triggers an immediate forced refresh, then 30 s rhythm while healthy.
        online.value = true
        runCurrent()
        assertEquals(listOf(true), calls)
        advanceTimeBy(60_000L)
        runCurrent()
        assertEquals(listOf(true, false, false), calls)

        // The next scheduled poll fails. Subsequent attempts use the shared one-minute interval.
        succeed = false
        calls.clear()
        advanceTimeBy(89_999L)
        runCurrent()
        assertEquals(1, calls.size)
        advanceTimeBy(1)
        runCurrent()
        assertEquals(2, calls.size)
        job.cancel()
    }

    @Test
    fun explorerTripPollingStopsOfflineOnEndedTripsAndBacksOffOnErrors() = runTest {
        val online = MutableStateFlow(false)
        var calls = 0
        var fail = false
        val runningTrip =
            Trip.newBuilder()
                .setTripId("T1")
                .setServiceDate("2026-12-22")
                .setPosition(Position.newBuilder().setState(PositionState.POSITION_STATE_BETWEEN))
                .build()
        val endedTrip =
            Trip.newBuilder()
                .setTripId("T1")
                .setServiceDate("2026-12-22")
                .setPosition(Position.newBuilder().setState(PositionState.POSITION_STATE_ENDED))
                .build()
        var current = runningTrip

        val job = launch {
            runExplorerTripPolling(
                online = online,
                initialAgeMs = { null },
                initiallyFailed = { false },
                randomUnit = { 0.5 },
                fetch = {
                    calls++
                    if (fail) throw IOException("offline")
                    current
                },
                onAnswer = {},
                onFailed = {},
                isEnded = { it.position.state == PositionState.POSITION_STATE_ENDED },
            )
        }

        // 1 minute offline: 0 polls (was 2/min).
        advanceTimeBy(60_000L)
        runCurrent()
        assertEquals(0, calls)

        // Online with errors backs off 30 s -> 60 s -> 120 s.
        fail = true
        online.value = true
        runCurrent()
        assertEquals(1, calls)
        advanceTimeBy(90_001L)
        runCurrent()
        // t=0 (wait 30s), t=30s (wait 60s), t=90s (wait 120s) -> 3 calls over 90 s (vs 4).
        assertEquals(3, calls)

        // Once the trip ends, polling stops completely for the entire next minute.
        fail = false
        current = endedTrip
        advanceTimeBy(120_000L)
        runCurrent()
        val afterEnded = calls
        advanceTimeBy(180_000L)
        runCurrent()
        assertEquals(afterEnded, calls)
        job.cancel()
    }

    @Test
    fun explorerTripPollingStopsCollectingOnlineFlowWhenTripEnds() = runTest {
        val online = MutableStateFlow(true)
        var calls = 0
        var failedCalls = 0
        val endedTrip =
            Trip.newBuilder()
                .setTripId("T1")
                .setServiceDate("2026-12-22")
                .setPosition(Position.newBuilder().setState(PositionState.POSITION_STATE_ENDED))
                .build()

        val job = launch {
            runExplorerTripPolling(
                online = online,
                initialAgeMs = { null },
                initiallyFailed = { false },
                randomUnit = { 0.5 },
                fetch = {
                    calls++
                    endedTrip
                },
                onAnswer = {},
                onFailed = { failedCalls++ },
                isEnded = { it.position.state == PositionState.POSITION_STATE_ENDED },
            )
        }

        runCurrent()
        assertEquals(1, calls)
        assertTrue("Expected polling to complete once trip ends", job.isCompleted)
        assertEquals("Expected online flow subscription to be released", 0, online.subscriptionCount.value)

        // Later tunnel drop and reconnect must neither mark the ended trip failed nor re-fetch it.
        online.value = false
        runCurrent()
        assertEquals(0, failedCalls)

        online.value = true
        runCurrent()
        assertEquals(1, calls)
    }
}
