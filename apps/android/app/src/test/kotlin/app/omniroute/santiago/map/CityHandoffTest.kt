package app.omniroute.santiago.map

import app.omniroute.santiago.terrain.BuildingCell
import app.omniroute.santiago.terrain.BuildingCellData
import app.omniroute.santiago.terrain.BuildingDataset
import app.omniroute.santiago.terrain.BuildingRules
import app.omniroute.santiago.terrain.CellBuildings
import app.omniroute.santiago.terrain.WorldFrame
import kotlin.coroutines.CoroutineContext
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNotSame
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/** The detailed buildings and MapLibre's blocks changing places: an area always shows one of the two. */
class CityHandoffTest {
    private val region =
        doubleArrayOf(Math.toRadians(5.9), Math.toRadians(45.8), Math.toRadians(10.6), Math.toRadians(47.9))
    private val sb3 = BuildingDataset("sb3_0", "x/", region, 11)
    private val sb2 = BuildingDataset("sb2_0", "y/", region, 9)

    private fun block(x0: Int, y0: Int, width: Int, height: Int, dataset: BuildingDataset = sb3): List<BuildingCell> =
        (0 until height).flatMap { j -> (0 until width).map { i -> BuildingCell(dataset, x0 + i, y0 + j) } }

    // ---- how a cell comes and goes ----

    @Test
    fun aFarCellFadesInAtFullHeightOverTheBlocks() {
        val h = CityHandoff()
        assertTrue(h.step("a", wanted = true, hidden = false, near = false, now = 1_000, animate = true))
        assertEquals(1f, h.lift, 0f)
        assertEquals(0f, h.alpha, 0f)
        assertFalse(h.settled)
        assertTrue(h.moving)
        h.step(
            "a",
            wanted = true,
            hidden = false,
            near = false,
            now = 1_000 + (DetailedRules.FADE_MS / 2).toLong(),
            animate = true,
        )
        assertEquals(1f, h.lift, 0f)
        assertEquals(0.5f, h.alpha, 0.01f)
        assertFalse("the blocks stay until it is whole", h.settled)
        h.step(
            "a",
            wanted = true,
            hidden = false,
            near = false,
            now = 1_000 + DetailedRules.FADE_MS.toLong(),
            animate = true,
        )
        assertEquals(1f, h.alpha, 0f)
        assertTrue(h.settled)
        assertFalse(h.moving)
    }

    @Test
    fun aNearCellRisesOutOfTheGround() {
        val h = CityHandoff()
        h.step("a", wanted = true, hidden = false, near = true, now = 0, animate = true)
        assertEquals(0f, h.lift, 0f)
        assertEquals(DetailedRules.arrival(0.0), h.alpha, 0f)
        var last = 0f
        val whole = BuildingRules.RISE_MS.toInt()
        for (t in 50 until whole step 50) {
            // (near or not later on: it goes on as it began)
            h.step("a", wanted = true, hidden = false, near = t % 100 == 0, now = t.toLong(), animate = true)
            assertTrue("rises steadily", h.lift >= last && h.lift < 1f)
            last = h.lift
            assertFalse("the blocks stay until it is whole", h.settled)
            assertTrue(h.moving)
        }
        h.step("a", wanted = true, hidden = false, near = true, now = whole + 20L, animate = true)
        assertEquals(1f, h.lift, 0f)
        assertEquals(1f, h.alpha, 0f)
        assertTrue(h.settled)
        assertFalse(h.moving)
    }

    @Test
    fun aCellWhoseBlocksAreHiddenIsSimplyThere() {
        val h = CityHandoff()
        // (after a lost context or a trim: nothing stands under it, so there is nothing to come in over)
        assertTrue(h.step("a", wanted = true, hidden = true, near = true, now = 0, animate = true))
        assertEquals(1f, h.lift, 0f)
        assertEquals(1f, h.alpha, 0f)
        assertTrue(h.settled)
        assertFalse(h.moving)
    }

    @Test
    fun aCellNobodyWantsStaysWholeWhileItsBlocksAreHidden() {
        val h = CityHandoff()
        h.step("a", wanted = true, hidden = false, near = false, now = 0, animate = true)
        h.step("a", wanted = true, hidden = false, near = false, now = 1_000, animate = true)
        assertTrue(h.settled)
        // The camera moved on, but the filter that brings the blocks back is not drawn yet.
        for (t in 1_100..3_000 step 100) {
            assertTrue(h.step("a", wanted = false, hidden = true, near = false, now = t.toLong(), animate = true))
            assertEquals(1f, h.alpha, 0f)
            assertEquals(1f, h.lift, 0f)
            assertFalse("not part of the next hole", h.settled)
        }
        // The blocks are back: it fades out over them and is gone.
        assertTrue(h.step("a", wanted = false, hidden = false, near = false, now = 3_100, animate = true))
        assertTrue(h.alpha < 1f && h.alpha > 0f)
        assertEquals(1f, h.lift, 0f)
        assertTrue(h.moving)
        assertFalse(
            h.step(
                "a",
                wanted = false,
                hidden = false,
                near = false,
                now = 3_100 + DetailedRules.FADE_MS.toLong(),
                animate = true,
            ),
        )
        assertFalse("a" in h)
    }

    @Test
    fun aCellThatComesBackWhileFadingOutFadesInAgainFromWhereItWas() {
        val h = CityHandoff()
        h.step("a", wanted = true, hidden = false, near = true, now = 0, animate = true)
        h.step("a", wanted = true, hidden = false, near = true, now = 1_000, animate = true)
        h.step("a", wanted = false, hidden = false, near = true, now = 1_000, animate = true)
        h.step("a", wanted = false, hidden = false, near = true, now = 1_100, animate = true)
        val low = h.alpha
        assertTrue(low < 1f)
        h.step("a", wanted = true, hidden = false, near = true, now = 1_150, animate = true)
        assertTrue(h.alpha > low)
        assertEquals("no second rise out of the ground", 1f, h.lift, 0f)
    }

    @Test
    fun withAnimationsOffNothingMoves() {
        val h = CityHandoff()
        assertTrue(h.step("a", wanted = true, hidden = false, near = true, now = 0, animate = false))
        assertEquals(1f, h.lift, 0f)
        assertEquals(1f, h.alpha, 0f)
        assertTrue(h.settled)
        assertFalse(h.moving)
        assertFalse(h.step("a", wanted = false, hidden = false, near = true, now = 1, animate = false))
        assertEquals(0, h.size)
    }

    @Test
    fun aCellNeverWantedIsNotKept() {
        val h = CityHandoff()
        assertFalse(h.step("a", wanted = false, hidden = false, near = true, now = 0, animate = true))
        assertEquals(0, h.size)
        h.step("b", wanted = true, hidden = false, near = true, now = 0, animate = true)
        assertEquals(setOf("b"), h.keys())
        h.forget("b")
        assertEquals(0, h.size)
    }

    // ---- where the blocks step aside ----

    @Test
    fun onlyCellsRingedByWholeNeighboursLoseTheirBlocks() {
        assertNull(CityHole.of(emptyList()))
        assertNull("a cell alone has no whole neighbour", CityHole.of(listOf(BuildingCell(sb3, 1000, 700))))
        assertNull(CityHole.of(block(1000, 700, 2, 2)))
        val hole = CityHole.of(block(1000, 700, 3, 3))!!
        val middle = BuildingCell(sb3, 1001, 701)
        assertEquals(1, hole.boxes.size)
        assertEquals(listOf(middle.west, middle.south, middle.east, middle.north), hole.boxes[0].toList())
        // The ring stands in for blocks on the middle cell's edge: all nine stay drawn.
        assertEquals(block(1000, 700, 3, 3).map { it.key }.toSet(), hole.cells)
    }

    @Test
    fun aGapInTheRingKeepsTheBlocksNextToIt() {
        val cells = block(1000, 700, 5, 3).filter { !(it.x == 1004 && it.y == 702) }
        val hole = CityHole.of(cells)!!
        // Of the three in the middle row, the one next to the missing corner keeps its blocks.
        assertEquals(1, hole.boxes.size)
        assertEquals(BuildingCell(sb3, 1001, 701).west, hole.boxes[0][0], 0.0)
        assertEquals(BuildingCell(sb3, 1002, 701).east, hole.boxes[0][2], 0.0)
        assertFalse(BuildingCell(sb3, 1004, 700).key in hole.cells)
        assertTrue(BuildingCell(sb3, 1003, 700).key in hole.cells)
    }

    @Test
    fun cellsSideBySideShareABoxAndRowsMeetExactly() {
        val hole = CityHole.of(block(1000, 700, 6, 4))!!
        assertEquals(2, hole.boxes.size)
        val (lower, upper) = hole.boxes
        assertEquals(BuildingCell(sb3, 1001, 701).west, lower[0], 0.0)
        assertEquals(BuildingCell(sb3, 1004, 701).east, lower[2], 0.0)
        assertEquals("no slit between the rows", lower[3], upper[1], 0.0)
        assertEquals(lower[0], upper[0], 0.0)
        assertEquals(24, hole.cells.size)
    }

    @Test
    fun theSameCellsGiveTheSameHoleWhateverTheirOrder() {
        val cells = block(1000, 700, 6, 5)
        val hole = CityHole.of(cells)!!
        val shuffled = CityHole.of(cells.shuffled(java.util.Random(7)) + cells.take(3))!!
        assertEquals(hole, shuffled)
        assertEquals(hole.hashCode(), shuffled.hashCode())
        assertEquals(hole.cells, shuffled.cells)
        assertNotEquals(hole, CityHole.of(block(1000, 700, 6, 4)))
    }

    @Test
    fun theDatasetsEdgeCountsAsNoNeighbour() {
        // Nothing lies west of column 0 or south of row 0: the corner cell is ringed by the three it has.
        val hole = CityHole.of(block(0, 0, 2, 2))!!
        assertEquals(1, hole.boxes.size)
        assertEquals(BuildingCell(sb3, 0, 0).west, hole.boxes[0][0], 0.0)
        assertEquals(4, hole.cells.size)
    }

    @Test
    fun datasetsDoNotStandInForEachOther() {
        // The same place in the older dataset is another cell: its neighbours do not ring a cell of the newer one.
        val mixed = block(1000, 700, 3, 3).filter { it.x != 1002 } + block(250, 175, 3, 3, sb2)
        val hole = CityHole.of(mixed)!!
        assertEquals(1, hole.boxes.size)
        assertEquals(BuildingCell(sb2, 251, 176).west, hole.boxes[0][0], 0.0)
        assertTrue(hole.cells.all { it.startsWith("sb2_0/") })
    }

    // ---- where the layer goes among the style's ----

    private fun entry(id: String, symbol: Boolean = false, visible: Boolean = true) =
        CityLayerPlace.Entry(id, symbol) { visible }

    @Test
    fun theLayerGoesOverTheRouteAndUnderEveryName() {
        val place =
            CityLayerPlace.of(
                listOf(
                    entry("background"),
                    entry("roads"),
                    entry(BUILDINGS),
                    entry("walk-line"),
                    entry(CityLayerPlace.ROUTE_TOP),
                    entry("place-names", symbol = true),
                ),
            )
        assertEquals(CityLayerPlace.ROUTE_TOP, place.above)
        assertNull(place.below)
    }

    @Test
    fun inSatelliteItStillGoesOverTheRouteNotUnderTheHiddenNames() {
        // The plain map's layers lie under the imagery, their names hidden; the route's lines come before the
        // imagery's own names.
        val place =
            CityLayerPlace.of(
                listOf(
                    entry("background"),
                    entry("roads"),
                    entry("place-names", symbol = true, visible = false),
                    entry("aerial_imagery"),
                    entry("aerial_roads"),
                    entry(BUILDINGS),
                    entry(CityLayerPlace.ROUTE_TOP),
                    entry("aerial_names", symbol = true),
                ),
            )
        assertEquals(CityLayerPlace.ROUTE_TOP, place.above)
    }

    @Test
    fun withoutTheRoutesLinesItFallsBackToTheBlocksThenTheFirstNameShown() {
        val blocks = CityLayerPlace.of(listOf(entry("roads"), entry(BUILDINGS), entry("names", symbol = true)))
        assertEquals(BUILDINGS, blocks.above)
        val names =
            CityLayerPlace.of(
                listOf(
                    entry("roads"),
                    entry("hidden-names", symbol = true, visible = false),
                    entry("aerial_imagery"),
                    entry("aerial_names", symbol = true),
                    entry("more-names", symbol = true),
                ),
            )
        assertNull(names.above)
        assertEquals("aerial_names", names.below)
        val none = CityLayerPlace.of(listOf(entry("roads")))
        assertNull(none.above)
        assertNull(none.below)
    }

    // ---- a cell decoded again keeps its buildings meanwhile ----

    private class Queue : CoroutineDispatcher() {
        val blocks = ArrayList<Runnable>()

        override fun dispatch(context: CoroutineContext, block: Runnable) {
            blocks.add(block)
        }

        fun run() {
            while (blocks.isNotEmpty()) blocks.removeAt(0).run()
        }
    }

    private fun cellData(cell: BuildingCell, frame: WorldFrame): BuildingCellData {
        val lon = (cell.west + cell.east) / 2
        val lat = (cell.south + cell.north) / 2
        val origin = CityOrigin(lon, lat)
        val corners = listOf(-10.0 to -10.0, 10.0 to -10.0, 10.0 to 10.0, -10.0 to 10.0)
        val x = DoubleArray(8) { frame.x(lon) + corners[it % 4].first * origin.stretch }
        val y = DoubleArray(8) { frame.y(lat) + corners[it % 4].second * origin.stretch }
        val z = DoubleArray(8) { if (it < 4) 400.0 else 412.0 }
        val triangles = ArrayList<Int>()
        for (s in 0 until 4) {
            val a = s
            val b = (s + 1) % 4
            triangles += listOf(a, b, b + 4, a, b + 4, a + 4)
        }
        triangles += listOf(4, 5, 6, 4, 6, 7)
        return BuildingCellData(
            cell,
            CellBuildings(x, y, z, triangles.toIntArray(), IntArray(8), doubleArrayOf(400.0), arrayOf(IntArray(0))),
        )
    }

    @Test
    fun aCellDecodedAgainKeepsItsMeshUntilTheNewOneIsBuilt() {
        val frame = WorldFrame(46.8, 8.23)
        val queue = Queue()
        val scope = CoroutineScope(SupervisorJob() + queue)
        try {
            val cache = CityMeshCache(frame, scope, requestRender = {})
            val cell = BuildingCell(sb3, 1000, 700)
            val glass = GlassSnapshot(1, GlassFootprints.EMPTY)
            cache.update(listOf(cellData(cell, frame)), glass, low = false, frameNo = 1L)
            assertNull(cache[cell.key])
            queue.run()
            val first = cache[cell.key]
            assertNotNull(first)
            // The source let the cell go and decoded it again (memory pressure, a pan away and back).
            cache.update(listOf(cellData(cell, frame)), glass, low = false, frameNo = 2L)
            assertSame("its blocks may be hidden: the buildings stay", first, cache[cell.key])
            queue.run()
            assertNotNull(cache[cell.key])
            assertNotSame(first, cache[cell.key])
            cache.release()
        } finally {
            scope.cancel()
        }
    }
}
