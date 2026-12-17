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

    @Test fun stopMasksFollowTheSwisstopoBottomLeftAnchorAndGrowWithZoom() {
        // Bern in the 411dp dark capture. The dot at x217 is followed by the whole
        // word through x382. The old centred mask ended in the middle of the word.
        val stop = CityLabels.box(7.44, 46.95, "Obergericht", 2.625f, subclass = "bus_stop", zoom = 15.5)
        assertTrue(stop.dx - stop.halfW < 0f)
        assertTrue(stop.dx + stop.halfW > 382 - 217)
        assertTrue(stop.dy - stop.halfH < -32f && stop.dy + stop.halfH > 0f)
        val closer = CityLabels.box(7.44, 46.95, "Obergericht", 2.625f, subclass = "bus_stop", zoom = 18.0)
        assertTrue(closer.halfW > stop.halfW)
        val rail = CityLabels.box(7.44, 46.95, "Bern", 2f, subclass = "railway_station")
        assertTrue(rail.dx > 0f && rail.dy < 0f)
        assertEquals(0f, CityLabels.box(7.44, 46.95, "Bern", 2f, subclass = "city").dx, 0f)
    }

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

    @Test fun namedLinesAreKeptOnceAndWithinTheirBudget() {
        val named = CityNamedLines()
        val street = doubleArrayOf(7.44, 46.95, 7.441, 46.951, 7.442, 46.951)
        named.addLonLat(street)
        named.addLonLat(street.copyOf()) // (the same street from the next tile)
        named.addLonLat(doubleArrayOf(7.44, 46.95)) // (a single point is no line)
        assertEquals(1, named.lines.size)
        repeat(CityNamedLines.MAX_LINES + 10) { named.addLonLat(doubleArrayOf(7.0 + it * 1e-4, 46.9, 7.0, 46.91)) }
        assertEquals(CityNamedLines.MAX_LINES, named.lines.size)
        // Named lines go into the mask as bands, like the route.
        val segs = CityRoute.segments(listOf(street), CityOrigin(7.441, 46.9505), 500.0)
        assertEquals(2, segs.size / 4)
    }

    @Test fun roofSlopesShowWhichWayTheyFace() {
        for (look in listOf(CityLook.DAY, CityLook.NIGHT)) {
            val flat = CityLighting.factor(0f, 0f, 1f, look.roofLight)
            assertEquals(1f, flat, 1e-3f)
            // A 35° roof towards the north-west (the light) and one towards the south-east.
            val s = 0.5736f; val c = 0.8192f
            val toLight = CityLighting.factor(-s * 0.6402f, s * 0.7682f, c, look.roofLight)
            val away = CityLighting.factor(s * 0.6402f, -s * 0.7682f, c, look.roofLight)
            assertTrue("$toLight vs $away", toLight - away > 0.45f)
        }
        // At night roofs and the walls' lit side stand well off the dark map round them.
        val ground = 0.16f
        val n = CityLook.NIGHT
        assertTrue(n.roof[2] * CityLighting.factor(0f, 0f, 1f, n.roofLight) > ground * 1.8f)
        assertTrue(n.wall[2] * CityLighting.factor(-0.64f, 0.77f, 0f, n.roofLight) > n.roof[2])
    }

    @Test fun theFarToneIsWhatTheBlocksLookLikeOverTheMap() {
        fun hex(h: String) = FloatArray(3) { Integer.parseInt(h.substring(1 + 2 * it, 3 + 2 * it), 16) / 255f }
        val a = CityLook.BLOCK_OPACITY.toFloat()
        for ((look, block, map) in listOf(
            Triple(CityLook.DAY, CityLook.BLOCK_DAY, floatArrayOf(0.95f, 0.945f, 0.93f)),
            Triple(CityLook.NIGHT, CityLook.BLOCK_NIGHT, floatArrayOf(0.12f, 0.13f, 0.16f)),
        )) {
            val b = hex(block)
            for (i in 0..2) assertEquals(look.ground[i], b[i] * a + map[i] * (1 - a), 0.04f)
        }
    }

    @Test fun cellsFadeInAsTheyRise() {
        assertEquals(0.3f, DetailedRules.arrival(0.0), 1e-6f)
        assertEquals(1f, DetailedRules.arrival(1.0), 0f)
        assertEquals(1f, DetailedRules.arrival(0.7), 0f)
        assertTrue(DetailedRules.arrival(0.2) < DetailedRules.arrival(0.4))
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
        assertTrue(fs.contains("uniform float uRoofLight;"))
        assertTrue(CityShaders.ROUTE_FRAGMENT.contains("uniform vec2 uChannel;"))
        val es2 = CityShaders.fragment(CityShaders.BUILDING_FRAGMENT, es3 = false, derivatives = true)
        assertTrue(es2.startsWith("#extension GL_OES_standard_derivatives : enable"))
        assertTrue(CityGpuCaps(es3 = false, derivatives = true, highp = true).supported)
        assertTrue(CityGpuCaps(es3 = true, derivatives = false, highp = true).useEs3)
        assertFalse(CityGpuCaps(es3 = true, derivatives = true, highp = false).supported)
        assertFalse(CityGpuCaps(es3 = false, derivatives = false, highp = true).supported)
    }
}
