package app.omniroute.santiago.search

import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.network.SharedHttp
import app.omniroute.santiago.network.boundedText
import java.net.URLEncoder
import java.util.Locale
import java.util.concurrent.TimeUnit
import kante.v1.BBox
import kante.v1.Place
import kante.v1.PlaceKind
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.CookieJar
import okhttp3.OkHttpClient
import okhttp3.Request
import org.json.JSONObject

// swisstopo's location search (api3.geo.admin.ch SearchServer), asked only after a tap on "Search with swisstopo" while
// the engine is out. Only the typed text goes: no position, no trip start, no saved label, no history. The web
// counterpart: searchSwisstopo() and parseResult() in apps/web/src/app/search-places.ts and search.ts.

internal const val SWISSTOPO_HOST = "api3.geo.admin.ch"
private const val SWISSTOPO_PATH = "/rest/services/api/SearchServer"
private val SWISSTOPO_LANGS = setOf("de", "fr", "it", "rm", "en")

private val SPACE_RUN_RE = Regex("\\s+")
private val CTRL_RE = Regex("[\\u0000-\\u001f\\u007f]")
private val LETTER_OR_ZIP_RE = Regex("\\p{L}|\\d{4}")
private val HTML_TAG_RE = Regex("<[^>]*>")
private val WATER_RE = Regex("see|lake|lac|lago|gewasser|fluss|river|bach")
private val MOUNTAIN_RE = Regex("berg|gipfel|mountain|peak|pass|hugel|gebirge|alp")
private val CITY_RE = Regex("siedlung|ort|stadt|dorf|town|village|city")
private val BOLD_RE = Regex("<b>(.*?)</b>", RegexOption.IGNORE_CASE)
private val ITALIC_RE = Regex("<i>(.*?)</i>", RegexOption.IGNORE_CASE)
private val CANTON_RE = Regex("\\(([A-Z]{2})\\)")
private val TRAILING_HASH_RE = Regex("\\s*#\\s*$")
private val TRAILING_CANTON_RE = Regex("\\s*\\([A-Z]{2}\\)\\s*$")
private val ZIP_LABEL_RE = Regex("^(\\d{4})\\s*-\\s*(.+)$")
private val UP_TO_BOLD_END_RE = Regex("^[\\s\\S]*</b>", RegexOption.IGNORE_CASE)
private val AFTER_DASH_RE = Regex("(?:^|\\s)-\\s([\\s\\S]*)$")

/**
 * Whether a text is one swisstopo can answer: an address, a town, a postcode, a mountain or lake. Not a coordinate
 * (read on the device), not a kind of place (swisstopo has no shops), not too short or long.
 */
internal fun swisstopoCanAnswer(text: String, categories: List<Category> = emptyList()): Boolean {
    val t = text.replace(SPACE_RUN_RE, " ").trim()
    if (t.length < 2 || t.length > 120) return false
    if (parseCoordinate(t) != null) return false
    if (!LETTER_OR_ZIP_RE.containsMatchIn(t)) return false
    val (withoutOpen, openNow) = splitOpenNow(t)
    if (openNow) return false
    val (plain, near) = stripNear(withoutOpen)
    if (near) return false
    if (categories.any { plain in it.index().wordSet || it.index().foldedLabel == plain }) return false
    return true
}

/** The request for [text], or null when it is not one to send. Only these parameters, always over HTTPS. */
internal fun swisstopoUrl(text: String, lang: String): String? {
    val t = text.replace(CTRL_RE, " ").replace(SPACE_RUN_RE, " ").trim().take(120)
    if (t.length < 2) return null
    fun enc(s: String) = URLEncoder.encode(s, "UTF-8")
    val l = lang.lowercase(Locale.ROOT).take(2).takeIf { it in SWISSTOPO_LANGS } ?: "en"
    return "https://$SWISSTOPO_HOST$SWISSTOPO_PATH?searchText=${enc(t)}&type=locations" +
        "&origins=${enc("zipcode,gg25,gazetteer,address")}&sr=4326&limit=15&lang=$l"
}

/** Roughly Switzerland and Liechtenstein, with a margin: swisstopo's answers outside it are dropped. */
internal fun inSwitzerland(lat: Double, lon: Double) = lat in 45.78..47.86 && lon in 5.90..10.53

private fun stripTags(s: String) = s.replace(HTML_TAG_RE, "").replace("&amp;", "&").trim()

private val CANTONS =
    mapOf(
        "AG" to "Aargau",
        "AI" to "Appenzell Innerrhoden",
        "AR" to "Appenzell Ausserrhoden",
        "BE" to "Bern",
        "BL" to "Basel-Landschaft",
        "BS" to "Basel-Stadt",
        "FR" to "Fribourg",
        "GE" to "Geneva",
        "GL" to "Glarus",
        "GR" to "Graubünden",
        "JU" to "Jura",
        "LU" to "Lucerne",
        "NE" to "Neuchâtel",
        "NW" to "Nidwalden",
        "OW" to "Obwalden",
        "SG" to "St. Gallen",
        "SH" to "Schaffhausen",
        "SO" to "Solothurn",
        "SZ" to "Schwyz",
        "TG" to "Thurgau",
        "TI" to "Ticino",
        "UR" to "Uri",
        "VD" to "Vaud",
        "VS" to "Valais",
        "ZG" to "Zug",
        "ZH" to "Zurich",
        "FL" to "Liechtenstein",
    )

/** A gazetteer entry's kind word ("Lake", "Berg", "Ort") read loosely into an icon and a label. */
private fun gazetteerIcon(type: String, objectclass: String): Pair<String, String> {
    val t = foldFast("$type $objectclass")
    return when {
        WATER_RE.containsMatchIn(t) -> "water" to (type.ifBlank { "Water" })
        MOUNTAIN_RE.containsMatchIn(t) -> "mountain" to (type.ifBlank { "Mountain" })
        CITY_RE.containsMatchIn(t) -> "city" to (type.ifBlank { "Place" })
        else -> "nature" to type
    }
}

/**
 * One answer's label and origin as a place, as the web's parseResult() reads them; null when it has nothing to show.
 */
internal fun swisstopoPlace(label: String, origin: String, lat: Double, lon: Double, objectclass: String = ""): Place? {
    if (!lat.isFinite() || !lon.isFinite() || !inSwitzerland(lat, lon)) return null
    val bold = stripTags(BOLD_RE.find(label)?.groupValues?.get(1).orEmpty())
    val italic = stripTags(ITALIC_RE.find(label)?.groupValues?.get(1).orEmpty()).replace(SPACE_RUN_RE, " ")
    val canton = CANTON_RE.find(label)?.groupValues?.get(1).orEmpty()
    val cantonName = CANTONS[canton].orEmpty()
    val (name, detail, kind, icon) =
        when (origin) {
            "address" -> {
                val street = stripTags(label.replace(BOLD_RE, "")).replace(TRAILING_HASH_RE, "")
                Quad(street.ifBlank { bold }, bold, PlaceKind.PLACE_KIND_ADDRESS, "address")
            }
            "gg25" ->
                Quad(
                    bold.replace(TRAILING_CANTON_RE, ""),
                    listOf("Municipality", cantonName).filter(String::isNotBlank).joinToString(" · "),
                    PlaceKind.PLACE_KIND_POI,
                    "city",
                )
            "zipcode" -> {
                val m = ZIP_LABEL_RE.find(bold)
                Quad(
                    m?.groupValues?.get(2) ?: bold,
                    "Postcode ${m?.groupValues?.get(1).orEmpty()}".trim(),
                    PlaceKind.PLACE_KIND_POI,
                    "postcode",
                )
            }
            "gazetteer" -> {
                val after = stripTags(label.replace(UP_TO_BOLD_END_RE, ""))
                val munis =
                    (AFTER_DASH_RE.find(after)?.groupValues?.get(1).orEmpty())
                        .split(',')
                        .map(String::trim)
                        .filter(String::isNotEmpty)
                val (glyph, type) = gazetteerIcon(italic, objectclass)
                val first =
                    munis
                        .firstOrNull()
                        ?.takeIf { it != bold }
                        ?.let { it + if (munis.size > 1) " +${munis.size - 1}" else "" }
                        .orEmpty()
                val where = listOf(first, cantonName).filter(String::isNotBlank).distinct().joinToString(", ")
                Quad(
                    bold,
                    listOf(type, where).filter(String::isNotBlank).joinToString(" · "),
                    PlaceKind.PLACE_KIND_POI,
                    glyph,
                )
            }
            else -> return null
        }
    if (name.isBlank()) return null
    return Place.newBuilder()
        .setId("swisstopo:$origin:${"%.6f".format(Locale.ROOT, lat)},${"%.6f".format(Locale.ROOT, lon)}")
        .setKind(kind)
        .setName(name)
        .setDetail(detail)
        .setPos(coord(lat, lon))
        .setIcon(icon)
        .build()
}

private data class Quad(val name: String, val detail: String, val kind: PlaceKind, val icon: String)

/** swisstopo's answer (JSON) as places: in Switzerland, each title and subtitle once, inside [area] when one is set. */
internal fun parseSwisstopo(json: String, area: BBox? = null): List<Place> {
    val results =
        try {
            JSONObject(json).optJSONArray("results")
        } catch (_: org.json.JSONException) {
            null
        } ?: return emptyList()
    val seen = HashSet<String>()
    val out = ArrayList<Place>()
    for (i in 0 until minOf(50, results.length())) {
        val attrs = results.optJSONObject(i)?.optJSONObject("attrs") ?: continue
        val label = attrs.optString("label").takeIf { it.length <= 2000 } ?: continue
        val place =
            swisstopoPlace(
                label,
                attrs.optString("origin"),
                attrs.optDouble("lat", Double.NaN),
                attrs.optDouble("lon", Double.NaN),
                attrs.optString("objectclass"),
            ) ?: continue
        if (area != null && !area.holds(place)) continue
        if (!seen.add(foldFast(place.name + "|" + place.detail))) continue
        out += place
    }
    return out
}

internal fun BBox.holds(place: Place): Boolean =
    place.hasPos() && place.pos.lat in southWest.lat..northEast.lat && place.pos.lon in southWest.lon..northEast.lon

/** What fetches a URL's text. The app's is [httpsFetch]; the tests give their own, so nothing goes out. */
internal fun interface UrlFetcher {
    suspend fun fetch(url: String): String
}

private val searchHttp by lazy {
    SharedHttp.newBuilder()
        .followRedirects(false)
        .followSslRedirects(false)
        .cookieJar(CookieJar.NO_COOKIES)
        .cache(null)
        .callTimeout(8, TimeUnit.SECONDS)
        .build()
}

/** Limit both the response and the time spent. A query change cancels the active call. */
internal val httpsFetch = UrlFetcher { url ->
    val request = Request.Builder().url(url).header("Accept", "application/json").build()
    val target = request.url
    require(
        target.isHttps && target.host == SWISSTOPO_HOST && target.port == 443 && target.encodedPath == SWISSTOPO_PATH,
    )
    searchHttp.boundedText(request, 512 * 1024L)
}

/** Asks swisstopo for [text] alone. Throws IOException when it does not answer. */
internal suspend fun searchSwisstopo(
    text: String,
    lang: String,
    area: BBox? = null,
    fetcher: UrlFetcher = httpsFetch,
): List<Place> {
    val url = swisstopoUrl(text, lang) ?: return emptyList()
    val json = fetcher.fetch(url)
    return withContext(Dispatchers.Default) { parseSwisstopo(json, area) }
}
