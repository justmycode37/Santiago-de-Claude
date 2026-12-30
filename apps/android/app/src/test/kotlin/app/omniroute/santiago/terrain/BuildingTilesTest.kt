package app.omniroute.santiago.terrain

import java.io.File
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Assume.assumeTrue
import org.junit.Test

/**
 * swissBUILDINGS3D on the terrain view, against a real cell: shared/fixtures/swissbuildings3d-sb3_0-11-1320-1630.b3dm
 * (Zürich, 2 Draco meshes; the expected numbers are Google's draco3d decoding the same bytes, as the web app does).
 */
class BuildingTilesTest {
    @get:org.junit.Rule val sceneRules = app.omniroute.santiago.kante.SharedRules.use()

    private fun fixture(): ByteArray? {
        var dir: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (dir != null) {
            val f = File(dir, "shared/fixtures/swissbuildings3d-sb3_0-11-1320-1630.b3dm")
            if (f.isFile) return f.readBytes()
            dir = dir.parentFile
        }
        return null
    }

    private fun tile(): B3dm {
        val bytes = fixture()
        assumeTrue("fixture not found", bytes != null)
        return B3dm.parse(bytes!!)
    }

    @Test
    fun decodesTheRealCellAsDraco3dDoes() {
        val t = tile()
        assertEquals(2, t.primitives.size)
        val expect =
            listOf(
                doubleArrayOf(
                    688.0,
                    -36590.34,
                    19549.79,
                    13619.96,
                    -2.896,
                    -23.455,
                    4.714,
                    40.991,
                    -19.458,
                    4.913,
                    39.608,
                    -20.129,
                    5.421,
                ),
                doubleArrayOf(
                    588.0,
                    47522.36,
                    -27150.25,
                    17095.27,
                    84.071,
                    -61.042,
                    11.836,
                    49.596,
                    -39.795,
                    -4.801,
                    51.509,
                    -34.73,
                    -4.801,
                ),
            )
        t.primitives.forEachIndexed { k, p ->
            val m = BuildingDraco.decode(t.bytes, p.offset, p.length)
            val e = expect[k]
            assertEquals(e[0].toInt(), m.triangleCount)
            val sums = DoubleArray(3)
            for (c in 0 until m.indices.size) for (j in 0..2) sums[j] += m.positions[m.indices[c] * 3 + j]
            for (j in 0..2) assertEquals(e[1 + j], sums[j], 0.5)
            val corners = intArrayOf(0, 100, m.indices.size - 1)
            for ((n, c) in corners.withIndex()) for (j in 0..2) assertEquals(
                e[4 + n * 3 + j],
                m.positions[m.indices[c] * 3 + j].toDouble(),
                0.002,
            )
        }
    }

    @Test
    fun aDamagedStreamIsLeftOutNotGuessed() {
        val t = tile()
        val p = t.primitives[0]
        // (Only the positions are read: the normals and batch ids after them are not needed.)
        for (cut in listOf(11, 40, p.length / 4, p.length / 3)) {
            try {
                BuildingDraco.decode(t.bytes, p.offset, cut)
                fail("decoded $cut bytes")
            } catch (_: DracoUnsupported) {}
        }
        val noise = t.bytes.copyOf()
        for (i in p.offset + 30 until p.offset + p.length step 7) noise[i] = (noise[i].toInt() xor 0x5A).toByte()
        try {
            BuildingDraco.decode(noise, p.offset, p.length)
        } catch (_: DracoUnsupported) {}
        try {
            B3dm.parse(ByteArray(40))
            fail()
        } catch (_: DracoUnsupported) {}
    }

    @Test
    fun measuredHeightsAndPlaceMatchTheBatchTable() {
        val t = tile()
        val frame = WorldFrame(47.3975, 8.5263)
        val c = CellBuildings.of(t, frame)
        // Each face once (the stream has both sides).
        assertTrue(c.triangleCount in 500..688)
        // The batch table's measured heights: 24.16 m and 20.53 m (and a 0.2 m open structure with no mesh).
        val heights =
            (0 until c.pieces)
                .map { pc -> (c.h.indices.filter { c.pieceOf[it] == pc }.maxOf { c.h[it] }) - c.pieceMin[pc] }
                .sortedDescending()
        assertEquals(24.16, heights[0], 0.6)
        assertTrue(heights.any { kotlin.math.abs(it - 20.53) < 0.6 })
        // The tiles' heights are the batch table's own: the tall one's roof at DACH_MAX 484.27 m.
        assertEquals(484.27, c.h.max(), 0.05)
        // Where: the batch table's 47.39751 N, 8.52595 E for the tall one.
        val tall =
            (0 until c.pieces).maxBy { pc ->
                c.h.indices.filter { c.pieceOf[it] == pc }.maxOf { c.h[it] } - c.pieceMin[pc]
            }
        val idx = c.h.indices.filter { c.pieceOf[it] == tall }
        val lon = frame.lon(idx.map { c.x[it] }.average())
        val lat = frame.lat(idx.map { c.y[it] }.average())
        assertEquals(47.39751, lat, 0.0003)
        assertEquals(8.52595, lon, 0.0004)
        // Feet: at most eight, at the piece's lowest.
        for (pc in 0 until c.pieces) {
            assertTrue(c.pieceFeet[pc].size in 1..8)
            for (i in c.pieceFeet[pc]) assertTrue(c.h[i] - c.pieceMin[pc] <= CellBuildings.FOOT_ABOVE)
        }
    }

    @Test
    fun groundsOnTheDrawnLandOrNotAtAll() {
        val t = tile()
        val frame = WorldFrame(47.3975, 8.5263)
        val c = CellBuildings.of(t, frame)
        assertNull(c.ground(frame, { _, _ -> null }))
        val v = c.ground(frame, { _, _ -> 400.0 })
        assertNotNull(v)
        v!!
        assertEquals(c.triangleCount * 3 * BuildingMesh.STRIDE, v.size)
        var minFoot = Double.MAX_VALUE
        var maxTop = 0.0
        for (i in v.indices step BuildingMesh.STRIDE) {
            val h = frame.height(v[i + 2].toDouble(), v[i + 1].toDouble())
            minFoot = minOf(minFoot, h)
            maxTop = maxOf(maxTop, frame.height((v[i + 2] + v[i + 3]).toDouble(), v[i + 1].toDouble()))
            assertTrue(v[i + 3] >= -0.01f)
            assertTrue(v[i + 4] in 0.5f..1.1f)
        }
        assertEquals(394.0, minFoot, 0.05) // walls 6 m into the land
        assertEquals(424.16, maxTop, 0.7) // the tall one's top: 400 m land + its measured 24.2 m
        // Land falling away: the foot goes where it is lowest under the lowest corners.
        val slope = c.ground(frame, { x, _ -> 400.0 + x * 0.1 })!!
        assertTrue(slope.isNotEmpty())
    }

    @Test
    fun cellsAreAddressedAsTheWebDoes() {
        val sb3 =
            BuildingDataset(
                "sb3_0",
                "https://example.invalid/20261116/sb3_0/",
                doubleArrayOf(0.1124855278350822, 0.7996693598163742, 0.1688218613180878, 0.8342953819889662),
                11,
            )
        val sb2 =
            BuildingDataset(
                "sb2_0",
                "https://example.invalid/20261116/sb2_0/",
                doubleArrayOf(0.1040118274090453, 0.8005554534866727, 0.1831240027021035, 0.8241716096914917),
                9,
            )
        val zhb = BuildingCells.around(listOf(sb3), 8.5402, 47.3782, 1.0).first()
        assertEquals("sb3_0/1329/1610", zhb.key)
        assertEquals("https://example.invalid/20261116/sb3_0/11/1329/1610.b3dm", zhb.url)
        assertEquals("sb2_0/76/246", BuildingCells.around(listOf(sb2), 6.6323, 46.5197, 1.0).first().key)
        val many = BuildingCells.around(listOf(sb3, sb2), 8.5402, 47.3782, 1100.0)
        assertTrue(many.size in 100..400)
        for (k in 1 until many.size) assertTrue(
            BuildingCells.distance(many[k - 1], 8.5402, 47.3782) <= BuildingCells.distance(many[k], 8.5402, 47.3782),
        )
        assertTrue(BuildingCells.around(listOf(sb3), 2.35, 48.85, 1000.0).isEmpty()) // Paris: outside
        assertEquals(1100.0, BuildingCells.radius(16.0, false), 1e-9)
        assertEquals(420.0, BuildingCells.radius(19.0, false), 1e-9)
        assertEquals(1500.0, BuildingCells.radius(14.0, false), 1e-9)
        assertEquals(300.0, BuildingCells.radius(16.0, true), 1e-9)
    }

    @Test
    fun readsTheDatasetsFromTheTilesets() {
        val root =
            """{"root":{"children":[{"content":{"uri":"20261116/sb2_0/tileset.json"}},{"content":{"uri":"20261116/sb3_0/tileset.json"}},{"content":{"uri":"../evil/x/tileset.json"}}]}}"""
        val list = BuildingCells.datasetTilesets(root)
        assertEquals(listOf("sb2_0", "sb3_0"), list.map { it.first })
        assertEquals(BUILDINGS_BASE + "20261116/sb3_0/tileset.json", list[1].second)
        val ds =
            BuildingCells.dataset(
                "sb3_0",
                list[1].second,
                """{"root":{"boundingVolume":{"region":[0.1124855278350822,0.7996693598163742,0.1688218613180878,0.8342953819889662,186.5,3705.0]}}}""",
            )!!
        assertEquals(11, ds.level)
        assertEquals(BUILDINGS_BASE + "20261116/sb3_0/", ds.base)
        assertNull(
            BuildingCells.dataset("sb9_0", list[1].second, """{"root":{"boundingVolume":{"region":[0,0,1,1]}}}"""),
        )
    }

    @Test
    fun visibilityFollowsZoomAndTilt() {
        assertEquals(0f, BuildingRules.visibility(14.5, 60.0))
        assertEquals(0.5f, BuildingRules.visibility(15.0, 60.0))
        assertEquals(0.5f, BuildingRules.visibility(17.0, 9.5))
        assertEquals(0f, BuildingRules.visibility(17.0, 3.0))
        assertEquals(1f, BuildingRules.visibility(16.0, 45.0))
        assertEquals(0.84375f, BuildingRules.visibility(15.25, 60.0))
    }

    @Test
    fun sourceRemembersEmptyCellsRetriesFailuresAndStopsWhenClosed() {
        val bytes = fixture()
        assumeTrue(bytes != null)
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)
        var now = 0L
        val asked = HashMap<String, Int>()
        val root = """{"root":{"children":[{"content":{"uri":"r/sb3_0/tileset.json"}}]}}"""
        val ts =
            """{"root":{"boundingVolume":{"region":[0.1124855278350822,0.7996693598163742,0.1688218613180878,0.8342953819889662]}}}"""
        var failNext = true
        val src =
            BuildingSource(
                scope,
                { url, _ ->
                    asked[url] = (asked[url] ?: 0) + 1
                    when {
                        url.endsWith("v1/tileset.json") -> Fetched.Bytes(root.toByteArray())
                        url.endsWith("sb3_0/tileset.json") -> Fetched.Bytes(ts.toByteArray())
                        url.endsWith("1320/1630.b3dm") ->
                            if (failNext) {
                                failNext = false
                                throw java.io.IOException("offline")
                            } else Fetched.Bytes(bytes!!)
                        else -> Fetched.Absent
                    }
                },
                WorldFrame(47.3975, 8.5263),
                { false },
                {},
                { now },
                { _, _ -> },
            )
        assertTrue(src.want(8.5263, 47.3975, 200.0).isEmpty()) // tilesets first
        assertTrue(src.want(8.5263, 47.3975, 200.0).isEmpty()) // the cell failed (offline)
        val emptyCells = asked.filterKeys { it.endsWith(".b3dm") && !it.endsWith("1320/1630.b3dm") }
        src.want(8.5263, 47.3975, 200.0)
        // Empty responses free slots for more distant cells. Every earlier 403 must stay at one read.
        assertTrue(emptyCells.isNotEmpty())
        val after = asked.filterKeys { it.endsWith(".b3dm") && !it.endsWith("1320/1630.b3dm") }
        assertTrue(after.keys.containsAll(emptyCells.keys))
        assertTrue(after.values.all { it == 1 })
        assertEquals(1, asked.getValue(BUILDINGS_BASE + "r/sb3_0/11/1320/1630.b3dm"))
        now += BuildingRules.RETRY_MS + 1
        src.want(8.5263, 47.3975, 200.0)
        val ready = src.want(8.5263, 47.3975, 200.0)
        assertEquals(listOf("sb3_0/1320/1630"), ready.map { it.cell.key })
        assertEquals(1, asked.getValue(BUILDINGS_BASE + "tileset.json"))
        src.close()
        assertTrue(src.want(8.5263, 47.3975, 200.0).isEmpty())
        scope.cancel()
    }

    @Test
    fun tilesetsThatNeverLoadStopTheBuildingsForTheVisit() {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)
        var now = 0L
        var asks = 0
        val src =
            BuildingSource(
                scope,
                { _, _ ->
                    asks++
                    throw java.io.IOException("down")
                },
                WorldFrame(47.0, 8.0),
                { true },
                {},
                { now },
                { _, _ -> },
            )
        repeat(10) {
            src.want(8.0, 47.0, 300.0)
            now += 61_000
        }
        assertEquals(3, asks)
        assertTrue(src.disabled)
        src.retryFailed()
        src.want(8.0, 47.0, 300.0)
        assertEquals(4, asks)
        scope.cancel()
    }

    @Test
    fun bernStationPortraitKeepsTheForegroundAndExtendsNorthOfTheTracks() {
        val sb3 =
            BuildingDataset(
                "sb3_0",
                "https://example.invalid/20261116/sb3_0/",
                doubleArrayOf(0.1124855278350822, 0.7996693598163742, 0.1688218613180878, 0.8342953819889662),
                11,
            )
        val frame = WorldFrame(46.94879, 7.43910)
        val radius = BuildingCells.radius(15.4, saver = false)
        val cam = TerrainCamera(0.0, 0.0, frame.z(540.0, 0.0), zoom = 15.4, pitchDeg = 55.0, bearingDeg = 0.0)
        val view = BuildingView(frame, cam, 1080, 2400, 2.625f, radius)
        val scratch = DoubleArray(3)
        val cells = BuildingCells.around(listOf(sb3), view.lon, view.lat, radius)
        val ranked =
            cells
                .sortedBy {
                    view.measure(frame, it, false, scratch)
                    scratch[0]
                }
                .take(BuildingRules.maxCells(false))
        val projector = Projector(cam.viewProjection(1080, 2400, 2.625f), 1080, 2400)
        val columns = 1 shl sb3.level
        fun groundCell(px: Int, py: Int): Int {
            val xy = requireNotNull(projector.ground(px.toDouble(), py.toDouble(), cam.targetZ))
            val lon = Math.toRadians(frame.lon(xy[0]))
            val lat = Math.toRadians(frame.lat(xy[1]))
            val x = ((lon - sb3.region[0]) * columns / (sb3.region[2] - sb3.region[0])).toInt()
            val y = ((lat - sb3.region[1]) * columns / (sb3.region[3] - sb3.region[1])).toInt()
            return y * columns + x
        }
        // Count projected ground area independently of the ranking function.
        // The 64 cells with most points are an upper bound on possible coverage
        // at this budget, even allowing a disjoint set and unlimited load radius.
        val samples = mutableMapOf<Int, Int>()
        for (y in 5 until 2400 step 10) for (x in 5 until 1080 step 10) {
            val cell = groundCell(x, y)
            samples[cell] = (samples[cell] ?: 0) + 1
        }
        val best = samples.values.sortedDescending().take(ranked.size).sum()
        val chosen = ranked.map { it.y * columns + it.x }.toSet()
        val covered = chosen.sumOf { samples[it] ?: 0 }
        assertTrue("only $covered of $best possible ground samples", covered >= best * 0.99)
        for (y in 1200..2300 step 100) assertTrue("missing foreground at y=$y", groundCell(540, y) in chosen)
        val north = ranked.maxOf { frame.y((it.south + it.north) * 0.5) / view.stretch }
        assertTrue("far edge $north m", north >= 800.0)
    }

    @Test
    fun bernTiltedViewPrioritizesVisibleFrustumOverOffscreenCircle() {
        val sb3 =
            BuildingDataset(
                "sb3_0",
                "https://example.invalid/20261116/sb3_0/",
                doubleArrayOf(0.1124855278350822, 0.7996693598163742, 0.1688218613180878, 0.8342953819889662),
                11,
            )
        val bernLon = 7.4415
        val bernLat = 46.9475
        val frame = WorldFrame(bernLat, bernLon)
        val radius = BuildingCells.radius(15.4, saver = false)
        val cam = TerrainCamera(0.0, 0.0, frame.z(540.0, 0.0), zoom = 15.4, pitchDeg = 55.0, bearingDeg = 0.0)
        val view = BuildingView(frame, cam, widthPx = 1080, heightPx = 2400, density = 3f, radius = radius)
        val scratch = DoubleArray(3)

        val circular64 = BuildingCells.around(listOf(sb3), bernLon, bernLat, radius).take(64)
        // Compare the actual viewport at ground level, independently of the
        // conservative relief/overhang envelope used to keep existing cells.
        val projector = Projector(cam.viewProjection(1080, 2400, 3f), 1080, 2400)
        fun onScreen(c: BuildingCell): Boolean {
            val corners =
                listOf(c.west, c.east).flatMap { lon ->
                    listOf(c.south, c.north).mapNotNull { lat ->
                        projector.project(frame.x(lon), frame.y(lat), cam.targetZ)
                    }
                }
            return corners.any { it[0] > 0 } &&
                corners.any { it[0] < 1080 } &&
                corners.any { it[1] > 0 } &&
                corners.any { it[1] < 2400 }
        }
        val offscreenInCircle = circular64.count { !onScreen(it) }
        assertTrue(
            "expected wide offscreen waste in portrait circle, got $offscreenInCircle/64",
            offscreenInCircle >= 18,
        )

        val pool = ArrayList<BuildingCell>()
        BuildingCells.collectAround(listOf(sb3), bernLon, bernLat, radius, pool)
        val ranked64 =
            pool
                .map { c ->
                    val vis = view.measure(frame, c, active = false, scratch)
                    Triple(c, vis, scratch[0])
                }
                .sortedWith(compareBy<Triple<BuildingCell, Boolean, Double>> { !it.second }.thenBy { it.third })
                .take(64)
        assertTrue("top 64 must all be visible on screen", ranked64.all { it.second })
        assertTrue("off-screen cells must not consume the portrait budget", ranked64.all { onScreen(it.first) })

        fun northMetres(c: BuildingCell) = frame.y((c.south + c.north) * 0.5) / view.stretch
        val circularNorth = circular64.maxOf(::northMetres)
        val frustumNorth = ranked64.maxOf { northMetres(it.first) }
        assertTrue(
            "frustum reach $frustumNorth m should far exceed circular $circularNorth m",
            frustumNorth > circularNorth * 1.7 && frustumNorth > 900.0,
        )

        // Frustum hysteresis keeps an already-active edge cell across small rotations without promoting cold offscreen
        // cells.
        val edgeCell = pool.first { c ->
            !view.measure(frame, c, active = false, scratch) && view.measure(frame, c, active = true, scratch)
        }
        assertFalse(view.measure(frame, edgeCell, active = false, scratch))
        assertTrue(view.measure(frame, edgeCell, active = true, scratch))
        assertEquals(0.8, BuildingView.angleDelta(359.6, 0.4), 1e-9)
    }
}
