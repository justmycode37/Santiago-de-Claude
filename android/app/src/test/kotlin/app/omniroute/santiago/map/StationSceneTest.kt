package app.omniroute.santiago.map

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** A station as the GPU takes it: what the shaders are handed, without a GL context. */
class StationSceneTest {
    private val bern = StationFrame(7.4391, 46.9488)

    // A 10 m floor at ground level with a wall going down to -5 m on its south side.
    private val vertices = floatArrayOf(
        0f, 0f, 0f, 10f, 0f, 0f, 10f, 10f, 0f, 0f, 10f, 0f,
        0f, 0f, -5f, 10f, 0f, -5f,
    )

    private fun mesh() = StationMesh(
        key = "test", frame = bern, vertices = vertices,
        // (the underground face comes first, as StationMeshBuilder leaves them)
        triangles = intArrayOf(4, 5, 1, 0, 1, 2, 0, 2, 3),
        shades = intArrayOf(7, 3, 5),
        outlines = intArrayOf(0, 1, 1, 2, 2, 3),
        creases = IntArray(0),
        plates = listOf(FloorPlate(-5.0, listOf(intArrayOf(4, 5, 1, 0))), FloorPlate(0.0, listOf(intArrayOf(0, 1, 2, 3)))),
        links = IntArray(0), walls = IntArray(0), roofSamples = emptyList(), credits = emptyList(), profile = null,
        underTriangles = 3,
        columns = intArrayOf(4, 0, 1, 2), underColumns = 2,
        veil = listOf(listOf(intArrayOf(0, 1, 2, 3))),
    )

    private fun point(i: Int) = floatArrayOf(vertices[3 * i], vertices[3 * i + 1], vertices[3 * i + 2])
    private fun segment(strokes: FloatArray, index: Int) =
        strokes.copyOfRange(index * StationBuffers.STROKE_STRIDE, (index + 1) * StationBuffers.STROKE_STRIDE)
    private fun range(layout: StationLayout, pass: Int, kind: Int) =
        layout.strokes[(pass * StationBuffers.KINDS + kind) * 2] to layout.strokes[(pass * StationBuffers.KINDS + kind) * 2 + 1]

    @Test fun glassIsUnweldedWithItsShadeAndDrawnBackToFrontWithinAPass() {
        val b = StationBuffers.of(mesh())
        assertEquals(9, b.layout.glassCorners)
        assertEquals(3, b.layout.underGlass)
        assertEquals(9 * StationBuffers.GLASS_STRIDE, b.glass.size)
        fun corner(i: Int) = b.glass.copyOfRange(i * 4, i * 4 + 4)
        // Underground first: its one face.
        assertArrayEquals(point(4) + 7f, corner(0), 0f)
        assertArrayEquals(point(1) + 7f, corner(2), 0f)
        // Above ground the mesh's last face comes first: the first drawn on a pixel is the one that stays.
        assertArrayEquals(point(0) + 5f, corner(3), 0f)
        assertArrayEquals(point(3) + 5f, corner(5), 0f)
        assertArrayEquals(point(0) + 3f, corner(6), 0f)
        assertArrayEquals(point(2) + 3f, corner(8), 0f)
    }

    @Test fun aSegmentKnowsThePointsBeforeAndAfterItAlongItsChain() {
        val b = StationBuffers.of(mesh())
        val (noneUnder, countUnder) = range(b.layout, 0, StationBuffers.SHELL)
        assertEquals(0, countUnder)
        assertTrue(noneUnder >= 0)
        val (first, count) = range(b.layout, 1, StationBuffers.SHELL)
        assertEquals(3, count)
        // 0-1-2-3: the chain's ends repeat themselves, the joints see their neighbours.
        assertArrayEquals(point(0) + point(0) + point(1) + point(2), segment(b.strokes, first), 0f)
        assertArrayEquals(point(0) + point(1) + point(2) + point(3), segment(b.strokes, first + 1), 0f)
        assertArrayEquals(point(1) + point(2) + point(3) + point(3), segment(b.strokes, first + 2), 0f)
    }

    @Test fun linesAreSplitIntoUndergroundAndAboveByKind() {
        val b = StationBuffers.of(mesh())
        val (underFirst, underCount) = range(b.layout, 0, StationBuffers.COLUMN)
        val (aboveFirst, aboveCount) = range(b.layout, 1, StationBuffers.COLUMN)
        assertEquals(1, underCount)
        assertEquals(1, aboveCount)
        assertArrayEquals(point(4) + point(4) + point(0) + point(0), segment(b.strokes, underFirst), 0f)
        assertArrayEquals(point(1) + point(1) + point(2) + point(2), segment(b.strokes, aboveFirst), 0f)
        // A floor's ring is closed: four edges, each rounded into its neighbours.
        val (floorFirst, floorCount) = range(b.layout, 1, StationBuffers.FLOOR)
        assertEquals(4, floorCount)
        assertArrayEquals(point(3) + point(0) + point(1) + point(2), segment(b.strokes, floorFirst), 0f)
        assertArrayEquals(point(2) + point(3) + point(0) + point(1), segment(b.strokes, floorFirst + 3), 0f)
        assertEquals(4, range(b.layout, 0, StationBuffers.FLOOR).second)
        for (kind in listOf(StationBuffers.ROOM, StationBuffers.LINK, StationBuffers.RIDGE)) {
            assertEquals(0, range(b.layout, 0, kind).second)
            assertEquals(0, range(b.layout, 1, kind).second)
        }
        assertEquals(b.strokes.size / StationBuffers.STROKE_STRIDE, 1 + 4 + 1 + 4 + 3)
    }

    @Test fun floorsAndTheVeilAreFansForAnEvenOddFill() {
        val b = StationBuffers.of(mesh())
        // Two plates and one veil band, a quad each: two triangles, six corners.
        assertArrayEquals(intArrayOf(0, 6, 1, 6, 6, 0), b.layout.plates)
        assertArrayEquals(intArrayOf(12, 6), b.layout.veil)
        assertEquals(18 * 3, b.fills.size)
        // The first plate's fan turns round its first corner.
        assertArrayEquals(point(4) + point(5) + point(1) + point(4) + point(1) + point(0), b.fills.copyOfRange(0, 18), 0f)
    }

    @Test fun theBoxHoldsEveryVertex() {
        val b = StationBuffers.of(mesh())
        assertArrayEquals(floatArrayOf(0f, 0f, -5f, 10f, 10f, 0f), b.layout.box, 0f)
        val empty = StationBuffers.of(
            StationMesh("empty", bern, FloatArray(0), IntArray(0), IntArray(0), IntArray(0), IntArray(0), emptyList(),
                IntArray(0), IntArray(0), emptyList(), emptyList(), null),
        )
        assertEquals(0, empty.layout.glassCorners)
        assertArrayEquals(FloatArray(6), empty.layout.box, 0f)
        assertEquals(0, empty.strokes.size)
    }

    @Test fun aPolylinesJointsSeeBothNeighbours() {
        val path = StrokePath()
        path.moveTo(0f, 0f)
        path.lineTo(10f, 0f)
        path.lineTo(10f, 10f)
        path.moveTo(50f, 50f)
        path.lineTo(60f, 50f)
        assertEquals(3, path.segments)
        val f = path.floats.toArray()
        // (x, y, 0) four times a segment: before, from, to, after.
        assertArrayEquals(floatArrayOf(0f, 0f, 0f, 0f, 0f, 0f, 10f, 0f, 0f, 10f, 10f, 0f), f.copyOfRange(0, 12), 0f)
        assertArrayEquals(floatArrayOf(0f, 0f, 0f, 10f, 0f, 0f, 10f, 10f, 0f, 10f, 10f, 0f), f.copyOfRange(12, 24), 0f)
        // A new polyline starts without a neighbour.
        assertArrayEquals(floatArrayOf(50f, 50f, 0f, 50f, 50f, 0f, 60f, 50f, 0f, 60f, 50f, 0f), f.copyOfRange(24, 36), 0f)
        path.clear()
        assertEquals(0, path.segments)
    }

    @Test fun theRaisedWalkIsSplitAtTheGroundAndSkipsWhatIsBehindTheEye() {
        // Along a platform, down a stair into the underpass, and on below ground.
        val walk = StationWalk(
            bern, 0, 4,
            floatArrayOf(0f, 0f, 0f, 20f, 0f, 0f, 40f, 0f, -4f, 60f, 0f, -4f, 80f, 0f, -4f),
            booleanArrayOf(false, true, false, false), 1.0,
        )
        val xy = floatArrayOf(100f, 500f, 200f, 500f, 300f, 500f, 400f, 500f, 500f, 500f)
        val strokes = WalkStrokes()
        strokes.build(walk, xy, IntArray(5), dp = 2f, zoom = 18.0)
        assertEquals(16f, strokes.band, 1e-4f)
        assertEquals(4, strokes.outline.segments)
        assertEquals(1, strokes.above.segments)
        assertEquals(3, strokes.under.segments)
        // Hatches every 4.5 dp along the 100 px stair, across the walk.
        assertEquals(11, strokes.steps.segments)
        val step = strokes.steps.floats.toArray().copyOfRange(0, 12)
        assertEquals(step[3], step[6], 1e-4f)
        assertEquals(2 * 16f * 0.48f, step[4] - step[7], 1e-3f)
        // An arrowhead (two strokes) every 30 dp at this zoom, the first half a spacing in.
        assertEquals(2 * 7, strokes.arrows.segments)

        // The last vertex behind the eye: its segment is left out, the rest stays.
        val clip = intArrayOf(0, 0, 0, 0, BEHIND_EYE)
        strokes.build(walk, xy, clip, dp = 2f, zoom = 18.0)
        assertEquals(3, strokes.outline.segments)
        assertEquals(2, strokes.under.segments)
        // Wholly off one edge of the screen: nothing to draw.
        strokes.build(walk, xy, IntArray(5) { 1 }, dp = 2f, zoom = 18.0)
        assertEquals(0, strokes.outline.segments)
        assertEquals(0, strokes.arrows.segments)
    }
}
