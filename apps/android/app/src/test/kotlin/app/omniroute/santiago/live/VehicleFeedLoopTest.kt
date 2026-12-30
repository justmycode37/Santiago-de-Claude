package app.omniroute.santiago.live

import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.SharedRules
import java.io.IOException
import kante.v1.VehiclesResponse
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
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
    @get:org.junit.Rule val rules = SharedRules.use()
    private val snap1 = VehiclesResponse.newBuilder().setT(100).build()
    private val snap2 = VehiclesResponse.newBuilder().setT(115).build()

    @Test
    fun aMissingBridgeServesOnlyCachedSnapshotsAndRecoversWithoutANetworkChange() = runTest {
        val real = Rules.forTests
        val snapshots = mutableListOf<VehiclesResponse>()
        Rules.forTests = { null }
        val job = launch {
            runLocalVehicleLoop(
                online = MutableStateFlow(true),
                publicView = true,
                cached = { snap1 },
                poll = { snap2 },
                onSnapshot = { snapshots += it },
                onError = {},
            )
        }
        runCurrent()
        assertEquals(listOf(snap1), snapshots)
        Rules.forTests = real
        advanceTimeBy(15_001)
        assertEquals(listOf(snap1, snap2), snapshots)
        job.cancel()
    }

    @Test
    fun privateViewsNeverLoadFilesAndDoNotRepublishIdenticalAnswers() = runTest {
        val snapshots = mutableListOf<VehiclesResponse>()
        var reads = 0
        val job = launch {
            runLocalVehicleLoop(
                online = MutableStateFlow(true),
                publicView = false,
                cached = {
                    reads++
                    snap1
                },
                poll = { error("private viewport") },
                onSnapshot = { snapshots += it },
                onError = {},
            )
        }
        advanceTimeBy(30_001)
        assertTrue(reads >= 2)
        assertEquals(listOf(snap1), snapshots)
        job.cancel()
    }

    @Test
    fun offlineCancelsPendingSnapshotsAndReconnectsImmediately() = runTest {
        val online = MutableStateFlow(false)
        val snapshots = mutableListOf<VehiclesResponse>()
        var reads = 0
        var cancelled = false
        val job = launch {
            runLocalVehicleLoop(
                online = online,
                publicView = true,
                cached = { error("expected public local snapshot") },
                poll = {
                    if (++reads == 1) {
                        try {
                            delay(50_000)
                        } finally {
                            cancelled = true
                        }
                        snap1
                    } else snap2
                },
                onSnapshot = { snapshots += it },
                onError = {},
            )
        }
        advanceTimeBy(60_000)
        assertEquals(0, reads)
        online.value = true
        runCurrent()
        assertEquals(1, reads)
        online.value = false
        advanceTimeBy(60_000)
        assertTrue(cancelled)
        assertTrue(snapshots.isEmpty())
        online.value = true
        runCurrent()
        assertEquals(listOf(snap2), snapshots)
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
                publicView = true,
                cached = { error("expected public local snapshot") },
                poll = {
                    polls++
                    if (fail) throw IOException("no live data")
                    VehiclesResponse.newBuilder().setT(100 + polls).build()
                },
                onSnapshot = { snapshots += it },
                onError = { errors += it },
            )
        }

        // Initial failures retry fast (0 s, 2 s) instead of waiting 15 s.
        runCurrent()
        assertEquals(1, polls)
        assertTrue(errors.last())
        assertTrue(snapshots.isEmpty())

        fail = false
        advanceTimeBy(2_500L)
        runCurrent()
        assertEquals(2, polls)
        assertFalse(errors.last())
        assertEquals(1, snapshots.size)

        // Subsequent failure sets error without wiping the previously published snapshot.
        fail = true
        advanceTimeBy(2_500L)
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
