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

    @Test fun offlineIssuesZeroRequestsAndReconnectsImmediately() = runTest {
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
                    flow { emit(snap1); delay(60_000L) }
                },
                poll = { pollCalls++; snap1 },
                onSnapshot = { published += it },
                onError = { lastError = it },
                randomUnit = { 0.5 },
            )
        }

        // 1 simulated minute offline: 0 RPCs (was 5 failed RPCs/min).
        advanceTimeBy(60_000L); runCurrent()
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

    @Test fun emptyStreamDropAndServerOutageBackOffExponentially() = runTest {
        val online = MutableStateFlow(true)
        var emptyDrops = 0
        val emptyJob = launch {
            runVehicleFeedLoop(
                online = online,
                stream = { emptyDrops++; emptyFlow() },
                poll = { snap1 },
                onSnapshot = {},
                onError = {},
                randomUnit = { 0.5 },
            )
        }
        // Minute 1: attempts at 0, 4s, 12s, 28s, 60s -> 4 calls before 60 s (was 40/min at 1.5 s).
        advanceTimeBy(59_999L); runCurrent()
        assertEquals(4, emptyDrops)
        // Minute 2 (60s..120s): 1 call at 60s, next at 120s (steady-state 1/min).
        advanceTimeBy(59_999L); runCurrent()
        assertEquals(5, emptyDrops)
        emptyJob.cancel()

        var outageCalls = 0
        val outageJob = launch {
            runVehicleFeedLoop(
                online = online,
                stream = { outageCalls++; flow { throw IOException("down") } },
                poll = { throw IOException("down") },
                onSnapshot = {},
                onError = {},
                randomUnit = { 0.5 },
            )
        }
        advanceTimeBy(59_999L); runCurrent()
        assertEquals(4, outageCalls)
        advanceTimeBy(59_999L); runCurrent()
        assertEquals(5, outageCalls)
        outageJob.cancel()
    }

    @Test fun refusedStreamPoolKeepsFifteenSecondPollingFreshness() = runTest {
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
                randomUnit = { 0.5 },
            )
        }
        advanceTimeBy(59_000L); runCurrent()
        assertEquals(1, streamCalls)
        assertEquals(4, pollCalls)
        assertEquals(4, published.size)
        job.cancel()
    }

    @Test fun duplicateSnapshotsAreNotRepublished() = runTest {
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
                randomUnit = { 0.5 },
            )
        }
        advanceTimeBy(45_000L); runCurrent()
        assertEquals(listOf(snap1, snap2), published)
        job.cancel()
    }
}
