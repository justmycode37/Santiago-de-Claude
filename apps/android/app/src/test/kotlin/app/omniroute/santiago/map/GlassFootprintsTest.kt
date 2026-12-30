package app.omniroute.santiago.map

import app.omniroute.santiago.stations.XY
import app.omniroute.santiago.terrain.B3dm
import app.omniroute.santiago.terrain.BuildingCell
import app.omniroute.santiago.terrain.BuildingCellData
import app.omniroute.santiago.terrain.BuildingDataset
import app.omniroute.santiago.terrain.CellBuildings
import app.omniroute.santiago.terrain.WorldFrame
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.zip.GZIPInputStream
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.cancel
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test

class GlassFootprintsTest {
    @get:org.junit.Rule val sceneRules = app.omniroute.santiago.kante.SharedRules.use()

    private val bernLon = 7.4391
    private val bernLat = 46.9488
    private val bernFrame = StationFrame(bernLon, bernLat)
    private val worldFrame = WorldFrame(46.8, 8.23)
    private val bernOrigin = CityOrigin(bernLon, bernLat)

    private val sb3Dataset =
        BuildingDataset(
            name = "sb3_0",
            base = "https://3d.geo.admin.ch/ch.swisstopo.swissbuildings3d.3d/v1/r/sb3_0/",
            region = doubleArrayOf(0.1124855278350822, 0.7996693598163742, 0.1688218613180878, 0.8342953819889662),
            level = 11,
        )

    private fun wx(x: Double, origin: CityOrigin = bernOrigin) = worldFrame.x(origin.longitude) + x * origin.stretch

    private fun wy(y: Double, origin: CityOrigin = bernOrigin) = worldFrame.y(origin.latitude) + y * origin.stretch

    private fun rect(x0: Double, y0: Double, x1: Double, y1: Double, z: Double): List<StationPoint> =
        listOf(
            StationPoint(x0, y0, z),
            StationPoint(x1, y0, z),
            StationPoint(x1, y1, z),
            StationPoint(x0, y1, z),
        )

    private fun box(
        x0: Double,
        y0: Double,
        x1: Double,
        y1: Double,
        foot: Double,
        roof: Double,
        base: Int,
    ): Pair<List<DoubleArray>, IntArray> {
        val pts =
            listOf(
                doubleArrayOf(x0, y0, foot),
                doubleArrayOf(x1, y0, foot),
                doubleArrayOf(x1, y1, foot),
                doubleArrayOf(x0, y1, foot),
                doubleArrayOf(x0, y0, roof),
                doubleArrayOf(x1, y0, roof),
                doubleArrayOf(x1, y1, roof),
                doubleArrayOf(x0, y1, roof),
            )
        val t = ArrayList<Int>(36)
        for (s in 0 until 4) {
            val a = s
            val b = (s + 1) % 4
            t += listOf(a, b, b + 4, a, b + 4, a + 4)
        }
        t += listOf(4, 5, 6, 4, 6, 7) // roof
        t += listOf(0, 2, 1, 0, 3, 2) // floor
        return pts to t.map { it + base }.toIntArray()
    }

    private fun buildCell(
        points: List<DoubleArray>,
        triangles: IntArray,
        pieceOf: IntArray = IntArray(points.size),
        origin: CityOrigin = bernOrigin,
    ): CellBuildings {
        val pieces = (pieceOf.maxOrNull() ?: 0) + 1
        val minH = DoubleArray(pieces) { Double.POSITIVE_INFINITY }
        for ((i, p) in points.withIndex()) {
            if (p[2] < minH[pieceOf[i]]) minH[pieceOf[i]] = p[2]
        }
        return CellBuildings(
            DoubleArray(points.size) { wx(points[it][0], origin) },
            DoubleArray(points.size) { wy(points[it][1], origin) },
            DoubleArray(points.size) { points[it][2] },
            triangles,
            pieceOf,
            minH,
            Array(pieces) { IntArray(0) },
        )
    }

    private fun repoFile(relative: String): File? {
        var dir: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (dir != null) {
            val candidate = File(dir, relative)
            if (candidate.exists()) return candidate
            dir = dir.parentFile
        }
        return null
    }

    @Test
    fun floorPlatesUseActualMercatorXyzAndKeepCourtyardHolesAndUndergroundClear() {
        val builder = StationMeshBuilder("bern-synthetic", bernFrame)
        // Underground passageway slab extending south under city blocks: must never hide surface buildings.
        builder.plate(-5.5, listOf(rect(-80.0, -100.0, 80.0, -40.0, -5.5)))
        // Elevated station terrace (z = 19.8 m) with an EVEN_ODD courtyard cutout [-15..15] × [45..75].
        builder.plate(
            19.8,
            listOf(
                rect(-50.0, 20.0, 50.0, 100.0, 19.8),
                rect(-15.0, 45.0, 15.0, 75.0, 19.8),
            ),
        )
        val station = builder.finish(emptyList())!!
        val footprints = GlassFootprints.of(listOf(station))
        assertFalse(footprints.isEmpty)

        // Piece 0: building on the z = 19.8 terrace -> hidden.
        val (p0, t0) = box(-42.0, 30.0, -22.0, 90.0, 540.0, 558.0, 0)
        // Piece 1: opaque building inside the courtyard hole -> kept.
        val (p1, t1) = box(-10.0, 50.0, 10.0, 70.0, 540.0, 555.0, p0.size)
        // Piece 2: opaque city block standing above the z = -5.5 underground slab -> kept.
        val (p2, t2) = box(-30.0, -90.0, 30.0, -55.0, 540.0, 560.0, p0.size + p1.size)
        // Piece 3: neighbor just 3 m east of the 50 m terrace edge (a sec(46.95°) ≈ 1.465x bug would swallow x=53..70)
        // -> kept.
        val (p3, t3) = box(53.0, 30.0, 70.0, 90.0, 540.0, 556.0, p0.size + p1.size + p2.size)

        val allPts = p0 + p1 + p2 + p3
        val pieceOf =
            IntArray(allPts.size) { i ->
                when {
                    i < p0.size -> 0
                    i < p0.size + p1.size -> 1
                    i < p0.size + p1.size + p2.size -> 2
                    else -> 3
                }
            }
        val cell = buildCell(allPts, t0 + t1 + t2 + t3, pieceOf)
        val mesh = DetailedMesher.build("bern-cell", bernLon, bernLat, cell, worldFrame, footprints)
        assertNotNull(mesh)
        mesh!!
        assertEquals(1, mesh.hiddenPieces)
        assertEquals(30, mesh.triangles) // 3 kept boxes × 10 non-floor triangles
        assertEquals(-30.0, mesh.minX, 0.03)
        assertEquals(70.0, mesh.maxX, 0.03)
        assertEquals(-90.0, mesh.minY, 0.03)
        assertEquals(90.0, mesh.maxY, 0.03)

        // Verify actual vertex xyz z-elevation and index bounds are checked even if FloorPlate.z claims > 0.
        val bogusVertices =
            floatArrayOf(
                0f,
                0f,
                -4f,
                20f,
                0f,
                -4f,
                20f,
                20f,
                -4f,
                0f,
                20f,
                -4f,
            )
        val bogus =
            StationMesh(
                key = "bogus",
                frame = bernFrame,
                vertices = bogusVertices,
                triangles = IntArray(0),
                shades = IntArray(0),
                outlines = IntArray(0),
                creases = IntArray(0),
                plates =
                    listOf(
                        FloorPlate(8.0, listOf(intArrayOf(0, 1, 2, 3))),
                        FloorPlate(8.0, listOf(intArrayOf(0, 1, 99))),
                    ),
                links = IntArray(0),
                walls = IntArray(0),
                roofSamples = emptyList(),
                credits = emptyList(),
                profile = null,
            )
        assertTrue(GlassFootprints.of(listOf(bogus)).isEmpty)
    }

    @Test
    fun syntheticSharedRoofHidesAllStationWingsAndSplitsWeldedPartyWallNeighbor() {
        // Part A: One StationMesh exterior roof covering multiple wings (flat L-roof + sloped gable wing),
        // disconnected rooftop penthouse & vertical curtain-wall pieces, plus a 0 m wall-adjacent city block.
        val builder = StationMeshBuilder("multi-wing", bernFrame)
        val lPts =
            listOf(
                StationPoint(-60.0, 0.0, 14.0),
                StationPoint(60.0, 0.0, 14.0),
                StationPoint(60.0, 90.0, 14.0),
                StationPoint(30.0, 90.0, 14.0),
                StationPoint(30.0, 30.0, 14.0),
                StationPoint(-60.0, 30.0, 14.0),
            )
        val lTris =
            intArrayOf(
                0,
                1,
                4,
                0,
                4,
                5,
                4,
                1,
                2,
                4,
                2,
                3,
            )
        builder.exterior(lPts, lTris)

        // Sloped gable roof wing over [-60..-30] × [30..70], eave z = 10 -> ridge z = 22 (~50° pitch).
        val gablePts =
            listOf(
                StationPoint(-60.0, 30.0, 10.0),
                StationPoint(-45.0, 30.0, 22.0),
                StationPoint(-30.0, 30.0, 10.0),
                StationPoint(-60.0, 70.0, 10.0),
                StationPoint(-45.0, 70.0, 22.0),
                StationPoint(-30.0, 70.0, 10.0),
            )
        builder.exterior(gablePts, intArrayOf(0, 1, 4, 0, 4, 3, 1, 2, 5, 1, 5, 4))
        val footprints = GlassFootprints.of(listOf(builder.finish(emptyList())!!))

        val (w0, t0) = box(-55.0, 4.0, -10.0, 26.0, 500.0, 514.0, 0)
        var base = w0.size
        val (w1, t1) = box(34.0, 35.0, 56.0, 85.0, 500.0, 520.0, base)
        base += w1.size
        val (w2, t2) = box(-56.0, 34.0, -34.0, 66.0, 500.0, 516.0, base)
        base += w2.size
        val (pent, tPent) = box(38.0, 50.0, 52.0, 70.0, 520.0, 527.0, base)
        base += pent.size
        // Disconnected vertical curtain-wall piece inside the hall (roofArea == 0).
        val wallPts =
            listOf(
                doubleArrayOf(0.0, 6.0, 500.0),
                doubleArrayOf(0.0, 24.0, 500.0),
                doubleArrayOf(0.0, 24.0, 514.0),
                doubleArrayOf(0.0, 6.0, 514.0),
            )
        val tWall = intArrayOf(base, base + 1, base + 2, base, base + 2, base + 3)
        base += wallPts.size
        // Adjacent city building touching the exact y = 0.0 station wall with 0 m gap.
        val (adj, tAdj) = box(-40.0, -24.0, 20.0, 0.0, 500.0, 515.0, base)

        val allPts = w0 + w1 + w2 + pent + wallPts + adj
        val sizes = intArrayOf(w0.size, w1.size, w2.size, pent.size, wallPts.size, adj.size)
        val pieceOf = IntArray(allPts.size)
        var cursor = 0
        for (p in sizes.indices) {
            repeat(sizes[p]) { pieceOf[cursor++] = p }
        }
        val multiCell = buildCell(allPts, t0 + t1 + t2 + tPent + tWall + tAdj, pieceOf)
        val multiMesh =
            DetailedMesher.build("shared-station-roof", bernLon, bernLat, multiCell, worldFrame, footprints)!!
        assertEquals(5, multiMesh.hiddenPieces)
        assertEquals(10, multiMesh.triangles)
        assertEquals(-24.0, multiMesh.minY, 0.03)
        assertEquals(0.0, multiMesh.maxY, 0.03)

        // Part B: Compound CellBuildings piece where a 24 m station wing [-24..0] and a 14 m adjacent city block
        // [0..22] share a party wall / roof seam at x = 0 and were welded into pieceOf == 0.
        val partyBuilder = StationMeshBuilder("party-glass", bernFrame)
        partyBuilder.exterior(rect(-26.0, -12.0, 0.0, 12.0, 24.0), intArrayOf(0, 1, 2, 0, 2, 3))
        val partyGlass = GlassFootprints.of(listOf(partyBuilder.finish(emptyList())!!))

        val (stWing, stTris) = box(-24.0, -10.0, 0.0, 10.0, 500.0, 524.0, 0)
        val (cityWing, cityTris) = box(0.0, -10.0, 22.0, 10.0, 500.0, 514.0, stWing.size)
        val weldedPts = stWing + cityWing
        val singlePiece = IntArray(weldedPts.size) { 0 }
        val weldedCell = buildCell(weldedPts, stTris + cityTris, singlePiece)

        val splitMesh = DetailedMesher.build("welded-shared-roof", bernLon, bernLat, weldedCell, worldFrame, partyGlass)
        assertNotNull(splitMesh)
        splitMesh!!
        assertEquals(1, splitMesh.hiddenPieces)
        assertEquals(0.0, splitMesh.minX, 0.03)
        assertEquals(22.0, splitMesh.maxX, 0.03)
        assertEquals(14.0, splitMesh.top, 0.03) // taller 24 m station wall above 14 m neighbor roof stripped
        assertEquals(10, splitMesh.triangles) // 8 neighbor walls (including 0..14 m party wall at x=0) + 2 roof tris

        // Removing glass restores the full welded block (both wings: 20 non-floor triangles, 24 m top).
        val restored =
            DetailedMesher.build(
                "welded-shared-roof",
                bernLon,
                bernLat,
                weldedCell,
                worldFrame,
                GlassFootprints.EMPTY,
            )!!
        assertEquals(0, restored.hiddenPieces)
        assertEquals(20, restored.triangles)
        assertEquals(-24.0, restored.minX, 0.03)
        assertEquals(24.0, restored.top, 0.03)
    }

    @Test
    fun openLevelTakesAwayWholeBuildingsAboveItAndLeavesTheNeighbour() {
        // A hall 200 m long over a passage of 20 × 8 m: only a small part of its roof lies above the passage.
        val passage = listOf(XY(-10.0, -4.0), XY(10.0, -4.0), XY(10.0, 4.0), XY(-10.0, 4.0))
        val cut = GlassFootprints.of(emptyList(), levelCut = bernFrame to listOf(passage))
        val (hall, hallTris) = box(-100.0, -20.0, 100.0, 4.0, 500.0, 520.0, 0)
        val (next, nextTris) = box(-30.0, 4.0, 30.0, 24.0, 500.0, 512.0, hall.size)
        val points = hall + next
        val cell = buildCell(points, hallTris + nextTris, IntArray(points.size) { if (it < hall.size) 0 else 1 })

        val open = DetailedMesher.build("open-level", bernLon, bernLat, cell, worldFrame, cut)!!
        assertEquals(1, open.hiddenPieces)
        assertEquals(12.0, open.top, 0.03)
        assertEquals(4.0, open.minY, 0.05)

        // In the street only what lies mostly over the platforms goes.
        val street = GlassFootprints.of(emptyList(), levelCut = bernFrame to listOf(passage), cutIsPit = false)
        val beside = DetailedMesher.build("open-level", bernLon, bernLat, cell, worldFrame, street)!!
        assertEquals(0, beside.hiddenPieces)

        // A building with a good part over them goes as a whole, it is not torn.
        val platforms = listOf(XY(-100.0, -20.0), XY(-40.0, -20.0), XY(-40.0, 4.0), XY(-100.0, 4.0))
        val part = GlassFootprints.of(emptyList(), levelCut = bernFrame to listOf(platforms), cutIsPit = false)
        val whole = DetailedMesher.build("open-level", bernLon, bernLat, cell, worldFrame, part)!!
        assertEquals(1, whole.hiddenPieces)
        assertEquals(12.0, whole.top, 0.03)

        val closed = DetailedMesher.build("open-level", bernLon, bernLat, cell, worldFrame, GlassFootprints.EMPTY)!!
        assertEquals(0, closed.hiddenPieces)
        assertEquals(20.0, closed.top, 0.03)
    }

    @Test
    fun removedGlassRestoresHiddenBuildingsCancelsObsoleteJobsAndBoundsMemory() {
        val stationBuilder = StationMeshBuilder("toggle-station", bernFrame)
        stationBuilder.exterior(rect(-40.0, -40.0, 40.0, 40.0, 16.0), intArrayOf(0, 1, 2, 0, 2, 3))
        val glassFp = GlassFootprints.of(listOf(stationBuilder.finish(emptyList())!!))

        // Cell 1 (630, 1167): near Bern station; building sits completely under glass.
        val cell1 = BuildingCell(sb3Dataset, 630, 1167)
        val o1 = CityOrigin((cell1.west + cell1.east) * 0.5, (cell1.south + cell1.north) * 0.5)
        val dx1 = bernOrigin.x(o1.longitude)
        val dy1 = bernOrigin.y(o1.latitude)
        val (fullPts, fullTris) = box(-10.0 - dx1, -10.0 - dy1, 10.0 - dx1, 10.0 - dy1, 540.0, 555.0, 0)
        val dataFull = BuildingCellData(cell1, buildCell(fullPts, fullTris, origin = o1))

        // Cell 2 (631, 1167): one building under glass, one city building outside glass.
        val cell2 = BuildingCell(sb3Dataset, 631, 1167)
        val o2 = CityOrigin((cell2.west + cell2.east) * 0.5, (cell2.south + cell2.north) * 0.5)
        val dx2 = bernOrigin.x(o2.longitude)
        val dy2 = bernOrigin.y(o2.latitude)
        val (inPts, inTris) = box(-12.0 - dx2, -12.0 - dy2, 12.0 - dx2, 12.0 - dy2, 540.0, 554.0, 0)
        val (outPts, outTris) = box(90.0 - dx2, -12.0 - dy2, 110.0 - dx2, 12.0 - dy2, 540.0, 552.0, inPts.size)
        val pieceOf2 = IntArray(inPts.size + outPts.size) { if (it < inPts.size) 0 else 1 }
        val dataSplit = BuildingCellData(cell2, buildCell(inPts + outPts, inTris + outTris, pieceOf2, origin = o2))

        // Cell 3 (650, 1185): far from station, never touched by glass.
        val cellFar = BuildingCell(sb3Dataset, 650, 1185)
        val oFar = CityOrigin((cellFar.west + cellFar.east) * 0.5, (cellFar.south + cellFar.north) * 0.5)
        val (farPts, farTris) = box(-10.0, -10.0, 10.0, 10.0, 540.0, 550.0, 0)
        val dataFar = BuildingCellData(cellFar, buildCell(farPts, farTris, origin = oFar))

        // 1. Synchronous lifecycle check (glass ON -> glass REMOVED -> glass ON + memory bounds).
        val syncScope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)
        val buildCounts = HashMap<String, Int>()
        val renders = AtomicInteger()
        val cache =
            CityMeshCache(
                frame = worldFrame,
                buildScope = syncScope,
                requestRender = { renders.incrementAndGet() },
                onOutOfMemory = {},
                buildMesh = { key, lon, lat, b, f, fp, check ->
                    buildCounts[key] = (buildCounts[key] ?: 0) + 1
                    DetailedMesher.build(key, lon, lat, b, f, fp, check)
                },
            )
        val cells = listOf(dataFull, dataSplit, dataFar)
        val snapOn = GlassSnapshot(1, glassFp)
        cache.update(cells, snapOn, low = false, frameNo = 1L)
        assertNull(cache[cell1.key])
        assertTrue(cache.isHiddenOnly(cell1.key))
        assertEquals(10, cache[cell2.key]!!.triangles)
        assertEquals(1, cache[cell2.key]!!.hiddenPieces)
        val farMeshInitial = cache[cellFar.key]!!
        assertEquals(10, farMeshInitial.triangles)
        assertEquals(1, buildCounts[cellFar.key])

        // Remove glass (switching 3D stations off): restores hidden buildings from cached CellBuildings without
        // re-decoding,
        // and leaves distant cells untouched.
        val snapOff = GlassSnapshot(2, GlassFootprints.EMPTY)
        assertTrue(
            "Replacing split mesh should signal orphan cleanup",
            cache.update(cells, snapOff, low = false, frameNo = 2L),
        )
        assertNotNull("100%-glassed cell must restore when glass is removed", cache[cell1.key])
        assertFalse(cache.isHiddenOnly(cell1.key))
        assertEquals(10, cache[cell1.key]!!.triangles)
        assertEquals(0, cache[cell1.key]!!.hiddenPieces)
        assertEquals(20, cache[cell2.key]!!.triangles)
        assertEquals(0, cache[cell2.key]!!.hiddenPieces)
        assertSame(farMeshInitial, cache[cellFar.key])
        assertEquals(1, buildCounts[cellFar.key])

        // Switch glass back on: hides station buildings again, distant cell still untouched.
        cache.update(cells, GlassSnapshot(3, glassFp), low = false, frameNo = 3L)
        assertNull(cache[cell1.key])
        assertTrue(cache.isHiddenOnly(cell1.key))
        assertEquals(10, cache[cell2.key]!!.triangles)
        assertEquals(1, buildCounts[cellFar.key])

        // Low-memory cache bounding across panning frames.
        val evicted = ArrayList<String>()
        for (i in 0 until 36) {
            val c = BuildingCell(sb3Dataset, 700 + i, 1200)
            val oc = CityOrigin((c.west + c.east) * 0.5, (c.south + c.north) * 0.5)
            val d = BuildingCellData(c, buildCell(farPts, farTris, origin = oc))
            cache.update(listOf(d), snapOff, low = true, frameNo = 10L + i) { evicted.add(it) }
        }
        assertTrue(
            "Expected cache <= ${CityMeshCache.MAX_CELLS_LOW}, got ${cache.cachedCount}",
            cache.cachedCount <= CityMeshCache.MAX_CELLS_LOW,
        )
        assertTrue(evicted.isNotEmpty())
        cache.release()
        syncScope.cancel()

        // 2. Concurrent worker cancellation: obsolete job cancelled immediately when glass is removed, panned away, or
        // 3D turned off.
        val executor = Executors.newSingleThreadExecutor()
        val workerScope = CoroutineScope(SupervisorJob() + executor.asCoroutineDispatcher())
        try {
            val blockFirst = AtomicBoolean(true)
            val firstStarted = CountDownLatch(1)
            val unblockFirst = CountDownLatch(1)
            val firstCancelled = AtomicBoolean(false)
            val restoredDone = CountDownLatch(1)

            val asyncCache =
                CityMeshCache(
                    frame = worldFrame,
                    buildScope = workerScope,
                    requestRender = { restoredDone.countDown() },
                    onOutOfMemory = {},
                    buildMesh = { key, lon, lat, b, f, fp, check ->
                        if (blockFirst.compareAndSet(true, false)) {
                            firstStarted.countDown()
                            unblockFirst.await(3, TimeUnit.SECONDS)
                            try {
                                check()
                            } catch (e: CancellationException) {
                                firstCancelled.set(true)
                                throw e
                            }
                        }
                        DetailedMesher.build(key, lon, lat, b, f, fp, check)
                    },
                )

            // Start job 1 with glass ON, then remove glass while job 1 is in-flight.
            asyncCache.update(listOf(dataFull), GlassSnapshot(1, glassFp), low = false, frameNo = 1L)
            assertTrue(firstStarted.await(3, TimeUnit.SECONDS))
            asyncCache.update(listOf(dataFull), GlassSnapshot(2, GlassFootprints.EMPTY), low = false, frameNo = 2L)
            unblockFirst.countDown()
            assertTrue(restoredDone.await(3, TimeUnit.SECONDS))
            assertTrue("Obsolete glass job must be cancelled when glass is removed", firstCancelled.get())
            assertEquals(10, asyncCache[cell1.key]!!.triangles)

            // Start a build on dataSplit, then pan away (empty wanted list) and verify immediate cancellation.
            val panStarted = CountDownLatch(1)
            val panUnblock = CountDownLatch(1)
            val panCancelled = AtomicBoolean(false)
            val idleStarted = CountDownLatch(1)
            val idleUnblock = CountDownLatch(1)
            val idleCancelled = AtomicBoolean(false)
            val resumeDone = CountDownLatch(1)
            val phase = AtomicInteger(0)

            val toggleCache =
                CityMeshCache(
                    frame = worldFrame,
                    buildScope = workerScope,
                    requestRender = { if (phase.get() == 2) resumeDone.countDown() },
                    onOutOfMemory = {},
                    buildMesh = { key, lon, lat, b, f, fp, check ->
                        when (phase.get()) {
                            0 -> {
                                panStarted.countDown()
                                panUnblock.await(3, TimeUnit.SECONDS)
                                try {
                                    check()
                                } catch (e: CancellationException) {
                                    panCancelled.set(true)
                                    throw e
                                }
                            }
                            1 -> {
                                idleStarted.countDown()
                                idleUnblock.await(3, TimeUnit.SECONDS)
                                try {
                                    check()
                                } catch (e: CancellationException) {
                                    idleCancelled.set(true)
                                    throw e
                                }
                            }
                        }
                        DetailedMesher.build(key, lon, lat, b, f, fp, check)
                    },
                )

            toggleCache.update(listOf(dataSplit), snapOff, low = false, frameNo = 1L)
            assertTrue(panStarted.await(3, TimeUnit.SECONDS))
            toggleCache.update(emptyList(), snapOff, low = false, frameNo = 2L) // panned away
            assertEquals(0, toggleCache.activeJobCount)
            panUnblock.countDown()

            phase.set(1)
            toggleCache.update(listOf(dataSplit), snapOff, low = false, frameNo = 3L)
            assertTrue(idleStarted.await(3, TimeUnit.SECONDS))
            toggleCache.idle() // 3D buildings switched off
            assertEquals(0, toggleCache.activeJobCount)
            idleUnblock.countDown()

            // Switch 3D buildings back on: builds cleanly.
            phase.set(2)
            toggleCache.update(listOf(dataSplit), snapOff, low = false, frameNo = 4L)
            assertTrue(resumeDone.await(3, TimeUnit.SECONDS))
            assertTrue(panCancelled.get())
            assertTrue(idleCancelled.get())
            assertEquals(20, toggleCache[cell2.key]!!.triangles)
            toggleCache.release()
            asyncCache.release()
        } finally {
            workerScope.cancel()
            executor.shutdownNow()
        }
    }

    @Test
    fun realBernAndZurichAssetsHideStationBuildingsAndKeepAdjacentCityBlocks() {
        val dir =
            listOf("build/santiagoAssets/public", "apps/android/app/build/santiagoAssets/public", "apps/web/dist")
                .mapNotNull(::repoFile)
                .firstOrNull { File(it, "stations3d/exterior/index.json").isFile }
        assumeTrue("Station assets not generated locally", dir != null)
        val root = dir!!
        val entries = root.listFiles()!!
        val pack = entries.single { it.name.startsWith("platforms-") && it.extension == "bin" }
        val platforms = GZIPInputStream(pack.inputStream()).use { Platforms.decode(it.readBytes()) }
        val assets =
            StationAssets(
                platforms,
                File(root, "stations3d").list()!!.first { it.startsWith("layouts-") },
                "station-ghosts",
            ) { name ->
                File(root, name).readText()
            }

        val bern = assets.load("bern")!!
        val bernFp = GlassFootprints.of(listOf(bern))
        assertEquals(1, bernFp.stationCount)

        fun bernAt(east: Double, north: Double) =
            bernFp.containsLonLat(bern.frame.longitude(east), bern.frame.latitude(north))

        // Inside Bern glass station (main hall, Bollwerk tower, Grosse Schanze / University, PostAuto canopies,
        // Welle7).
        assertTrue("Bern main hall", bernAt(65.0, 10.0))
        assertTrue("Bern Bollwerk wing", bernAt(80.0, 88.0))
        assertTrue("Bern west hall building", bernAt(-139.6, -25.0))
        assertTrue("Bern Grosse Schanze / University", bernAt(-20.0, 145.0))
        assertTrue("Bern PostAuto canopies", bernAt(-46.5, 10.0))
        assertTrue("Bern Welle7", bernAt(-217.0, -98.0))

        // Adjacent Bern city blocks outside the glass station must stay opaque.
        assertFalse("Bahnhofplatz / Schweizerhof", bernAt(45.0, -95.0))
        assertFalse("Heiliggeistkirche / Spitalgasse", bernAt(135.0, -35.0))

        // Real Bern adjacent tile (Bubenbergplatz / Burgerspital / Schweizerhof, 6 buildings) if cached locally.
        repoFile("apps/android/build/buildings-extra/data/sb3_0-11-630-1166.b3dm")?.let { bernTileFile ->
            val cell = BuildingCell(sb3Dataset, 630, 1166)
            val decoded = CellBuildings.of(B3dm.parse(bernTileFile.readBytes()), worldFrame)
            val oLon = (cell.west + cell.east) * 0.5
            val oLat = (cell.south + cell.north) * 0.5
            val unmasked = DetailedMesher.build(cell.key, oLon, oLat, decoded, worldFrame, GlassFootprints.EMPTY)!!
            val masked = DetailedMesher.build(cell.key, oLon, oLat, decoded, worldFrame, bernFp)!!
            assertEquals(
                "Adjacent Bubenbergplatz/Burgerspital blocks must not be falsely cleared",
                0,
                masked.hiddenPieces,
            )
            assertEquals(unmasked.triangles, masked.triangles)
        }

        // Real Zürich HB main hall tile (1 building in 5 disconnected pieces) if cached locally.
        val zurich = assets.load("zurich")!!
        val zurichFp = GlassFootprints.of(listOf(zurich))
        repoFile("apps/android/build/buildings-extra/data/sb3_0-11-1329-1610.b3dm")?.let { zhTileFile ->
            val cell = BuildingCell(sb3Dataset, 1329, 1610)
            val decoded = CellBuildings.of(B3dm.parse(zhTileFile.readBytes()), worldFrame)
            val oLon = (cell.west + cell.east) * 0.5
            val oLat = (cell.south + cell.north) * 0.5
            val unmasked = DetailedMesher.build(cell.key, oLon, oLat, decoded, worldFrame, GlassFootprints.EMPTY)!!
            val masked = DetailedMesher.build(cell.key, oLon, oLat, decoded, worldFrame, zurichFp)
            assertTrue(
                "Zürich HB main hall must be suppressed under glass",
                masked == null || masked.triangles < unmasked.triangles / 4,
            )
            val restored = DetailedMesher.build(cell.key, oLon, oLat, decoded, worldFrame, GlassFootprints.EMPTY)!!
            assertEquals(unmasked.triangles, restored.triangles)
        }
    }
}
