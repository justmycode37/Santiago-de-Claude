package app.omniroute.santiago.map

import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import java.io.File
import kante.v1.BBox
import kante.v1.Coord
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.maplibre.android.style.expressions.Expression
import org.maplibre.geojson.Feature
import org.robolectric.RobolectricTestRunner

/** What the map finds of tunnels in the style that the app ships, on tiles with swisstopo's own fields. */
@RunWith(RobolectricTestRunner::class)
class TunnelLayerTest {
    private val shipped = File("../../../shared/map-overlays.json").readText()
    private val box: BBox = BBox.newBuilder().setSouthWest(coord(46.94, 7.43)).setNorthEast(coord(46.96, 7.45)).build()

    private fun line(kind: String, brunnel: String?, north: Double, from: Double, to: Double): Feature =
        Feature.fromJson(
            JSONObject()
                .put("type", "Feature")
                .put("properties", JSONObject().put("class", kind).put("brunnel", brunnel))
                .put("geometry", JSONObject("""{"type":"LineString","coordinates":[[$from,$north],[$to,$north]]}"""))
                .toString(),
        )

    /** The `transportation` of a tile: a railway into its tunnel, a road tunnel, and what neither of them is. */
    private val tile =
        listOf(
            line("rail", null, 46.950, 7.431, 7.436),
            line("rail", "tunnel", 46.950, 7.436, 7.444),
            line("primary", "tunnel", 46.953, 7.436, 7.444),
            line("primary", null, 46.953, 7.431, 7.436),
            line("rail", "bridge", 46.955, 7.436, 7.444),
            line("footway", "tunnel", 46.947, 7.436, 7.444),
        )

    private class DrawnMap(private val style: JSONObject, private val zoom: Double, private val tile: List<Feature>) {
        val asked = mutableListOf<String>()

        fun read(layer: String, filter: Expression): List<Feature> {
            asked += layer
            val layers = style.getJSONArray("layers")
            val found =
                (0 until layers.length()).map(layers::getJSONObject).find { it.getString("id") == layer }
                    ?: return emptyList()
            if (!isDrawn(found, zoom)) return emptyList()
            assertEquals("transportation", found.getString("source-layer"))
            assertTrue(style.getJSONObject("sources").has(found.getString("source")))
            return tile.filter { value(filter.toArray(), it) == true }
        }

        private fun value(e: Any?, of: Feature): Any? {
            val a = e as? Array<*> ?: return e
            return when (a[0]) {
                "get" -> a[1].toString().let { if (of.hasProperty(it)) of.getStringProperty(it) else null }
                "==" -> value(a[1], of) == value(a[2], of)
                "any" -> a.drop(1).any { value(it, of) == true }
                "match" -> {
                    val it = value(a[1], of)
                    val hit = (2 until a.size - 1 step 2).firstOrNull { i -> a[i] == it }
                    value(if (hit == null) a.last() else a[hit + 1], of)
                }
                else -> error("no such expression: ${a[0]}")
            }
        }
    }

    @Test
    fun aHillsStreetsComeWithALayerThatIsDrawn() {
        // (HillSnapshot reads the source itself, from zoom 16 on)
        for (theme in BaseMap.entries) {
            val layers = JSONObject(MapStyles.prepare(shipped, theme)).getJSONArray("layers")
            val streets =
                (0 until layers.length()).map(layers::getJSONObject).filter {
                    it.optString("source") == HillSnapshot.BASE && it.optString("source-layer") == "transportation"
                }
            assertTrue("no tiles with streets in $theme", streets.any { isDrawn(it, 16.0) })
        }
    }

    private fun scan(style: String, zoom: Double, trains: Boolean): Pair<List<Coord>, TunnelNetwork?> = runBlocking {
        val said = CompletableDeferred<Pair<List<Coord>, TunnelNetwork?>>()
        val map = DrawnMap(JSONObject(style), zoom, tile)
        TunnelLayer(this) { roads, network -> said.complete(roads to network) }.update(box, zoom, trains, map::read)
        withTimeout(10_000) { said.await() }
    }

    private fun TunnelNetwork.holds(north: Double, from: Double, to: Double) =
        onTunnel(doubleArrayOf(north, from, north, to), 0)

    @Test
    fun theShippedStyleTellsOfRailAndRoadTunnelsInEveryTheme() {
        for (theme in BaseMap.entries) {
            val (roads, network) = scan(MapStyles.prepare(shipped, theme), zoom = 16.0, trains = true)
            assertNotNull("no railway tunnels in $theme", network)
            assertTrue(network!!.holds(46.950, 7.4400, 7.4403))
            assertFalse("before its mouth", network.holds(46.950, 7.4330, 7.4333))
            assertFalse("on a bridge", network.holds(46.955, 7.4400, 7.4403))
            assertEquals("the two mouths of the road in $theme", 2, roads.size)
            for ((mouth, lon) in roads.sortedBy { it.lon }.zip(listOf(7.436, 7.444))) {
                assertEquals(lon, mouth.lon, 1e-6)
                assertEquals(46.953, mouth.lat, 1e-6)
            }
        }
    }

    @Test
    fun roadSignsNeedNoTrains() {
        val (roads, network) = scan(MapStyles.prepare(shipped, BaseMap.DAY), zoom = 14.2, trains = false)
        assertEquals(2, roads.size)
        assertNull(network)
    }

    @Test
    fun theLayerIsLoadedAndNotSeen() {
        for (theme in BaseMap.entries) {
            val layers = JSONObject(MapStyles.prepare(shipped, theme)).getJSONArray("layers")
            val query =
                (0 until layers.length()).map(layers::getJSONObject).single { it.getString("id") == TRANSPORT_QUERY }
            val opacity = query.getJSONObject("paint").getDouble("line-opacity")
            // (less than half of one of 255 steps)
            assertTrue("$opacity", opacity > 0 && opacity < 0.5 / 255)
            assertEquals("transportation", query.getString("source-layer"))
            assertEquals(14, query.getInt("minzoom"))
        }
    }

    @Test
    fun nothingIsAskedOfAMapThatIsTooFarAway() = runBlocking {
        val map = DrawnMap(JSONObject(MapStyles.prepare(shipped, BaseMap.DAY)), 13.0, tile)
        val layer = TunnelLayer(this) { _, _ -> error("nothing was there before") }
        layer.update(box, 13.0, trains = false, map::read)
        assertTrue(map.asked.isEmpty())
    }
}

/** As in MapLibre Native 13.8 (render_orchestrator.cpp): only a layer that is drawn has its source's tiles loaded. */
private fun isDrawn(layer: JSONObject, zoom: Double): Boolean {
    val opacity = layer.optJSONObject("paint")?.optDouble("line-opacity", 1.0) ?: 1.0
    val hidden = layer.optJSONObject("layout")?.optString("visibility") == "none"
    return opacity > 0 && !hidden && zoom >= layer.optDouble("minzoom", 0.0)
}
