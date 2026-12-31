package app.omniroute.santiago.map.levels

import app.omniroute.santiago.map.BaseMap
import app.omniroute.santiago.map.GlassFootprints
import app.omniroute.santiago.map.LEVEL_PLAN
import app.omniroute.santiago.map.LEVEL_SIGNS
import app.omniroute.santiago.map.MapStyles
import app.omniroute.santiago.map.StationFrame
import app.omniroute.santiago.stations.XY
import kotlin.math.abs
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Unit tests for Step 2 map integration contracts (styles, building cuts, marker elevation, shaders). */
class LevelRenderingContractTest {
    private val sampleStyle =
        """
        {
          "version":8,
          "sources":{"base_v1.0.0":{"type":"vector","url":"https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0/tiles.json"}},
          "layers":[
            {"id":"ground","type":"background","paint":{"background-color":"#fff"}},
            {"id":"road_fill","type":"line","paint":{"line-color":"#fff"}},
            {"id":"name","type":"symbol","paint":{"text-color":"#222"}}
          ]
        }
        """
            .trimIndent()

    @Test
    fun mapStylesRegistersLevelPlanAndLevelSignSourcesWithValidFilters() {
        for (theme in BaseMap.entries) {
            val style = JSONObject(MapStyles.prepare(sampleStyle, theme))
            val sources = style.getJSONObject("sources")
            assertTrue("Missing $LEVEL_PLAN source in $theme", sources.has(LEVEL_PLAN))
            assertTrue("Missing $LEVEL_SIGNS source in $theme", sources.has(LEVEL_SIGNS))

            val layers = style.getJSONArray("layers")
            val byId = HashMap<String, JSONObject>()
            for (i in 0 until layers.length()) {
                val l = layers.getJSONObject(i)
                val id = l.getString("id")
                byId[id] = l
                // MapLibre Native rejects ["zoom"] expressions inside layer filters.
                val filter = l.optJSONArray("filter")
                if (filter != null && id.startsWith("level-")) {
                    assertFalse("Filter on $id must not contain [\"zoom\"]", containsZoomExpression(filter))
                }
            }

            // 2D plan layers start hidden so tilted 3D mode incurs zero MapLibre fill/line cost.
            for (id in listOf("level-plan-pit", "level-plan-floor", "level-plan-platform", "level-plan-track")) {
                val layer = byId[id]
                assertTrue("Missing $id in $theme", layer != null)
                assertTrue(layer!!.getJSONObject("layout").getString("visibility") == "none")
            }

            // Tappable level sign layers exist for island, solo platform, and paired platform badges.
            for (id in LevelLayer.SIGN_TAP_LAYERS) {
                assertTrue("Missing tap layer $id in $theme", id in byId)
            }
        }
    }

    @Test
    fun glassFootprintsIncludesOpenLevelCutRings() {
        val frame = StationFrame(7.4391, 46.9488)
        val ring = listOf(XY(-30.0, -20.0), XY(30.0, -20.0), XY(30.0, 20.0), XY(-30.0, 20.0))
        val fp = GlassFootprints.of(emptyList(), levelCut = frame to listOf(ring))
        assertFalse(fp.isEmpty)
        assertTrue("Station centre must be cut out", fp.containsLonLat(frame.longitude, frame.latitude))
        assertFalse("Point 500 m away must remain uncut", fp.containsLonLat(frame.longitude + 0.01, frame.latitude))
    }

    @Test
    fun theMapWritesNoNamesOnAnyPartOfAnOpenLevel() {
        // An L of cells of a metre: a hall, and a passage as narrow as two of them.
        val (nx, ny) = 120 to 100
        val mask = ByteArray(nx * ny) { i -> if ((i % nx < 60 && i / nx < 50) || (i % nx in 20..31)) 1 else 0 }
        val field = LevelField(-10.0, 5.0, 1.0, nx, ny, mask, ByteArray(nx * ny), emptyList(), -10.0, 5.0, 110.0, 105.0)
        val side = LevelLayer.COVER_M
        val squares = field.squares(side)
        for (i in mask.indices step 7) {
            if (mask[i].toInt() == 0) continue
            val (x, y) = field.x0 + i % nx + 0.5 to field.y0 + i / nx + 0.5
            assertTrue("$x $y", squares.any { abs(it.x - x) <= side / 2 && abs(it.y - y) <= side / 2 })
        }
        assertTrue("the open ground keeps its names", squares.none { it.x > 60 })
    }

    @Test
    fun levelShadersAreValidEs300Sources() {
        for (src in
            listOf(
                LevelGlShaders.VERTEX,
                LevelGlShaders.SOLID_FRAGMENT,
                LevelGlShaders.RIM_BACK_FRAGMENT,
                LevelGlShaders.RIM_FRONT_FRAGMENT,
            )) {
            assertTrue(src.trimStart().startsWith("#version 300 es"))
            assertTrue(src.contains("void main()"))
        }
    }

    private fun containsZoomExpression(arr: JSONArray): Boolean {
        if (arr.length() == 1 && arr.optString(0) == "zoom") return true
        for (i in 0 until arr.length()) {
            val child = arr.optJSONArray(i)
            if (child != null && containsZoomExpression(child)) return true
        }
        return false
    }
}
