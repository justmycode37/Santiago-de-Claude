package app.omniroute.santiago.hiking

import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import kante.v1.BBox
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import okhttp3.Call
import okhttp3.Callback
import okhttp3.CookieJar
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import okhttp3.ResponseBody
import org.json.JSONArray
import org.json.JSONObject
import org.json.JSONStringer
import java.io.IOException
import java.net.URLEncoder
import java.util.Locale
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlin.math.abs

/** Remote data source for Switzerland's signed hiking trails and terrain elevation profiles. */
interface HikingRepository {
    suspend fun routesInView(
        bounds: BBox,
        widthPx: Int = 800,
        heightPx: Int = 600,
        lang: String = "en",
    ): List<RouteRow>

    suspend fun searchRoutes(
        query: String,
        lang: String = "en",
    ): List<RouteRow>

    suspend fun routeHike(
        featureId: String,
        lang: String = "en",
    ): Hike

    suspend fun profileHeights(
        points: List<HikePoint>,
    ): List<Double>
}

/** Shared singleton client to avoid recreating OkHttp thread/connection pools per sheet open. */
internal object SharedHikingApi {
    val instance: SwisstopoHikingApi by lazy { SwisstopoHikingApi() }
}

/**
 * Native OkHttp client for swisstopo's public `api3.geo.admin.ch` hiking endpoints:
 * - `MapServer/identify` (`ch.astra.wanderland`, no geometry) for routes crossing the viewport
 * - `SearchServer` (`type=featuresearch&features=ch.astra.wanderland`) for text search
 * - `MapServer/ch.astra.wanderland/<featureId>` (GeoJSON, SR 4326) for a route's geometry
 * - `profile.json` (POST LV95, form-urlencoded without charset) for terrain heights
 */
class SwisstopoHikingApi(
    http: OkHttpClient = OkHttpClient(),
    baseUrl: String = DEFAULT_BASE_URL,
) : HikingRepository {

    private val base = baseUrl.trimEnd('/').toHttpUrl()
    private val client = http.newBuilder()
        .followRedirects(false)
        .followSslRedirects(false)
        .cookieJar(CookieJar.NO_COOKIES)
        .cache(null)
        .connectTimeout(8, TimeUnit.SECONDS)
        .writeTimeout(8, TimeUnit.SECONDS)
        .readTimeout(12, TimeUnit.SECONDS)
        .callTimeout(15, TimeUnit.SECONDS)
        .build()

    override suspend fun routesInView(
        bounds: BBox,
        widthPx: Int,
        heightPx: Int,
        lang: String,
    ): List<RouteRow> {
        val west = bounds.southWest.lon.coerceIn(-180.0, 180.0)
        val south = bounds.southWest.lat.coerceIn(-90.0, 90.0)
        val east = bounds.northEast.lon.coerceIn(-180.0, 180.0)
        val north = bounds.northEast.lat.coerceIn(-90.0, 90.0)
        val minLon = minOf(west, east)
        val maxLon = maxOf(west, east)
        val minLat = minOf(south, north)
        val maxLat = maxOf(south, north)
        val box = String.format(Locale.US, "%.5f,%.5f,%.5f,%.5f", minLon, minLat, maxLon, maxLat)
        val w = widthPx.coerceIn(100, 4096)
        val h = heightPx.coerceIn(100, 4096)

        val url = base.newBuilder()
            .addPathSegments("api/MapServer/identify")
            .addQueryParameter("geometry", box)
            .addQueryParameter("geometryType", "esriGeometryEnvelope")
            .addQueryParameter("layers", "all:$ROUTES_LAYER")
            .addQueryParameter("mapExtent", box)
            .addQueryParameter("imageDisplay", "$w,$h,96")
            .addQueryParameter("tolerance", "0")
            .addQueryParameter("sr", "4326")
            .addQueryParameter("returnGeometry", "false")
            .addQueryParameter("limit", "50")
            .addQueryParameter("lang", sanitizeLang(lang))
            .build()

        val raw = executeGet(url.toString(), MAX_LIST_RESPONSE_BYTES)
        return withContext(Dispatchers.Default) { parseIdentifyResponse(raw) }
    }

    override suspend fun searchRoutes(
        query: String,
        lang: String,
    ): List<RouteRow> {
        val trimmed = query.trim().take(120)
        if (trimmed.isEmpty()) return emptyList()

        val url = base.newBuilder()
            .addPathSegments("api/SearchServer")
            .addQueryParameter("type", "featuresearch")
            .addQueryParameter("features", ROUTES_LAYER)
            .addQueryParameter("searchText", trimmed)
            .addQueryParameter("sr", "4326")
            .addQueryParameter("limit", "30")
            .addQueryParameter("lang", sanitizeLang(lang))
            .build()

        val raw = executeGet(url.toString(), MAX_LIST_RESPONSE_BYTES)
        return withContext(Dispatchers.Default) { parseSearchResponse(raw) }
    }

    override suspend fun routeHike(
        featureId: String,
        lang: String,
    ): Hike {
        val cleanId = featureId.removePrefix("s:").trim()
        if (!isValidFeatureId(cleanId)) {
            throw IllegalArgumentException("Invalid swisstopo route feature id: $featureId")
        }

        val url = base.newBuilder()
            .addPathSegments("api/MapServer/$ROUTES_LAYER")
            .addPathSegment(cleanId)
            .addQueryParameter("geometryFormat", "geojson")
            .addQueryParameter("sr", "4326")
            .addQueryParameter("lang", sanitizeLang(lang))
            .build()

        val raw = executeGet(url.toString(), MAX_FEATURE_RESPONSE_BYTES)
        return withContext(Dispatchers.Default) { parseRouteFeatureResponse(cleanId, raw) }
    }

    override suspend fun profileHeights(
        points: List<HikePoint>,
    ): List<Double> {
        if (points.size < 2) return emptyList()
        val body = withContext(Dispatchers.Default) { buildProfileRequestBody(points) }
        val url = base.newBuilder()
            .addPathSegment("profile.json")
            .build()
        val raw = executePost(url.toString(), body, MAX_PROFILE_RESPONSE_BYTES)
        return withContext(Dispatchers.Default) { parseProfileResponse(raw) }
    }

    private suspend fun executeGet(url: String, maxBytes: Long): String {
        val request = Request.Builder()
            .url(url)
            .header("Accept", "application/json")
            .header("User-Agent", USER_AGENT)
            .get()
            .build()
        return executeBounded(request, maxBytes)
    }

    private suspend fun executePost(url: String, body: RequestBody, maxBytes: Long): String {
        val request = Request.Builder()
            .url(url)
            .header("Accept", "application/json")
            .header("User-Agent", USER_AGENT)
            .post(body)
            .build()
        return executeBounded(request, maxBytes)
    }

    private suspend fun executeBounded(request: Request, maxBytes: Long): String =
        withContext(Dispatchers.IO) {
            suspendCancellableCoroutine { cont ->
                val call = client.newCall(request)
                cont.invokeOnCancellation { call.cancel() }
                call.enqueue(object : Callback {
                    override fun onFailure(call: Call, e: IOException) {
                        if (cont.isActive) cont.resumeWithException(e)
                    }

                    override fun onResponse(call: Call, response: Response) {
                        try {
                            response.use { res ->
                                if (!res.isSuccessful) {
                                    throw IOException("swisstopo HTTP ${res.code}")
                                }
                                val body = res.body ?: throw IOException("Empty swisstopo response")
                                val text = readBoundedBodyUtf8(body, maxBytes)
                                if (cont.isActive) cont.resume(text)
                            }
                        } catch (t: Throwable) {
                            if (cont.isActive) cont.resumeWithException(t)
                        }
                    }
                })
            }
        }

    companion object {
        const val DEFAULT_BASE_URL = "https://api3.geo.admin.ch/rest/services"
        const val ROUTES_LAYER = "ch.astra.wanderland"
        private const val USER_AGENT = "santiago-android/1"
        internal const val MAX_LIST_RESPONSE_BYTES = 1_048_576L
        internal const val MAX_PROFILE_RESPONSE_BYTES = 1_048_576L
        internal const val MAX_FEATURE_RESPONSE_BYTES = 4_194_304L
        internal const val MAX_ROUTE_POINTS = 100_000
    }
}

private val ALLOWED_LANGS = setOf("de", "fr", "it", "rm", "en")
private val FEATURE_ID_RE = Regex("""^[A-Za-z0-9._-]{1,64}$""")

/**
 * Plain `application/x-www-form-urlencoded` MediaType with NO charset parameter:
 * swisstopo's `profile.json` returns HTTP 415 if `; charset=utf-8` is appended.
 */
internal val PLAIN_FORM_MEDIA_TYPE = "application/x-www-form-urlencoded".toMediaType()

internal fun sanitizeLang(lang: String): String {
    val norm = lang.trim().lowercase(Locale.ROOT)
    return if (norm in ALLOWED_LANGS) norm else "en"
}

internal fun isValidFeatureId(featureId: String): Boolean = FEATURE_ID_RE.matches(featureId)

private fun JSONObject.optCleanString(key: String): String =
    if (isNull(key)) "" else optString(key, "")

private fun readBoundedBodyUtf8(body: ResponseBody, maxBytes: Long): String {
    val contentLength = body.contentLength()
    if (contentLength > maxBytes) {
        throw IOException("Response exceeds limit ($contentLength > $maxBytes bytes)")
    }
    val bytes = body.byteStream().use { input ->
        readBoundedBytes(input, maxBytes)
            ?: throw IOException("Response exceeds limit ($maxBytes bytes)")
    }
    return String(bytes, Charsets.UTF_8)
}

/** Build the URL-encoded body string for swisstopo `profile.json` (LV95, at most 300 points). */
internal fun buildProfileFormEncodedString(points: List<HikePoint>): String {
    val sampled = thin(points, PROFILE_MAX_POINTS)
    val geom = JSONStringer().`object`()
        .key("type").value("LineString")
        .key("coordinates").array()
    for (p in sampled) {
        val (e, n) = toLv95(p.lon, p.lat)
        geom.array().value(e).value(n).endArray()
    }
    val geomJson = geom.endArray().endObject().toString()
    val encGeom = URLEncoder.encode(geomJson, "UTF-8")
    return "geom=$encGeom&sr=2056&nb_points=$PROFILE_MAX_POINTS"
}

/**
 * Construct an OkHttp [RequestBody] whose `Content-Type` is strictly
 * `application/x-www-form-urlencoded` (using `ByteArray.toRequestBody`, which unlike
 * `String.toRequestBody` does not append `; charset=utf-8`).
 */
internal fun buildProfileRequestBody(points: List<HikePoint>): RequestBody {
    val encoded = buildProfileFormEncodedString(points)
    return encoded.toByteArray(Charsets.UTF_8).toRequestBody(PLAIN_FORM_MEDIA_TYPE)
}

internal fun parseIdentifyResponse(raw: String): List<RouteRow> {
    val root = JSONObject(raw)
    val results = root.optJSONArray("results") ?: return emptyList()
    val seen = HashSet<String>()
    val out = ArrayList<RouteRow>(minOf(results.length(), 60))
    val limit = minOf(results.length(), 100)
    for (i in 0 until limit) {
        val item = results.optJSONObject(i) ?: continue
        val fid = item.optCleanString("featureId").ifBlank { item.optCleanString("id") }.trim()
        if (!isValidFeatureId(fid)) continue
        val attrs = item.optJSONObject("attributes") ?: continue
        val label = attrs.optCleanString("label")
            .ifBlank { attrs.optCleanString("chmobil_title") }
            .trim()
        if (label.isEmpty()) continue
        val row = routeRowOf(fid, label)
        if (seen.add(row.id)) out.add(row)
    }
    return out
}

internal fun parseSearchResponse(raw: String): List<RouteRow> {
    val root = JSONObject(raw)
    val results = root.optJSONArray("results") ?: return emptyList()
    val seen = HashSet<String>()
    val out = ArrayList<RouteRow>(minOf(results.length(), 40))
    val limit = minOf(results.length(), 100)
    for (i in 0 until limit) {
        val item = results.optJSONObject(i) ?: continue
        val attrs = item.optJSONObject("attrs") ?: continue
        val fid = attrs.optCleanString("featureId")
            .ifBlank { attrs.optCleanString("feature_id") }
            .trim()
        if (!isValidFeatureId(fid)) continue
        val label = attrs.optCleanString("label").trim()
        if (label.isEmpty()) continue
        val row = routeRowOf(fid, label)
        if (seen.add(row.id)) out.add(row)
    }
    return out
}

internal fun parseRouteFeatureResponse(featureId: String, raw: String): Hike {
    val root = JSONObject(raw)
    val feature = root.optJSONObject("feature")
        ?: throw IOException("Missing feature in swisstopo response")
    val props = feature.optJSONObject("properties") ?: JSONObject()
    val label = props.optCleanString("label")
        .ifBlank { props.optCleanString("chmobil_title") }
        .ifBlank { "Route $featureId" }
    val geom = feature.optJSONObject("geometry")
        ?: throw IOException("Route without geometry: $featureId")
    val type = geom.optCleanString("type")
    val coords = geom.optJSONArray("coordinates")
        ?: throw IOException("Route without coordinates: $featureId")

    var remainingBudget = SwisstopoHikingApi.MAX_ROUTE_POINTS
    fun parseLine(arr: JSONArray): List<HikePoint> {
        val count = minOf(arr.length(), remainingBudget)
        val line = ArrayList<HikePoint>(count)
        for (i in 0 until count) {
            val pt = arr.optJSONArray(i) ?: continue
            if (pt.length() < 2) continue
            val lon = pt.optDouble(0, Double.NaN)
            val lat = pt.optDouble(1, Double.NaN)
            if (!lon.isFinite() || !lat.isFinite() || abs(lon) > 180.0 || abs(lat) > 90.0) continue
            if (lat == 0.0 && lon == 0.0) continue
            val ele = if (pt.length() >= 3) {
                pt.optDouble(2, Double.NaN).takeIf { it.isFinite() }
            } else {
                null
            }
            line.add(HikePoint(lon = lon, lat = lat, ele = ele))
        }
        remainingBudget -= line.size
        return line
    }

    val parts: List<List<HikePoint>> = when (type) {
        "LineString" -> listOf(parseLine(coords))
        "MultiLineString" -> {
            val list = ArrayList<List<HikePoint>>(coords.length())
            for (i in 0 until coords.length()) {
                if (remainingBudget <= 0) break
                val partArr = coords.optJSONArray(i) ?: continue
                val parsed = parseLine(partArr)
                if (parsed.isNotEmpty()) list.add(parsed)
            }
            list
        }
        else -> throw IOException("Unsupported route geometry type: $type")
    }

    val points = joinParts(parts)
    if (points.size < 2) {
        throw IOException("A route without a line: $featureId")
    }
    val row = routeRowOf(featureId, label)
    return Hike(id = row.id, name = row.name, stretch = row.stretch, points = points)
}

internal fun parseProfileResponse(raw: String): List<Double> {
    val arr = JSONArray(raw)
    val limit = minOf(arr.length(), 1000)
    val out = ArrayList<Double>(limit)
    for (i in 0 until limit) {
        val item = arr.optJSONObject(i)
        val alts = item?.optJSONObject("alts")
        val h = if (alts != null) {
            alts.optDouble("COMB", Double.NaN).takeIf { it.isFinite() }
                ?: alts.optDouble("DTM2", Double.NaN).takeIf { it.isFinite() }
                ?: alts.optDouble("DTM25", Double.NaN).takeIf { it.isFinite() }
                ?: Double.NaN
        } else {
            Double.NaN
        }
        out.add(h)
    }
    return out
}
