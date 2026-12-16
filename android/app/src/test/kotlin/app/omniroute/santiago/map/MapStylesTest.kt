package app.omniroute.santiago.map

import org.json.JSONObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class MapStylesTest {
    private val sample = """
        {
          "version":8, "zoom":9, "pitch":12, "bearing":190, "center":[8,47],
          "sources":{
            "base_v1.0.0":{"type":"vector","url":"https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0/tiles.json"},
            "relief_v1.0.0":{"type":"vector","url":"https://example.org/tiles.json"}
          },
          "layers":[
            {"id":"ground","type":"background","paint":{"background-color":"#fff"}},
            {"id":"hillshade_18","type":"fill","paint":{"fill-color":"#ddd"}},
            {"id":"road_fill","type":"line","paint":{"line-color":["interpolate",["linear"],["zoom"],2,"rgb(240, 230, 220)",10,"#FFFFFF"]}},
            {"id":"name","type":"symbol","paint":{"text-color":"#222","text-halo-color":"hsla(0, 0%, 100%, 0.5)"}},
            {"id":"road_number","type":"symbol","paint":{"text-color":"#222"}}
          ]
        }
    """.trimIndent()

    private fun JSONObject.layers(): Map<String, JSONObject> {
        val all = getJSONArray("layers")
        return List(all.length()) { all.getJSONObject(it) }.associateBy { it.getString("id") }.also {
            assertEquals("duplicate style layer", all.length(), it.size)
        }
    }

    @Test fun allThemesRetainCameraAndWireSourcesInDrawingOrder() {
        for (theme in BaseMap.entries) {
            val style = JSONObject(MapStyles.prepare(sample, theme))
            assertFalse(listOf("zoom", "center", "pitch", "bearing").any { style.has(it) })
            val sources = style.getJSONObject("sources")
            val base = sources.getJSONObject("base_v1.0.0")
            assertFalse(base.has("url"))
            assertTrue(base.getJSONArray("tiles").getString(0).endsWith("/{z}/{x}/{y}.pbf"))
            assertEquals(14, base.getInt("maxzoom"))
            assertEquals("https://example.org/tiles.json", sources.getJSONObject("relief_v1.0.0").getString("url"))
            for (id in listOf(ROUTE, PLACES, PLATFORMS, BOARD_PLATFORM, TRAILS, ROAD_PORTALS)) {
                val source = sources.getJSONObject(id)
                assertEquals("geojson", source.getString("type"))
                assertEquals(0, source.getJSONObject("data").getJSONArray("features").length())
            }
            val layers = style.layers()
            assertEquals(14, layers.getValue("road-portal").getInt("minzoom"))
            assertEquals(ROUTE, layers.getValue("ride-tunnel").getString("source"))
            assertTrue(layers.getValue("ride-tunnel").getJSONObject("paint").has("line-dasharray"))
            assertEquals(PLACES, layers.getValue("community-pin").getString("source"))
            assertEquals("icon", layers.getValue("community-pin").getJSONObject("layout")
                .getJSONArray("icon-image").getString(1))
            val order = layers.keys.toList()
            assertTrue(order.indexOf("board-platform") > order.indexOf("platform-ref"))
            assertTrue(order.indexOf("road_fill") < order.indexOf("ride-line"))
            assertTrue(order.indexOf("ride-line") < order.indexOf("name"))
            assertTrue(order.indexOf("name") < order.indexOf("route-platform"))
            val buildings = layers.getValue(BUILDINGS)
            assertEquals("none", buildings.getJSONObject("layout").getString("visibility"))
            assertEquals("render_height", buildings.getJSONArray("filter").getString(1))
        }
    }

    @Test fun nightMapAdjustsNestedColorsWithoutInvertingRoadSigns() {
        val night = JSONObject(MapStyles.prepare(sample, BaseMap.NIGHT)).layers()
        assertEquals("none", night.getValue("hillshade_18").getJSONObject("layout").getString("visibility"))
        val color = night.getValue("road_fill").getJSONObject("paint").getJSONArray("line-color")
        assertEquals("interpolate", color.getString(0))
        assertTrue(color.getString(4).startsWith("rgba("))
        assertTrue(color.getString(6).startsWith("rgba("))
        assertTrue(night.getValue("name").getJSONObject("paint").getString("text-halo-color").endsWith(",0.5)"))
        assertEquals("#14161A", night.getValue("road_number").getJSONObject("paint").getString("text-color"))
        assertEquals("#fff", JSONObject(MapStyles.prepare(sample, BaseMap.DAY)).layers()
            .getValue("ground").getJSONObject("paint").getString("background-color"))
    }

    @Test fun wanderlandUsesSwissWebMercatorTilesAndKeepsRoutesVisibleAboveIt() {
        val style = JSONObject(MapStyles.prepare(sample, BaseMap.AERIAL))
        val hiking = style.getJSONObject("sources").getJSONObject(HIKING)
        assertEquals("raster", hiking.getString("type"))
        assertEquals("xyz", hiking.getString("scheme"))
        assertEquals(256, hiking.getInt("tileSize"))
        assertEquals(18, hiking.getInt("maxzoom"))
        assertEquals(HIKING_CREDIT, hiking.getString("attribution"))
        assertEquals("https://wmts.geo.admin.ch/1.0.0/ch.astra.wanderland/default/current/3857/{z}/{x}/{y}.png",
            hiking.getJSONArray("tiles").getString(0))
        val layers = style.layers()
        assertEquals("none", layers.getValue(HIKING).getJSONObject("layout").getString("visibility"))
        assertTrue(layers.keys.indexOf(HIKING) < layers.keys.indexOf("trail-line"))
    }

    @Test fun terrariumElevationIsOptInAtTiltAndSkippedForImagery() {
        val style = JSONObject(MapStyles.prepare(sample, BaseMap.NIGHT))
        val source = style.getJSONObject("sources").getJSONObject(RELIEF)
        assertEquals("raster-dem", source.getString("type"))
        assertEquals("terrarium", source.getString("encoding"))
        assertEquals(512, source.getInt("tileSize"))
        assertEquals(13, source.getInt("maxzoom"))
        val layer = style.layers().getValue(RELIEF)
        assertEquals("hillshade", layer.getString("type"))
        assertEquals("none", layer.getJSONObject("layout").getString("visibility"))
        val satellite = JSONObject(MapStyles.prepare(sample, BaseMap.AERIAL))
        assertFalse(satellite.getJSONObject("sources").has(RELIEF))
        assertFalse(satellite.layers().containsKey(RELIEF))
    }

    @Test fun restoredPaddingKeepsTheTargetAlignedAndFitsTheNewWindow() {
        val portrait = doubleArrayOf(64.0, 250.0, 64.0, 720.0)
        assertArrayEquals(portrait, restoredInsets(portrait, 1080, 1920), 0.0001)
        val landscape = restoredInsets(portrait, 1920, 800)!!
        assertEquals(624.0, landscape[1] + landscape[3], 0.0001)
        assertEquals(portrait[1] / portrait[3], landscape[1] / landscape[3], 0.0001)
        assertNull(restoredInsets(doubleArrayOf(0.0, 2.0), 1080, 1920))
        assertNull(restoredInsets(doubleArrayOf(0.0, 0.0, Double.NaN, 0.0), 1080, 1920))
        assertNull(restoredInsets(null, 1080, 1920))
    }

    @Test fun landscapeAndTallSheetsAlwaysLeaveRoomForTheCamera() {
        assertArrayEquals(intArrayOf(64, 280, 64, 424), cameraInsets(720, 1600, 2f, 100f, 180f))
        val cramped = cameraInsets(360, 320, 3f, 200f, 500f)
        assertTrue(cramped[1] + cramped[3] <= 250)
        assertTrue(cramped[0] + cramped[2] < 360)
        assertTrue(cramped.all { it >= 0 })
    }
}
