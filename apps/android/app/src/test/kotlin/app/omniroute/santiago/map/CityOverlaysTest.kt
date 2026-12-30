package app.omniroute.santiago.map

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class CityOverlaysTest {
    private val route =
        """
        {"type":"FeatureCollection","features":[
          {"type":"Feature","properties":{"kind":"ride","color":"#ff0000"},"geometry":{"type":"LineString","coordinates":[[8.5400,47.3780],[8.5420,47.3790],[8.5450,47.3800]]}},
          {"type":"Feature","properties":{"kind":"walk"},"geometry":{"type":"MultiLineString","coordinates":[[[8.5401,47.3781],[8.5402,47.3782]],[[8.5403,47.3783],[8.5404,47.3784]]]}},
          {"type":"Feature","properties":{"kind":"stop"},"geometry":{"type":"Point","coordinates":[8.54,47.378]}},
          {"type":"Feature","properties":{},"geometry":{"type":"LineString","coordinates":[[9.0,47.0],[9.001,47.001]]}}
        ]}
        """
            .trimIndent()

    @Test
    fun aJourneysOpenLinesComeFromTheEngine() {
        // (as Transit::tell gives them: transit/tests.rs, a_host_learns_which_lines_lie_open_on_the_ground)
        val open = OpenRoute.parse("""{"width":10.5,"lines":[[7.4,46.9,7.41,46.9],[7.43,46.9,7.44,46.9,7.45,46.91]]}""")
        assertEquals(10.5, open.width, 0.0)
        assertEquals(listOf(4, 6), open.lines.map { it.size })
        assertEquals(46.91, open.lines[1][5], 0.0)
        val origin = CityOrigin(7.43, 46.9)
        assertEquals(3 * 4, CityRoute.segments(open.lines, origin, 5_000.0).size)
        for (nothing in listOf(null, "", "[]", """{"width":1}""", """{"width":9,"lines":[]}""")) assertTrue(
            OpenRoute.parse(nothing).lines.isEmpty(),
        )
    }

    @Test
    fun theLinesOfAFileAreKept() {
        val lines = CityRoute.parse(route)
        // (not the stop, which is a point)
        assertEquals(4, lines.size)
        assertEquals(6, lines[0].size)
        assertEquals(8.5400, lines[0][0], 0.0)
        assertTrue(CityRoute.parse(null).isEmpty())
        assertTrue(CityRoute.parse("not json").isEmpty())
        assertTrue(
            CityRoute.parse("""{"features":[{"geometry":{"type":"LineString","coordinates":[[1,2]]}}]}""").isEmpty(),
        )
    }

    @Test
    fun onlySegmentsNearTheMiddleGoIntoTheMask() {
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

    @Test
    fun maskQuadsHaveFourCornersAndSixIndices() {
        val segs = floatArrayOf(0f, 0f, 10f, 0f, 10f, 0f, 10f, 10f)
        val v = CityMaskMesh.route(segs)
        assertEquals(2 * 4 * CityMaskMesh.ROUTE_STRIDE, v.size)
        // corner 3: at b, across +1
        assertEquals(1f, v[3 * 6 + 4], 0f)
        assertEquals(1f, v[3 * 6 + 5], 0f)
        val idx = CityMaskMesh.indices(2)
        assertEquals(listOf<Short>(0, 1, 2, 1, 3, 2, 4, 5, 6, 5, 7, 6), idx.toList())
    }

    @Test
    fun roofSlopesShowWhichWayTheyFace() {
        for (look in listOf(CityLook.DAY, CityLook.NIGHT)) {
            val flat = CityLighting.factor(0f, 0f, 1f, look.roofLight)
            assertEquals(1f, flat, 1e-3f)
            // A 35° roof towards the north-west (the light) and one towards the south-east.
            val s = 0.5736f
            val c = 0.8192f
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

    @Test
    fun theFarToneIsWhatTheBlocksLookLikeOverTheMap() {
        fun hex(h: String) = FloatArray(3) { Integer.parseInt(h.substring(1 + 2 * it, 3 + 2 * it), 16) / 255f }
        val a = CityLook.BLOCK_OPACITY.toFloat()
        for ((look, block, map) in
            listOf(
                Triple(CityLook.DAY, CityLook.BLOCK_DAY, floatArrayOf(0.95f, 0.945f, 0.93f)),
                Triple(CityLook.NIGHT, CityLook.BLOCK_NIGHT, floatArrayOf(0.12f, 0.13f, 0.16f)),
            )) {
            val b = hex(block)
            for (i in 0..2) assertEquals(look.ground[i], b[i] * a + map[i] * (1 - a), 0.04f)
        }
    }

    @Test
    fun cellsFadeInAsTheyRise() {
        assertEquals(0.3f, DetailedRules.arrival(0.0), 1e-6f)
        assertEquals(1f, DetailedRules.arrival(1.0), 0f)
        assertEquals(1f, DetailedRules.arrival(0.7), 0f)
        assertTrue(DetailedRules.arrival(0.2) < DetailedRules.arrival(0.4))
    }

    @Test
    fun theShadersAreWrittenForEs3() {
        for (source in
            listOf(
                CityShaders.BUILDING_VERTEX,
                CityShaders.BUILDING_FRAGMENT,
                CityShaders.ROUTE_VERTEX,
                CityShaders.ROUTE_FRAGMENT,
            )) {
            assertTrue(source.startsWith("#version 300 es"))
            assertFalse(source.contains("gl_FragColor"))
        }
        assertTrue(CityShaders.BUILDING_FRAGMENT.contains("uniform float uRoofLight;"))
    }
}
