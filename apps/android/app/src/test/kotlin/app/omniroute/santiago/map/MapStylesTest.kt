package app.omniroute.santiago.map

import java.io.File
import org.json.JSONObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class MapStylesTest {

    @Test
    fun fitLeavesRoomForTheEndControlsInBothDirections() {
        val ltr = cameraInsets(1080, 2400, 3f, 50f, 420f, controlsAtEnd = true)
        val rtl = cameraInsets(1080, 2400, 3f, 50f, 420f, controlsAtEnd = true, rtl = true)
        assertEquals(84 * 3, ltr[2])
        assertEquals(32 * 3, ltr[0])
        assertArrayEquals(intArrayOf(ltr[2], ltr[1], ltr[0], ltr[3]), rtl)
        val narrow = cameraInsets(480, 900, 3f, 0f, 0f, controlsAtEnd = true)
        assertTrue(narrow[0] + narrow[2] <= 250)
    }

    private val sample = File("../../../shared/map-overlays.json").readText()

    private fun JSONObject.layers(): Map<String, JSONObject> {
        val all = getJSONArray("layers")
        return List(all.length()) { all.getJSONObject(it) }
            .associateBy { it.getString("id") }
            .also {
                assertEquals("duplicate style layer", all.length(), it.size)
            }
    }

    @Test
    fun allThemesRetainCameraAndWireSourcesInDrawingOrder() {
        for (theme in BaseMap.entries) {
            val style = JSONObject(MapStyles.prepare(sample, theme))
            assertFalse(listOf("zoom", "center", "pitch", "bearing").any { style.has(it) })
            val sources = style.getJSONObject("sources")
            val base = sources.getJSONObject("base_v1.0.0")
            assertFalse(base.has("url"))
            assertTrue(base.getJSONArray("tiles").getString(0).endsWith("/{z}/{x}/{y}.pbf"))
            assertEquals(14, base.getInt("maxzoom"))
            assertFalse(sources.has("swissimage_wmts"))
            assertFalse(style.layers().values.any { it.getString("type") == "background" })
            assertEquals(0, style.layers().getValue("transport-query").getJSONObject("paint").getInt("line-opacity"))
            for (id in
                listOf(
                    ROUTE,
                    PLACES,
                    PLATFORMS,
                    BOARD_PLATFORM,
                    TRAILS,
                    ROAD_PORTALS,
                    COMMUNITY_PINS,
                    PIN_FEEDBACK,
                    TRIP_PINS,
                    SEARCH_PINS,
                )) {
                val source = sources.getJSONObject(id)
                assertEquals("geojson", source.getString("type"))
                assertEquals(0, source.getJSONObject("data").getJSONArray("features").length())
            }
            val layers = style.layers()
            assertEquals(14, layers.getValue("road-portal").getInt("minzoom"))
            val rideCasing = layers.getValue("ride-casing")
            assertEquals("[\"==\",\"kind\",\"ride\"]", rideCasing.getJSONArray("filter").toString())
            val rideCasingTunnel = layers.getValue("ride-casing-tunnel")
            assertEquals(ROUTE, rideCasingTunnel.getString("source"))
            assertTrue(rideCasingTunnel.getJSONArray("filter").toString().contains("\"deep\""))
            val rideTunnel = layers.getValue("ride-tunnel")
            assertEquals(ROUTE, rideTunnel.getString("source"))
            val tunnelPaint = rideTunnel.getJSONObject("paint")
            assertFalse(tunnelPaint.has("line-dasharray"))
            assertTrue(tunnelPaint.has("line-blur"))
            assertTrue(tunnelPaint.getJSONArray("line-opacity").toString().contains("0.64"))
            assertEquals(PLACES, layers.getValue("community-pin").getString("source"))
            // Hidden symbols must not leave an invisible circle that still receives taps.
            assertEquals("rank", layers.getValue("place-dot").getJSONArray("filter").getString(1))
            // Keep the raw name as an identity key for taps. Both normal and
            // selected labels must display the localized feature text.
            for (name in listOf("place-name", "selected-name")) {
                assertEquals(
                    "label",
                    layers.getValue(name).getJSONObject("layout").getJSONArray("text-field").getString(1),
                )
            }
            val icons = layers.getValue("community-pin").getJSONObject("layout")
            assertFalse(icons.optBoolean("icon-allow-overlap"))
            assertEquals(18, icons.getJSONArray("text-field").getInt(3))
            assertTrue(icons.getBoolean("text-optional"))
            assertEquals(
                "icon",
                layers.getValue("community-pin").getJSONObject("layout").getJSONArray("icon-image").getString(1),
            )
            val order = layers.keys.toList()
            assertTrue(order.indexOf("board-platform") > order.indexOf("platform-ref"))
            assertTrue(order.indexOf("ride-line") < order.indexOf("route-platform"))
            // Community pins use MapLibre collision ordering while selected/search stay always visible.
            assertFalse(
                layers.getValue("community-direct-pin").getJSONObject("layout").optBoolean("icon-allow-overlap"),
            )
            assertTrue(
                layers
                    .getValue("community-direct-pin-selected")
                    .getJSONObject("layout")
                    .getBoolean("icon-allow-overlap"),
            )
            assertTrue(
                layers.getValue("community-pin-selected").getJSONObject("layout").getBoolean("icon-allow-overlap"),
            )
            assertTrue(layers.getValue("search-pin").getJSONObject("layout").getBoolean("icon-allow-overlap"))
            // Vehicles and Follow markers move at animation rate: marker layers draw them, added under these two
            // layers, and the style keeps neither a layer nor a source for them.
            assertTrue(order.none { it.startsWith("vehicle-") || it.startsWith("follow-") })
            assertFalse(sources.has("santiago-vehicles") || sources.has("santiago-follow-markers"))
            assertTrue(order.indexOf("community-direct-pin") < order.indexOf(VEHICLE_LAYER_BELOW))
            assertTrue(order.indexOf(VEHICLE_LAYER_BELOW) < order.indexOf("trip-pin"))
            assertTrue(order.indexOf("trip-pin") < order.indexOf(FOLLOW_LAYER_BELOW))
            assertTrue(order.indexOf(FOLLOW_LAYER_BELOW) < order.indexOf("search-pin"))
            val buildings = layers.getValue(BUILDINGS)
            assertEquals("none", buildings.getJSONObject("layout").getString("visibility"))
            assertEquals("render_height", buildings.getJSONArray("filter").getString(1))
            // The blocks share the detailed buildings' far tone, so the measured city does not end in pale slabs.
            val paint = buildings.getJSONObject("paint")
            assertEquals(
                if (theme == BaseMap.NIGHT) CityLook.BLOCK_NIGHT else CityLook.BLOCK_DAY,
                paint.getString("fill-extrusion-color"),
            )
            assertEquals(CityLook.BLOCK_OPACITY, paint.getDouble("fill-extrusion-opacity"), 1e-9)
        }
    }

    @Test
    fun wanderlandUsesSwissWebMercatorTilesAndKeepsRoutesVisibleAboveIt() {
        val style = JSONObject(MapStyles.prepare(sample, BaseMap.AERIAL))
        val hiking = style.getJSONObject("sources").getJSONObject(HIKING)
        assertEquals("raster", hiking.getString("type"))
        assertEquals("xyz", hiking.getString("scheme"))
        assertEquals(256, hiking.getInt("tileSize"))
        assertEquals(18, hiking.getInt("maxzoom"))
        assertEquals(HIKING_CREDIT, hiking.getString("attribution"))
        assertEquals(
            "https://wmts.geo.admin.ch/1.0.0/ch.astra.wanderland/default/current/3857/{z}/{x}/{y}.png",
            hiking.getJSONArray("tiles").getString(0),
        )
        val layers = style.layers()
        assertEquals("none", layers.getValue(HIKING).getJSONObject("layout").getString("visibility"))
        assertTrue(layers.keys.indexOf(HIKING) < layers.keys.indexOf("trail-line"))
    }

    @Test
    fun onlySatelliteStylesDependOnTheDarkMode() {
        assertEquals(StyleKey(BaseMap.DAY, false), StyleKey.of(BaseMap.DAY, true))
        assertEquals(StyleKey(BaseMap.NIGHT, true), StyleKey.of(BaseMap.NIGHT, false))
        assertEquals(BaseMap.NIGHT, StyleKey.of(BaseMap.AERIAL, true).map)
        assertEquals(BaseMap.DAY, StyleKey.of(BaseMap.AERIAL, false).map)
        assertFalse(StyleKey.of(BaseMap.AERIAL, true) == StyleKey.of(BaseMap.AERIAL, false))
    }

    @Test
    fun terrariumElevationIsOptInAtTiltAndSkippedForImagery() {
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

    @Test
    fun routeFitKeepsEndpointsClearOfPanelsAndCredit() {
        // Pixel-like portrait phone, planner header and a tall result sheet (Bern-Zurich screenshot).
        val density = 2.625f
        val (top, bottom) = 170f to 480f
        val insets = cameraInsets(1080, 2400, density, top, bottom)
        // The fitted origin sits above the panel by at least the credit chip (two lines, about 36dp).
        assertTrue(insets[3] >= ((bottom + 36f) * density).toInt())
        assertTrue(insets[1] >= ((top + 24f) * density).toInt())
        assertTrue(insets[1] + insets[3] <= 2400 * 0.86f + 1)
        // Margins shrink before the panels: a point is never fitted under the sheet while the sheet fits.
        for (sheet in listOf(0f, 200f, 500f, 560f, 600f)) {
            val fitted = cameraInsets(1080, 2400, density, top, sheet)
            if ((top + sheet) * density <= 2400 * 0.78f) {
                assertTrue(fitted[3] >= (sheet * density).toInt())
                assertTrue(fitted[1] >= (top * density).toInt())
            }
        }
    }

    @Test
    fun restoredPaddingKeepsTheTargetAlignedAndFitsTheNewWindow() {
        val portrait = doubleArrayOf(64.0, 250.0, 64.0, 720.0)
        assertArrayEquals(portrait, restoredInsets(portrait, 1080, 1920), 0.0001)
        val landscape = restoredInsets(portrait, 1920, 800)!!
        assertEquals(624.0, landscape[1] + landscape[3], 0.0001)
        assertEquals(portrait[1] / portrait[3], landscape[1] / landscape[3], 0.0001)
        assertNull(restoredInsets(doubleArrayOf(0.0, 2.0), 1080, 1920))
        assertNull(restoredInsets(doubleArrayOf(0.0, 0.0, Double.NaN, 0.0), 1080, 1920))
        assertNull(restoredInsets(null, 1080, 1920))
    }

    @Test
    fun landscapeAndTallSheetsAlwaysLeaveRoomForTheCamera() {
        assertArrayEquals(intArrayOf(64, 280, 64, 456), cameraInsets(720, 1600, 2f, 100f, 180f))
        val cramped = cameraInsets(360, 320, 3f, 200f, 500f)
        assertTrue(cramped[1] + cramped[3] <= 250)
        assertTrue(cramped[0] + cramped[2] < 360)
        assertTrue(cramped.all { it >= 0 })
    }
}
