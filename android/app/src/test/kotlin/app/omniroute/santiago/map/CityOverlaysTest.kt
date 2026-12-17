package app.omniroute.santiago.map

import app.omniroute.santiago.terrain.BuildingCell
import app.omniroute.santiago.terrain.BuildingDataset
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class CityOverlaysTest {
    private val route = """
        {"type":"FeatureCollection","features":[
          {"type":"Feature","properties":{"kind":"ride","color":"#ff0000"},"geometry":{"type":"LineString","coordinates":[[8.5400,47.3780],[8.5420,47.3790],[8.5450,47.3800]]}},
          {"type":"Feature","properties":{"kind":"ride-tunnel"},"geometry":{"type":"LineString","coordinates":[[8.5,47.3],[8.6,47.4]]}},
          {"type":"Feature","properties":{"kind":"walk"},"geometry":{"type":"MultiLineString","coordinates":[[[8.5401,47.3781],[8.5402,47.3782]],[[8.5403,47.3783],[8.5404,47.3784]]]}},
          {"type":"Feature","properties":{"kind":"underpass"},"geometry":{"type":"LineString","coordinates":[[8.54,47.37],[8.55,47.38]]}},
          {"type":"Feature","properties":{"kind":"stop"},"geometry":{"type":"Point","coordinates":[8.54,47.378]}},
          {"type":"Feature","properties":{},"geometry":{"type":"LineString","coordinates":[[9.0,47.0],[9.001,47.001]]}}
        ]}
    """.trimIndent()

    @Test fun theRouteLinesOnTheGroundAreKept() {
        val lines = CityRoute.parse(route)
        // ride, the walk's two lines, and the trail without a kind; not the tunnel, the underpass nor the stop.
        assertEquals(4, lines.size)
        assertEquals(6, lines[0].size)
        assertEquals(8.5400, lines[0][0], 0.0)
        assertTrue(CityRoute.parse(null).isEmpty())
        assertTrue(CityRoute.parse("not json").isEmpty())
        assertTrue(CityRoute.parse("""{"features":[{"geometry":{"type":"LineString","coordinates":[[1,2]]}}]}""").isEmpty())
    }

    @Test fun onlySegmentsNearTheMiddleGoIntoTheMask() {
        val lines = CityRoute.parse(route)
        val origin = CityOrigin(8.5402, 47.3782)
        val segs = CityRoute.segments(lines, origin, 500.0)
        // ride: 2 segments, walk: 2 (one each); the trail 60 km away is passed by.
        assertEquals(4 * 4, segs.size)
        assertEquals(origin.x(8.5400).toFloat(), segs[0], 1e-3f)
        assertEquals(origin.y(47.3780).toFloat(), segs[1], 1e-3f)
        assertEquals(2 * 4, CityRoute.segments(lines, origin, 500.0, max = 2).size)
        assertTrue(CityRoute.segments(lines, CityOrigin(7.0, 46.0), 500.0).isEmpty())
    }

    @Test fun maskQuadsHaveFourCornersAndSixIndices() {
        val segs = floatArrayOf(0f, 0f, 10f, 0f, 10f, 0f, 10f, 10f)
        val v = CityMaskMesh.route(segs)
        assertEquals(2 * 4 * CityMaskMesh.ROUTE_STRIDE, v.size)
        // corner 3: at b, across +1
        assertEquals(1f, v[3 * 6 + 4], 0f)
        assertEquals(1f, v[3 * 6 + 5], 0f)
        val idx = CityMaskMesh.indices(2)
        assertEquals(listOf<Short>(0, 1, 2, 1, 3, 2, 4, 5, 6, 5, 7, 6), idx.toList())
        val origin = CityOrigin(8.54, 47.378)
        val labels = CityMaskMesh.labels(listOf(CityLabel(8.541, 47.378, 5f, 0f, 20f, 10f)), origin)
        assertEquals(4 * CityMaskMesh.LABEL_STRIDE, labels.size)
        assertEquals(origin.x(8.541).toFloat(), labels[0], 1e-3f)
        assertEquals(5f - 20f, labels[2], 0f)
        assertEquals(-10f, labels[3], 0f)
    }

    @Test fun labelBoxesGrowWithTheirText() {
        val short = CityLabels.box(8.0, 47.0, "Bern", 3f)
        val long = CityLabels.box(8.0, 47.0, "Zürich Hauptbahnhof Süd", 3f)
        assertTrue(long.halfW > short.halfW)
        assertTrue(long.halfH > short.halfH) // two lines
        val left = CityLabels.box(8.0, 47.0, "Gleis 7", 3f, anchorLeft = true)
        assertTrue(left.dx > left.halfW - 1f)
        val dot = CityLabels.box(8.0, 47.0, null, 3f, dot = true)
        assertEquals(dot.halfW, dot.halfH, 0f)
    }

    private val sb3 = BuildingDataset("sb3_0", "x/", doubleArrayOf(Math.toRadians(5.9), Math.toRadians(45.8), Math.toRadians(10.6), Math.toRadians(47.9)), 11)
    private val sb2 = BuildingDataset("sb2_0", "y/", doubleArrayOf(Math.toRadians(5.9), Math.toRadians(45.8), Math.toRadians(10.6), Math.toRadians(47.9)), 9)

    @Test fun theHoleCoversTheCellsThatStand() {
        assertNull(CityHole.of(emptyList()))
        val small = CityHole.of(listOf(BuildingCell(sb3, 1000, 700), BuildingCell(sb3, 1001, 700)))!!
        assertEquals(1, small.groups.size)
        val (points, reach) = small.groups[0]
        val c = BuildingCell(sb3, 1000, 700)
        // Every point within its cell (or its neighbour's), a grid about 140 m apart.
        for (k in 0 until points.size / 2) {
            assertTrue(points[2 * k] > c.west && points[2 * k] < c.east + (c.east - c.west))
            assertTrue(points[2 * k + 1] > c.south && points[2 * k + 1] < c.north)
        }
        assertEquals((c.south + c.north) / 2, points[1], (c.north - c.south) / 2)
        assertTrue(reach in 40.0..200.0)
        val big = CityHole.of(listOf(BuildingCell(sb2, 250, 175)))!!
        assertTrue("an sb2_0 cell is covered by a grid", big.groups[0].first.size / 2 >= 4)
        assertEquals(small, CityHole.of(listOf(BuildingCell(sb3, 1000, 700), BuildingCell(sb3, 1001, 700))))
        assertNotEquals(small, big)
    }

    @Test fun es3ShadersAreConvertedWhereTheExtensionIsMissing() {
        val fs = CityShaders.fragment(CityShaders.BUILDING_FRAGMENT, es3 = true, derivatives = false)
        assertTrue(fs.startsWith("#version 300 es"))
        assertFalse(fs.contains("varying"))
        assertFalse(fs.contains("texture2D"))
        assertFalse(fs.contains("gl_FragColor"))
        assertTrue(fs.contains("out vec4 fragColor;"))
        val vs = CityShaders.vertex(CityShaders.BUILDING_VERTEX, es3 = true)
        assertFalse(vs.contains("attribute"))
        assertTrue(vs.contains("in vec4 aPos;"))
        val es2 = CityShaders.fragment(CityShaders.BUILDING_FRAGMENT, es3 = false, derivatives = true)
        assertTrue(es2.startsWith("#extension GL_OES_standard_derivatives : enable"))
        assertTrue(CityGpuCaps(es3 = false, derivatives = true, highp = true).supported)
        assertTrue(CityGpuCaps(es3 = true, derivatives = false, highp = true).useEs3)
        assertFalse(CityGpuCaps(es3 = true, derivatives = true, highp = false).supported)
        assertFalse(CityGpuCaps(es3 = false, derivatives = false, highp = true).supported)
    }
}
