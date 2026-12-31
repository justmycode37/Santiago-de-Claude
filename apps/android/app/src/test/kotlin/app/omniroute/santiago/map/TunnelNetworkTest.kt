package app.omniroute.santiago.map

import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import kante.v1.BBox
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
    fun carriagesAreBelowOnlyOnTheAlignedTunnel() {
        fun under(network: TunnelNetwork, from: Int, to: Int, north: Int = 0) =
            network.onTunnel(doubleArrayOf(p(from, north).lat, p(from).lon, p(to, north).lat, p(to).lon), 0)
        val tunnel = rail(-100, 100, true)
        val network = TunnelNetwork(box(), 15.0, listOf(rail(-280, -100, false), tunnel, rail(100, 250, false)))
        assertTrue(under(network, -25, 0))
        assertFalse(under(network, 170, 195))
        // one that crosses, one on an open track beside it, and one of which both are as near
        assertFalse(network.onTunnel(doubleArrayOf(p(0, -20).lat, p(0).lon, p(0, 20).lat, p(0).lon), 0))
        val beside = TunnelNetwork(box(), 15.0, listOf(tunnel, rail(-300, 300, false, north = 3)))
        assertFalse(under(beside, -20, 20, north = 3))
        assertFalse(under(TunnelNetwork(box(), 15.0, listOf(tunnel, rail(-100, 100, false))), -20, 20))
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
