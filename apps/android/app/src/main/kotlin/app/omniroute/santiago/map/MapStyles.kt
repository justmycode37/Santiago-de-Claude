package app.omniroute.santiago.map

import android.content.Context
import kotlin.math.min
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

internal enum class BaseMap(val styleName: String) {
    DAY("light"),
    NIGHT("dark"),
    AERIAL("satellite"),
}

/**
 * One prepared style. Satellite carries the day or night map beneath its imagery, so it also depends on the dark mode.
 * [dark] is implied by the theme for the plain maps.
 */
internal data class StyleKey(val theme: BaseMap, val dark: Boolean) {
    /** The map drawn beneath the imagery, and the plain map's own style. */
    val map
        get() = if (dark) BaseMap.NIGHT else BaseMap.DAY

    companion object {
        fun of(theme: BaseMap, dark: Boolean) =
            StyleKey(theme, if (theme == BaseMap.AERIAL) dark else theme == BaseMap.NIGHT)
    }
}

/** swisstopo's streets and tracks, to be asked for: the engine draws them. shared/map-overlays.json */
internal const val TRANSPORT_QUERY = "transport-query"
internal const val ROUTE = "santiago-route"
internal const val TRAILS = "santiago-trails"
internal const val LEVEL_PLAN = "santiago-level-plan"
internal const val LEVEL_SIGNS = "santiago-level-signs"
internal const val BUILDINGS = "santiago-buildings"
internal const val ROAD_PORTALS = "santiago-road-portals"
internal const val TRIP_PINS = "santiago-trip-pins"
internal const val HIKING = "santiago-wanderland"
internal const val HIKING_CREDIT = "© FEDRO + canton"
internal const val HIKING_URL = "https://www.astra.admin.ch/astra/en/home.html"
internal const val RELIEF = "santiago-relief"
internal const val RELIEF_CREDIT = "© Mapterhorn · swissALTI3D © swisstopo"
internal const val RELIEF_CREDITS_URL = "https://mapterhorn.com/attribution/"

/** A readiness notification also dismisses a failure shown *after* the first successful load. */
internal class StyleRecovery {
    private var ready = false
    private var attempts = 0
    val retrying
        get() = attempts > 0

    fun failed(): Long {
        val backoff = 2_000L shl attempts
        attempts = min(4, attempts + 1)
        return backoff
    }

    fun loaded(): Boolean {
        val notify = !ready || retrying
        ready = true
        attempts = 0
        return notify
    }
}

internal object MapStyles {
    // Only the layers which still need a native custom layer host. All three
    // ground styles and their sources are part of the engine binary.
    private val prepared = mutableMapOf<StyleKey, String>()

    suspend fun prewarm(context: Context, key: StyleKey) {
        runCatching { load(context, key, fresh = false) }
    }

    fun clearMemory(keep: StyleKey? = null) {
        synchronized(prepared) { prepared.keys.retainAll(setOfNotNull(keep)) }
    }

    suspend fun load(context: Context, key: StyleKey, fresh: Boolean): String =
        withContext(Dispatchers.IO) {
            synchronized(prepared) {
                if (fresh) prepared.remove(key)
                prepared.getOrPut(key) {
                    val template = context.assets.open("map-overlays.json").bufferedReader().use { it.readText() }
                    prepare(template, key.theme)
                }
            }
        }

    fun prepare(raw: String, theme: BaseMap): String {
        val style = JSONObject(raw)
        val sources = style.getJSONObject("sources")
        for (name in
            listOf(
                TRAILS,
                LEVEL_PLAN,
                LEVEL_SIGNS,
                ROAD_PORTALS,
            )) {
            sources.put(name, JSONObject("""{"type":"geojson","data":{"type":"FeatureCollection","features":[]}}"""))
        }
        // ch.astra.wanderland, WMTS matrix set 3857_18. Inline XYZ tiles avoid any
        // metadata request while this optional layer is hidden. The service uses 256 px PNGs.
        sources.put(
            HIKING,
            JSONObject(
                """
            {"type":"raster","scheme":"xyz","tileSize":256,"minzoom":0,"maxzoom":18,
             "bounds":[5.140242,45.398181,11.47757,48.230651],"attribution":"$HIKING_CREDIT",
             "tiles":["https://wmts.geo.admin.ch/1.0.0/ch.astra.wanderland/default/current/3857/{z}/{x}/{y}.png"]}
        """,
            ),
        )
        val dark = theme == BaseMap.NIGHT
        // Android supports GPU hillshading of Terrarium DEMs, but has no style terrain mesh.
        // Do not request additional tiles for an aerial map, which has its own shadows.
        val addRelief = theme != BaseMap.AERIAL
        if (addRelief)
            sources.put(
                RELIEF,
                JSONObject(
                    """
            {"type":"raster-dem","tiles":["https://tiles.mapterhorn.com/{z}/{x}/{y}.webp"],
             "encoding":"terrarium","tileSize":512,"maxzoom":13,
             "bounds":[4.5,44.9,12.2,48.6],"attribution":"$RELIEF_CREDIT"}
        """,
                ),
            )
        val merged = style.getJSONArray("layers")
        // MapLibre Native neither loads nor searches a layer whose opacity is 0 (the web's does both). This little
        // of it is not seen.
        for (i in 0 until merged.length()) {
            val layer = merged.getJSONObject(i)
            if (layer.getString("id") != TRANSPORT_QUERY) continue
            layer.put("minzoom", 14).getJSONObject("paint").put("line-opacity", 0.001)
        }
        if (addRelief) merged.put(reliefLayer(dark))
        merged.append(levelPlanLayers(dark))
        if (sources.has("base_v1.0.0")) merged.put(buildingsLayer(dark))
        merged.append(routeLines(dark))
        merged.append(mapSymbols(dark))
        style.put("layers", merged)
        return style.toString()
    }

    private fun JSONArray.append(json: String) {
        val layers = JSONArray(json)
        for (i in 0 until layers.length()) put(layers.getJSONObject(i))
    }

    private fun reliefLayer(dark: Boolean) =
        JSONObject(
            """
        {"id":"$RELIEF","type":"hillshade","source":"$RELIEF","layout":{"visibility":"none"},
         "paint":{"hillshade-illumination-anchor":"map","hillshade-exaggeration":0.38,
                  "hillshade-shadow-color":"${if (dark) "#000006" else "#554e49"}",
                  "hillshade-highlight-color":"${if (dark) "#55627e" else "#ffffff"}",
                  "hillshade-accent-color":"${if (dark) "#0b0f18" else "#625c52"}"}}
    """,
        )

    // The swisstopo vector tiles carry individual render heights. Only extrude where supplied.
    // This layer is switched on for pitched cameras. The footprint map stays at ground level. Its colours are the
    // detailed buildings' far tone (CityLook), so the measured city and the blocks round it read as one.
    private fun buildingsLayer(dark: Boolean) =
        JSONObject(
            """
        {"id":"$BUILDINGS","source":"base_v1.0.0","source-layer":"building","type":"fill-extrusion",
         "minzoom":14.3,"filter":["has","render_height"],"layout":{"visibility":"none"},
         "paint":{"fill-extrusion-color":"${if (dark) CityLook.BLOCK_NIGHT else CityLook.BLOCK_DAY}",
                  "fill-extrusion-height":["get","render_height"],
                  "fill-extrusion-base":["coalesce",["get","render_min_height"],0],
                  "fill-extrusion-opacity":${CityLook.BLOCK_OPACITY}}}
    """,
        )

    private const val round = """"layout":{"line-cap":"round","line-join":"round"}"""

    /** 2D flat-map (and low-RAM fallback) floor plan layers for an open station level, hidden until active. */
    private fun levelPlanLayers(dark: Boolean): String {
        val pitBg = if (dark) "#1b2029" else "#c8c2b7"
        val groundBg = if (dark) "#232833" else "#e5dfd5"
        val floorCol = if (dark) "#383e48" else "#ebe5da"
        val platCol = if (dark) "#414e5f" else "#cfd8e3"
        val roomCol = if (dark) "#4a5365" else "#ccd2e1"
        val trackCol = if (dark) "#1e222a" else "#5c626b"
        val stairsCol = if (dark) "#7c8594" else "#7d766b"
        val escCol = if (dark) "#26c3ad" else "#0f9d8a"
        val wallCol = if (dark) "#788296" else "#5e6573"
        val liftCol = if (dark) "#6e9de0" else "#3e70b3"
        return """
        [
          {"id":"level-plan-pit","type":"fill","source":"$LEVEL_PLAN","filter":["==","kind","pit"],
           "layout":{"visibility":"none"},
           "paint":{"fill-color":"$pitBg","fill-opacity":0.95}},
          {"id":"level-plan-ground","type":"fill","source":"$LEVEL_PLAN","filter":["==","kind","ground"],
           "layout":{"visibility":"none"},
           "paint":{"fill-color":"$groundBg","fill-opacity":0.92}},
          {"id":"level-plan-floor","type":"fill","source":"$LEVEL_PLAN","filter":["==","kind","floor"],
           "layout":{"visibility":"none"},
           "paint":{"fill-color":"$floorCol","fill-outline-color":"$wallCol"}},
          {"id":"level-plan-platform","type":"fill","source":"$LEVEL_PLAN","filter":["==","kind","platform"],
           "layout":{"visibility":"none"},
           "paint":{"fill-color":"$platCol","fill-outline-color":"$wallCol"}},
          {"id":"level-plan-room","type":"fill","source":"$LEVEL_PLAN","filter":["==","kind","room"],
           "layout":{"visibility":"none"},
           "paint":{"fill-color":"$roomCol","fill-outline-color":"$wallCol"}},
          {"id":"level-plan-lift","type":"fill","source":"$LEVEL_PLAN","filter":["==","kind","lift"],
           "layout":{"visibility":"none"},
           "paint":{"fill-color":"$liftCol","fill-opacity":0.75}},
          {"id":"level-plan-track","type":"line","source":"$LEVEL_PLAN","filter":["==","kind","track"],
           "layout":{"visibility":"none","line-cap":"round","line-join":"round"},
           "paint":{"line-color":"$trackCol","line-width":["interpolate",["linear"],["zoom"],15,1.5,18,4.2]}},
          {"id":"level-plan-stairs","type":"fill","source":"$LEVEL_PLAN","filter":["in","kind","stairs","ramp"],
           "layout":{"visibility":"none"},
           "paint":{"fill-color":"$stairsCol"}},
          {"id":"level-plan-escalator","type":"fill","source":"$LEVEL_PLAN","filter":["==","kind","escalator"],
           "layout":{"visibility":"none"},
           "paint":{"fill-color":"$escCol"}},
          {"id":"level-plan-wall","type":"line","source":"$LEVEL_PLAN","filter":["==","kind","wall"],
           "layout":{"visibility":"none","line-cap":"round","line-join":"round"},
           "paint":{"line-color":"$wallCol","line-width":["interpolate",["linear"],["zoom"],16,1.1,19,2.2]}}
        ]
        """
    }

    private fun routeLines(dark: Boolean): String {
        val casing = if (dark) "#0b0d10" else "#ffffff"
        return """
        [
          {"id":"$HIKING","type":"raster","source":"$HIKING","layout":{"visibility":"none"},
           "paint":{"raster-opacity":0.6,"raster-fade-duration":150}},
          {"id":"trail-outline","type":"line","source":"$TRAILS",$round,
           "filter":["==",["get","dashed"],false],
           "paint":{"line-width":7,"line-color":"$casing","line-opacity":0.93}},
          {"id":"trail-line","type":"line","source":"$TRAILS",$round,
           "filter":["==",["get","dashed"],false],
           "paint":{"line-width":4,"line-color":["get","color"]}},
          {"id":"trail-dashed","type":"line","source":"$TRAILS","filter":["==",["get","dashed"],true],
           "paint":{"line-width":4,"line-color":["get","color"],"line-dasharray":[1.4,1]}},
          {"id":"road-portal","type":"symbol","source":"$ROAD_PORTALS","minzoom":14,
           "layout":{"icon-image":"santiago-road-portal","icon-padding":1}}
        ]
        """
    }

    private fun mapSymbols(dark: Boolean): String {
        val ink = if (dark) "#f2f3f5" else "#14161a"
        val paper = if (dark) "#14161a" else "#ffffff"
        return """
        [
          {"id":"level-sign-island-bg","type":"circle","source":"$LEVEL_SIGNS","minzoom":16.2,"maxzoom":18.0,
           "filter":["==","kind","island"],
           "paint":{"circle-color":"${if (dark) "#1f293a" else "#1f3251"}","circle-stroke-color":"#ffffff",
                    "circle-stroke-width":1.4,
                    "circle-radius":["interpolate",["linear"],["zoom"],16.2,11,17.9,14]}},
          {"id":"level-sign-island-text","type":"symbol","source":"$LEVEL_SIGNS","minzoom":16.2,"maxzoom":18.0,
           "filter":["==","kind","island"],
           "layout":{"text-field":["get","text"],"text-font":["Frutiger Neue Bold"],
                     "text-size":["interpolate",["linear"],["zoom"],16.2,10,17.9,12],"text-offset":[0,0.08],
                     "text-allow-overlap":true,"text-ignore-placement":true},
           "paint":{"text-color":"#ffffff"}},
          {"id":"level-sign-platform-solo-bg","type":"circle","source":"$LEVEL_SIGNS","minzoom":16.2,
           "filter":["==","kind","platform-solo"],
           "paint":{"circle-color":"${if (dark) "#1f293a" else "#1f3251"}","circle-stroke-color":"#ffffff",
                    "circle-stroke-width":1.4,
                    "circle-radius":["interpolate",["linear"],["zoom"],16.2,9.5,19,13]}},
          {"id":"level-sign-platform-solo-text","type":"symbol","source":"$LEVEL_SIGNS","minzoom":16.2,
           "filter":["==","kind","platform-solo"],
           "layout":{"text-field":["get","text"],"text-font":["Frutiger Neue Bold"],
                     "text-size":["interpolate",["linear"],["zoom"],16.2,10.5,19,13.5],"text-offset":[0,0.08],
                     "text-allow-overlap":true,"text-ignore-placement":true},
           "paint":{"text-color":"#ffffff"}},
          {"id":"level-sign-platform-bg","type":"circle","source":"$LEVEL_SIGNS","minzoom":18.0,
           "filter":["==","kind","platform"],
           "paint":{"circle-color":"${if (dark) "#1f293a" else "#1f3251"}","circle-stroke-color":"#ffffff",
                    "circle-stroke-width":1.4,
                    "circle-radius":["interpolate",["linear"],["zoom"],18.0,11,19,13]}},
          {"id":"level-sign-platform-text","type":"symbol","source":"$LEVEL_SIGNS","minzoom":18.0,
           "filter":["==","kind","platform"],
           "layout":{"text-field":["get","text"],"text-font":["Frutiger Neue Bold"],
                     "text-size":["interpolate",["linear"],["zoom"],18.0,12,19,13.5],"text-offset":[0,0.08],
                     "text-allow-overlap":true,"text-ignore-placement":true},
           "paint":{"text-color":"#ffffff"}},
          {"id":"level-sign-sector","type":"symbol","source":"$LEVEL_SIGNS","minzoom":18.4,
           "filter":["==","kind","sector"],
           "layout":{"text-field":["get","text"],"text-font":["Frutiger Neue Bold"],"text-size":11,
                     "text-padding":2},
           "paint":{"text-color":"${if (dark) "#c8d6eb" else "#2c466e"}","text-halo-color":"$paper","text-halo-width":1.8}},
          {"id":"level-sign-place","type":"symbol","source":"$LEVEL_SIGNS","minzoom":17.2,
           "filter":["==","kind","place"],
           "layout":{"text-field":["get","text"],"text-font":["Frutiger Neue Bold"],"text-size":11.5,
                     "text-max-width":10,"text-padding":4},
           "paint":{"text-color":"$ink","text-halo-color":"$paper","text-halo-width":2.0}},
          {"id":"level-sign-exit","type":"symbol","source":"$LEVEL_SIGNS","minzoom":17.6,
           "filter":["==","kind","exit"],
           "layout":{"text-field":["get","text"],"text-font":["Frutiger Neue Regular"],"text-size":11,
                     "text-max-width":10,"text-padding":4},
           "paint":{"text-color":"$ink","text-halo-color":"$paper","text-halo-width":1.8}},
          {"id":"level-sign-shop","type":"symbol","source":"$LEVEL_SIGNS","minzoom":18.4,
           "filter":["==","kind","shop"],
           "layout":{"text-field":["get","text"],"text-font":["Frutiger Neue Regular"],"text-size":10.5,
                     "text-max-width":9,"text-padding":4},
           "paint":{"text-color":"${if (dark) "#d8dce6" else "#3e4652"}","text-halo-color":"$paper","text-halo-width":1.6}},
          {"id":"level-sign-service","type":"symbol","source":"$LEVEL_SIGNS","minzoom":18.4,
           "filter":["==","kind","service"],
           "layout":{"text-field":["get","text"],"text-font":["Frutiger Neue Regular"],"text-size":10.5,
                     "text-max-width":9,"text-padding":4},
           "paint":{"text-color":"${if (dark) "#d8dce6" else "#3e4652"}","text-halo-color":"$paper","text-halo-width":1.6}}
        ]
        """
    }
}
