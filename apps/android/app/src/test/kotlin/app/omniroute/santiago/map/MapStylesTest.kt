package app.omniroute.santiago.map

import java.io.File
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class MapStylesTest {
    @get:Rule val temp = TemporaryFolder()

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

    private val sample =
        """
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
        """
            .trimIndent()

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
            assertEquals("https://example.org/tiles.json", sources.getJSONObject("relief_v1.0.0").getString("url"))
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
            assertTrue(order.indexOf("road_fill") < order.indexOf("ride-line"))
            assertTrue(order.indexOf("ride-line") < order.indexOf("name"))
            assertTrue(order.indexOf("name") < order.indexOf("route-platform"))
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
    fun nightMapAdjustsNestedColorsWithoutInvertingRoadSigns() {
        val night = JSONObject(MapStyles.prepare(sample, BaseMap.NIGHT)).layers()
        assertEquals("none", night.getValue("hillshade_18").getJSONObject("layout").getString("visibility"))
        val color = night.getValue("road_fill").getJSONObject("paint").getJSONArray("line-color")
        assertEquals("interpolate", color.getString(0))
        assertTrue(color.getString(4).startsWith("rgba("))
        assertTrue(color.getString(6).startsWith("rgba("))
        assertTrue(night.getValue("name").getJSONObject("paint").getString("text-halo-color").endsWith(",0.5)"))
        assertEquals("#14161A", night.getValue("road_number").getJSONObject("paint").getString("text-color"))
        assertEquals(
            "#fff",
            JSONObject(MapStyles.prepare(sample, BaseMap.DAY))
                .layers()
                .getValue("ground")
                .getJSONObject("paint")
                .getString("background-color"),
        )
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

    // Upstream imagerybasemap shape: a grey background, the swissimage raster, then lines and
    // labels on the same vector source, several with the light map's layer ids.
    private val imagery =
        """
        {"version":8,"zoom":9,"center":[8,47],
         "sprite":"https://vectortiles.geo.admin.ch/styles/ch.swisstopo.imagerybasemap.vt/v1.26.0/sprite/sprite",
         "sources":{
           "base_v1.0.0":{"type":"vector","url":"https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0/tiles.json"},
           "swissimage_wmts":{"type":"raster","tileSize":256,"tiles":["https://wmts.geo.admin.ch/swissimage/{z}/{x}/{y}.jpeg"]}
         },
         "layers":[
           {"id":"background","type":"background","paint":{"background-color":"rgba(187, 187, 187, 1)"}},
           {"id":"swissimage","type":"raster","source":"swissimage_wmts"},
           {"id":"road_fill","type":"line","source":"base_v1.0.0","source-layer":"transportation","paint":{"line-color":"#fff"}},
           {"id":"name","type":"symbol","source":"base_v1.0.0","source-layer":"place","paint":{"text-color":"#fff"}}
         ]}
        """
            .trimIndent()

    @Test
    fun satelliteKeepsTheMapItReplacesBeneathItsImagery() {
        for (dark in listOf(false, true)) {
            val map = JSONObject(MapStyles.prepare(sample, if (dark) BaseMap.NIGHT else BaseMap.DAY)).layers()
            val style = JSONObject(MapStyles.prepare(imagery, BaseMap.AERIAL, sample, dark))
            assertTrue(style.getString("sprite").contains("imagerybasemap"))
            val sources = style.getJSONObject("sources")
            assertTrue(sources.has("swissimage_wmts"))
            assertEquals("https://example.org/tiles.json", sources.getJSONObject("relief_v1.0.0").getString("url"))
            assertTrue(sources.getJSONObject("base_v1.0.0").getJSONArray("tiles").getString(0).endsWith(".pbf"))
            val layers = style.layers()
            // The swapped-in style must draw the same vector layers, so tiles parsed for one draw
            // correctly in the other: identical layers, only the map's own labels switched off.
            for (id in listOf("ground", "hillshade_18", "road_fill")) {
                assertEquals(map.getValue(id).toString(), layers.getValue(id).toString())
            }
            for (id in listOf("name", "road_number")) {
                assertEquals("none", layers.getValue(id).getJSONObject("layout").getString("visibility"))
                assertEquals(
                    map.getValue(id).getJSONObject("paint").toString(),
                    layers.getValue(id).getJSONObject("paint").toString(),
                )
            }
            // The grey imagery background would flash over the dark map while the imagery loads.
            assertFalse(layers.containsKey("background"))
            assertFalse(layers.containsKey(AERIAL_PREFIX + "background"))
            val order = layers.keys.toList()
            val photo = order.indexOf(AERIAL_PREFIX + "swissimage")
            assertTrue(order.indexOf("road_fill") < photo && order.indexOf("name") < photo)
            assertTrue(photo < order.indexOf(AERIAL_PREFIX + "road_fill"))
            assertTrue(order.indexOf(AERIAL_PREFIX + "road_fill") < order.indexOf("ride-line"))
            assertTrue(order.indexOf("ride-line") < order.indexOf(AERIAL_PREFIX + "name"))
            assertTrue(order.indexOf(AERIAL_PREFIX + "name") < order.indexOf("route-platform"))
            // Satellite overlays and labels keep today's look, whatever the dark mode.
            val plain = JSONObject(MapStyles.prepare(imagery, BaseMap.AERIAL)).layers()
            assertEquals("#fff", layers.getValue(AERIAL_PREFIX + "name").getJSONObject("paint").getString("text-color"))
            for (id in listOf(BUILDINGS, "ride-casing", "place-name")) {
                assertEquals(plain.getValue(id).toString(), layers.getValue(id).toString())
            }
            assertFalse(layers.containsKey(RELIEF))
        }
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

    // Upstream lightbasemap v1.26.0 labels: point text from "name:latin", sized by expressions,
    // drawn from the swisstopo fontstacks. prepare() must hand these to MapLibre untouched.
    private val labelled =
        """
        {"version":8,"glyphs":"https://vectortiles.geo.admin.ch/fonts/{fontstack}/{range}.pbf",
         "sprite":"https://vectortiles.geo.admin.ch/styles/ch.swisstopo.lightbasemap.vt/v1.26.0/sprite/sprite",
         "sources":{"base_v1.0.0":{"type":"vector","url":"https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0/tiles.json"}},
         "layers":[
           {"id":"ground","type":"background","paint":{"background-color":"#fff"}},
           {"id":"place_town_village","type":"symbol","source":"base_v1.0.0","source-layer":"place",
            "minzoom":6.0,"maxzoom":16.0,"filter":["in","class","town","village"],
            "layout":{"text-font":["match",["get","class"],"town",["literal",["Frutiger Neue Condensed Bold"]],
                                   ["literal",["Frutiger Neue Condensed Medium"]]],
                      "text-field":["get","name:latin"],"visibility":"visible","icon-image":"circle_dark_grey_8"},
            "paint":{"text-color":"rgba(64, 64, 64, 1)","text-opacity":1}},
           {"id":"place_country","type":"symbol","source":"base_v1.0.0","source-layer":"place",
            "layout":{"text-font":["Frutiger Neue Condensed Regular"],"text-field":"{name:latin}"},
            "paint":{"text-color":"rgba(145, 70, 145, 0.9)"}}
         ]}
        """
            .trimIndent()

    @Test
    fun swisstopoLabelsKeepTheirGlyphsFontsAndFields() {
        val upstream = JSONObject(labelled).layers()
        for (theme in BaseMap.entries) {
            val style = JSONObject(MapStyles.prepare(labelled, theme))
            assertEquals("https://vectortiles.geo.admin.ch/fonts/{fontstack}/{range}.pbf", style.getString("glyphs"))
            assertTrue(style.getString("sprite").endsWith("/sprite/sprite"))
            val layers = style.layers()
            for (id in listOf("place_town_village", "place_country")) {
                val before = upstream.getValue(id)
                val after = layers.getValue(id)
                for (key in listOf("source", "source-layer")) assertEquals(before.getString(key), after.getString(key))
                assertEquals(before.optJSONArray("filter")?.toString(), after.optJSONArray("filter")?.toString())
                assertEquals(before.optDouble("minzoom"), after.optDouble("minzoom"), 0.0)
                val (was, now) = before.getJSONObject("layout") to after.getJSONObject("layout")
                for (key in listOf("text-font", "text-field")) assertEquals(
                    was.get(key).toString(),
                    now.get(key).toString(),
                )
                assertEquals(was.optString("visibility", "visible"), now.optString("visibility", "visible"))
                assertTrue(after.getJSONObject("paint").has("text-color"))
            }
            // App overlay labels request a fontstack the swisstopo glyph server serves.
            val fonts =
                layers.values
                    .filter { it.getString("type") == "symbol" }
                    .mapNotNull { it.optJSONObject("layout")?.optJSONArray("text-font") }
                    .filter { it.length() == 1 }
                    .map { it.getString(0) }
                    .toSet()
            assertTrue(fonts.all { it.startsWith("Frutiger Neue ") })
        }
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

    @Test
    fun preparedDiskCacheHitsAndInvalidatesOnRawThemeVersionFreshOrCorruption() = runBlocking {
        val dir = temp.newFolder("prepared-styles")
        val night = StyleKey.of(BaseMap.NIGHT, dark = true)
        var prepares = 0

        val first = MapStyles.prepareCached(dir, night, sample, null, fresh = false, versionKey = "1:a") { prepares++ }
        assertEquals(1, prepares)

        // Second load with matching raw, theme, and version serves directly from disk without calling prepare().
        val second = MapStyles.prepareCached(dir, night, sample, null, fresh = false, versionKey = "1:a") { prepares++ }
        assertEquals(1, prepares)
        assertEquals(first, second)

        // App version change invalidates the cache and overwrites the single per-key file (no pileup).
        val afterUpgrade =
            MapStyles.prepareCached(dir, night, sample, null, fresh = false, versionKey = "2:b") { prepares++ }
        assertEquals(2, prepares)
        assertEquals(first, afterUpgrade)
        assertEquals(1, dir.listFiles()?.size)

        // Raw style change invalidates the cache.
        val updatedRaw = sample.replace("#fff", "#eee")
        val updated =
            MapStyles.prepareCached(dir, night, updatedRaw, null, fresh = false, versionKey = "2:b") { prepares++ }
        assertEquals(3, prepares)
        assertFalse(updated == first)

        // fresh=true bypasses disk read and refreshes the cache.
        val forced =
            MapStyles.prepareCached(dir, night, updatedRaw, null, fresh = true, versionKey = "2:b") { prepares++ }
        assertEquals(4, prepares)
        assertEquals(updated, forced)
        val afterForced =
            MapStyles.prepareCached(dir, night, updatedRaw, null, fresh = false, versionKey = "2:b") { prepares++ }
        assertEquals(4, prepares)
        assertEquals(updated, afterForced)

        // Truncated/cut cache file (even ending on a nested '}') must trigger a rebuild.
        val cacheFile = File(dir, "night-dark.cache")
        val originalBytes = cacheFile.readBytes()
        val nl = originalBytes.indexOf('\n'.code.toByte())
        val bodyStr = String(originalBytes, nl + 1, originalBytes.size - nl - 1, Charsets.UTF_8)
        val innerBrace = bodyStr.indexOf('}')
        assertTrue(innerBrace in 1 until bodyStr.lastIndex)
        val truncated = originalBytes.copyOfRange(0, nl + 1 + innerBrace + 1)
        cacheFile.writeBytes(truncated)
        val rebuiltAfterCut =
            MapStyles.prepareCached(dir, night, updatedRaw, null, fresh = false, versionKey = "2:b") { prepares++ }
        assertEquals(5, prepares)
        assertEquals(updated, rebuiltAfterCut)

        // Same-length damaged cache body (1-byte bit flip inside valid braces) must also rebuild.
        val damaged = cacheFile.readBytes()
        val flipAt = nl + 1 + 2
        damaged[flipAt] = if (damaged[flipAt] == 'a'.code.toByte()) 'b'.code.toByte() else 'a'.code.toByte()
        cacheFile.writeBytes(damaged)
        val rebuiltAfterFlip =
            MapStyles.prepareCached(dir, night, updatedRaw, null, fresh = false, versionKey = "2:b") { prepares++ }
        assertEquals(6, prepares)
        assertEquals(updated, rebuiltAfterFlip)

        // Aerial without beneath style is never cached (must stay uncached until beneath arrives).
        val aerial = StyleKey.of(BaseMap.AERIAL, dark = true)
        MapStyles.prepareCached(dir, aerial, imagery, beneath = null, fresh = false, versionKey = "2:b") { prepares++ }
        MapStyles.prepareCached(dir, aerial, imagery, beneath = null, fresh = false, versionKey = "2:b") { prepares++ }
        assertEquals(8, prepares)
        MapStyles.prepareCached(dir, aerial, imagery, beneath = sample, fresh = false, versionKey = "2:b") {
            prepares++
        }
        MapStyles.prepareCached(dir, aerial, imagery, beneath = sample, fresh = false, versionKey = "2:b") {
            prepares++
        }
        assertEquals(9, prepares)
    }

    @Test
    fun styleOptimizationTightensZeroOpacityRangesAndFoldsRedundantExpressions() {
        val raw =
            """
            {
              "version":8,
              "sources":{"base_v1.0.0":{"type":"vector","tiles":["https://example.org/{z}/{x}/{y}.pbf"]}},
              "layers":[
                {"id":"ground","type":"background","paint":{"background-color":"#fff"}},
                {"id":"landuse_parking","type":"fill","source":"base_v1.0.0","source-layer":"landuse",
                 "paint":{"fill-color":"#fff","fill-opacity":{"stops":[[14,0],[15,1]]}}},
                {"id":"water_outline","type":"line","source":"base_v1.0.0","source-layer":"water",
                 "paint":{"line-color":"#08f","line-opacity":["interpolate",["exponential",1.5],["zoom"],0,0,8,1,14,0]}},
                {"id":"scree_z15","type":"fill","source":"base_v1.0.0","source-layer":"scree","minzoom":15,"maxzoom":17,
                 "paint":{"fill-opacity":["interpolate",["linear"],["zoom"],9,0,11,0.2,14,0.25]}},
                {"id":"contour_line_blue","type":"line","source":"base_v1.0.0","source-layer":"contour","minzoom":13,
                 "filter":["in","class","ice","water"],
                 "paint":{"line-opacity":["interpolate",["linear"],["zoom"],13,["match",["get","class"],["scree","ice","water"],0.25,0.45],14,["match",["get","class"],["scree","ice","water"],0.3,0.55]]}},
                {"id":"contour_partial","type":"line","source":"base_v1.0.0","source-layer":"contour","minzoom":13,
                 "filter":["in","class","ice","water"],
                 "paint":{"line-opacity":["match",["get","class"],"ice",0.1,["ice","water"],0.25,0.45]}},
                {"id":"transportation_label","type":"symbol","source":"base_v1.0.0","source-layer":"transportation_name","minzoom":13,
                 "layout":{"text-field":["get","name:latin"],"text-font":["Frutiger Neue Regular"]},
                 "paint":{"text-color":"#222","text-halo-width":["interpolate",["linear"],["zoom"],14,["match",["get","class"],["rail","transit"],1.5,1.5],20,["match",["get","class"],["rail","transit"],3,3]]}},
                {"id":"poi_rank2","type":"symbol","source":"base_v1.0.0","source-layer":"poi","minzoom":13,
                 "layout":{"text-field":["get","name:latin"],"text-font":["Frutiger Neue Regular"]},
                 "paint":{"text-color":"#222","text-opacity":["interpolate",["linear"],["zoom"],14,0,14.5,1]}}
              ]
            }
            """
                .trimIndent()
        val layers = JSONObject(MapStyles.prepare(raw, BaseMap.DAY)).layers()
        // Zero-opacity ranges tightened on fill and line layers, never on symbol layers (collision index).
        assertEquals(14.0, layers.getValue("landuse_parking").getDouble("minzoom"), 0.0)
        assertFalse(layers.getValue("water_outline").has("minzoom"))
        assertEquals(14.0, layers.getValue("water_outline").getDouble("maxzoom"), 0.0)
        assertEquals(13.0, layers.getValue("poi_rank2").getDouble("minzoom"), 0.0)
        // Clamped zoom interpolate folded to constant.
        assertEquals(0.25, layers.getValue("scree_z15").getJSONObject("paint").getDouble("fill-opacity"), 0.0)
        // Filter-implied match and equal-branch match folded out of data-driven paths.
        assertEquals(
            """["interpolate",["linear"],["zoom"],13,0.25,14,0.3]""",
            layers.getValue("contour_line_blue").getJSONObject("paint").getJSONArray("line-opacity").toString(),
        )
        // Earlier partial match ("ice") blocks folding into the later ["ice","water"] branch.
        assertEquals(
            """["match",["get","class"],"ice",0.1,["ice","water"],0.25,0.45]""",
            layers.getValue("contour_partial").getJSONObject("paint").getJSONArray("line-opacity").toString(),
        )
        assertEquals(
            """["interpolate",["linear"],["zoom"],14,1.5,20,3]""",
            layers.getValue("transportation_label").getJSONObject("paint").getJSONArray("text-halo-width").toString(),
        )
    }
}
