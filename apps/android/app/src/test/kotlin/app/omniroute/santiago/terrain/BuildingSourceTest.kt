package app.omniroute.santiago.terrain

import java.io.File
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.withContext
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test

class BuildingSourceTest {
    @get:org.junit.Rule val sceneRules = app.omniroute.santiago.kante.SharedRules.use()

    private val root = """{"root":{"children":[{"content":{"uri":"r/sb3_0/tileset.json"}}]}}"""
    private val ts =
        """{"root":{"boundingVolume":{"region":[0.1124855278350822,0.7996693598163742,0.1688218613180878,0.8342953819889662]}}}"""
    private val lon = 8.5263
    private val lat = 47.3975
    private val fixtureUrl = BUILDINGS_BASE + "r/sb3_0/11/1320/1630.b3dm"

    private fun fixture(): ByteArray? {
        var dir: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (dir != null) {
            val f = File(dir, "shared/fixtures/swissbuildings3d-sb3_0-11-1320-1630.b3dm")
            if (f.isFile) return f.readBytes()
            dir = dir.parentFile
        }
        return null
    }

    /** A source whose tilesets answer at once and whose cells answer with [cell]. */
    private fun source(
        scope: CoroutineScope,
        clock: () -> Long,
        lowMemory: () -> Boolean = { false },
        onPressure: () -> Unit = {},
        cell: suspend (String) -> Fetched,
    ) =
        BuildingSource(
            scope,
            { url, _ ->
                when {
                    url.endsWith("v1/tileset.json") -> Fetched.Bytes(root.toByteArray())
                    url.endsWith("sb3_0/tileset.json") -> Fetched.Bytes(ts.toByteArray())
                    else -> cell(url)
                }
            },
            WorldFrame(lat, lon),
            lowMemory,
            {},
            clock,
            { _, _ -> },
            onPressure = onPressure,
        )

    private fun unconfined() = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)

    @Test
    fun fitTakesNearestFirstAndStopsAtTheFirstThatDoesNotFit() {
        val f = { c: LongArray, t: LongArray -> BuildingSource.fit(c, t, 100, 1_000) }
        assertEquals(5, f(longArrayOf(30, 30, 30, 5, 5), longArrayOf(1, 1, 1, 1, 1))) // fits exactly
        assertEquals(
            3,
            f(longArrayOf(30, 30, 30, 11, 5), longArrayOf(1, 1, 1, 1, 1)),
        ) // not the small ones behind the gap
        assertEquals(1, f(longArrayOf(500, 1), longArrayOf(1, 1))) // the nearest always
        assertEquals(2, f(longArrayOf(1, 1, 1), longArrayOf(400, 400, 400))) // triangles too
        assertEquals(0, f(LongArray(0), LongArray(0)))
    }

    @Test
    fun costReservesTheGroundedVertices() {
        assertEquals(1000L + 10 * 3 * BuildingMesh.STRIDE * 4L, BuildingSource.cost(1000, 10, null))
        assertEquals(1000L + 10_000 * 4L, BuildingSource.cost(1000, 10, 10_000))
    }

    @Test
    fun unreadableCellsAreNotFetchedAgain() {
        val scope = unconfined()
        var now = 0L
        val asked = HashMap<String, Int>()
        val src =
            source(scope, { now }) { url ->
                asked[url] = (asked[url] ?: 0) + 1
                Fetched.Bytes(ByteArray(64) { 7 })
            }
        repeat(10) {
            src.want(lon, lat, 300.0)
            now += 10 * BuildingRules.RETRY_MS
        }
        src.retryFailed()
        repeat(3) {
            src.want(lon, lat, 300.0)
            now += 10 * BuildingRules.RETRY_MS
        }
        assertTrue(asked.isNotEmpty())
        assertTrue(asked.toString(), asked.values.all { it == 1 })
        assertEquals(0, src.status()[0])
        scope.cancel()
    }

    @Test
    fun tooLargeCellsAreSkippedForTheVisit() {
        val scope = unconfined()
        var now = 0L
        val asked = HashMap<String, Int>()
        val src =
            source(scope, { now }) { url ->
                asked[url] = (asked[url] ?: 0) + 1
                throw java.io.IOException("Buildings file too large")
            }
        repeat(6) {
            src.want(lon, lat, 300.0)
            now += 10 * BuildingRules.RETRY_MS
        }
        src.retryFailed()
        src.want(lon, lat, 300.0)
        assertTrue(asked.isNotEmpty())
        assertTrue(asked.values.all { it == 1 })
        scope.cancel()
    }

    @Test
    fun failedFetchesBackOffAndGiveUpUntilAskedAgain() {
        val scope = unconfined()
        var now = 0L
        var asks = 0
        val src =
            source(scope, { now }) { url ->
                if (url == fixtureUrl) asks++
                throw java.io.IOException("offline")
            }
        src.want(lon, lat, 200.0) // tilesets
        src.want(lon, lat, 200.0)
        assertEquals(1, asks)
        now += BuildingRules.RETRY_MS + 1
        src.want(lon, lat, 200.0)
        assertEquals(2, asks)
        now += BuildingRules.RETRY_MS + 1 // the second wait is twice as long
        src.want(lon, lat, 200.0)
        assertEquals(2, asks)
        repeat(20) {
            now += 10 * BuildingRules.RETRY_MS
            src.want(lon, lat, 200.0)
        }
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
            running++
            most = maxOf(most, running)
            try {
                return d.await()
            } catch (e: CancellationException) {
                cancelled++
                throw e
            } finally {
                running--
                waiting.remove(d)
            }
        }

        fun answerAll(with: Fetched = Fetched.Absent) {
            while (waiting.isNotEmpty()) waiting.first().complete(with)
        }
    }

    @Test
    fun downloadsInFlightAreBounded() {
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

    @Test
    fun saverWantsAtMostTwelveCells() {
        val scope = unconfined()
        val p = Pending()
        val src = source(scope, { 0L }) { p.fetch() }
        src.want(lon, lat, 1000.0, saver = true)
        src.want(lon, lat, 1000.0, saver = true)
        assertEquals(BuildingSource.SAVER_CELLS, src.status()[1])
        scope.cancel()
    }

    @Test
    fun cellsNoLongerWantedAreCancelledAndIdleStopsAll() {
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

    @Test
    fun aCellCancelledWhileFetchingNeverEntersTheCache() {
        val bytes = fixture()
        assumeTrue(bytes != null)
        val scope = unconfined()
        val late = CompletableDeferred<Fetched>()
        // A fetch that does not stop when cancelled, as a network call already answering may not.
        val src =
            source(scope, { 0L }) { url ->
                if (url == fixtureUrl) withContext(NonCancellable) { late.await() } else Fetched.Absent
            }
        src.want(lon, lat, 200.0)
        src.want(lon, lat, 200.0)
        assertTrue(src.status()[1] > 0)
        src.want(lon + 0.1, lat, 200.0)
        late.complete(Fetched.Bytes(bytes!!)) // too late: its job is gone
        assertEquals(0, src.status()[0])
        assertEquals(0, src.want(lon + 0.1, lat, 200.0).size)
        scope.cancel()
    }

    @Test
    fun groundingIsGatedAndVersionsOnlyRise() {
        val bytes = fixture()
        assumeTrue(bytes != null)
        val scope = unconfined()
        var now = 0L
        var fetches = 0
        val src =
            source(scope, { now }) { url ->
                if (url == fixtureUrl) {
                    fetches++
                    Fetched.Bytes(bytes!!)
                } else Fetched.Absent
            }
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
        src.want(lon + 0.1, lat, 200.0)
        src.trim()
        now += BuildingSource.REGROUND_MS + 1
        val before = again.version
        src.ground(again, 4) { _, _ -> 420.0 }
        assertEquals(before, again.version)
        scope.cancel()
    }

    @Test
    fun aCrowdedSceneSettlesInsteadOfLoadingForever() {
        val bytes = fixture()
        assumeTrue(bytes != null)
        for (low in listOf(false, true)) {
            val scope = unconfined()
            val asked = HashMap<String, Int>()
            val src =
                source(scope, { 0L }, { low }) { url ->
                    asked[url] = (asked[url] ?: 0) + 1
                    Fetched.Bytes(bytes!!)
                }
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

    @Test
    fun viewWantFillsVisibleFrustumNotifiesOnEmptyCellsAndSetsCutoff() {
        val bernLon = 7.4415
        val bernLat = 46.9475
        val frame = WorldFrame(bernLat, bernLon)
        val cam = TerrainCamera(0.0, 0.0, frame.z(540.0, 0.0), zoom = 15.4, pitchDeg = 55.0, bearingDeg = 0.0)
        val radius = BuildingCells.radius(cam.zoom, saver = false)
        val scope = unconfined()
        val p = Pending()
        var changes = 0
        val askedUrls = ArrayList<String>()
        val src =
            BuildingSource(
                scope,
                { url, _ ->
                    when {
                        url.endsWith("v1/tileset.json") -> Fetched.Bytes(root.toByteArray())
                        url.endsWith("sb3_0/tileset.json") -> Fetched.Bytes(ts.toByteArray())
                        else -> {
                            askedUrls += url
                            p.fetch()
                        }
                    }
                },
                frame,
                { false },
                { changes++ },
                { 0L },
                { _, _ -> },
            )

        val fitGuess = (BuildingRules.maxTriangles(false).toLong() / BuildingSource.GUESS_TRIANGLES).toInt()
        val view = BuildingView(frame, cam, widthPx = 1080, heightPx = 2400, density = 3f, radius = radius)
        src.want(view) // loads tilesets
        src.want(view) // queues fitGuess visible sb3_0 cells under initial triangle guess; IN_FLIGHT enter fetch
        assertEquals(fitGuess, src.status()[1])
        assertTrue("clipped Bern view sets finite cutoffWorld=${view.cutoffWorld}", view.cutoffWorld.isFinite())

        // Stationary 403 response notifies onChange and refills the vacated budget slot on the next want(view).
        val beforeEmpty = changes
        p.waiting.first().complete(Fetched.Absent)
        assertTrue("403 in wanted view should notify onChange", changes > beforeEmpty)
        assertEquals(fitGuess - 1, src.status()[1])
        src.want(view)
        assertEquals(fitGuess, src.status()[1])

        // Drain all queued jobs so every cell chosen by want(view) records its URL; none may be offscreen.
        p.answerAll(Fetched.Absent)
        val sb3 = BuildingCells.dataset("sb3_0", BUILDINGS_BASE + "r/sb3_0/tileset.json", ts)!!
        val byUrl = BuildingCells.around(listOf(sb3), bernLon, bernLat, radius).associateBy { it.url }
        val scratch = DoubleArray(3)
        assertEquals(fitGuess + 1, askedUrls.size)
        for (u in askedUrls) {
            val cell = byUrl.getValue(u)
            assertTrue("offscreen cell requested: ${cell.key}", view.measure(frame, cell, active = false, scratch))
        }

        // Fresh area 3 km north: saver mode caps wanted jobs to SAVER_CELLS at 300 m radius; unclipped small radius has
        // infinite cutoff.
        val northCam = cam.withTarget(0.0, 3000.0 * view.stretch)
        val saverView =
            BuildingView(
                frame,
                northCam,
                widthPx = 1080,
                heightPx = 2400,
                density = 3f,
                radius = BuildingCells.radius(15.4, saver = true),
            )
        src.want(saverView, saver = true)
        assertEquals(BuildingSource.SAVER_CELLS, src.status()[1])

        val unclippedView =
            BuildingView(
                frame,
                northCam.withTarget(3000.0 * view.stretch, 3000.0 * view.stretch),
                widthPx = 1080,
                heightPx = 2400,
                density = 3f,
                radius = 100.0,
            )
        src.want(unclippedView, saver = false)
        assertTrue(src.status()[1] in 1..9)
        assertFalse(
            "unclipped view should not set early budget cutoff: ${unclippedView.cutoffWorld}",
            unclippedView.cutoffWorld.isFinite(),
        )
        scope.cancel()
    }

    @Test
    fun cameraHysteresisAvoidsThrashAndPanKeepsGroundedStandInsWhileLoading() {
        val bytes = fixture()
        assumeTrue(bytes != null)
        val frame = WorldFrame(lat, lon)
        val cam = TerrainCamera(0.0, 0.0, frame.z(400.0, 0.0), zoom = 15.6, pitchDeg = 55.0, bearingDeg = 0.0)
        val radius = BuildingCells.radius(cam.zoom, saver = false)

        // 1. Sub-threshold pan, bearing/pitch micro-jitter, and targetZ ground easing cancel zero in-flight jobs.
        val scope1 = unconfined()
        val p1 = Pending()
        val src1 = source(scope1, { 0L }) { p1.fetch() }
        val v = BuildingView(frame, cam, 1080, 2400, 3f, radius)
        src1.want(v)
        src1.want(v)
        assertTrue(src1.status()[1] > 0)
        val nudged =
            cam.copy(
                targetX = 8.0 * v.stretch,
                targetY = -9.0 * v.stretch,
                targetZ = frame.z(435.0, 0.0),
                pitchDeg = 55.8,
                bearingDeg = 359.3,
            )
        v.update(frame, nudged, 1080, 2400, 3f, radius)
        src1.want(v)
        assertEquals("micro-movement must not cancel active downloads", 0, p1.cancelled)
        scope1.cancel()

        // 2. Panning into uncached foreground keeps already-grounded visible stand-ins drawn until replacements arrive.
        val scope2 = unconfined()
        var gateNew = false
        val gated = Pending()
        val seen = HashSet<String>()
        val src2 =
            source(scope2, { 0L }, lowMemory = { true }) { url ->
                if (!gateNew || url in seen) {
                    seen += url
                    Fetched.Bytes(bytes!!)
                } else gated.fetch()
            }
        val v2 = BuildingView(frame, cam, 1080, 2400, 3f, radius = 600.0)
        repeat(4) { src2.want(v2) } // tilesets, initial 4-cell guess, then full 16-cell measured low-memory fill
        val initial = src2.want(v2)
        assertEquals(BuildingRules.maxCells(true), initial.size)
        for (d in initial) src2.ground(d, 1) { _, _ -> 400.0 }
        assertTrue(initial.all { it.vertices != null })

        // Pan south by 220 m so uncached foreground cells enter ahead of the previously grounded cells without
        // shrinking radius.
        gateNew = true
        val pannedCam = cam.copy(targetY = -220.0 * v2.stretch)
        v2.update(frame, pannedCam, 1080, 2400, 3f, radius = 600.0)
        val duringPan = src2.want(v2)
        assertTrue("new foreground downloads should be in flight", gated.running > 0)
        assertTrue("already grounded visible cells stay drawn while replacements load", duringPan.containsAll(initial))
        assertFalse(duringPan.any { it.vertices == null })

        // Once replacements finish fetching, decoding and grounding, the view settles cleanly within low-memory
        // budgets.
        gated.answerAll(Fetched.Bytes(bytes!!))
        val ungrounded = src2.want(v2)
        assertEquals(
            "grounded stand-ins hold during grounding gap too",
            BuildingRules.maxCells(true),
            ungrounded.count { it.vertices != null },
        )
        for (d in ungrounded) if (d.vertices == null) src2.ground(d, 1) { _, _ -> 400.0 }
        val settled = src2.want(v2)
        assertEquals(BuildingRules.maxCells(true), settled.size)
        assertTrue(settled.all { it.vertices != null })
        assertTrue(settled.sumOf { it.cost } <= BuildingRules.heapBudget(true))
        scope2.cancel()
    }

    @Test
    fun reliefZoomAndPitchSweepKeepsVisibleBuildingsStandingAcrossFlatTilt() {
        val bytes = fixture()
        assumeTrue(bytes != null)
        val frame = WorldFrame(lat, lon)
        val startCam = TerrainCamera(0.0, 0.0, frame.z(401.0, 0.0), zoom = 15.8, pitchDeg = 55.0, bearingDeg = 0.0)
        val scope = unconfined()
        var gateNew = false
        val gated = Pending()
        val seen = HashSet<String>()
        val src =
            source(scope, { 0L }, lowMemory = { true }) { url ->
                if (!gateNew || url in seen) {
                    seen += url
                    Fetched.Bytes(bytes!!)
                } else gated.fetch()
            }
        val sb3 = BuildingCells.dataset("sb3_0", BUILDINGS_BASE + "r/sb3_0/tileset.json", ts)!!
        val centerKey = BuildingCells.around(listOf(sb3), lon, lat, 1.0).first().key
        val view = BuildingView(frame, startCam, 1080, 2340, 3f, BuildingCells.radius(startCam.zoom, saver = false))
        repeat(4) { src.want(view) }
        val initial = src.want(view)
        assertTrue(initial.isNotEmpty())
        for (d in initial) src.ground(d, 1) { _, _ -> 401.0 }
        assertTrue(
            "center cell must be grounded before gesture",
            initial.any { it.cell.key == centerKey && it.vertices != null },
        )

        // Mirror the two-finger zoom/tilt down to flat and back up while new fetches are delayed.
        gateNew = true
        val steps =
            listOf(
                16.5 to 40.0,
                17.2 to 22.0,
                17.5 to 16.0,
                17.5 to 12.0,
                17.5 to 8.0,
                17.5 to 3.0,
                17.5 to 0.0,
                17.5 to 3.0,
                17.5 to 8.0,
                17.5 to 16.0,
                17.2 to 30.0,
            )
        for ((zoom, pitch) in steps) {
            val vis = BuildingRules.terrainVisibility(zoom, pitch, baseHasBuildings = false)
            assertEquals(
                "relief base omits roofs, so buildings must stay at full height at zoom=$zoom pitch=$pitch",
                1f,
                vis,
                0f,
            )
            val cam = startCam.copy(zoom = zoom, pitchDeg = pitch)
            val drawn =
                if (vis > 0f) {
                    view.update(frame, cam, 1080, 2340, 3f, BuildingCells.radius(zoom, saver = false))
                    src.want(view)
                } else {
                    src.idle()
                    emptyList()
                }
            assertTrue("visible grounded set emptied at zoom=$zoom pitch=$pitch", drawn.any { it.vertices != null })
            assertTrue(
                "center cell missing at zoom=$zoom pitch=$pitch",
                drawn.any { it.cell.key == centerKey && it.vertices != null },
            )
        }

        // Base layers with their own roofs/footprints still fade buildings out when tilted flat.
        assertEquals(0f, BuildingRules.terrainVisibility(17.5, 3.0, baseHasBuildings = true), 0f)
        assertEquals(0f, BuildingRules.terrainVisibility(17.5, 0.0, baseHasBuildings = true), 0f)
        assertEquals(0.5f, BuildingRules.terrainVisibility(17.5, 9.5, baseHasBuildings = true), 0f)
        assertEquals(1f, BuildingRules.terrainVisibility(17.5, 16.0, baseHasBuildings = true), 0f)
        // Zoom-out ramp still applies on relief.
        assertEquals(0f, BuildingRules.terrainVisibility(14.5, 0.0, baseHasBuildings = false), 0f)
        assertEquals(0.5f, BuildingRules.terrainVisibility(15.0, 0.0, baseHasBuildings = false), 0f)

        // Late arrivals settle cleanly within low-memory budgets.
        gated.answerAll(Fetched.Bytes(bytes!!))
        val settled = src.want(view)
        for (d in settled) if (d.vertices == null) src.ground(d, 1) { _, _ -> 401.0 }
        val finalDrawn = src.want(view)
        assertTrue(finalDrawn.size <= BuildingRules.maxCells(true))
        assertTrue(finalDrawn.sumOf { it.cost } <= BuildingRules.heapBudget(true))
        scope.cancel()
    }
}
