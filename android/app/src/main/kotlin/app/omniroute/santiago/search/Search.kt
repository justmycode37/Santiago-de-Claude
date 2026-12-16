package app.omniroute.santiago.search

import android.content.Context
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

internal fun matchCategory(categories: List<Category>, text: String): Category? {
    val query = folded(text).replace(Regex("^(the |a |an |some |closest |nearest |next |nachste[rsn]? )"), "")
        .replace(Regex(" (near me|nearby|around me|close by|in der nahe|pres de moi|vicino)$"), "")
    return categories.firstOrNull { query == folded(it.label) || query in it.words }
}

internal fun coordinatePlace(point: Coord, name: String, detail: String = ""): Place = Place.newBuilder()
    .setName(name).setDetail(detail).setKind(PlaceKind.PLACE_KIND_COORD).setPos(point).setIcon("pin").build()

internal fun parseCoordinate(text: String): Place? {
    val parts = Regex("""^\s*([-+]?\d{1,2}(?:\.\d+)?)\s*[,; ]\s*([-+]?\d{1,3}(?:\.\d+)?)\s*$""").matchEntire(text)
        ?: return null
    val lat = parts.groupValues[1].toDoubleOrNull() ?: return null
    val lon = parts.groupValues[2].toDoubleOrNull() ?: return null
    if (lat !in -90.0..90.0 || lon !in -180.0..180.0) return null
    return coordinatePlace(coord(lat, lon), String.format(Locale.ROOT, "%.5f, %.5f", lat, lon))
}

internal data class SearchResults(val items: List<Place>, val offline: Boolean = false)

/** Kante can return an address, a station and POIs with the same name. Keep
 * the station particularly easy to find, including with an offline platform index. */
internal suspend fun lookup(
    client: KanteClient,
    context: Context,
    query: String,
    center: Coord,
    category: Category?,
    area: BBox? = null,
): SearchResults {
    val text = query.trim().take(200)
    parseCoordinate(text)?.let { return SearchResults(listOf(it)) }
    val request = SearchRequest.newBuilder().setNear(center).setLimit(if (category != null) 35 else 18).apply {
        if (category != null) {
            addAllTags(category.tags)
            if (area != null) within = area else radiusM = 5000
            named = 10
            if (text.isNotEmpty() && folded(text) !in category.words && folded(category.label) != folded(text)) q = text
        } else q = text
    }.build()
    var offline = false
    val answers = try {
        client.search(request).resultsList.filter { place ->
            place.hasPos() && (category?.names == null || place.category == "Town hall" || category.names.containsMatchIn(place.name))
        }.sortedByDescending { it.kind == PlaceKind.PLACE_KIND_STATION && folded(it.name) == folded(text) }
    } catch (e: CancellationException) {
        throw e
    } catch (_: java.io.IOException) {
        offline = true
        emptyList()
    }
    val results = answers.toMutableList()
    if (category == null && text.isNotBlank() && (offline || answers.size < 8 || answers.none { it.kind == PlaceKind.PLACE_KIND_STATION })) {
        for (stop in findStops(context, text, center)) if (results.none { samePlace(it, stop) }) results.add(stop)
    }
    return SearchResults(results, offline)
}

internal fun distanceLabel(metres: Int): String = when {
    metres < 1000 -> "$metres m"
    metres < 10000 -> String.format(Locale.ROOT, "%.1f km", metres / 1000.0)
    else -> "${(metres + 500) / 1000} km"
}
