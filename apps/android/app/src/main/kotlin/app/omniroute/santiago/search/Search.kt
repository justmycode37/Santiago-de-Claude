package app.omniroute.santiago.search

import android.content.Context
import app.omniroute.santiago.community.searchCommunity
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.map.findStops
import app.omniroute.santiago.places.openState
import app.omniroute.santiago.places.swissNow
import app.omniroute.santiago.storage.metres
import java.time.LocalDateTime
import java.util.Locale
import kante.v1.BBox
import kante.v1.Coord
import kante.v1.Place
import kante.v1.PlaceKind
import kante.v1.SearchRequest
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONArray

private val COORD_PAIR_RE = Regex("""^\s*([-+]?\d{1,2}(?:\.\d+)?)\s*[,; ]\s*([-+]?\d{1,3}(?:\.\d+)?)\s*$""")
private val SWISS_GRID_RE = Regex("""^\s*(\d{6,7}(?:\.\d+)?)\s*[,;/ ]\s*(\d{6,7}(?:\.\d+)?)\s*$""")
private val PARENS_RE = Regex("\\(.*?\\)")
private const val CATEGORY_RESULTS_LIMIT = 24
private const val CATEGORY_AREA_LIMIT = 35

internal data class Category(
    val label: String,
    val words: List<String>,
    val tags: List<String>,
    val names: Regex? = null,
) {
    val id
        get() = tags.joinToString(",")
}

private fun JSONArray?.texts(): List<String> =
    if (this == null) emptyList() else (0 until length()).map { getString(it) }

internal suspend fun loadCategories(context: Context) =
    withContext(Dispatchers.IO) {
        val json = context.assets.open("categories.json").bufferedReader().use { JSONArray(it.readText()) }
        List(json.length()) {
            val item = json.getJSONObject(it)
            Category(
                    item.getString("label"),
                    item.getJSONArray("words").texts().map(::foldFast),
                    item.getJSONArray("tags").texts(),
                    item.optString("names").takeUnless(String::isBlank)?.let { pattern ->
                        Regex(pattern, RegexOption.IGNORE_CASE)
                    },
                )
                .also { cat -> cat.index() } // pre-warm index off the UI thread during startup
        }
    }

internal fun coordinatePlace(point: Coord, name: String, detail: String = ""): Place =
    Place.newBuilder()
        .setName(name)
        .setDetail(detail)
        .setKind(PlaceKind.PLACE_KIND_COORD)
        .setPos(point)
        .setIcon("pin")
        .build()

/** "46.948, 7.439", "46.948 7.439", or Swiss grid coordinates (LV95 "2600000 1200000", LV03 "600000 200000"). */
internal fun parseCoordinate(text: String): Place? {
    swissGrid(text)?.let {
        return it
    }
    val parts = COORD_PAIR_RE.matchEntire(text) ?: return null
    val lat = parts.groupValues[1].toDoubleOrNull() ?: return null
    val lon = parts.groupValues[2].toDoubleOrNull() ?: return null
    if (lat !in -90.0..90.0 || lon !in -180.0..180.0) return null
    return coordinatePlace(coord(lat, lon), String.format(Locale.ROOT, "%.5f, %.5f", lat, lon))
}

/** swisstopo's approximate formulas (about 1 m): CH1903+/LV95 or CH1903/LV03 east, north → WGS84. */
internal fun swissGrid(text: String): Place? {
    val m = SWISS_GRID_RE.matchEntire(text) ?: return null
    var e = m.groupValues[1].replace("'", "").toDoubleOrNull() ?: return null
    var n = m.groupValues[2].replace("'", "").toDoubleOrNull() ?: return null
    if (e >= 2_000_000) e -= 2_000_000
    if (n >= 1_000_000) n -= 1_000_000
    if (e !in 480_000.0..850_000.0 || n !in 60_000.0..310_000.0) return null
    val y = (e - 600_000) / 1_000_000
    val x = (n - 200_000) / 1_000_000
    val lon = (2.6779094 + 4.728982 * y + 0.791484 * y * x + 0.1306 * y * x * x - 0.0436 * y.pow(3)) * 100 / 36
    val lat =
        (16.9023892 + 3.238272 * x - 0.270978 * y * y - 0.002528 * x * x - 0.0447 * y * y * x - 0.0140 * x.pow(3)) *
            100 / 36
    return coordinatePlace(
        coord(lat, lon),
        String.format(Locale.ROOT, "%.5f, %.5f", lat, lon),
        String.format(Locale.ROOT, "Swiss grid %.0f / %.0f", e, n),
    )
}

internal data class SearchResults(
    val items: List<Place>,
    /** The engine did not answer: [items] are only what this device has (its stops, its bundled map places). */
    val offline: Boolean = false,
    /**
     * While [offline]: the typed text is one swisstopo can answer (an address, town, postcode, mountain, lake), so the
     * screen offers "Search with swisstopo". Nothing is sent until that is tapped.
     */
    val swisstopo: Boolean = false,
    /** The kind of place the text named ("restaurants in Bern", "nächste Apotheke"), when the list is of one. */
    val category: Category? = null,
    /** "restaurants in Bern": the place the list is around. */
    val around: Place? = null,
    /** "pharmacy open now": open places lead and places known to be closed are omitted. */
    val openNow: Boolean = false,
)

/**
 * The street ↖ put into the box and the town it came with ("Bahnhofstrasse", "8001 Zürich"): a house number typed after
 * it is looked for in that town. Set by the search screen, read by [lookup].
 */
internal object SearchFill {
    @Volatile var street: String? = null
    @Volatile var place: String? = null

    fun clear() {
        street = null
        place = null
    }

    fun apply(text: String): String {
        val st = street ?: return text
        val where = place ?: return text
        if (!onStreet(text, st)) {
            clear()
            return text
        }
        return withPlace(text, st, where)
    }
}

private fun Category.keeps(place: Place) =
    place.hasPos() && (names == null || place.category == "Town hall" || names.containsMatchIn(place.name))

/**
 * Open places first, then places with unknown hours; known-closed places are omitted (apps/web/src/places.ts
 * openFirst()).
 */
internal fun filterOpenFirst(places: List<Place>, now: LocalDateTime): List<Place> {
    if (places.isEmpty()) return places
    val open = ArrayList<Place>(places.size)
    val unknown = ArrayList<Place>(places.size)
    for (p in places) {
        val hours = if (p.hasInfo()) p.info.openingHours else ""
        val state = if (hours.isBlank()) null else openState(hours, now)
        when (state?.open) {
            true -> open.add(p)
            null -> unknown.add(p)
            false -> Unit
        }
    }
    return open + unknown
}

private fun Place.measuredFrom(origin: Coord): Place =
    if (hasDistM() || !hasPos()) this else toBuilder().setDistM(metres(origin, pos).roundToInt()).build()

private suspend fun ofKind(
    client: KanteClient,
    category: Category,
    around: Coord?,
    origin: Coord,
    text: String,
    area: BBox?,
    radius: Int = 5000,
    openNow: Boolean = false,
): List<Place> {
    val idx = category.index()
    val cap = if (area != null) CATEGORY_AREA_LIMIT else CATEGORY_RESULTS_LIMIT
    // A synthetic name-only map list ("See N places on the map" for "Migros") carries empty tags and the searched name
    // in words.
    if (category.tags.isEmpty()) {
        val nameQuery = text.ifBlank { category.words.firstOrNull().orEmpty() }.trim()
        if (nameQuery.isEmpty()) return emptyList()
        val req = SearchRequest.newBuilder().setLimit(30).setQ(nameQuery).build()
        val raw =
            client
                .search(req)
                .resultsList
                .filter { it.hasPos() && isPlaceDestination(it) && (area == null || area.holds(it)) }
                .map { it.measuredFrom(origin) }
        // A chain can have more branches than the map shows. Select the nearest before cutting the list.
        val ranked = bestFirst(raw, distanceOnly = true)
        return (if (openNow) filterOpenFirst(ranked, swissNow()) else ranked).take(cap)
    }
    val request =
        SearchRequest.newBuilder()
            .setLimit(cap)
            .addAllTags(category.tags)
            .setNamed(12)
            .apply {
                if (area != null) within = area
                else {
                    near = requireNotNull(around)
                    radiusM = radius
                }
                val (withoutOpen, _) = splitOpenNow(text)
                val (q, _) = stripNear(withoutOpen)
                if (q.isNotEmpty() && q !in idx.wordSet && q != idx.foldedLabel) this.q = withoutOpen.trim()
            }
            .build()
    val ranked = bestFirst(client.search(request).resultsList.filter(category::keeps).map { it.measuredFrom(origin) })
    val filtered = if (openNow) filterOpenFirst(ranked, swissNow()) else ranked
    return filtered.take(cap)
}

/**
 * Kante can return an address, a station and POIs with the same name. Keep the station particularly easy to find,
 * including with an offline platform index. `here`: where you are by GPS (null: no pull towards you); `categories`: to
 * read "restaurants in Bern" as a kind of place around a place. Only the typed text goes to the engine, never the name
 * of a saved place.
 *
 * Runs entirely on [Dispatchers.Default] so regex parsing, protobuf filtering, distance/prominence ranking and bundled
 * tile fallback never block the main UI thread.
 */
internal suspend fun lookup(
    client: KanteClient,
    context: Context,
    query: String,
    center: Coord,
    category: Category?,
    area: BBox? = null,
    here: Coord? = null,
    categories: List<Category> = emptyList(),
    publicMap: Coord? = null, // A map centre independent of GPS and picked places.
): SearchResults =
    withContext(Dispatchers.Default) {
        val rawText = query.trim().take(200)
        parseCoordinate(rawText)?.let {
            return@withContext SearchResults(listOf(it))
        }
        val (cleanedText, openNow) = splitOpenNow(rawText)
        val text = if (openNow) cleanedText else rawText

        if (category != null) {
            val cap = if (area != null) CATEGORY_AREA_LIMIT else CATEGORY_RESULTS_LIMIT
            val mapCenter = publicMap.takeIf { here == null }
            val localOnly = category.tags.isNotEmpty() && mapCenter == null
            if (!localOnly)
                try {
                    val found = ofKind(client, category, mapCenter, center, text, area, openNow = openNow)
                    prewarmPlaceFacts(found, swissNow())
                    return@withContext SearchResults(found, category = category, openNow = openNow)
                } catch (e: CancellationException) {
                    throw e
                } catch (_: java.io.IOException) {
                    // Fall through to the same local lookup as a private origin.
                }
            return@withContext run {
                // only the bundled map places that are this kind of place: none (not a guess) when the bundle has no
                // such kind
                val word = if (category.tags.isEmpty()) category.words.firstOrNull().orEmpty() else bundleWord(category)
                val bundled = bundledPlaces(context, word, center, area, cap)
                val matched = if (category.tags.isEmpty()) bundled else bundledOfKind(category, bundled)
                val now = swissNow()
                val items = (if (openNow) filterOpenFirst(matched, now) else matched).take(cap)
                prewarmPlaceFacts(items, now)
                SearchResults(items, offline = !localOnly, category = category, openNow = openNow)
            }
        }

        var offline = false
        // "restaurants in Bern": the place first, then that kind of place around it
        if (area == null)
            categoryInPlace(categories, text)?.let { (kind, where) ->
                try {
                    val places =
                        client
                            .search(SearchRequest.newBuilder().setLimit(5).setQ(where).build())
                            .resultsList
                            .filter(Place::hasPos)
                    val foldedWhere = foldFast(where)
                    val around = places.firstOrNull { foldFast(it.name) == foldedWhere } ?: places.firstOrNull()
                    if (around != null) {
                        val items =
                            ofKind(client, kind, around.pos, around.pos, "", null, radius = 2500, openNow = openNow)
                        if (items.isNotEmpty()) {
                            prewarmPlaceFacts(items, swissNow())
                            return@withContext SearchResults(items, category = kind, around = around, openNow = openNow)
                        }
                    }
                } catch (e: CancellationException) {
                    throw e
                } catch (_: java.io.IOException) {
                    offline = true
                }
            }

        val filled = SearchFill.apply(text)
        val intent = parseQuery(filled)
        val asked = (intent.platformOf ?: intent.text).ifBlank { text }
        val address = intent.houseNumber != null
        val answers =
            if (offline) emptyList()
            else
                try {
                    val request = SearchRequest.newBuilder().setLimit(if (address) 24 else 18).setQ(asked).build()
                    client
                        .search(request)
                        .resultsList
                        .filter { it.hasPos() && (area == null || area.holds(it)) }
                        .map { it.measuredFrom(center) }
                } catch (e: CancellationException) {
                    throw e
                } catch (_: java.io.IOException) {
                    offline = true
                    emptyList()
                }
        val results = answers.toMutableList()
        if (
            asked.isNotBlank() &&
                !address &&
                (offline || answers.size < 8 || answers.none { it.kind == PlaceKind.PLACE_KIND_STATION })
        ) {
            for (stop in findStops(context, asked, center)) {
                if (area != null && !area.holds(stop)) continue
                if (results.none { sameSearchPlace(it, stop) }) results.add(stop)
            }
        }
        if (offline && asked.isNotBlank()) {
            // the bundled map places near here whose label, name or address has the words; a kind of place typed
            // ("restaurants", "Apotheke"): only bundled places of that kind
            val (plain, _) = stripNear(asked)
            val kind = categories.firstOrNull { plain in it.index().wordSet || it.index().foldedLabel == plain }
            val bundled =
                if (kind != null) bundledOfKind(kind, bundledPlaces(context, bundleWord(kind), center, area, 20))
                else bundledPlaces(context, asked, center, area, 12)
            for (p in bundled) if (results.none { sameSearchPlace(it, p) }) results.add(p)
        }
        val ranked = rankResults(filled, results, here)
        val now = swissNow()
        val finalItems = if (openNow) filterOpenFirst(ranked, now) else ranked
        prewarmPlaceFacts(finalItems, now)
        SearchResults(
            finalItems,
            offline,
            swisstopo = offline && swisstopoCanAnswer(rawText, categories),
            openNow = openNow,
        )
    }

/** The bundled map places (public/map-places, on the device) matching [text] near [center], not the events. */
private suspend fun bundledPlaces(context: Context, text: String, center: Coord, area: BBox?, limit: Int): List<Place> =
    try {
        if (text.isBlank()) emptyList()
        else
            searchCommunity(context, text, center, limit).filter {
                !it.id.startsWith("ev:") && (area == null || area.holds(it))
            }
    } catch (e: CancellationException) {
        throw e
    } catch (_: Exception) {
        emptyList()
    }

/** A bundled place's category as words to compare: "Cash machine (ATM)" → "cash machine". */
private fun bundleLabel(label: String) = stemPhrase(foldFast(label.replace(PARENS_RE, "")))

/** What the bundle is searched with for a category: its label in the singular ("Restaurants" → "restaurant"). */
internal fun bundleWord(category: Category) = stemPhrase(category.index().foldedLabel)

/**
 * Of the bundled places, those whose own category is [category] (its label or one of its words, singular or plural;
 * "Public toilet" for "Toilets", a customer toilet only when asked): a list of a kind the bundle does not have stays
 * empty, never filled with something else.
 */
internal fun bundledOfKind(category: Category, places: List<Place>): List<Place> {
    if (places.isEmpty()) return emptyList()
    val idx = category.index()
    val names = idx.stemmedNames
    val customerAsked = idx.asksCustomer
    return places.filter { p ->
        if (!p.hasPos() || p.category.isBlank()) return@filter false
        val label = bundleLabel(p.category)
        if (label.startsWith("customer ") && !customerAsked) return@filter false
        label in names || (label.substringAfterLast(' ') in names && label.substringBeforeLast(' ') == "public")
    }
}

internal fun distanceLabel(metres: Int): String =
    when {
        metres < 1000 -> "$metres m"
        metres < 10000 -> String.format(Locale.ROOT, "%.1f km", metres / 1000.0)
        else -> "${(metres + 500) / 1000} km"
    }
