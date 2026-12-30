package app.omniroute.santiago.search

import android.content.Context
import app.omniroute.santiago.board.platformKey
import app.omniroute.santiago.community.searchCommunity
import app.omniroute.santiago.i18n.AppLocalization
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.map.findStops
import app.omniroute.santiago.map.platformIndex
import app.omniroute.santiago.places.openState
import app.omniroute.santiago.places.swissNow
import app.omniroute.santiago.storage.metres
import java.time.LocalDateTime
import java.util.Locale
import kante.v1.BBox
import kante.v1.Coord
import kante.v1.Mode
import kante.v1.Place
import kante.v1.PlaceKind
import kante.v1.SearchRequest
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONArray
import org.json.JSONObject

private val COORD_PAIR_RE = Regex("""^\s*([-+]?\d{1,2}(?:\.\d+)?)\s*[,; ]\s*([-+]?\d{1,3}(?:\.\d+)?)\s*$""")
private val SWISS_GRID_RE = Regex("""^\s*(\d{6,7}(?:\.\d+)?)\s*[,;/ ]\s*(\d{6,7}(?:\.\d+)?)\s*$""")

internal data class Category(
    val label: String,
    val words: List<String>,
    val tags: List<String>,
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
                    item.getJSONArray("words").texts() + item.optJSONArray("aliases").texts(),
                    item.getJSONArray("tags").texts(),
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

internal fun BBox.holds(place: Place): Boolean =
    place.hasPos() && place.pos.lat in southWest.lat..northEast.lat && place.pos.lon in southWest.lon..northEast.lon

internal data class SearchResults(
    val items: List<Place>,
    /** The engine did not answer: [items] are only what this device has (its stops, its bundled map places). */
    val offline: Boolean = false,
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

    /** Capture the street on the UI thread. A late lookup must never clear the next edit's town. */
    fun snapshot(text: String): Pair<String, String>? {
        val st = street ?: return null
        val where = place ?: return null
        if (onStreet(text, st)) return st to where
        clear()
        return null
    }
}

/**
 * Open places first, then places with unknown hours; known-closed places are omitted (apps/web/src/places.ts
 * openFirst()).
 */
internal fun filterOpenFirst(places: List<Place>, now: LocalDateTime): List<Place> {
    if (places.isEmpty()) return places
    val hits = JSONArray()
    for (p in places) {
        val hours = if (p.hasInfo()) p.info.openingHours else ""
        val state = if (hours.isBlank()) null else openState(hours, now)
        hits.put(JSONObject().put("open", state?.open))
    }
    val order = Rules.ask(RuleName.RANKING, JSONObject().put("list", "open").put("hits", hits)) as? JSONObject
    return order?.getJSONArray("hits")?.run { List(length()) { places[getInt(it)] } } ?: places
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
    val byName = category.tags.isEmpty()
    val input =
        JSONObject()
            .put("text", text.ifBlank { if (byName) category.words.firstOrNull().orEmpty() else category.label })
            .put("label", category.label.takeUnless { byName })
            .put("byName", byName)
            .put("publicMap", around != null)
            .put("radiusKm", radius / 1000.0)
            .put("area", area != null)
    fun plan() = searchFlow("places", input) as? JSONObject
    val initial = plan() ?: return emptyList()
    var step = initial.optJSONObject("request")
    var found = emptyList<Place>()
    while (step != null) {
        val req = SearchRequest.newBuilder().setQ(step.getString("q")).setLimit(step.getInt("limit"))
        if (step.has("tags")) {
            req.addAllTags(step.getJSONArray("tags").texts()).setNamed(step.getInt("named"))
            req.near = requireNotNull(around)
            if (area != null) req.within = area else req.radiusM = step.getInt("radius")
        }
        val rows = client.search(req.build()).resultsList
        val facts = describePlaces(rows, category.label.takeUnless { byName }) ?: return emptyList()
        found =
            rows
                .filterIndexed { i, p ->
                    val f = facts[i]
                    p.hasPos() &&
                        (area == null || area.holds(p)) &&
                        f.getBoolean("searchable") &&
                        (!byName || f.getBoolean("place"))
                }
                .map { it.measuredFrom(origin) }
        if (byName || input.has("named")) break
        input.put("named", describePlaces(found)?.count { !it.getBoolean("unnamed") } ?: return emptyList())
        step = plan()?.optJSONObject("request")
    }
    val ranked = bestFirst(found, distanceOnly = byName)
    return (if (openNow) filterOpenFirst(ranked, swissNow()) else ranked).take(initial.getInt("displayLimit"))
}

/** Only the primary reply contributes ordinary results. A bare sign can also be part of an address. */
private data class NameMatches(val primary: List<Place>, val stations: List<Place>?)

private suspend fun KanteClient.searchNames(intent: QueryIntent, asked: String): NameMatches = coroutineScope {
    // Both queries are text-only. Map bounds and distance from a private origin are applied on the device.
    suspend fun ask(q: String, limit: Int) =
        search(SearchRequest.newBuilder().setQ(q).setLimit(limit).build()).resultsList

    val plan = requireNotNull(searchPlan(asked))
    val limit = plan.getInt("limit")
    val stations =
        intent.asks.getOrNull(1)?.let { stop ->
            async {
                // A slow or failed station lookup must not discard a successful address search.
                try {
                    withTimeoutOrNull(plan.getLong("stationMs")) { ask(stop, limit) }.orEmpty()
                } catch (_: java.io.IOException) {
                    emptyList()
                }
            }
        }
    NameMatches(ask(asked, limit), stations?.await())
}

/** Route to the signed edge itself. A station ID would send the user to the whole station instead. */
private suspend fun platformResult(context: Context, ref: String, candidates: List<Place>, area: BBox?): Place? {
    val indices =
        searchFlow("stations", JSONArray(candidates.map { it.kind == PlaceKind.PLACE_KIND_STATION })) as? JSONArray
            ?: return null
    val stops = List(indices.length()) { candidates[indices.getInt(it)] }
    val key = platformKey(ref)
    for (stop in stops) {
        val index = platformIndex(context) ?: return null
        val edge = index.edges(stop.id).firstOrNull { platformKey(index.ref(it)) == key } ?: continue
        val point = index.at(edge) ?: continue
        if (area != null && !area.holds(point)) continue
        val modes = stop.modesList + point.modesList
        val noun =
            when {
                stop.modesCount == 0 -> "Platform"
                modes.all { it == Mode.MODE_BUS || it == Mode.MODE_TRAM } -> "Bay"
                modes.all { it == Mode.MODE_BOAT } -> "Pier"
                else -> "Platform"
            }
        // Translate only the fixed label. The station name and platform sign stay on the phone.
        val label = AppLocalization.translate(noun).let { if (it == noun) noun.lowercase() else it }
        return coordinatePlace(point.pos, "${point.name}, $label ${index.ref(edge)}", stationModesSummary(point, "en"))
    }
    return null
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
    fill: Pair<String, String>? = null,
): SearchResults =
    withContext(Dispatchers.Default) {
        val rawText = query.trim().take(200)
        parseCoordinate(rawText)?.let {
            return@withContext SearchResults(listOf(it))
        }
        val (cleanedText, openNow) = splitOpenNow(rawText)
        val text = if (openNow) cleanedText else rawText

        if (category != null) {
            val cap = 40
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
                    val at =
                        searchFlow(
                            "around",
                            JSONObject().put("text", where).put("names", JSONArray(places.map { it.name })),
                        )
                            as? Number
                    val around = at?.let { places[it.toInt()] }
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

        val filledText = fill?.let { (street, town) -> withPlace(text, street, town) } ?: text
        val intent = parseQuery(filledText)
        val asked = intent.text.ifBlank { text }
        val matches =
            if (offline) null
            else
                try {
                    client.searchNames(intent, asked)
                } catch (_: java.io.IOException) {
                    offline = true
                    null
                }
        val answers =
            matches
                ?.primary
                .orEmpty()
                .filter { it.hasPos() && (area == null || area.holds(it)) }
                .map { it.measuredFrom(center) }
        val results = answers.toMutableList()
        val extra =
            searchFlow(
                "supplement",
                JSONObject()
                    .put("text", filledText)
                    .put("offline", offline)
                    .put("count", answers.size)
                    .put("station", answers.any { it.kind == PlaceKind.PLACE_KIND_STATION }),
            )
                as? JSONObject
        if (extra?.getBoolean("stops") == true) {
            for (stop in findStops(context, asked, center)) {
                if (area != null && !area.holds(stop)) continue
                results.add(stop)
            }
        }
        if (extra?.getBoolean("bundle") == true) {
            // the bundled map places near here whose label, name or address has the words; a kind of place typed
            // ("restaurants", "Apotheke"): only bundled places of that kind
            val kind = matchCategory(categories, asked)
            val bundled =
                if (kind != null)
                    bundledOfKind(kind, bundledPlaces(context, bundleWord(kind), center, area, extra.getInt("limit")))
                else bundledPlaces(context, asked, center, area, extra.getInt("limit"))
            results.addAll(bundled)
        }
        val primary = rankResults(intent, results, here)
        val platform =
            intent.platform?.let { ref ->
                platformResult(context, ref, matches?.stations ?: primary, area)?.measuredFrom(center)
            }
        val ranked = if (platform == null) primary else listOf(platform) + primary
        val now = swissNow()
        val finalItems = if (openNow) filterOpenFirst(ranked, now) else ranked
        prewarmPlaceFacts(finalItems, now)
        SearchResults(
            finalItems,
            offline,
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

/** What the bundle is searched with for a category: its label in the singular ("Restaurants" → "restaurant"). */
internal fun bundleWord(category: Category) = stemPhrase(category.index().foldedLabel)

/**
 * Of the bundled places, those whose own category is [category] (its label or one of its words, singular or plural;
 * "Public toilet" for "Toilets", a customer toilet only when asked): a list of a kind the bundle does not have stays
 * empty, never filled with something else.
 */
internal fun bundledOfKind(category: Category, places: List<Place>): List<Place> {
    if (places.isEmpty()) return emptyList()
    val input =
        JSONObject()
            .put("label", category.label)
            .put("words", JSONArray(category.words))
            .put("labels", JSONArray(places.map { if (it.hasPos()) it.category else "" }))
    val indices = searchFlow("bundle", input) as? JSONArray ?: return emptyList()
    return List(indices.length()) { places[indices.getInt(it)] }
}

internal fun distanceLabel(metres: Int): String =
    when {
        metres < 1000 -> "$metres m"
        metres < 10000 -> String.format(Locale.ROOT, "%.1f km", metres / 1000.0)
        else -> "${(metres + 500) / 1000} km"
    }
