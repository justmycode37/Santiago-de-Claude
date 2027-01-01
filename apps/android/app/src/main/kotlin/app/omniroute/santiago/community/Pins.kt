package app.omniroute.santiago.community

import app.omniroute.santiago.i18n.TranslateRules
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import kante.v1.BBox
import kante.v1.Coord
import kante.v1.Place
import kante.v1.PlaceKind
import kante.v1.PoiInfo
import kotlin.math.floor
import kotlin.math.roundToInt

/**
 * Ids of the pins this package makes: "ev:<event id>" for a door with events, "pl:<group>:<lon µ°>:<lat µ°>" for a
 * place.
 */
const val COMMUNITY_EVENT_PREFIX = "ev:"
const val COMMUNITY_PLACE_PREFIX = "pl:"

/**
 * The pins say nothing of a place when the map is wider than this (degrees of longitude; about zoom 12.5 on a phone).
 */
internal const val MAX_PLACE_VIEW_DEG = 0.16
internal const val EVENT_PIN_LIMIT = 80
internal const val PLACE_PIN_LIMIT = 220

internal fun BBox.asBox(): GeoBox? =
    if (hasSouthWest() && hasNorthEast()) GeoBox(southWest.lon, southWest.lat, northEast.lon, northEast.lat) else null

internal data class PlaceId(val group: String, val lon: Double, val lat: Double)

internal fun placeId(group: String, lon: Double, lat: Double): String =
    "$COMMUNITY_PLACE_PREFIX$group:${Math.round(lon * 1e6)}:${Math.round(lat * 1e6)}"

internal fun parsePlaceId(id: String): PlaceId? {
    if (!id.startsWith(COMMUNITY_PLACE_PREFIX)) return null
    val parts = id.split(':')
    if (parts.size != 4) return null
    val lon = parts[2].toLongOrNull() ?: return null
    val lat = parts[3].toLongOrNull() ?: return null
    return PlaceId(parts[1], lon / 1e6, lat / 1e6)
}

internal fun eventIdOf(placeId: String): String? =
    if (placeId.startsWith(COMMUNITY_EVENT_PREFIX))
        placeId.removePrefix(COMMUNITY_EVENT_PREFIX).takeIf { it.isNotEmpty() }
    else null

private fun Place.Builder.metersFrom(center: GeoBox?, lat: Double, lon: Double): Place.Builder {
    if (center != null)
        setDistM(metersBetween(center.centerLat, center.centerLon, lat, lon).roundToInt().coerceAtLeast(0))
    return this
}

internal fun eventPlace(venue: Venue, center: GeoBox? = null, words: Map<String, String> = emptyMap()): Place {
    fun local(value: String) = TranslateRules.resolveTranslation(value, words) ?: value
    val top = venue.top
    val more = venue.events.size - 1
    val detail = buildString {
        append(EventRules.shortWhen(local(top.whenText)))
        if (top.venue.isNotEmpty()) append(" · ").append(top.venue)
        if (more > 0)
            append(" · +").append(more).append(" ").append(local(if (more == 1) "more event" else "more events"))
    }
    return Place.newBuilder()
        .setId(COMMUNITY_EVENT_PREFIX + top.id)
        .setKind(PlaceKind.PLACE_KIND_POI)
        .setName(local(top.title))
        .setDetail(detail)
        .setPos(coord(top.lat, top.lon))
        .setIcon(top.kind.key)
        .setCategory(top.kind.label)
        .setInfo(PoiInfo.newBuilder().setWebsite(top.url).build())
        .metersFrom(center, top.lat, top.lon)
        .build()
}

private val MORE = Regex(""" · \+(\d+) [^·]+$""")

/** How many events a pin of [eventPlace] stands for: its detail says how many more there are. */
internal fun eventCount(place: Place): Int = 1 + (MORE.find(place.detail)?.groupValues?.get(1)?.toIntOrNull() ?: 0)

internal fun eventPlace(event: CommunityEvent, words: Map<String, String> = emptyMap()): Place =
    eventPlace(Venue(event.lon, event.lat, listOf(event)), words = words)

internal fun placePlace(place: LocatedPlace, center: GeoBox? = null): Place {
    val row = place.row
    val label = place.category.label
    val info = PoiInfo.newBuilder()
    row.text("h")?.let { info.setOpeningHours(it) }
    row.text("u")?.let { info.setWebsite(it) }
    row.text("p")?.let { info.setPhone(it) }
    row.text("w")?.let { info.setWheelchair(it) }
    return Place.newBuilder()
        .setId(placeId(place.category.group, row.lon, row.lat))
        .setKind(PlaceKind.PLACE_KIND_POI)
        .setName(row.name ?: label)
        .setDetail(listOfNotNull(label.takeIf { row.name != null }, row.text("a")).joinToString(" · "))
        .setPos(coord(row.lat, row.lon))
        .setIcon(place.category.glyph)
        .setCategory(label)
        .setInfo(info.build())
        .metersFrom(center, row.lat, row.lon)
        .build()
}

/**
 * Keeps the first of the items, in the order given, that has no kept item within (dx, dy) degrees of it, up to `limit`.
 * (The web map keeps the same room between icons at every zoom: here the room is a fraction of the view.)
 */
internal fun <T> thin(
    items: List<T>,
    dx: Double,
    dy: Double,
    limit: Int,
    lon: (T) -> Double,
    lat: (T) -> Double,
): List<T> {
    if (dx <= 0.0 || dy <= 0.0) return items.take(limit)
    val kept = ArrayList<T>()
    val cells = HashMap<Long, MutableList<T>>()
    fun key(cx: Long, cy: Long) = cx * 1_000_003L + cy
    for (item in items) {
        if (kept.size >= limit) break
        val cx = floor(lon(item) / dx).toLong()
        val cy = floor(lat(item) / dy).toLong()
        var free = true
        loop@ for (ox in -1L..1L) for (oy in -1L..1L) {
            val near = cells[key(cx + ox, cy + oy)] ?: continue
            for (other in near) {
                if (Math.abs(lon(other) - lon(item)) < dx && Math.abs(lat(other) - lat(item)) < dy) {
                    free = false
                    break@loop
                }
            }
        }
        if (free) {
            kept += item
            cells.getOrPut(key(cx, cy)) { ArrayList() } += item
        }
    }
    return kept
}

internal object Pins {
    /**
     * The doors with events a map shows: those of the events for you inside the view, the most important first with
     * some room between them; none in view: the few nearest ones (like the web's "go to the nearest events").
     */
    fun events(
        events: List<CommunityEvent>,
        centerLat: Double,
        centerLon: Double,
        view: GeoBox?,
        limit: Int = EVENT_PIN_LIMIT,
        words: Map<String, String> = emptyMap(),
    ): List<Place> {
        if (events.isEmpty()) return emptyList()
        val around = view ?: GeoBox(centerLon, centerLat, centerLon, centerLat)
        val venues = venuesOf(events)
        val inView = if (view == null) venues else venues.filter { view.contains(it.lon, it.lat) }
        val ordered = inView.sortedWith { a, b -> EventRules.priority.compare(a.top, b.top) }
        val chosen =
            if (ordered.isNotEmpty()) {
                if (view != null) thin(ordered, view.width / 14, view.height / 18, limit, { it.lon }, { it.lat })
                else ordered.take(limit)
            } else {
                venues.sortedBy { metersBetween(centerLat, centerLon, it.lat, it.lon) }.take(6)
            }
        return chosen.map { eventPlace(it, around, words) }
    }

    /** The places of the groups switched on inside the view, higher ranks first with some room between them. */
    fun places(
        store: PlaceStore,
        groups: Set<String>,
        centerLat: Double,
        centerLon: Double,
        view: GeoBox?,
        limit: Int = PLACE_PIN_LIMIT,
    ): List<Place> {
        if (groups.isEmpty()) return emptyList()
        val box = view ?: GeoBox.around(centerLat, centerLon, 1.0)
        if (box.width > MAX_PLACE_VIEW_DEG) return emptyList()
        val order = placeGroups.mapIndexed { i, g -> g.key to i }.toMap()
        val found = store.placesIn(box).filter { it.category.group in groups && it.category.glyph != "sign" }
        // who gets the room where icons would overlap: higher rank, then the earlier group, then named before unnamed
        fun rank(p: LocatedPlace) =
            p.category.rank * 100 + (order[p.category.group] ?: 0) * 2 + (if (p.row.name != null) 0 else 1)
        val sorted =
            found.sortedWith(compareBy({ rank(it) }, { metersBetween(centerLat, centerLon, it.row.lat, it.row.lon) }))
        val chosen = thin(sorted, box.width / 12, box.height / 18, limit, { it.row.lon }, { it.row.lat })
        return chosen.map { placePlace(it, box) }
    }

    /**
     * Places near a point whose label, name, group or address has every word of the query (words as the aliases say).
     */
    fun searchPlaces(
        store: PlaceStore,
        query: String,
        centerLat: Double,
        centerLon: Double,
        limit: Int = 12,
        km: Double = 6.0,
    ): List<Place> = searchPlaceRows(store, query, centerLat, centerLon, limit, km).map { it.pin }

    /** The sheet needs the specific record: group and coordinates alone identify only the map pin. */
    class PlaceResult(val pin: Place, val source: LocatedPlace? = null)

    fun searchPlaceRows(
        store: PlaceStore,
        query: String,
        centerLat: Double,
        centerLon: Double,
        limit: Int = 12,
        km: Double = 6.0,
    ): List<PlaceResult> {
        val words = expandQuery(query)
        if (words.isEmpty()) return emptyList()
        val box = GeoBox.around(centerLat, centerLon, km)
        val groupLabels = placeGroups.associate { it.key to EventRules.normalise(it.label) }
        data class Hit(val place: LocatedPlace, val score: Int, val meters: Double)
        val hits = ArrayList<Hit>()
        for (p in store.placesIn(box, maxTiles = 16)) {
            val label = EventRules.normalise(p.category.label)
            val name = EventRules.normalise(p.row.name.orEmpty())
            val rest =
                EventRules.normalise(listOfNotNull(groupLabels[p.category.group], p.row.text("a")).joinToString(" "))
            val all = "$label $name $rest"
            if (!words.all { all.contains(it) }) continue
            val score = if (words.all { label.contains(it) }) 0 else if (words.all { name.contains(it) }) 1 else 2
            hits += Hit(p, score, metersBetween(centerLat, centerLon, p.row.lat, p.row.lon))
        }
        return hits
            .sortedWith(compareBy({ it.score }, { it.meters }))
            .asSequence()
            .map { PlaceResult(placePlace(it.place, box), it.place) }
            .distinctBy { it.pin to it.source?.row?.details }
            .take(limit)
            .toList()
    }

    /** The query as normalised words, each alias ("wc", "apotheke") replaced by the words of the labels it means. */
    fun expandQuery(query: String): List<String> =
        EventRules.normalise(query)
            .split(' ')
            .filter { it.isNotEmpty() }
            .flatMap { word ->
                val means = PlaceCatalog.aliases[word]
                if (means != null) EventRules.normalise(means).split(' ') else listOf(word)
            }
}

internal fun Coord.centerBox(): GeoBox = GeoBox(lon, lat, lon, lat)
