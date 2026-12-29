package app.omniroute.santiago.map

import android.content.Context
import app.omniroute.santiago.BuildConfig
import app.omniroute.santiago.network.SharedHttp
import java.io.File
import java.io.IOException
import java.security.MessageDigest
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import okhttp3.Cache
import okhttp3.CacheControl
import okhttp3.Call
import okhttp3.Callback
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import org.json.JSONArray
import org.json.JSONObject

/** swisstopo supplies a single light style. The night palette follows apps/web/src/map-style.ts. */
internal enum class BaseMap(val styleName: String) {
    DAY("lightbasemap"),
    NIGHT("lightbasemap"),
    AERIAL("imagerybasemap");

    val url
        get() = "https://vectortiles.geo.admin.ch/styles/ch.swisstopo.$styleName.vt/style.json"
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

/** The imagery style's own lines and labels share ids with the map's layers, so they get their own. */
internal const val AERIAL_PREFIX = "aerial_"

internal const val ROUTE = "santiago-route"
internal const val TRAILS = "santiago-trails"
internal const val PLACES = "santiago-places"
internal const val PLATFORMS = "santiago-platforms"
internal const val BOARD_PLATFORM = "santiago-board-platform"
internal const val LEVEL_PLAN = "santiago-level-plan"
internal const val LEVEL_SIGNS = "santiago-level-signs"
internal const val BUILDINGS = "santiago-buildings"
internal const val ROAD_PORTALS = "santiago-road-portals"
internal const val COMMUNITY_PINS = "santiago-community"
internal const val PIN_FEEDBACK = "santiago-pin-feedback"
internal const val TRIP_PINS = "santiago-trip-pins"
internal const val SEARCH_PINS = "santiago-search-pins"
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
    private const val PREPARED_DIR = "santiago-prepared-styles"
    private const val RAW_CACHE_DIR = "swisstopo-styles"
    private const val CACHE_SCHEMA = "v4"
    private const val MAX_CACHED_BYTES = 8L * 1024 * 1024

    private var http: OkHttpClient? = null
    private val prepared = mutableMapOf<StyleKey, String>()
    private val loadLocks = mutableMapOf<StyleKey, Mutex>()

    @Synchronized private fun lockFor(key: StyleKey): Mutex = loadLocks.getOrPut(key) { Mutex() }

    @Synchronized
    private fun client(context: Context) =
        http
            ?: SharedHttp.newBuilder()
                .cache(Cache(File(context.cacheDir, RAW_CACHE_DIR), 4L * 1024 * 1024))
                .connectTimeout(5, TimeUnit.SECONDS)
                .callTimeout(10, TimeUnit.SECONDS)
                .build()
                .also { http = it }

    /**
     * Pre-warms a cached style off the main thread when the HTTP style cache already exists, so style loading overlaps
     * with Compose and GL initialization without starting extra network traffic on fresh installs or offline unit
     * tests.
     */
    suspend fun prewarm(context: Context, key: StyleKey) {
        val app = context.applicationContext
        val hasRawCache = withContext(Dispatchers.IO) { File(app.cacheDir, RAW_CACHE_DIR).isDirectory }
        if (!hasRawCache) return
        runCatching { load(app, key, fresh = false) }
    }

    /** Drops cached prepared style strings from RAM (disk cache makes reloading cheap). */
    fun clearMemory(keep: StyleKey? = null) {
        synchronized(prepared) {
            if (keep == null) prepared.clear() else prepared.keys.retainAll(setOf(keep))
        }
    }

    suspend fun load(context: Context, key: StyleKey, fresh: Boolean): String {
        if (!fresh) {
            synchronized(prepared) {
                prepared[key]?.let {
                    return it
                }
            }
        }
        return lockFor(key).withLock {
            synchronized(prepared) {
                if (fresh) prepared.remove(key)
                else
                    prepared[key]?.let {
                        return@withLock it
                    }
            }
            val factory = withContext(Dispatchers.IO) { client(context) }
            val raw = fetch(factory, key.theme, fresh)
            // Without the map beneath, satellite still opens: it then switches like a separate style.
            val beneath =
                if (key.theme != BaseMap.AERIAL) null
                else
                    try {
                        fetch(factory, key.map, fresh)
                    } catch (e: IOException) {
                        null
                    }
            val cacheDir = File(context.cacheDir, PREPARED_DIR)
            prepareCached(cacheDir, key, raw, beneath, fresh).also {
                if (key.theme != BaseMap.AERIAL || beneath != null) synchronized(prepared) { prepared[key] = it }
            }
        }
    }

    internal suspend fun prepareCached(
        cacheDir: File,
        key: StyleKey,
        raw: String,
        beneath: String?,
        fresh: Boolean,
        versionKey: String = "${BuildConfig.VERSION_CODE}:${BuildConfig.VERSION_NAME}",
        onPrepare: () -> Unit = {},
    ): String {
        val cacheable = key.theme != BaseMap.AERIAL || beneath != null
        val digest = if (cacheable) cacheDigest(versionKey, key, raw, beneath) else null
        val file = if (cacheable) cacheFile(cacheDir, key) else null
        if (!fresh && file != null && digest != null) {
            val cached = withContext(Dispatchers.IO) { readDiskCache(file, digest) }
            if (cached != null) return cached
        }
        val built =
            withContext(Dispatchers.Default) {
                onPrepare()
                prepare(raw, key.theme, beneath, key.dark)
            }
        if (file != null && digest != null) {
            withContext(Dispatchers.IO) { writeDiskCache(file, digest, built) }
        }
        return built
    }

    private fun cacheFile(cacheDir: File, key: StyleKey): File =
        File(cacheDir, "${key.theme.name.lowercase()}-${if (key.dark) "dark" else "light"}.cache")

    private fun cacheDigest(versionKey: String, key: StyleKey, raw: String, beneath: String?): String {
        val md = MessageDigest.getInstance("SHA-256")
        fun feed(part: String) {
            val bytes = part.toByteArray(Charsets.UTF_8)
            md.update(bytes.size.toString().toByteArray(Charsets.UTF_8))
            md.update(':'.code.toByte())
            md.update(bytes)
            md.update('\n'.code.toByte())
        }
        feed(CACHE_SCHEMA)
        feed(versionKey)
        feed(key.theme.name)
        feed(if (key.dark) "1" else "0")
        feed(raw)
        feed(beneath ?: "<none>")
        return md.digest().joinToString("") { "%02x".format(it) }
    }

    private fun sha256Hex(bytes: ByteArray, offset: Int = 0, length: Int = bytes.size - offset): String {
        val md = MessageDigest.getInstance("SHA-256")
        md.update(bytes, offset, length)
        return md.digest().joinToString("") { "%02x".format(it) }
    }

    private fun readDiskCache(file: File, expectedDigest: String): String? =
        try {
            if (!file.isFile || file.length() !in 132L..MAX_CACHED_BYTES) return null
            val bytes = file.readBytes()
            val nl = bytes.indexOf('\n'.code.toByte())
            if (nl <= 0 || nl >= bytes.size - 1) return null
            // Header format: "<inputSha256> <bodyByteLength> <bodySha256>"
            val parts = String(bytes, 0, nl, Charsets.UTF_8).split(' ')
            if (parts.size != 3 || parts[0] != expectedDigest) return null
            val expectedLen = parts[1].toIntOrNull() ?: return null
            val bodyOffset = nl + 1
            val bodyLen = bytes.size - bodyOffset
            if (bodyLen != expectedLen || bodyLen < 2) return null
            if (bytes[bodyOffset] != '{'.code.toByte() || bytes[bytes.size - 1] != '}'.code.toByte()) return null
            if (sha256Hex(bytes, bodyOffset, bodyLen) != parts[2]) return null
            String(bytes, bodyOffset, bodyLen, Charsets.UTF_8)
        } catch (_: IOException) {
            null
        }

    private fun writeDiskCache(file: File, digest: String, json: String) {
        try {
            val dir = file.parentFile ?: return
            if (!dir.exists()) dir.mkdirs()
            val bodyBytes = json.toByteArray(Charsets.UTF_8)
            val header = "$digest ${bodyBytes.size} ${sha256Hex(bodyBytes)}\n".toByteArray(Charsets.UTF_8)
            val tmp = File(dir, "${file.name}.tmp")
            tmp.outputStream().buffered().use { out ->
                out.write(header)
                out.write(bodyBytes)
            }
            if (!tmp.renameTo(file)) {
                file.delete()
                if (!tmp.renameTo(file)) tmp.delete()
            }
        } catch (_: IOException) {
            // Cache write failure is harmless; next start falls back to prepare().
        }
    }

    internal suspend fun fetch(factory: Call.Factory, theme: BaseMap, fresh: Boolean): String {
        suspend fun read(policy: CacheControl): String = suspendCancellableCoroutine { continuation ->
            val request = Request.Builder().url(theme.url).cacheControl(policy).build()
            val call = factory.newCall(request)
            continuation.invokeOnCancellation { call.cancel() }
            call.enqueue(
                object : Callback {
                    override fun onFailure(call: Call, e: IOException) = continuation.resumeWithException(e)

                    override fun onResponse(call: Call, response: Response) {
                        try {
                            val json = response.use {
                                if (!it.isSuccessful) throw IOException("Map style HTTP ${it.code}")
                                val body = it.body ?: throw IOException("Empty map style")
                                // Enforce this limit on the decoded stream, including gzip responses.
                                if (body.source().request(2L * 1024 * 1024)) throw IOException("Invalid map style")
                                body.string()
                            }
                            continuation.resume(json)
                        } catch (e: IOException) {
                            continuation.resumeWithException(e)
                        }
                    }
                },
            )
        }
        return try {
            // A failed native style parse may involve a malformed cached response.
            read(if (fresh) CacheControl.FORCE_NETWORK else CacheControl.Builder().maxStale(12, TimeUnit.HOURS).build())
        } catch (e: IOException) {
            // Even after a long offline period the previously visited area should open.
            try {
                read(CacheControl.FORCE_CACHE)
            } catch (_: IOException) {
                throw e
            }
        }
    }

    /**
     * Put all overlays in the style before handing it to MapLibre. Replacing the style recreates every source as a
     * unit, with the vehicle and location canvas independent of the swap.
     *
     * For satellite, [beneath] is the light base style. Its layers go under the imagery unchanged (in the night palette
     * if [darkBeneath]), with only its labels hidden. MapLibre keeps the shared vector tiles across a style swap and
     * draws them with the layers they were last parsed for until they are parsed again. With the same layers in both
     * styles, the map stays in place until imagery covers it, and on the way back its buildings and water are already
     * there.
     */
    fun prepare(raw: String, theme: BaseMap, beneath: String? = null, darkBeneath: Boolean = false): String {
        val style = JSONObject(raw)
        require(style.getInt("version") == 8)
        listOf("center", "zoom", "bearing", "pitch").forEach { style.remove(it) }
        val sources = style.getJSONObject("sources")
        val under = beneath?.takeIf { theme == BaseMap.AERIAL }?.let(::JSONObject)?.takeIf { it.getInt("version") == 8 }
        under?.getJSONObject("sources")?.let { extra ->
            for (id in extra.keys()) if (!sources.has(id)) sources.put(id, extra.get(id))
        }
        // These two TileJSONs are shared by the light and dark map, and base by satellite too.
        // Inlining v1.0.0 gives the renderer one connection and cache key per tile, like tilejson.ts.
        for (id in listOf("base", "relief")) {
            val src = sources.optJSONObject("${id}_v1.0.0") ?: continue
            val base = "https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.$id.vt/v1.0.0/"
            if (src.optString("url") != base + "tiles.json") continue
            src.remove("url")
            src.put("tiles", JSONArray().put(base + "{z}/{x}/{y}.pbf"))
                .put("minzoom", 0)
                .put("maxzoom", 14)
                .put("bounds", JSONArray("[3.57,44.18,13.66,48.88]"))
                .put("attribution", "© swisstopo")
        }
        for (name in
            listOf(
                ROUTE,
                TRAILS,
                PLACES,
                PLATFORMS,
                BOARD_PLATFORM,
                LEVEL_PLAN,
                LEVEL_SIGNS,
                ROAD_PORTALS,
                COMMUNITY_PINS,
                PIN_FEEDBACK,
                TRIP_PINS,
                SEARCH_PINS,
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
        var addRelief = theme != BaseMap.AERIAL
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
        val baseLayers = style.getJSONArray("layers")
        val merged = JSONArray()
        if (under != null) {
            val mapLayers = under.getJSONArray("layers")
            for (i in 0 until mapLayers.length()) {
                val layer = mapLayers.getJSONObject(i)
                optimizeLayer(layer)
                if (darkBeneath) nightLayer(layer)
                // Labels are the imagery style's own. Hidden ones are not even laid out.
                if (layer.getString("type") == "symbol") {
                    layer.put("layout", (layer.optJSONObject("layout") ?: JSONObject()).put("visibility", "none"))
                }
                merged.put(layer)
            }
        }
        var inserted = false
        fun insertLines() {
            if (inserted) return
            inserted = true
            merged.append(levelPlanLayers(dark))
            if (sources.has("base_v1.0.0")) merged.put(buildingsLayer(dark))
            merged.append(routeLines(dark))
        }
        for (i in 0 until baseLayers.length()) {
            val layer = baseLayers.getJSONObject(i)
            if (under != null) {
                // The map beneath has the background: it shows until the imagery arrives.
                if (layer.getString("type") == "background") continue
                layer.put("id", AERIAL_PREFIX + layer.getString("id"))
            }
            optimizeLayer(layer)
            if (dark) nightLayer(layer)
            if (addRelief && (layer.getString("id") == "landuse_outline" || layer.getString("type") == "symbol")) {
                merged.put(reliefLayer(dark))
                addRelief = false
            }
            if (layer.getString("type") == "symbol") insertLines()
            merged.put(layer)
        }
        if (addRelief) merged.put(reliefLayer(dark))
        insertLines()
        merged.append(mapSymbols(dark, theme == BaseMap.AERIAL))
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
          {"id":"level-plan-stairs","type":"line","source":"$LEVEL_PLAN","filter":["in","kind","stairs","ramp"],
           "layout":{"visibility":"none"},
           "paint":{"line-color":"$stairsCol","line-width":["interpolate",["linear"],["zoom"],16,2.5,19,6],
                    "line-dasharray":[0.8,0.6]}},
          {"id":"level-plan-escalator","type":"line","source":"$LEVEL_PLAN","filter":["==","kind","escalator"],
           "layout":{"visibility":"none"},
           "paint":{"line-color":"$escCol","line-width":["interpolate",["linear"],["zoom"],16,2.5,19,6],
                    "line-dasharray":[0.8,0.6]}},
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
           "layout":{"icon-image":"santiago-road-portal","icon-padding":1}},
          {"id":"friend-ride","type":"line","source":"$ROUTE","filter":["==","kind","friend"],
           "layout":{"line-join":"round"},
           "paint":{"line-width":4,"line-color":"${if (dark) "#d6e3ff" else "#344d77"}","line-dasharray":[1.4,1]}},
          {"id":"ride-casing","type":"line","source":"$ROUTE","layout":{"line-join":"round"},"filter":["==","kind","ride"],
           "paint":{"line-color":"$casing","line-width":["interpolate",["linear"],["zoom"],10,5,17,10],"line-opacity":["get","opacity"]}},
          {"id":"ride-casing-tunnel","type":"line","source":"$ROUTE","layout":{"line-join":"round"},
           "filter":["all",["==",["get","kind"],"ride-tunnel"],["<",["coalesce",["get","deep"],1],1]],
           "paint":{"line-color":"$casing","line-width":["interpolate",["linear"],["zoom"],10,5,17,10],
                    "line-opacity":["*",["get","opacity"],["-",1,["coalesce",["get","deep"],1]]]}},
          {"id":"ride-tunnel","type":"line","source":"$ROUTE","filter":["==","kind","ride-tunnel"],
           "layout":{"line-join":"round"},
           "paint":{"line-color":["get","color"],"line-width":["interpolate",["linear"],["zoom"],10,3,17,6],
                    "line-blur":["interpolate",["linear"],["zoom"],10,["*",["coalesce",["get","deep"],1],0.75],17,["*",["coalesce",["get","deep"],1],1.5]],
                    "line-opacity":["*",["get","opacity"],["-",1,["*",0.64,["coalesce",["get","deep"],1]]]]}},
          {"id":"ride-line","type":"line","source":"$ROUTE",$round,"filter":["==","kind","ride"],
           "paint":{"line-color":["get","color"],"line-width":["interpolate",["linear"],["zoom"],10,3,17,6],
                    "line-opacity":["get","opacity"]}},
          {"id":"walk-casing","type":"line","source":"$ROUTE",$round,"filter":["in","kind","walk","underpass"],
           "paint":{"line-color":"#14161a","line-width":["interpolate",["linear"],["zoom"],10,5,17,10.5],
                    "line-opacity":["*",0.75,["get","opacity"]]}},
          {"id":"walk-line","type":"line","source":"$ROUTE",$round,"filter":["==","kind","walk"],
           "paint":{"line-color":"#ffd34b","line-width":["interpolate",["linear"],["zoom"],10,3.5,17,8],"line-opacity":["get","opacity"]}},
          {"id":"walk-underpass","type":"line","source":"$ROUTE","filter":["==","kind","underpass"],
           "paint":{"line-color":"#ffe199","line-width":["interpolate",["linear"],["zoom"],10,3.5,17,8],
                    "line-dasharray":[2.5,0.85],"line-opacity":["get","opacity"]}},
          {"id":"walk-guess","type":"line","source":"$ROUTE","filter":["==","kind","guess"],
           "paint":{"line-color":"#ffd34b","line-width":["interpolate",["linear"],["zoom"],10,3.5,17,8],
                    "line-dasharray":[1,1.2],"line-opacity":["get","opacity"]}},
          {"id":"walk-covered","type":"line","source":"$ROUTE","minzoom":15,"filter":["==","kind","covered"],
           "paint":{"line-color":"#14161a","line-width":["interpolate",["linear"],["zoom"],10,1,17,2.2],
                    "line-dasharray":[2,2],"line-opacity":["*",0.8,["get","opacity"]]}}
        ]
        """
    }

    private fun mapSymbols(dark: Boolean, satellite: Boolean = false): String {
        val ink = if (dark) "#f2f3f5" else "#14161a"
        val paper = if (dark) "#14161a" else "#ffffff"
        val lightOnDarkSearch = dark || satellite
        val searchInk = if (lightOnDarkSearch) "#ffffff" else "#1c1c1e"
        val searchHalo = if (lightOnDarkSearch) "#000000" else "#ffffff"
        val searchGlowColor = if (lightOnDarkSearch) "#f2f3f5" else "#14161a"
        val searchGlowOpacity = if (lightOnDarkSearch) 0.26 else 0.20
        return """
        [
          {"id":"platform-dot","type":"circle","source":"$PLATFORMS","minzoom":17,
           "paint":{"circle-color":"#ffffff","circle-stroke-color":"#808994","circle-stroke-width":0.45,
                    "circle-radius":["interpolate",["linear"],["zoom"],17,["case",["==",["get","ref"],""],4,7],19,["case",["==",["get","ref"],""],6,11]],
                    "circle-opacity":["interpolate",["linear"],["zoom"],17,0,17.4,1]}},
          {"id":"platform-ref","type":"symbol","source":"$PLATFORMS","minzoom":17,"filter":["!=","ref",""],
           "layout":{"text-field":["get","ref"],"text-font":["Frutiger Neue Bold"],
                     "text-size":["interpolate",["linear"],["zoom"],17,10,19,14],"text-offset":[0,0.135],
                     "text-ignore-placement":true,"text-padding":0},
           "paint":{"text-color":"#1c1c1e","text-halo-color":"#1c1c1e","text-halo-width":0.35,
                    "text-opacity":["interpolate",["linear"],["zoom"],17,0,17.4,1]}},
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
          {"id":"walk-arrows","type":"symbol","source":"$ROUTE","minzoom":14.5,"filter":["in","kind","walk","underpass"],
           "layout":{"symbol-placement":"line","symbol-spacing":["interpolate",["linear"],["zoom"],14.5,18,18,30],
                     "icon-image":"santiago-walk-arrow","icon-rotation-alignment":"map",
                     "icon-allow-overlap":true,"icon-ignore-placement":true,"icon-padding":0,
                     "icon-size":["interpolate",["linear"],["zoom"],14.5,0.6,17,1]},
           "paint":{"icon-opacity":["get","opacity"]}},
          {"id":"route-stops","type":"circle","source":"$ROUTE","filter":["==","kind","stop"],
           "paint":{"circle-color":"$paper","circle-stroke-color":["get","color"],
                    "circle-stroke-width":["case",["get","end"],3,2],
                    "circle-radius":["interpolate",["linear"],["zoom"],9,["case",["get","end"],3,0],13,["case",["get","end"],5,2.5],17,["case",["get","end"],7,4.5]],
                    "circle-opacity":["get","opacity"],"circle-stroke-opacity":["get","opacity"]}},
          {"id":"route-portal","type":"symbol","source":"$ROUTE","minzoom":14,"filter":["==","kind","portal"],
           "layout":{"icon-image":"santiago-portal","icon-padding":2},"paint":{"icon-opacity":["get","opacity"]}},
          {"id":"route-door","type":"circle","source":"$ROUTE","minzoom":15,"filter":["==","kind","door"],
           "paint":{"circle-color":"#ffd34b","circle-stroke-color":"#14161a","circle-stroke-width":2.5,
                    "circle-radius":["interpolate",["linear"],["zoom"],15,3.5,18,7],
                    "circle-opacity":["get","opacity"],"circle-stroke-opacity":["get","opacity"]}},
          {"id":"route-platform","type":"symbol","source":"$ROUTE","minzoom":13,"filter":["==","kind","sign"],
           "layout":{"text-field":["get","label"],"text-font":["Frutiger Neue Bold"],"text-size":13,"text-anchor":"left",
                     "text-offset":[0.95,0],"text-allow-overlap":true,"text-ignore-placement":true},
           "paint":{"text-color":"$ink","text-halo-color":"$paper","text-halo-width":2.75,"text-opacity":["get","opacity"]}},
          {"id":"route-level","type":"symbol","source":"$ROUTE","minzoom":16,"filter":["==","kind","level"],
           "layout":{"text-field":["get","label"],"text-font":["Frutiger Neue Bold"],"text-size":12,"text-anchor":"bottom",
                     "text-offset":[0,-0.5],"text-ignore-placement":true},
           "paint":{"text-color":"$ink","text-halo-color":"$paper","text-halo-width":2.5,"text-opacity":["get","opacity"]}},
          {"id":"place-halo","type":"circle","source":"$PLACES","filter":["==","selected",true],
           "paint":{"circle-radius":25,"circle-color":"$ink","circle-opacity":0.22,"circle-blur":0.4}},
          {"id":"community-direct-halo","type":"circle","source":"$COMMUNITY_PINS","filter":["==",["get","selected"],true],
           "paint":{"circle-radius":25,"circle-color":"$ink","circle-opacity":0.22,"circle-blur":0.4}},
          {"id":"pin-press-halo","type":"circle","source":"$PIN_FEEDBACK",
           "paint":{"circle-radius":25,"circle-color":"$ink","circle-opacity":0.22,"circle-blur":0.4}},
          {"id":"place-dot","type":"circle","source":"$PLACES","filter":["has","rank"],
           "paint":{"circle-radius":["case",["get","selected"],20,12],"circle-color":["get","color"],
                    "circle-stroke-color":["case",["get","selected"],"$ink","#ffffff"],"circle-stroke-width":2}},
          {"id":"place-number","type":"symbol","source":"$PLACES","filter":["has","rank"],
           "layout":{"text-field":["get","rank"],"text-font":["Frutiger Neue Bold"],
                     "text-size":["case",["get","selected"],16,13],"text-offset":[0,0.08],
                     "text-ignore-placement":true,"text-allow-overlap":true},"paint":{"text-color":"#ffffff"}},
          {"id":"community-pin","type":"symbol","source":"$PLACES","filter":["all",["has","icon"],["!=",["get","selected"],true]],
           "layout":{"icon-image":["get","icon"],"icon-size":["interpolate",["linear"],["zoom"],12.5,0.65,17,0.8125],
                     "icon-padding":["interpolate",["linear"],["zoom"],13,16,17,8,18.5,3],
                     "symbol-sort-key":["get","index"],
                     "text-field":["step",["zoom"],"",18,["get","label"]],
                     "text-font":["Frutiger Neue Regular"],"text-size":12,"text-anchor":"top",
                     "text-offset":[0,1.15],"text-max-width":9,"text-optional":true},
           "paint":{"text-color":"$ink","text-halo-color":"$paper","text-halo-width":2}},
          {"id":"community-pin-selected","type":"symbol","source":"$PLACES","filter":["all",["has","icon"],["==",["get","selected"],true]],
           "layout":{"icon-image":["get","icon"],"icon-size":["interpolate",["linear"],["zoom"],12.5,0.65,17,0.8125],
                     "icon-padding":["interpolate",["linear"],["zoom"],13,16,17,8,18.5,3],
                     "icon-allow-overlap":true,
                     "text-field":["step",["zoom"],"",18,["get","label"]],
                     "text-font":["Frutiger Neue Regular"],"text-size":12,"text-anchor":"top",
                     "text-offset":[0,1.15],"text-max-width":9,"text-optional":true},
           "paint":{"text-color":"$ink","text-halo-color":"$paper","text-halo-width":2}},
          {"id":"community-direct-pin","type":"symbol","source":"$COMMUNITY_PINS","filter":["!=",["get","selected"],true],
           "layout":{"icon-image":["get","icon"],"icon-size":["interpolate",["linear"],["zoom"],12.5,0.65,17,0.8125],
                     "icon-padding":["interpolate",["linear"],["zoom"],13,16,17,8,18.5,3],
                     "symbol-sort-key":["get","index"],
                     "text-field":["step",["zoom"],"",18,["get","label"]],
                     "text-font":["Frutiger Neue Regular"],"text-size":12,"text-anchor":"top",
                     "text-offset":[0,1.15],"text-max-width":9,"text-optional":true},
           "paint":{"text-color":"$ink","text-halo-color":"$paper","text-halo-width":2}},
          {"id":"community-direct-pin-selected","type":"symbol","source":"$COMMUNITY_PINS","filter":["==",["get","selected"],true],
           "layout":{"icon-image":["get","icon"],"icon-size":["interpolate",["linear"],["zoom"],12.5,0.65,17,0.8125],
                     "icon-padding":["interpolate",["linear"],["zoom"],13,16,17,8,18.5,3],
                     "icon-allow-overlap":true,
                     "text-field":["step",["zoom"],"",18,["get","label"]],
                     "text-font":["Frutiger Neue Regular"],"text-size":12,"text-anchor":"top",
                     "text-offset":[0,1.15],"text-max-width":9,"text-optional":true},
           "paint":{"text-color":"$ink","text-halo-color":"$paper","text-halo-width":2}},
          {"id":"place-name","type":"symbol","source":"$PLACES",
           "filter":["all",["has","rank"],["==","selected",false]],
           "layout":{"text-field":["get","label"],"text-font":["Frutiger Neue Bold"],"text-anchor":"top","text-size":12,
                     "text-offset":[0,1.45],"text-max-width":11,"text-padding":4},
           "paint":{"text-color":"$ink","text-halo-color":"$paper","text-halo-width":2}},
          {"id":"selected-name","type":"symbol","source":"$PLACES","filter":["==","selected",true],
           "layout":{"text-field":["get","label"],"text-font":["Frutiger Neue Bold"],"text-anchor":"top","text-size":14,
                     "text-offset":[0,1.9],"text-max-width":13,"text-allow-overlap":true},
           "paint":{"text-color":"$ink","text-halo-color":"$paper","text-halo-width":2.8}},
          {"id":"board-platform-glow","type":"circle","source":"$BOARD_PLATFORM","minzoom":13.5,
           "paint":{"circle-color":"#ffd34b","circle-radius":["+",["get","radius"],11],
                    "circle-blur":0.45,"circle-opacity":0.54}},
          {"id":"board-platform","type":"circle","source":"$BOARD_PLATFORM","minzoom":13.5,
           "paint":{"circle-color":"#ffd34b","circle-radius":["get","radius"],
                    "circle-stroke-color":"#14161a","circle-stroke-width":2.5}},
          {"id":"board-platform-label","type":"symbol","source":"$BOARD_PLATFORM","minzoom":13.5,
           "layout":{"text-field":["get","ref"],"text-font":["Frutiger Neue Bold"],"text-size":14,
                     "text-offset":[0,0.09],"text-allow-overlap":true,"text-ignore-placement":true},
           "paint":{"text-color":"#14161a"}},
          {"id":"trip-trail-pin","type":"circle","source":"$TRIP_PINS","filter":["==",["get","kind"],"trail"],
           "paint":{"circle-color":"#c55a82","circle-stroke-color":"#ffffff","circle-stroke-width":2,
                    "circle-radius":["get","radius"]}},
          {"id":"trip-pin","type":"symbol","source":"$TRIP_PINS","filter":["==",["get","kind"],"pin"],
           "layout":{"icon-image":["get","icon"],"icon-anchor":"bottom","icon-offset":[0,5],
                     "icon-allow-overlap":true,"icon-ignore-placement":true,"symbol-sort-key":["get","sort"]}},
          {"id":"trip-trail-cursor","type":"circle","source":"$TRIP_PINS","filter":["==",["get","kind"],"cursor"],
           "paint":{"circle-color":"#c55a82","circle-stroke-color":"#ffffff","circle-stroke-width":2,
                    "circle-radius":["get","radius"]}},
          {"id":"search-pin-halo","type":"circle","source":"$SEARCH_PINS","filter":["==",["get","selected"],true],
           "paint":{"circle-radius":["get","haloRadius"],"circle-color":"$searchGlowColor",
                    "circle-opacity":$searchGlowOpacity,"circle-blur":0.42}},
          {"id":"search-pin","type":"symbol","source":"$SEARCH_PINS","filter":["==",["get","kind"],"pin"],
           "layout":{"icon-image":["get","icon"],"icon-size":["get","scale"],
                     "icon-allow-overlap":true,"icon-ignore-placement":true,"symbol-sort-key":["get","sort"]}},
          {"id":"search-pin-label","type":"symbol","source":"$SEARCH_PINS",
           "filter":["all",["==",["get","kind"],"pin"],["!=",["get","label"],""]],
           "layout":{"text-field":["get","label"],"text-font":["Frutiger Neue Bold"],"text-size":11.5,
                     "text-anchor":["match",["get","anchor"],"bottom","bottom","top"],
                     "text-offset":["array","number",2,["get","offset"]],"text-max-width":99,
                     "text-allow-overlap":true,"text-ignore-placement":true,"symbol-sort-key":["get","sort"]},
           "paint":{"text-color":"$searchInk","text-halo-color":"$searchHalo","text-halo-width":1.75}}
        ]
        """
    }
}

private val hideAtNight = Regex("^(hillshade|scree|hachure|pattern_landcover|contour_line)")

/**
 * Provably zero-visual-diff layer cleanups for upstream vector styles:
 * 1) Tighten [minzoom]/[maxzoom] on fill and line layers whose opacity expression is identically 0 outside that range
 *    (MapLibre's RenderFillLayer and data-driven RenderLineLayer still emit alpha=0 drawables).
 * 2) Fold provably redundant match / zoom-clamped interpolate / step expressions so MapLibre avoids extra per-vertex
 *    data-driven VBOs and per-frame zoom re-evaluations.
 */
private fun optimizeLayer(layer: JSONObject) {
    val layout = layer.optJSONObject("layout")
    if (layout?.optString("visibility") == "none") return
    val type = layer.optString("type")
    val paint = layer.optJSONObject("paint")
    if ((type == "fill" || type == "line") && paint != null) {
        tightenZoomFromOpacity(layer, paint.opt("$type-opacity"))
    }
    val minZoom = if (layer.has("minzoom")) layer.optDouble("minzoom").takeIf { it.isFinite() } else null
    val maxZoom = if (layer.has("maxzoom")) layer.optDouble("maxzoom").takeIf { it.isFinite() } else null
    val allowedClasses = extractAllowedClasses(layer.optJSONArray("filter"))
    for (section in arrayOf(paint, layout)) {
        if (section == null) continue
        for (key in section.keys().asSequence().toList()) {
            val value = section.get(key)
            if (value is JSONArray) {
                val simplified = simplifyExpression(value, minZoom, maxZoom, allowedClasses)
                if (simplified !== value) section.put(key, simplified)
            }
        }
    }
}

private fun tightenZoomFromOpacity(layer: JSONObject, opacity: Any?) {
    val stops = extractZoomStops(opacity) ?: return
    if (stops.size < 2) return
    for (i in 1 until stops.size) if (stops[i].first <= stops[i - 1].first) return
    var lead = -1
    for (i in stops.indices) {
        if (isAlwaysZero(stops[i].second)) lead = i else break
    }
    if (lead in 0 until stops.lastIndex) {
        val z0 = stops[lead].first
        if (z0 > 0.0 && (!layer.has("minzoom") || z0 > layer.optDouble("minzoom", 0.0))) {
            layer.put("minzoom", z0)
        }
    }
    var trail = stops.size
    for (i in stops.lastIndex downTo 0) {
        if (isAlwaysZero(stops[i].second)) trail = i else break
    }
    if (trail in 1..stops.lastIndex) {
        val z1 = stops[trail].first
        if (!layer.has("maxzoom") || z1 < layer.optDouble("maxzoom", 24.0)) {
            layer.put("maxzoom", z1)
        }
    }
}

private fun extractZoomStops(v: Any?): List<Pair<Double, Any>>? =
    when (v) {
        is JSONObject -> {
            val raw = v.optJSONArray("stops") ?: return null
            val out = ArrayList<Pair<Double, Any>>(raw.length())
            for (i in 0 until raw.length()) {
                val pair = raw.optJSONArray(i) ?: return null
                if (pair.length() != 2) return null
                val z = (pair.opt(0) as? Number)?.toDouble() ?: return null
                out.add(z to pair.get(1))
            }
            out
        }
        is JSONArray -> {
            if (v.length() < 7 || v.length() % 2 == 0 || v.optString(0) != "interpolate" || !isZoomCall(v.opt(2)))
                return null
            val out = ArrayList<Pair<Double, Any>>((v.length() - 3) / 2)
            var i = 3
            while (i < v.length()) {
                val z = (v.opt(i) as? Number)?.toDouble() ?: return null
                out.add(z to v.get(i + 1))
                i += 2
            }
            out
        }
        else -> null
    }

private fun isZoomCall(v: Any?): Boolean = v is JSONArray && v.length() == 1 && v.optString(0) == "zoom"

private fun isGetClassCall(v: Any?): Boolean =
    v is JSONArray && v.length() == 2 && v.optString(0) == "get" && v.optString(1) == "class"

private fun isAlwaysZero(v: Any?): Boolean =
    when (v) {
        is Number -> v.toDouble() == 0.0
        is JSONArray ->
            when (v.optString(0)) {
                "match" ->
                    v.length() >= 5 &&
                        v.length() % 2 == 1 &&
                        run {
                            var i = 3
                            while (i < v.length()) {
                                if (!isAlwaysZero(v.get(i))) return@run false
                                i += 2
                            }
                            isAlwaysZero(v.get(v.length() - 1))
                        }
                "case" ->
                    v.length() >= 4 &&
                        v.length() % 2 == 0 &&
                        run {
                            var i = 2
                            while (i < v.length() - 1) {
                                if (!isAlwaysZero(v.get(i))) return@run false
                                i += 2
                            }
                            isAlwaysZero(v.get(v.length() - 1))
                        }
                else -> false
            }
        else -> false
    }

private fun extractAllowedClasses(filter: JSONArray?): Set<String>? {
    if (filter == null || filter.length() < 2) return null
    return when (filter.optString(0)) {
        "in" -> {
            if (filter.length() < 3 || filter.optString(1) != "class") return null
            val out = HashSet<String>(filter.length() - 2)
            for (i in 2 until filter.length()) {
                val s = filter.opt(i) as? String ?: return null
                out.add(s)
            }
            out
        }
        "==" -> {
            if (filter.length() != 3 || filter.optString(1) != "class") return null
            val s = filter.opt(2) as? String ?: return null
            setOf(s)
        }
        "all" -> {
            for (i in 1 until filter.length()) {
                extractAllowedClasses(filter.optJSONArray(i))?.let {
                    return it
                }
            }
            null
        }
        else -> null
    }
}

private fun simplifyExpression(v: Any, minZoom: Double?, maxZoom: Double?, allowedClasses: Set<String>?): Any {
    if (v !is JSONArray || v.length() == 0) return v
    when (v.optString(0)) {
        "match" ->
            if (v.length() >= 5 && v.length() % 2 == 1) {
                val input = v.get(1)
                val fallback = simplifyExpression(v.get(v.length() - 1), minZoom, maxZoom, allowedClasses)
                var allEqual = true
                var changed = fallback !== v.get(v.length() - 1)
                val outs = arrayOfNulls<Any>((v.length() - 3) / 2)
                var idx = 0
                var i = 2
                while (i < v.length() - 1) {
                    val orig = v.get(i + 1)
                    val simp = simplifyExpression(orig, minZoom, maxZoom, allowedClasses)
                    if (simp !== orig) changed = true
                    if (!jsonEquals(simp, fallback)) allEqual = false
                    outs[idx++] = simp
                    i += 2
                }
                if (allEqual) return fallback
                if (allowedClasses != null && isGetClassCall(input)) {
                    idx = 0
                    i = 2
                    while (i < v.length() - 1) {
                        val lbl = v.get(i)
                        if (labelCoversAll(lbl, allowedClasses)) return outs[idx]!!
                        if (labelIntersects(lbl, allowedClasses)) break
                        idx++
                        i += 2
                    }
                }
                if (!changed) return v
                return JSONArray().apply {
                    put("match")
                    put(input)
                    var k = 0
                    var j = 2
                    while (j < v.length() - 1) {
                        put(v.get(j))
                        put(outs[k++])
                        j += 2
                    }
                    put(fallback)
                }
            }
        "interpolate" ->
            if (v.length() >= 5 && v.length() % 2 == 1 && isZoomCall(v.opt(2))) {
                val count = (v.length() - 3) / 2
                val zs = DoubleArray(count)
                val outs = arrayOfNulls<Any>(count)
                var changed = false
                for (k in 0 until count) {
                    val z = (v.opt(3 + 2 * k) as? Number)?.toDouble() ?: return v
                    zs[k] = z
                    val orig = v.get(4 + 2 * k)
                    val simp = simplifyExpression(orig, minZoom, maxZoom, allowedClasses)
                    if (simp !== orig) changed = true
                    outs[k] = simp
                }
                if (count == 1) return outs[0]!!
                var allEqual = true
                for (k in 1 until count) if (!jsonEquals(outs[k], outs[0])) {
                    allEqual = false
                    break
                }
                if (allEqual) return outs[0]!!
                if (minZoom != null && minZoom >= zs[count - 1]) return outs[count - 1]!!
                if (maxZoom != null && maxZoom <= zs[0]) return outs[0]!!
                if (!changed) return v
                return JSONArray().apply {
                    put("interpolate")
                    put(v.get(1))
                    put(v.get(2))
                    for (k in 0 until count) {
                        put(v.get(3 + 2 * k))
                        put(outs[k])
                    }
                }
            }
        "step" ->
            if (v.length() >= 5 && v.length() % 2 == 1 && isZoomCall(v.opt(1))) {
                val baseOrig = v.get(2)
                val base = simplifyExpression(baseOrig, minZoom, maxZoom, allowedClasses)
                val count = (v.length() - 3) / 2
                val zs = DoubleArray(count)
                val outs = arrayOfNulls<Any>(count)
                var changed = base !== baseOrig
                var allEqual = true
                for (k in 0 until count) {
                    val z = (v.opt(3 + 2 * k) as? Number)?.toDouble() ?: return v
                    zs[k] = z
                    val orig = v.get(4 + 2 * k)
                    val simp = simplifyExpression(orig, minZoom, maxZoom, allowedClasses)
                    if (simp !== orig) changed = true
                    if (!jsonEquals(simp, base)) allEqual = false
                    outs[k] = simp
                }
                if (allEqual) return base
                if (minZoom != null && minZoom >= zs[count - 1]) return outs[count - 1]!!
                if (maxZoom != null && maxZoom <= zs[0]) return base
                if (!changed) return v
                return JSONArray().apply {
                    put("step")
                    put(v.get(1))
                    put(base)
                    for (k in 0 until count) {
                        put(v.get(3 + 2 * k))
                        put(outs[k])
                    }
                }
            }
    }
    var changed = false
    val copy = arrayOfNulls<Any>(v.length())
    for (i in 0 until v.length()) {
        val orig = v.get(i)
        val simp = if (orig is JSONArray) simplifyExpression(orig, minZoom, maxZoom, allowedClasses) else orig
        if (simp !== orig) changed = true
        copy[i] = simp
    }
    if (!changed) return v
    return JSONArray().apply { for (item in copy) put(item) }
}

private fun labelCoversAll(label: Any?, allowed: Set<String>): Boolean =
    when (label) {
        is String -> allowed.size == 1 && label in allowed
        is JSONArray -> {
            val covered = HashSet<String>(label.length())
            for (i in 0 until label.length()) (label.opt(i) as? String)?.let(covered::add)
            allowed.all { it in covered }
        }
        else -> false
    }

private fun labelIntersects(label: Any?, allowed: Set<String>): Boolean =
    when (label) {
        is String -> label in allowed
        is JSONArray -> (0 until label.length()).any { (label.opt(it) as? String)?.let { s -> s in allowed } == true }
        else -> false
    }

private fun jsonEquals(a: Any?, b: Any?): Boolean =
    when {
        a === b -> true
        a is Number && b is Number -> a.toDouble() == b.toDouble()
        a is JSONArray && b is JSONArray ->
            a.length() == b.length() && (0 until a.length()).all { jsonEquals(a.get(it), b.get(it)) }
        a is JSONObject && b is JSONObject ->
            a.length() == b.length() && a.keys().asSequence().all { b.has(it) && jsonEquals(a.get(it), b.get(it)) }
        else -> a == b
    }

private val roadFill = Regex("(^|_)fill$")
private val roadCasing = Regex("road_casing|tunnel_road|pedestrian|footway|parking")

private enum class Hue {
    GROUND,
    FILL,
    CASING,
    TEXT,
    HALO,
}

private fun nightLayer(layer: JSONObject) {
    val id = layer.getString("id")
    if (hideAtNight.containsMatchIn(id)) {
        layer.put("layout", (layer.optJSONObject("layout") ?: JSONObject()).put("visibility", "none"))
        return
    }
    val paint = layer.optJSONObject("paint") ?: return
    val tone =
        when {
            roadFill.containsMatchIn(id) && layer.optString("type") == "line" -> Hue.FILL
            roadCasing.containsMatchIn(id) -> Hue.CASING
            else -> Hue.GROUND
        }
    for (key in paint.keys().asSequence().toList()) {
        if (!key.endsWith("-color")) continue
        val role =
            when (key) {
                "text-halo-color",
                "icon-halo-color" -> Hue.HALO
                "text-color",
                "icon-color" -> Hue.TEXT
                else -> tone
            }
        paint.put(key, remap(paint.get(key), role))
    }
    // The atlas uses white shields, so keep dark lettering on them.
    if (id == "road_number") paint.put("text-color", "#14161A").put("text-halo-width", 0)
}

private fun remap(v: Any, role: Hue): Any =
    when (v) {
        is JSONArray -> v.apply { for (i in 0 until length()) put(i, remap(get(i), role)) }
        is JSONObject -> v.apply { for (key in keys().asSequence().toList()) put(key, remap(get(key), role)) }
        is String -> darkColor(v, role) ?: v
        else -> v
    }

private val cssArgs = Regex("[\\s,/]+")

private fun darkColor(color: String, role: Hue): String? {
    val value = color.trim().lowercase()
    val h: Double
    val s: Double
    val l: Double
    val alpha: Double
    if (value.startsWith("hsl")) {
        val parts = value.substringAfter('(').substringBefore(')').split(cssArgs)
        h = parts.getOrNull(0)?.toDoubleOrNull() ?: return null
        s = (parts.getOrNull(1)?.removeSuffix("%")?.toDoubleOrNull() ?: return null) / 100
        l = (parts.getOrNull(2)?.removeSuffix("%")?.toDoubleOrNull() ?: return null) / 100
        alpha = parts.getOrNull(3)?.toDoubleOrNull() ?: 1.0
    } else {
        val rgb =
            when {
                value.startsWith("#") -> {
                    val hex =
                        value.drop(1).let { if (it.length in 3..4) it.map { ch -> "$ch$ch" }.joinToString("") else it }
                    if (hex.length != 6 && hex.length != 8) return null
                    val bytes = hex.chunked(2).map { (it.toIntOrNull(16) ?: return null) / 255.0 }
                    alpha = bytes.getOrNull(3) ?: 1.0
                    bytes
                }
                value.startsWith("rgb") -> {
                    val parts = value.substringAfter('(').substringBefore(')').split(cssArgs)
                    if (parts.size < 3) return null
                    alpha = parts.getOrNull(3)?.toDoubleOrNull() ?: 1.0
                    parts.take(3).map { (it.toDoubleOrNull() ?: return null) / 255 }
                }
                else -> return null
            }
        val (r, g, b) = rgb
        val hi = maxOf(r, g, b)
        val lo = minOf(r, g, b)
        val d = hi - lo
        l = (lo + hi) / 2
        s = if (d == 0.0) 0.0 else d / (1 - abs(2 * l - 1))
        h =
            60 *
                when {
                    d == 0.0 -> 0.0
                    hi == r -> (g - b) / d + if (g < b) 6 else 0
                    hi == g -> (b - r) / d + 2
                    else -> (r - g) / d + 4
                }
    }
    val grey = s < 0.1
    val hue = if (grey || role == Hue.HALO) 222.0 else h
    val (sat, light) =
        when (role) {
            Hue.GROUND -> if (grey) 0.2 to 0.075 + (1 - l) * 0.5 else 0.55 * s to 0.08 + (1 - l) * 0.62
            Hue.FILL -> (if (grey) 0.16 else s * 0.5) to 0.2 + l * 0.12
            Hue.CASING -> (if (grey) 0.18 else s * 0.5) to 0.1 + (1 - l) * 0.12
            Hue.TEXT -> (if (grey) 0.12 else s * 0.7) to min(0.86, 0.5 + (1 - l) * 0.4)
            Hue.HALO -> 0.25 to 0.08
        }
    fun channel(n: Int): Int {
        val k = (n + hue / 30 + 12) % 12
        val adjusted = light - sat * min(light, 1 - light) * max(-1.0, minOf(k - 3, 9 - k, 1.0))
        return (adjusted * 255).roundToInt().coerceIn(0, 255)
    }
    return "rgba(${channel(0)},${channel(8)},${channel(4)},$alpha)"
}
