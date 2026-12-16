package app.omniroute.santiago.search

import android.content.Context
import app.omniroute.santiago.community.searchCommunity
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.map.findStops
import app.omniroute.santiago.storage.folded
import app.omniroute.santiago.storage.samePlace
import java.util.Locale
import kante.v1.BBox
import kante.v1.Coord
import kante.v1.Place
import kante.v1.PlaceKind
import kante.v1.SearchRequest
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONArray
import kotlin.math.pow

internal data class Category(
    val label: String, val words: List<String>, val tags: List<String>, val names: Regex? = null,
) {
    val id get() = tags.joinToString(",")
}

private fun JSONArray?.texts(): List<String> = if (this == null) emptyList() else
    (0 until length()).map { getString(it) }

internal suspend fun loadCategories(context: Context) = withContext(Dispatchers.IO) {
    val json = context.assets.open("categories.json").bufferedReader().use { JSONArray(it.readText()) }
    List(json.length()) {
        val item = json.getJSONObject(it)
        Category(item.getString("label"), item.getJSONArray("words").texts().map(::folded),
            item.getJSONArray("tags").texts(),
            item.optString("names").takeUnless(String::isBlank)?.let { pattern -> Regex(pattern, RegexOption.IGNORE_CASE) })
    }
}

internal fun coordinatePlace(point: Coord, name: String, detail: String = ""): Place = Place.newBuilder()
    .setName(name).setDetail(detail).setKind(PlaceKind.PLACE_KIND_COORD).setPos(point).setIcon("pin").build()

/** "46.948, 7.439", "46.948 7.439", or Swiss grid coordinates (LV95 "2600000 1200000", LV03 "600000 200000"). */
internal fun parseCoordinate(text: String): Place? {
    swissGrid(text)?.let { return it }
    val parts = Regex("""^\s*([-+]?\d{1,2}(?:\.\d+)?)\s*[,; ]\s*([-+]?\d{1,3}(?:\.\d+)?)\s*$""").matchEntire(text)
        ?: return null
    val lat = parts.groupValues[1].toDoubleOrNull() ?: return null
    val lon = parts.groupValues[2].toDoubleOrNull() ?: return null
    if (lat !in -90.0..90.0 || lon !in -180.0..180.0) return null
    return coordinatePlace(coord(lat, lon), String.format(Locale.ROOT, "%.5f, %.5f", lat, lon))
}

/** swisstopo's approximate formulas (about 1 m): CH1903+/LV95 or CH1903/LV03 east, north → WGS84. */
internal fun swissGrid(text: String): Place? {
    val m = Regex("""^\s*(\d{6,7}(?:\.\d+)?)\s*[,;/ ]\s*(\d{6,7}(?:\.\d+)?)\s*$""").matchEntire(text) ?: return null
    var e = m.groupValues[1].replace("'", "").toDoubleOrNull() ?: return null
    var n = m.groupValues[2].replace("'", "").toDoubleOrNull() ?: return null
    if (e >= 2_000_000) e -= 2_000_000
    if (n >= 1_000_000) n -= 1_000_000
    if (e !in 480_000.0..850_000.0 || n !in 60_000.0..310_000.0) return null
    val y = (e - 600_000) / 1_000_000
    val x = (n - 200_000) / 1_000_000
    val lon = (2.6779094 + 4.728982 * y + 0.791484 * y * x + 0.1306 * y * x * x - 0.0436 * y.pow(3)) * 100 / 36
    val lat = (16.9023892 + 3.238272 * x - 0.270978 * y * y - 0.002528 * x * x - 0.0447 * y * y * x -
        0.0140 * x.pow(3)) * 100 / 36
    return coordinatePlace(coord(lat, lon), String.format(Locale.ROOT, "%.5f, %.5f", lat, lon),
        String.format(Locale.ROOT, "Swiss grid %.0f / %.0f", e, n))
}

internal data class SearchResults(
    val items: List<Place>,
    /** The engine did not answer: [items] are only what this device has (its stops, its bundled map places). */
    val offline: Boolean = false,
    /** While [offline]: the typed text is one swisstopo can answer (an address, town, postcode, mountain, lake), so the
     * screen offers "Search with swisstopo". Nothing is sent until that is tapped. */
    val swisstopo: Boolean = false,
    /** The kind of place the text named ("restaurants in Bern", "nächste Apotheke"), when the list is of one. */
    val category: Category? = null,
    /** "restaurants in Bern": the place the list is around. */
    val around: Place? = null,
)

/** The street ↖ put into the box and the town it came with ("Bahnhofstrasse", "8001 Zürich"): a house number typed
 * after it is looked for in that town. Set by the search screen, read by [lookup]. */
internal object SearchFill {
    @Volatile var street: String? = null
    @Volatile var place: String? = null
    fun clear() { street = null; place = null }
    fun apply(text: String): String {
        val st = street ?: return text
        val where = place ?: return text
        if (!onStreet(text, st)) { clear(); return text }
        return withPlace(text, st, where)
    }
}

private fun Category.keeps(place: Place) =
    place.hasPos() && (names == null || place.category == "Town hall" || names.containsMatchIn(place.name))

private suspend fun ofKind(
    client: KanteClient, category: Category, near: Coord, text: String, area: BBox?, radius: Int = 5000,
): List<Place> {
    val request = SearchRequest.newBuilder().setNear(near).setLimit(35).addAllTags(category.tags).setNamed(10).apply {
        if (area != null) within = area else radiusM = radius
        val (q, _) = stripNear(text)
        if (q.isNotEmpty() && !category.allWords().contains(q) && folded(category.label) != q) this.q = text.trim()
    }.build()
    return bestFirst(client.search(request).resultsList.filter(category::keeps))
}

/** Kante can return an address, a station and POIs with the same name. Keep the station particularly easy to find,
 * including with an offline platform index. `here`: where you are by GPS (null: no pull towards you); `categories`:
 * to read "restaurants in Bern" as a kind of place around a place. Only the typed text goes to the engine, never the
 * name of a saved place. */
internal suspend fun lookup(
    client: KanteClient,
    context: Context,
    query: String,
    center: Coord,
    category: Category?,
    area: BBox? = null,
    here: Coord? = null,
    categories: List<Category> = emptyList(),
): SearchResults {
    val text = query.trim().take(200)
    parseCoordinate(text)?.let { return SearchResults(listOf(it)) }
    if (category != null) return try {
        SearchResults(ofKind(client, category, center, text, area), category = category)
    } catch (e: CancellationException) {
        throw e
    } catch (_: java.io.IOException) {
        // only the bundled map places that are this kind of place: none (not a guess) when the bundle has no such kind
        val bundled = bundledPlaces(context, bundleWord(category), center, area, 40)
        SearchResults(bundledOfKind(category, bundled), offline = true, category = category)
    }

    var offline = false
    // "restaurants in Bern": the place first, then that kind of place around it
    if (area == null) categoryInPlace(categories, text)?.let { (kind, where) ->
        try {
            val places = client.search(SearchRequest.newBuilder().setNear(center).setLimit(5).setQ(where).build())
                .resultsList.filter(Place::hasPos)
            val around = places.firstOrNull { folded(it.name) == folded(where) } ?: places.firstOrNull()
            if (around != null) {
                val items = ofKind(client, kind, around.pos, "", null, radius = 2500)
                if (items.isNotEmpty()) return SearchResults(items, category = kind, around = around)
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
    val answers = if (offline) emptyList() else try {
        val request = SearchRequest.newBuilder().setNear(center).setLimit(if (address) 24 else 18).setQ(asked).apply {
            if (area != null) within = area
        }.build()
        client.search(request).resultsList.filter(Place::hasPos)
    } catch (e: CancellationException) {
        throw e
    } catch (_: java.io.IOException) {
        offline = true
        emptyList()
    }
    val results = answers.toMutableList()
    if (asked.isNotBlank() && !address &&
        (offline || answers.size < 8 || answers.none { it.kind == PlaceKind.PLACE_KIND_STATION })) {
        for (stop in findStops(context, asked, center)) {
            if (area != null && !area.holds(stop)) continue
            if (results.none { samePlace(it, stop) }) results.add(stop)
        }
    }
    if (offline && asked.isNotBlank()) {
        // the bundled map places near here whose label, name or address has the words; a kind of place typed ("restaurants", "Apotheke"): only bundled places of that kind
        val (plain, _) = stripNear(asked)
        val kind = categories.firstOrNull { it.allWords().contains(plain) || folded(it.label) == plain }
        val bundled = if (kind != null) bundledOfKind(kind, bundledPlaces(context, bundleWord(kind), center, area, 20))
            else bundledPlaces(context, asked, center, area, 12)
        for (p in bundled) if (results.none { samePlace(it, p) }) results.add(p)
    }
    return SearchResults(rankResults(filled, results, here), offline,
        swisstopo = offline && swisstopoCanAnswer(text, categories))
}

/** The bundled map places (public/map-places, on the device) matching [text] near [center], not the events. */
private suspend fun bundledPlaces(context: Context, text: String, center: Coord, area: BBox?, limit: Int): List<Place> = try {
    searchCommunity(context, text, center, limit).filter { !it.id.startsWith("ev:") && (area == null || area.holds(it)) }
} catch (e: CancellationException) {
    throw e
} catch (_: Exception) {
    emptyList()
}

private fun stemmed(word: String) = word.split(' ').joinToString(" ") { w ->
    when {
        w.length > 4 && w.endsWith("ies") -> w.dropLast(3) + "y"
        w.length > 3 && w.endsWith("s") && !w.endsWith("ss") -> w.dropLast(1)
        else -> w
    }
}

/** A bundled place's category as words to compare: "Cash machine (ATM)" → "cash machine". */
private fun bundleLabel(label: String) = stemmed(folded(label.replace(Regex("\\(.*?\\)"), "")).trim())

/** What the bundle is searched with for a category: its label in the singular ("Restaurants" → "restaurant"). */
internal fun bundleWord(category: Category) = stemmed(folded(category.label))

/** Of the bundled places, those whose own category is [category] (its label or one of its words, singular or plural;
 * "Public toilet" for "Toilets", a customer toilet only when asked): a list of a kind the bundle does not have stays
 * empty, never filled with something else. */
internal fun bundledOfKind(category: Category, places: List<Place>): List<Place> {
    val names = (category.allWords() + folded(category.label)).map(::stemmed).toSet()
    val customerAsked = names.any { it.contains("customer") }
    return places.filter { p ->
        if (!p.hasPos() || p.category.isBlank()) return@filter false
        val label = bundleLabel(p.category)
        if (label.startsWith("customer ") && !customerAsked) return@filter false
        label in names || label.substringAfterLast(' ') in names && label.substringBeforeLast(' ') in setOf("public")
    }
}

internal fun distanceLabel(metres: Int): String = when {
    metres < 1000 -> "$metres m"
    metres < 10000 -> String.format(Locale.ROOT, "%.1f km", metres / 1000.0)
    else -> "${(metres + 500) / 1000} km"
}
