package app.omniroute.santiago.map

import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import kante.v1.BBox
import kante.v1.Coord
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Quay
import kante.v1.StopCall
import kante.v1.Trip
import kotlin.math.cos
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class TunnelNetworkTest {
    @get:org.junit.Rule val sharedRules = app.omniroute.santiago.kante.SharedRules.use()

    private val kx = 111_195 * cos(Math.toRadians(46.95))

    private fun p(east: Int, north: Int = 0) = coord(46.95 + north / 111_195.0, 7.44 + east / kx)

    private fun box(span: Int = 600) =
        BBox.newBuilder().setSouthWest(p(-span, -span)).setNorthEast(p(span, span)).build()

    private fun road(a: Int, b: Int, north: Int = 0, kind: String = "primary") =
        TransportLine(kind, true, listOf(p(a, north), p(b, north)))

    private fun rail(a: Int, b: Int, tunnel: Boolean, north: Int = 0) =
        TransportLine("rail", tunnel, listOf(p(a, north), p(b, north)))

    @Test
    fun portalsJoinQuantisedTileCutsEvenWhenNeitherPieceMeetsTheMinimumLength() {
        val lines = listOf(road(-30, 0), road(2, 30), road(0, -30), road(250, 280))
        val network = TunnelNetwork(box(), 14.0, lines)
        assertEquals(listOf(p(-30), p(30)), network.roads)
        val json = JSONObject(roadPortalShapes(network.roads))
        assertEquals(2, json.getJSONArray("features").length())
        assertTrue(TunnelNetwork(box(), 13.99, lines).roads.isEmpty())
    }

    @Test
    fun roadsExcludePedestriansMinorUnderpassesPlatformStairsAndViewportCuts() {
        val lines =
            listOf(
                road(-100, 100, 0, "minor"),
                rail(-105, -95, tunnel = false, north = 7),
                road(-100, 20, 80, "minor"),
                road(-100, 150, -80, "footway"),
                road(-595, -360, 135),
                road(-450, -300, -135, "path"),
            )
        val network = TunnelNetwork(box(), 15.0, lines)
        assertEquals(listOf(p(100), p(-360, 135)), network.roads)
        assertFalse(network.hasRailTunnels)
    }

    @Test
    fun trainDashesOnlyOnTheAlignedTunnelAndKeepsEveryOriginalVertex() {
        val lines = listOf(rail(-280, -100, false), rail(-100, 100, true), rail(100, 250, false))
        val network = TunnelNetwork(box(), 15.0, lines)
        val path = listOf(p(-240), p(-50), p(50), p(220))
        val parts = network.ride(path)
        assertEquals(listOf(false, true, false), parts.map { it.underground })
        assertEquals(listOf(true, true, false), parts.map { it.portalAtEnd })
        assertEquals(parts[0].points.last(), parts[1].points.first())
        assertEquals(parts[1].points.last(), parts[2].points.first())
        assertEquals(-100.0, (parts[1].points.first().lon - 7.44) * kx, 5.0)
        assertTrue(path.all { at -> parts.any { at in it.points } })
        assertTrue(network.ride(listOf(p(0, -100), p(0, 100))).isEmpty())
        assertTrue(network.onTunnel(doubleArrayOf(46.95, p(-25).lon, 46.95, p(0).lon), 0))
        assertFalse(network.onTunnel(doubleArrayOf(46.95, p(170).lon, 46.95, p(195).lon), 0))
    }

    @Test
    fun parallelOpenRailOrMissingNeighbourPreventsFalsePortal() {
        val tunnel = rail(-100, 100, true)
        val nearby = TunnelNetwork(box(), 15.0, listOf(tunnel, rail(-300, 300, false, north = 3)))
        assertTrue(nearby.ride(listOf(p(-200, 3), p(200, 3))).isEmpty())
        val clipped = TunnelNetwork(box(), 15.0, listOf(tunnel))
        val parts = clipped.ride(listOf(p(-200), p(200)))
        assertTrue(parts.any { it.underground })
        assertTrue(parts.none { it.portalAtEnd })
        val tied = TunnelNetwork(box(), 15.0, listOf(tunnel, rail(-100, 100, false)))
        assertTrue(tied.ride(listOf(p(-200), p(200))).isEmpty())
    }

    @Test
    fun onlyRoutedRailLegsUseTheTunnelNetwork() {
        val tracks = listOf(rail(0, 150, false), rail(150, 350, true), rail(350, 560, false))
        val network = TunnelNetwork(box(), 16.0, tracks)
        val eastbound = "_e_o~Z_o_|lC?_pR?_pR?_pR?_pR?_pR?_pR?_pR"
        fun buildFeatures(mode: Mode, geometry: String): List<JSONObject> {
            val trip =
                Trip.newBuilder()
                    .setLine(Line.newBuilder().setMode(mode).setName("1"))
                    .setGeometry(geometry)
                    .addCalls(StopCall.newBuilder().setQuay(Quay.newBuilder().setPos(p(0))))
                    .addCalls(StopCall.newBuilder().setQuay(Quay.newBuilder().setPos(p(530))))
                    .build()
            val route = RouteInput(null, trip, false, null, SignText(), tunnels = network)
            val features = JSONObject(routeShapes(route).json).getJSONArray("features")
            return List(features.length()) { features.getJSONObject(it).getJSONObject("properties") }
        }
        val props = buildFeatures(Mode.MODE_RAIL, eastbound)
        val types = props.map { it.getString("kind") }
        val tunnelDeeps = props.filter { it.getString("kind") == "ride-tunnel" }.map { it.getDouble("deep") }
        assertTrue("portal ramps split a tunnel with surface at both ends", tunnelDeeps.size > 2)
        assertTrue("starts softly at the entrance portal", tunnelDeeps.first() in 0.0..0.2)
        assertTrue("reaches full depth in the interior", tunnelDeeps.any { it == 1.0 })
        assertTrue("returns softly at the exit portal", tunnelDeeps.last() in 0.0..0.2)
        assertEquals(2, types.count { it == "portal" })
        assertEquals(2, types.count { it == "ride" })
        assertFalse("ride-tunnel" in buildFeatures(Mode.MODE_BUS, eastbound).map { it.getString("kind") })
        assertFalse("ride-tunnel" in buildFeatures(Mode.MODE_RAIL, "").map { it.getString("kind") })
        // Underground stretches without a surface portal stay at full tunnel depth without portal slicing.
        val closed = tunnelRampSlices(listOf(p(0), p(200)), fromSurface = false, toSurface = false)
        assertEquals(1, closed.size)
        assertEquals(1.0, closed.single().deep, 0.0)
        // A short 20 m underpass dips smoothly without jumping to 1.
        val short = tunnelRampSlices(listOf(p(0), p(20)), fromSurface = true, toSurface = true)
        assertTrue(short.all { it.deep in 0.0..0.5 })
    }

    @Test
    fun segmentGridHandlesZeroDiagonalAndManyCellsAfterResize() {
        val lines = ArrayList<TransportLine>(1200)
        // Diagonal segments hit cells (k, k), which all share Long.hashCode == 0, plus (0, 0).
        for (k in -550..550) {
            val c = k * 50
            val tunnel = (k and 1) == 0
            lines.add(TransportLine("rail", tunnel, listOf(p(c - 10, c - 10), p(c + 10, c + 10))))
        }
        val network = TunnelNetwork(box(span = 30_000), 15.0, lines)
        assertTrue(network.hasRailTunnels)
        for (k in listOf(-550, -300, -1, 0, 1, 300, 550)) {
            val c = k * 50
            val a = p(c - 5, c - 5)
            val b = p(c + 5, c + 5)
            val expected = (k and 1) == 0
            assertEquals(
                "cell ($k, $k) tunnel mismatch",
                expected,
                network.onTunnel(doubleArrayOf(a.lat, a.lon, b.lat, b.lon), 0),
            )
        }
    }
}
