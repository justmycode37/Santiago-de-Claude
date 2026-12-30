package app.omniroute.santiago.search

import app.omniroute.santiago.isStation
import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.storage.Recent
import app.omniroute.santiago.storage.SavedPlace
import app.omniroute.santiago.storage.metres
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import kante.v1.Coord
import kante.v1.Place
import kante.v1.PlaceKind
import org.json.JSONArray
import org.json.JSONObject

// Keep only the bridge and the original display rows on this side of the shared search rules.
internal fun searchIntent(key: String, input: Any): Any? =
    Rules.ask(RuleName.SEARCH_INTENT, JSONObject().put(key, input))

private fun JSONArray.strings() = List(length()) { getString(it) }

internal fun foldFast(value: String): String = searchIntent("fold", value) as? String ?: value.lowercase(Locale.ROOT)

internal fun tokenizeWords(text: String): List<String> =
    (searchIntent("words", text) as? JSONArray)?.strings().orEmpty()

internal fun stemPhrase(word: String): String = searchIntent("stem", word) as? String ?: word

internal data class QueryIntent(
    val asks: List<String>,
    val stop: Boolean = false,
    val platform: String? = null,
    val houseNumber: String? = null,
    val postcode: String? = null,
) {
    val text
        get() = asks.first()
}

internal fun splitOpenNow(text: String): Pair<String, Boolean> {
    val result = searchIntent("open", text) as? JSONObject ?: return text to false
    return result.getString("text") to result.getBoolean("open")
}

internal fun stripNear(text: String): Pair<String, Boolean> {
    val result = searchIntent("near", text) as? JSONObject ?: return text to false
    return result.getString("plain") to result.getBoolean("near")
}

internal fun parseQuery(raw: String): QueryIntent {
    val result = searchIntent("parse", raw) as? JSONObject ?: return QueryIntent(listOf(raw))
    fun field(key: String) = if (result.isNull(key)) null else result.getString(key)
    return QueryIntent(
        result.getJSONArray("asks").strings(),
        result.getBoolean("stopAsked"),
        field("platform"),
        field("houseNumber"),
        field("postcode"),
    )
}

/** Local references used by the map bundle and category chips. */
internal class CategoryIndex(category: Category) {
    private val keys =
        searchIntent("index", JSONObject().put("label", category.label).put("words", JSONArray(category.words)))
            as? JSONObject
    val foldedLabel = keys?.getString("label") ?: category.label
    val wordSet = keys?.getJSONArray("words")?.strings()?.toSet() ?: category.words.toSet()
}

private val categoryIndices = ConcurrentHashMap<Category, CategoryIndex>(64)

internal fun Category.index(): CategoryIndex =
    categoryIndices[this]
        ?: CategoryIndex(this).also {
            if (categoryIndices.size > 256) categoryIndices.clear()
            categoryIndices[this] = it
        }

internal fun matchCategory(categories: List<Category>, text: String): Category? {
    if (categories.isEmpty()) return null
    val request = JSONObject().put("text", text).put("whole", true)
    val matched = searchIntent("category", request) as? JSONObject ?: return null
    return categories.firstOrNull { it.label == matched.getString("label") }
}

internal fun suggestCategories(categories: List<Category>, text: String, limit: Int = 2): List<Category> {
    val suggestions = searchIntent("suggestions", text) as? JSONArray ?: return emptyList()
    return suggestions.strings().mapNotNull { label -> categories.firstOrNull { it.label == label } }.take(limit)
}

internal fun categoryInPlace(categories: List<Category>, text: String): Pair<Category, String>? {
    if (categories.isEmpty()) return null
    val result = searchIntent("around", text) as? JSONArray ?: return null
    return categories.firstOrNull { it.label == result.getString(0) }?.let { it to result.getString(1) }
}

internal fun describePlaces(rows: List<Place>, filterCategory: String? = null): List<JSONObject>? {
    val features = rows.map { p ->
        JSONObject()
            .put("id", p.id)
            .put("name", p.name)
            .put("category", p.category)
            .put("detail", p.detail)
            .put("filterCategory", filterCategory)
            .put("icon", p.icon)
            .put("tag", p.tag)
            .put("cuisine", p.info.cuisine)
            .put("diet", p.info.diet)
            .put("stars", p.info.stars)
            .put("origin", if (!p.isStation && p.kind == PlaceKind.PLACE_KIND_POI) "poi" else "")
    }
    val facts = searchFlow("features", JSONArray(features)) as? JSONArray ?: return null
    return List(facts.length()) { facts.getJSONObject(it) }
}

internal fun isPlaceDestination(place: Place): Boolean =
    describePlaces(listOf(place))?.first()?.getBoolean("place") == true

/** Keep original rows, including their action and localized presentation. */
internal fun sameSearchPlace(a: Place, b: Place): Boolean = distinctPlaces(listOf(a, b)).size == 1

internal fun distinctPlaces(places: List<Place>, excluding: List<Place> = emptyList()): List<Place> {
    val rows = excluding + places
    val features = describePlaces(rows) ?: return emptyList()
    val hits = JSONArray(rows.mapIndexed { i, place -> place.rankRow(feature = features[i]) })
    val question = JSONObject().put("distinct", true).put("hits", hits)
    val order = Rules.ask(RuleName.RANKING, question) as? JSONObject ?: return emptyList()
    val indices = order.getJSONArray("hits")
    return List(indices.length()) { indices.getInt(it) }.filter { it >= excluding.size }.map { rows[it] }
}

internal fun nameFits(text: String, names: List<String>): List<Int> {
    val request = JSONObject().put("text", text).put("names", JSONArray(names))
    val fits = searchIntent("fit", request) as? JSONArray ?: return List(names.size) { 3 }
    return List(fits.length()) { fits.getInt(it) }
}

internal fun nameFit(name: String, text: String): Int = nameFits(text, listOf(name)).first()

private fun Place.rankRow(here: Coord? = null, distanceOnly: Boolean = false, feature: JSONObject): JSONObject =
    JSONObject().apply {
        put("title", name)
        put("detail", detail)
        put("id", id)
        if (hasPos()) {
            put("ll", JSONArray().put(pos.lon).put(pos.lat))
            if (here != null) put("km", metres(here, pos) / 1000.0)
        }
        if (this@rankRow.isStation) put("kind", "station")
        if (kind == PlaceKind.PLACE_KIND_ADDRESS) put("kind", "address")
        if (hasDistM()) put("distance", distM)
        if (feature.getBoolean("facility")) put("kind", "toilet")
        put("place", feature.getBoolean("place"))
        if (!distanceOnly) {
            if (hasProminence()) put("prominence", prominence)
            put("unnamed", feature.getBoolean("unnamed"))
        }
    }

private fun <T> JSONObject.rows(key: String, source: List<T>): List<T> =
    getJSONArray(key).run { List(length()) { source[getInt(it)] } }

internal fun rankResults(intent: QueryIntent, places: List<Place>, here: Coord?): List<Place> =
    ordered(places, intent, here)

internal fun bestFirst(places: List<Place>, distanceOnly: Boolean = false): List<Place> =
    ordered(places, null, null, distanceOnly)

private fun ordered(
    places: List<Place>,
    intent: QueryIntent?,
    here: Coord?,
    distanceOnly: Boolean = false,
): List<Place> {
    if (places.size < 2 || !Rules.isThere) return places
    val features = describePlaces(places) ?: return places
    val question =
        JSONObject()
            .put("category", intent == null)
            .put("distinct", true)
            .put("hits", JSONArray(places.mapIndexed { i, p -> p.rankRow(here, distanceOnly, features[i]) }))
    if (intent != null)
        question
            .put("text", intent.text)
            .put("exact_station", true)
            .put("stops", intent.stop)
            .put("house", intent.houseNumber)
    val order = Rules.ask(RuleName.RANKING, question) as? JSONObject
    return order?.rows("hits", places) ?: places
}

internal fun fillText(title: String, address: Boolean, typed: String): String =
    searchIntent("fill", JSONObject().put("title", title).put("address", address).put("typed", typed)) as? String
        ?: typed

internal fun placeOf(address: Boolean, detail: String): String? =
    if (address) searchIntent("town", detail) as? String else null

internal fun onStreet(text: String, street: String): Boolean =
    searchIntent("street", JSONObject().put("text", text).put("street", street)) == true

internal fun withPlace(text: String, street: String, place: String): String =
    searchIntent("street", JSONObject().put("text", text).put("street", street).put("place", place)) as? String ?: text

/** Keep the public record, including its saved star, on a match. */
internal fun suggestions(
    text: String,
    hits: List<Place>,
    saved: List<SavedPlace>,
    recent: List<Recent>,
    now: Long,
): Pair<List<SavedPlace>, List<Recent>> {
    if (text.isBlank() || (saved.isEmpty() && recent.isEmpty()) || !Rules.isThere)
        return emptyList<SavedPlace>() to emptyList()
    val history = recent.filter { it.origin == null && (it.destination != null || it.category != null) }
    val descriptions =
        describePlaces(hits + saved.map { it.place } + history.mapNotNull { it.destination })?.iterator()
            ?: return emptyList<SavedPlace>() to emptyList()
    fun Place.row() = rankRow(feature = descriptions.next())
    val question =
        JSONObject()
            .put("text", text)
            .put("hits", JSONArray(hits.map { it.row() }))
            .put("saved", JSONArray(saved.map { it.place.row().put("alias", it.name).put("role", it.role) }))
            .put(
                "recent",
                JSONArray(
                    history.map { r ->
                        val row = r.destination?.row() ?: JSONObject().put("title", r.label)
                        row.put("score", r.weight(now))
                    },
                ),
            )
    val order = Rules.ask(RuleName.RANKING, question) as? JSONObject ?: return emptyList<SavedPlace>() to emptyList()
    return order.rows("saved", saved) to order.rows("recent", history)
}
