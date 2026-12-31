package app.omniroute.santiago.map

import app.omniroute.santiago.kante.coord
import kante.v1.BBox
import kotlin.math.cos
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Test

class RoadTunnelsTest {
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
        val mouths = roadTunnelMouths(box(), lines)
        assertEquals(listOf(p(-30), p(30)), mouths)
        val json = JSONObject(roadPortalShapes(mouths))
        assertEquals(2, json.getJSONArray("features").length())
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
        assertEquals(listOf(p(100), p(-360, 135)), roadTunnelMouths(box(), lines))
    }
}
