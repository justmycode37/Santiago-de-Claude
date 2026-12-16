package app.omniroute.santiago.terrain

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.withContext
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.io.File

class BuildingSourceTest {
    private val root = """{"root":{"children":[{"content":{"uri":"r/sb3_0/tileset.json"}}]}}"""
    private val ts = """{"root":{"boundingVolume":{"region":[0.1124855278350822,0.7996693598163742,0.1688218613180878,0.8342953819889662]}}}"""
    private val lon = 8.5263
    private val lat = 47.3975
    private val fixtureUrl = BUILDINGS_BASE + "r/sb3_0/11/1320/1630.b3dm"

    private fun fixture(): ByteArray? {
        var dir: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (dir != null) {
            val f = File(dir, "tools/fixtures/swissbuildings3d-sb3_0-11-1320-1630.b3dm")
            if (f.isFile) return f.readBytes()
            dir = dir.parentFile
        }
        return null
    }

    /** A source whose tilesets answer at once and whose cells answer with [cell]. */
    private fun source(
        scope: CoroutineScope, clock: () -> Long, lowMemory: () -> Boolean = { false }, onPressure: () -> Unit = {},
        cell: suspend (String) -> Fetched,
    ) = BuildingSource(scope, { url, _ ->
        when {
            url.endsWith("v1/tileset.json") -> Fetched.Bytes(root.toByteArray())
            url.endsWith("sb3_0/tileset.json") -> Fetched.Bytes(ts.toByteArray())
            else -> cell(url)
        }
    }, WorldFrame(lat, lon), lowMemory, {}, clock, { _, _ -> }, onPressure = onPressure)

    private fun unconfined() = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)

    @Test fun fitTakesNearestFirstAndStopsAtTheFirstThatDoesNotFit() {
        val f = { c: LongArray, t: LongArray -> BuildingSource.fit(c, t, 100, 1_000) }
        assertEquals(5, f(longArrayOf(30, 30, 30, 5, 5), longArrayOf(1, 1, 1, 1, 1))) // fits exactly
        assertEquals(3, f(longArrayOf(30, 30, 30, 11, 5), longArrayOf(1, 1, 1, 1, 1))) // not the small ones behind the gap
        assertEquals(1, f(longArrayOf(500, 1), longArrayOf(1, 1))) // the nearest always
        assertEquals(2, f(longArrayOf(1, 1, 1), longArrayOf(400, 400, 400))) // triangles too
        assertEquals(0, f(LongArray(0), LongArray(0)))
    }

    @Test fun costReservesTheGroundedVertices() {
        assertEquals(1000L + 10 * 3 * BuildingMesh.STRIDE * 4L, BuildingSource.cost(1000, 10, null))
        assertEquals(1000L + 10_000 * 4L, BuildingSource.cost(1000, 10, 10_000))
    }

    @Test fun unreadableCellsAreNotFetchedAgain() {
        val scope = unconfined()
        var now = 0L
        val asked = HashMap<String, Int>()
        val src = source(scope, { now }) { url -> asked[url] = (asked[url] ?: 0) + 1; Fetched.Bytes(ByteArray(64) { 7 }) }
        repeat(10) { src.want(lon, lat, 300.0); now += 10 * BuildingRules.RETRY_MS }
        src.retryFailed()
        repeat(3) { src.want(lon, lat, 300.0); now += 10 * BuildingRules.RETRY_MS }
        assertTrue(asked.isNotEmpty())
        assertTrue(asked.toString(), asked.values.all { it == 1 })
        assertEquals(0, src.status()[0])
        scope.cancel()
    }

    @Test fun tooLargeCellsAreSkippedForTheVisit() {
        val scope = unconfined()
        var now = 0L
        val asked = HashMap<String, Int>()
        val src = source(scope, { now }) { url -> asked[url] = (asked[url] ?: 0) + 1; throw java.io.IOException("Buildings file too large") }
        repeat(6) { src.want(lon, lat, 300.0); now += 10 * BuildingRules.RETRY_MS }
        src.retryFailed()
        src.want(lon, lat, 300.0)
        assertTrue(asked.isNotEmpty())
        assertTrue(asked.values.all { it == 1 })
        scope.cancel()
    }

    @Test fun failedFetchesBackOffAndGiveUpUntilAskedAgain() {
        val scope = unconfined()
        var now = 0L
        var asks = 0
        val src = source(scope, { now }) { url -> if (url == fixtureUrl) asks++; throw java.io.IOException("offline") }
        src.want(lon, lat, 200.0) // tilesets
        src.want(lon, lat, 200.0)
        assertEquals(1, asks)
        now += BuildingRules.RETRY_MS + 1
        src.want(lon, lat, 200.0)
        assertEquals(2, asks)
        now += BuildingRules.RETRY_MS + 1 // the second wait is twice as long
        src.want(lon, lat, 200.0)
        assertEquals(2, asks)
        repeat(20) { now += 10 * BuildingRules.RETRY_MS; src.want(lon, lat, 200.0) }
        assertEquals(BuildingSource.MAX_ATTEMPTS, asks)
        src.retryFailed()
        src.want(lon, lat, 200.0)
        assertEquals(BuildingSource.MAX_ATTEMPTS + 1, asks)
        scope.cancel()
    }

    /** Fetches that wait until the test answers them, counting how many run at once. */
    private class Pending {
        val waiting = ArrayList<CompletableDeferred<Fetched>>()
        var running = 0
        var most = 0
        var cancelled = 0
        suspend fun fetch(): Fetched {
            val d = CompletableDeferred<Fetched>()
            waiting.add(d)
            running++; most = maxOf(most, running)
            try { return d.await() } catch (e: CancellationException) { cancelled++; throw e } finally { running--; waiting.remove(d) }
        }
        fun answerAll(with: Fetched = Fetched.Absent) { while (waiting.isNotEmpty()) waiting.first().complete(with) }
    }

    @Test fun downloadsInFlightAreBounded() {
        for (low in listOf(false, true)) {
            val scope = unconfined()
            val p = Pending()
            val src = source(scope, { 0L }, { low }) { p.fetch() }
            src.want(lon, lat, 600.0)
            src.want(lon, lat, 600.0)
            assertTrue(src.status()[1] > 3)
            p.answerAll()
            assertEquals(if (low) 1 else BuildingSource.IN_FLIGHT, p.most)
            scope.cancel()
        }
    }

    @Test fun saverWantsAtMostTwelveCells() {
        val scope = unconfined()
        val p = Pending()
        val src = source(scope, { 0L }) { p.fetch() }
        src.want(lon, lat, 1000.0, saver = true)
        src.want(lon, lat, 1000.0, saver = true)
        assertEquals(BuildingSource.SAVER_CELLS, src.status()[1])
        scope.cancel()
    }

    @Test fun cellsNoLongerWantedAreCancelledAndIdleStopsAll() {
        val scope = unconfined()
        val p = Pending()
        val src = source(scope, { 0L }) { p.fetch() }
        src.want(lon, lat, 300.0)
        src.want(lon, lat, 300.0)
        val first = src.status()[1]
        assertTrue(first > 0)
        src.want(lon + 0.1, lat, 300.0) // far away: the old ones go
        assertTrue(p.cancelled > 0)
        src.idle()
        assertEquals(0, src.status()[1])
        assertEquals(0, p.running)
        src.want(lon, lat, 300.0) // shown again: loads again
        assertEquals(first, src.status()[1])
        scope.cancel()
    }

    @Test fun aCellCancelledWhileFetchingNeverEntersTheCache() {
        val bytes = fixture(); assumeTrue(bytes != null)
        val scope = unconfined()
        val late = CompletableDeferred<Fetched>()
        // A fetch that does not stop when cancelled, as a network call already answering may not.
        val src = source(scope, { 0L }) { url -> if (url == fixtureUrl) withContext(NonCancellable) { late.await() } else Fetched.Absent }
        src.want(lon, lat, 200.0)
        src.want(lon, lat, 200.0)
        assertTrue(src.status()[1] > 0)
        src.want(lon + 0.1, lat, 200.0)
        late.complete(Fetched.Bytes(bytes!!)) // too late: its job is gone
        assertEquals(0, src.status()[0])
        assertEquals(0, src.want(lon + 0.1, lat, 200.0).size)
        scope.cancel()
    }

    @Test fun groundingIsGatedAndVersionsOnlyRise() {
        val bytes = fixture(); assumeTrue(bytes != null)
        val scope = unconfined()
        var now = 0L
        var fetches = 0
        val src = source(scope, { now }) { url -> if (url == fixtureUrl) { fetches++; Fetched.Bytes(bytes!!) } else Fetched.Absent }
        src.want(lon, lat, 200.0)
        src.want(lon, lat, 200.0)
        val d = src.want(lon, lat, 200.0).single()
        src.ground(d, 1) { _, _ -> 400.0 }
        val v1 = d.version
        assertTrue(v1 > 0 && d.vertices != null)
        src.ground(d, 2) { _, _ -> 400.0 } // too soon
        assertEquals(1, d.demVersion)
        now += BuildingSource.REGROUND_MS + 1
        src.ground(d, 2) { _, _ -> 400.0 } // the same land: no new upload
        assertEquals(2, d.demVersion)
        assertEquals(v1, d.version)
        src.ground(d, 2) { _, _ -> 500.0 } // the same land version: not again
        assertEquals(v1, d.version)
        now += BuildingSource.REGROUND_MS + 1
        src.ground(d, 3) { _, _ -> 410.0 }
        val v2 = d.version
        assertTrue(v2 > v1)
        // Let go, decoded again: its versions go on rising (the GPU copy is kept by cell).
        src.want(lon + 0.1, lat, 200.0)
        src.trim()
        assertEquals(0, src.status()[0])
        src.want(lon, lat, 200.0)
        val again = src.want(lon, lat, 200.0).single()
        assertEquals(2, fetches)
        src.ground(again, 3) { _, _ -> 410.0 }
        assertTrue(again.version > v2)
        // A cell the source let go is not grounded.
        src.want(lon + 0.1, lat, 200.0); src.trim()
        now += BuildingSource.REGROUND_MS + 1
        val before = again.version
        src.ground(again, 4) { _, _ -> 420.0 }
        assertEquals(before, again.version)
        scope.cancel()
    }

    @Test fun aCrowdedSceneSettlesInsteadOfLoadingForever() {
        val bytes = fixture(); assumeTrue(bytes != null)
        for (low in listOf(false, true)) {
            val scope = unconfined()
            val asked = HashMap<String, Int>()
            val src = source(scope, { 0L }, { low }) { url -> asked[url] = (asked[url] ?: 0) + 1; Fetched.Bytes(bytes!!) }
            repeat(30) { src.want(lon, lat, 1500.0) }
            val settled = HashMap(asked)
            repeat(30) { src.want(lon, lat, 1500.0) }
            assertEquals(settled, asked)
            assertTrue(asked.values.all { it == 1 })
            val held = src.want(lon, lat, 1500.0)
            assertTrue(held.isNotEmpty())
            assertTrue(held.sumOf { it.cost } <= BuildingRules.heapBudget(low) || held.size == 1)
            scope.cancel()
        }
    }
}
