package app.omniroute.santiago.map

import app.omniroute.santiago.terrain.CellBuildings
import app.omniroute.santiago.terrain.WorldFrame
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class DetailedBuildingMeshTest {
    private val lon0 = 8.5402
    private val lat0 = 47.3782
    private val frame = WorldFrame(46.8, 8.23)
    private val origin = CityOrigin(lon0, lat0)

    /** World x/y (the frame's) of a point [x], [y] true metres round the origin. */
    private fun wx(x: Double) = frame.x(lon0) + x * origin.stretch

    private fun wy(y: Double) = frame.y(lat0) + y * origin.stretch

    /** Builds CellBuildings from points (x, y, h in metres) and triangles, pieces as given. */
    private fun cell(
        points: List<DoubleArray>,
        triangles: IntArray,
        pieceOf: IntArray = IntArray(points.size),
    ): CellBuildings {
        val pieces = (pieceOf.maxOrNull() ?: 0) + 1
        val min = DoubleArray(pieces) { Double.POSITIVE_INFINITY }
        for ((i, p) in points.withIndex()) if (p[2] < min[pieceOf[i]]) min[pieceOf[i]] = p[2]
        return CellBuildings(
            DoubleArray(points.size) { wx(points[it][0]) },
            DoubleArray(points.size) { wy(points[it][1]) },
            DoubleArray(points.size) { points[it][2] },
            triangles,
            pieceOf,
            min,
            Array(pieces) { IntArray(0) },
        )
    }

    /** A box: 4 foot corners at [foot] heights (sw, se, ne, nw), a flat roof at [roof]; walls, roof and floor. */
    private fun box(
        x0: Double,
        y0: Double,
        x1: Double,
        y1: Double,
        foot: DoubleArray,
        roof: Double,
        base: Int,
    ): Pair<List<DoubleArray>, IntArray> {
        val pts =
            listOf(
                doubleArrayOf(x0, y0, foot[0]),
                doubleArrayOf(x1, y0, foot[1]),
                doubleArrayOf(x1, y1, foot[2]),
                doubleArrayOf(x0, y1, foot[3]),
                doubleArrayOf(x0, y0, roof),
                doubleArrayOf(x1, y0, roof),
                doubleArrayOf(x1, y1, roof),
                doubleArrayOf(x0, y1, roof),
            )
        val t = ArrayList<Int>()
        for (s in 0 until 4) {
            val a = s
            val b = (s + 1) % 4
            t += listOf(a, b, b + 4, a, b + 4, a + 4)
        }
        t += listOf(4, 5, 6, 4, 6, 7) // roof
        t += listOf(0, 2, 1, 0, 3, 2) // floor
        return pts to t.map { it + base }.toIntArray()
    }

    private fun heights(mesh: DetailedCellMesh): List<Double> =
        mesh.parts.flatMap { p -> (0 until p.vertexCount).map { p.positions[it * 4 + 2] * mesh.scale } }

    @Test
    fun aHouseOnASlopeStandsOnTheFlatMapWithAllItsWalls() {
        // The ground falls 4 m across the house: its uphill walls' feet are 4 m over its lowest corner.
        val (pts, tris) = box(-6.0, -5.0, 6.0, 5.0, doubleArrayOf(500.0, 502.0, 504.0, 502.0), 515.0, 0)
        val mesh = DetailedMesher.build("t", lon0, lat0, cell(pts, tris), frame)
        assertNotNull(mesh)
        mesh!!
        // The floor (all on the ground now) is left out: 8 wall and 2 roof triangles.
        assertEquals(10, mesh.triangles)
        val hs = heights(mesh).map { Math.round(it * 100) / 100.0 }.toSet()
        assertEquals(setOf(0.0, 15.0), hs)
        assertEquals(15.0, mesh.top, 0.02)
        assertEquals(-6.0, mesh.minX, 0.02)
        assertEquals(6.0, mesh.maxX, 0.02)
        assertEquals(-5.0, mesh.minY, 0.02)
        assertEquals(5.0, mesh.maxY, 0.02)
    }

    @Test
    fun aSetBackStoreyKeepsStandingOnTheLowerRoof() {
        val (low, lowT) = box(-10.0, -10.0, 10.0, 10.0, doubleArrayOf(400.0, 400.0, 400.0, 400.0), 410.0, 0)
        val (up, upT) = box(-4.0, -4.0, 4.0, 4.0, doubleArrayOf(410.0, 410.0, 410.0, 410.0), 420.0, low.size)
        val mesh = DetailedMesher.build("t", lon0, lat0, cell(low + up, lowT + upT), frame)!!
        val hs = heights(mesh).map { Math.round(it * 100) / 100.0 }
        assertTrue("the set-back storey's feet stay at 10 m", hs.count { it == 10.0 } >= 8)
        assertTrue(hs.contains(20.0))
        assertTrue(hs.contains(0.0))
    }

    @Test
    fun groundPlaneFitsFeetAndIgnoresSetBacks() {
        val xs = doubleArrayOf(0.0, 10.0, 10.0, 0.0, 3.0, 7.0)
        val ys = doubleArrayOf(0.0, 0.0, 10.0, 10.0, 5.0, 5.0)
        val zs = DoubleArray(6) { 0.1 * xs[it] + 0.05 * ys[it] }
        zs[4] = 9.0
        zs[5] = 9.5 // feet of a storey on a roof
        val plane = DoubleArray(3)
        DetailedMesher.fitGround(intArrayOf(0, 1, 2, 3, 4, 5), 0, 6, xs, ys, zs, plane)
        assertEquals(0.0, plane[0], 1e-6)
        assertEquals(0.1, plane[1], 1e-6)
        assertEquals(0.05, plane[2], 1e-6)
    }

    @Test
    fun bigCellsAreSplitIntoPartsOf16BitIndices() {
        val pts = ArrayList<DoubleArray>()
        val tris = ArrayList<Int>()
        // 30 000 separate upright triangles (90 000 corners): two parts at least.
        for (i in 0 until 30_000) {
            val x = (i % 300) * 2.0 - 300
            val y = (i / 300) * 2.0 - 100
            val b = pts.size
            pts += doubleArrayOf(x, y, 600.0)
            pts += doubleArrayOf(x + 1, y, 600.0)
            pts += doubleArrayOf(x, y, 605.0)
            tris += listOf(b, b + 1, b + 2)
        }
        val pieceOf = IntArray(pts.size) { it / 3 }
        val mesh = DetailedMesher.build("t", lon0, lat0, cell(pts, tris.toIntArray(), pieceOf), frame)!!
        assertTrue(mesh.parts.size >= 2)
        assertEquals(30_000, mesh.triangles)
        assertEquals(30_000 * 3, mesh.parts.sumOf { it.indices.size })
        for (p in mesh.parts) {
            assertTrue(p.vertexCount <= DetailedMesher.MAX_VERTICES)
            for (k in p.indices) assertTrue((k.toInt() and 0xFFFF) < p.vertexCount)
        }
    }

    @Test
    fun quantizationKeepsCentimetres() {
        val pts =
            listOf(
                doubleArrayOf(123.456, -78.912, 300.0),
                doubleArrayOf(130.0, -78.912, 300.0),
                doubleArrayOf(123.456, -78.912, 312.34),
            )
        val mesh = DetailedMesher.build("t", lon0, lat0, cell(pts, intArrayOf(0, 1, 2)), frame)!!
        val p = mesh.parts[0]
        assertEquals(123.456, p.positions[0] * mesh.scale, 0.006)
        assertEquals(-78.912, p.positions[1] * mesh.scale, 0.006)
        assertEquals(12.34, p.positions[10] * mesh.scale, 0.006)
    }

    @Test
    fun buildingsUnderAGlassStationAreLeftOut() {
        val (a, aT) = box(-30.0, -10.0, -10.0, 10.0, doubleArrayOf(400.0, 400.0, 400.0, 400.0), 412.0, 0)
        val (b, bT) = box(10.0, -10.0, 30.0, 10.0, doubleArrayOf(400.0, 400.0, 400.0, 400.0), 425.0, a.size)
        val pieceOf = IntArray(a.size + b.size) { if (it < a.size) 0 else 1 }
        val c = cell(a + b, aT + bT, pieceOf)
        // A roof sample over the second house.
        val lon = frame.lon(wx(20.0))
        val lat = frame.lat(wy(0.0))
        val mesh = DetailedMesher.build("t", lon0, lat0, c, frame, doubleArrayOf(lon, lat))!!
        assertEquals(1, mesh.hiddenPieces)
        assertEquals(10, mesh.triangles)
        assertEquals(12.0, mesh.top, 0.02)
        // Over both: nothing left.
        val both = doubleArrayOf(frame.lon(wx(-20.0)), lat, lon, lat)
        assertNull(DetailedMesher.build("t", lon0, lat0, c, frame, both))
    }

    @Test
    fun pointInTriangleEitherWinding() {
        assertTrue(DetailedMesher.inTriangle(1.0, 1.0, 0.0, 0.0, 4.0, 0.0, 0.0, 4.0))
        assertTrue(DetailedMesher.inTriangle(1.0, 1.0, 0.0, 0.0, 0.0, 4.0, 4.0, 0.0))
        assertFalse(DetailedMesher.inTriangle(3.0, 3.0, 0.0, 0.0, 4.0, 0.0, 0.0, 4.0))
        assertFalse(DetailedMesher.inTriangle(1.0, 1.0, 0.0, 0.0, 1.0, 1.0, 2.0, 2.0)) // no area
    }
}
