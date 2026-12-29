package app.omniroute.santiago.live

import app.omniroute.santiago.kante.KanteException
import java.io.IOException
import kante.v1.VehiclesResponse
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.emptyFlow
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class VehicleFeedLoopTest {
    private val snap1 = VehiclesResponse.newBuilder().setT(100).build()
    private val snap2 = VehiclesResponse.newBuilder().setT(115).build()

    @Test
    fun offlineIssuesZeroRequestsAndReconnectsImmediately() = runTest {
        val online = MutableStateFlow(false)
        var streamCalls = 0
        var pollCalls = 0
        val published = mutableListOf<VehiclesResponse>()
        var lastError = false

        val job = launch {
            runVehicleFeedLoop(
                online = online,
                stream = {
                    streamCalls++
                    flow {
                        emit(snap1)
                        delay(60_000L)
                    }
                },
                poll = {
                    pollCalls++
                    snap1
                },
                onSnapshot = { published += it },
                onError = { lastError = it },
                clockMs = { testScheduler.currentTime },
                randomUnit = { 0.5 },
            )
        }

        // 1 simulated minute offline: 0 RPCs (was 5 failed RPCs/min).
        advanceTimeBy(60_000L)
        runCurrent()
        assertEquals(0, streamCalls)
        assertEquals(0, pollCalls)
        assertTrue(lastError)

        // Reconnect resumes immediately without waiting for backoff.
        online.value = true
        runCurrent()
        assertEquals(1, streamCalls)
        assertEquals(listOf(snap1), published)
        assertFalse(lastError)
        job.cancel()
    }

    @Test
    fun streamBlockedNetworkFallsBackToOneShotPollsWhileBackingOffStreams() = runTest {
        val online = MutableStateFlow(true)
        var streamCalls = 0
        var pollCalls = 0
        val deliveredAt = mutableListOf<Long>()
        var lastError = true

        val job = launch {
            runVehicleFeedLoop(
                online = online,
                stream = {
                    streamCalls++
                    flow { throw IOException("proxy killed stream") }
                },
                poll = {
                    pollCalls++
                    VehiclesResponse.newBuilder().setT(100 + pollCalls * 15).build()
                },
                onSnapshot = { deliveredAt += testScheduler.currentTime },
                onError = { lastError = it },
                clockMs = { testScheduler.currentTime },
                randomUnit = { 0.5 },
            )
        }

        // Minute 1: immediate poll at 0s, then polls at 15s, 30s, 45s while stream retries back off (0, 4, 12, 28s).
        advanceTimeBy(59_999L)
        runCurrent()
        assertEquals(4, streamCalls)
        assertEquals(4, pollCalls)
        assertEquals(listOf(0L, 15_000L, 30_000L, 45_000L), deliveredAt)
        assertFalse(lastError)

        // Minute 2: stream retries drop to 1/min (at 60s), while screen stays <= 15s fresh (polls at 60, 75, 90, 105s).
        advanceTimeBy(60_000L)
        runCurrent()
        assertEquals(5, streamCalls)
        assertEquals(8, pollCalls)
        for (i in 1 until deliveredAt.size) {
            assertTrue(
                "gap > 15 s: ${deliveredAt[i] - deliveredAt[i - 1]}",
                deliveredAt[i] - deliveredAt[i - 1] <= 15_000L,
            )
        }
        job.cancel()
    }

    @Test
    fun streamDeliveringOnceThenBreakingStillBacksOffAndKeepsScreenFresh() = runTest {
        val online = MutableStateFlow(true)
        var streamCalls = 0
        var pollCalls = 0
        var seq = 0
        val deliveredAt = mutableListOf<Long>()

        val job = launch {
            runVehicleFeedLoop(
                online = online,
                stream = {
                    streamCalls++
                    flow {
                        emit(VehiclesResponse.newBuilder().setT(++seq).build())
                        throw IOException("dropped after first snapshot")
                    }
                },
                poll = {
                    pollCalls++
                    VehiclesResponse.newBuilder().setT(++seq).build()
                },
                onSnapshot = { deliveredAt += testScheduler.currentTime },
                onError = {},
                clockMs = { testScheduler.currentTime },
                randomUnit = { 0.5 },
            )
        }

        // Minute 1: short-lived streams (< 30 s) do NOT reset backoff -> stream attempts at 0, 4, 12, 28 s (4, not 15).
        advanceTimeBy(59_999L)
        runCurrent()
        assertEquals(4, streamCalls)
        // Minute 2 (60s..120s): only 1 stream attempt (at 60s -> next at 120s); polls keep max gap <= 15 s.
        advanceTimeBy(59_999L)
        runCurrent()
        assertEquals(5, streamCalls)
        assertTrue("expected fallback polls during long stream backoff", pollCalls >= 4)
        for (i in 1 until deliveredAt.size) {
            assertTrue(
                "stale gap ${deliveredAt[i] - deliveredAt[i - 1]} ms",
                deliveredAt[i] - deliveredAt[i - 1] <= 15_000L,
            )
        }
        job.cancel()
    }

    @Test
    fun healthyStreamLivingThirtySecondsResetsBackoff() = runTest {
        val online = MutableStateFlow(true)
        var streamCalls = 0
        var seq = 0

        val job = launch {
            runVehicleFeedLoop(
                online = online,
                stream = {
                    streamCalls++
                    if (streamCalls == 1) {
                        // First stream fails quickly -> failures = 1.
                        flow { throw IOException("blip") }
                    } else {
                        // Second stream lives 35 s with regular 15 s ticks -> healthy, resets backoff to 1.5 s.
                        flow {
                            emit(VehiclesResponse.newBuilder().setT(++seq).build())
                            delay(15_000L)
                            emit(VehiclesResponse.newBuilder().setT(++seq).build())
                            delay(15_000L)
                            emit(VehiclesResponse.newBuilder().setT(++seq).build())
                            delay(5_000L)
                            emit(VehiclesResponse.newBuilder().setT(++seq).build())
                        }
                    }
                },
                poll = { throw IOException("blip") },
                onSnapshot = {},
                onError = {},
                clockMs = { testScheduler.currentTime },
                randomUnit = { 0.5 },
            )
        }

        // t=0 fail (backoff 4s) -> t=4s healthy stream ends at t=39s -> reconnects at t=40.5s (1.5s, not 8s).
        advanceTimeBy(41_000L)
        runCurrent()
        assertEquals(3, streamCalls)
        job.cancel()
    }

    @Test
    fun totalOutageAndEmptyStreamDropsAreTriedAgainWithinFifteenSeconds() = runTest {
        val online = MutableStateFlow(true)
        var outageStreams = 0
        var outagePolls = 0
        val outageJob = launch {
            runVehicleFeedLoop(
                online = online,
                stream = {
                    outageStreams++
                    flow { throw IOException("down") }
                },
                poll = {
                    outagePolls++
                    throw IOException("down")
                },
                onSnapshot = {},
                onError = {},
                clockMs = { testScheduler.currentTime },
                randomUnit = { 0.5 },
            )
        }
        // Minute 1: 6 attempts (0, 4, 12, 27, 42, 57 s); minute 2: one every 15 s.
        advanceTimeBy(59_999L)
        runCurrent()
        assertEquals(6, outageStreams)
        assertEquals(6, outagePolls)
        advanceTimeBy(59_999L)
        runCurrent()
        assertEquals(10, outageStreams)
        assertEquals(10, outagePolls)
        outageJob.cancel()

        var emptyStreams = 0
        val emptyJob = launch {
            runVehicleFeedLoop(
                online = online,
                stream = {
                    emptyStreams++
                    emptyFlow()
                },
                poll = { throw IOException("down") },
                onSnapshot = {},
                onError = {},
                clockMs = { testScheduler.currentTime },
                randomUnit = { 0.5 },
            )
        }
        advanceTimeBy(59_999L)
        runCurrent()
        assertEquals(6, emptyStreams)
        advanceTimeBy(59_999L)
        runCurrent()
        assertEquals(10, emptyStreams)
        emptyJob.cancel()
    }

    @Test
    fun refusedStreamPoolKeepsFifteenSecondPollingFreshness() = runTest {
        val online = MutableStateFlow(true)
        var streamCalls = 0
        var pollCalls = 0
        val published = mutableListOf<VehiclesResponse>()

        val job = launch {
            runVehicleFeedLoop(
                online = online,
                stream = {
                    streamCalls++
                    flow { throw KanteException(8, "pool full", streaming = true) }
                },
                poll = {
                    pollCalls++
                    VehiclesResponse.newBuilder().setT(100 + pollCalls * 15).build()
                },
                onSnapshot = { published += it },
                onError = {},
                clockMs = { testScheduler.currentTime },
                randomUnit = { 0.5 },
            )
        }
        advanceTimeBy(59_000L)
        runCurrent()
        assertEquals(1, streamCalls)
        assertEquals(4, pollCalls)
        assertEquals(4, published.size)
        job.cancel()
    }

    @Test
    fun duplicateSnapshotsAreNotRepublished() = runTest {
        val online = MutableStateFlow(true)
        val published = mutableListOf<VehiclesResponse>()

        val job = launch {
            runVehicleFeedLoop(
                online = online,
                stream = {
                    flow {
                        emit(snap1)
                        delay(15_000L)
                        emit(snap1)
                        delay(15_000L)
                        emit(snap2)
                        delay(60_000L)
                    }
                },
                poll = { snap1 },
                onSnapshot = { published += it },
                onError = {},
                clockMs = { testScheduler.currentTime },
                randomUnit = { 0.5 },
            )
        }
        advanceTimeBy(45_000L)
        runCurrent()
        assertEquals(listOf(snap1, snap2), published)
        job.cancel()
    }

    @Test
    fun silentStreamPollsEarlyThenRestartsWhenStalled() = runTest {
        val online = MutableStateFlow(true)
        var streamCalls = 0
        var pollCalls = 0
        val delivered = mutableListOf<Long>()

        val job = launch {
            runVehicleFeedLoop(
                online = online,
                stream = {
                    streamCalls++
                    if (streamCalls == 1) {
                        // Opens and never delivers anything.
                        flow { delay(120_000L) }
                    } else {
                        flow {
                            emit(snap2)
                            delay(60_000L)
                        }
                    }
                },
                poll = {
                    pollCalls++
                    snap1
                },
                onSnapshot = { delivered += testScheduler.currentTime },
                onError = {},
                clockMs = { testScheduler.currentTime },
                randomUnit = { 0.5 },
            )
        }

        // At 7 s, late-first-snapshot poll fills the map without waiting for the stall timeout.
        advanceTimeBy(7_000L)
        runCurrent()
        assertEquals(1, streamCalls)
        assertEquals(1, pollCalls)
        assertEquals(listOf(7_000L), delivered)

        // At 22 s, the silent stream is cancelled; after 4 s backoff it restarts at 26 s and delivers snap2.
        advanceTimeBy(20_000L)
        runCurrent()
        assertEquals(2, streamCalls)
        assertEquals(listOf(7_000L, 26_000L), delivered)
        job.cancel()
    }

    @Test
    fun healthyStreamGoingSilentRestartsWithinSeconds() = runTest {
        val online = MutableStateFlow(true)
        var streamCalls = 0
        var seq = 0

        val job = launch {
            runVehicleFeedLoop(
                online = online,
                stream = {
                    streamCalls++
                    if (streamCalls == 1) {
                        flow {
                            emit(VehiclesResponse.newBuilder().setT(++seq).build())
                            delay(15_000L)
                            emit(VehiclesResponse.newBuilder().setT(++seq).build())
                            delay(15_000L)
                            emit(VehiclesResponse.newBuilder().setT(++seq).build())
                            // Now goes completely silent at t=30 s.
                            delay(120_000L)
                        }
                    } else {
                        flow {
                            emit(VehiclesResponse.newBuilder().setT(++seq).build())
                            delay(60_000L)
                        }
                    }
                },
                poll = { VehiclesResponse.newBuilder().setT(++seq).build() },
                onSnapshot = {},
                onError = {},
                clockMs = { testScheduler.currentTime },
                randomUnit = { 0.5 },
            )
        }

        // Silent from t=30 s -> stalled at t=52 s -> restarts at t=53.5 s (1.5 s reconnect).
        advanceTimeBy(54_000L)
        runCurrent()
        assertEquals(2, streamCalls)
        job.cancel()
    }

    @Test
    fun localVehicleLoopKeepsLastSnapshotOnFailureAndRetriesFastWhenEmpty() = runTest {
        val online = MutableStateFlow(true)
        var polls = 0
        var fail = true
        val snapshots = mutableListOf<VehiclesResponse>()
        val errors = mutableListOf<Boolean>()

        val job = launch {
            runLocalVehicleLoop(
                online = online,
                poll = {
                    polls++
                    if (fail) throw IOException("no live data")
                    VehiclesResponse.newBuilder().setT(100 + polls).build()
                },
                onSnapshot = { snapshots += it },
                onError = { errors += it },
            )
        }

        // Initial failures retry fast (0 s, 2.5 s) instead of waiting 15 s.
        runCurrent()
        assertEquals(1, polls)
        assertTrue(errors.last())
        assertTrue(snapshots.isEmpty())

        fail = false
        advanceTimeBy(LOCAL_FAST_RETRY_MS)
        runCurrent()
        assertEquals(2, polls)
        assertFalse(errors.last())
        assertEquals(1, snapshots.size)

        // Subsequent failure sets error without wiping the previously published snapshot.
        fail = true
        advanceTimeBy(LOCAL_FAST_RETRY_MS)
        runCurrent()
        assertEquals(3, polls)
        assertTrue(errors.last())
        assertEquals(1, snapshots.size)

        // Going offline stops polling and still preserves the last snapshot.
        online.value = false
        advanceTimeBy(60_000L)
        runCurrent()
        assertEquals(3, polls)
        assertEquals(1, snapshots.size)
        job.cancel()
    }
}
