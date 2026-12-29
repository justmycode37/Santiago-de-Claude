package app.omniroute.santiago.community

import java.text.Normalizer
import java.util.Calendar
import kotlin.math.PI
import kotlin.math.asin
import kotlin.math.cos
import kotlin.math.roundToInt
import kotlin.math.sin
import kotlin.math.sqrt

/** Metres between two points (haversine). */
internal fun metersBetween(lat1: Double, lon1: Double, lat2: Double, lon2: Double): Double {
    val r = 6_371_000.0
    val p1 = lat1 * PI / 180
    val p2 = lat2 * PI / 180
    val dp = p2 - p1
    val dl = (lon2 - lon1) * PI / 180
    val a = sin(dp / 2) * sin(dp / 2) + cos(p1) * cos(p2) * sin(dl / 2) * sin(dl / 2)
    return 2 * r * asin(sqrt(a))
}

/** "850 m", "3.4 km", "27 km". */
internal fun distanceText(meters: Double): String =
    when {
        meters < 50 -> "<50 m"
        meters < 950 -> "${(meters / 50).roundToInt() * 50} m"
        meters < 9_950 -> String.format(java.util.Locale.ROOT, "%.1f km", meters / 1000)
        else -> "${(meters / 1000).roundToInt()} km"
    }

/** A box in degrees. */
internal data class GeoBox(val west: Double, val south: Double, val east: Double, val north: Double) {
    val width: Double
        get() = east - west

    val height: Double
        get() = north - south

    fun contains(lon: Double, lat: Double) = lon in west..east && lat in south..north

    fun intersects(o: GeoBox) = west <= o.east && east >= o.west && south <= o.north && north >= o.south

    val centerLon: Double
        get() = (west + east) / 2

    val centerLat: Double
        get() = (south + north) / 2

    companion object {
        /** About [km] kilometres around a point. */
        fun around(lat: Double, lon: Double, km: Double): GeoBox {
            val dLat = km / 111.32
            val dLon = km / (111.32 * cos(lat * PI / 180).coerceAtLeast(0.2))
            return GeoBox(lon - dLon, lat - dLat, lon + dLon, lat + dLat)
        }
    }
}

/**
 * Which events show for whom (Settings › "Events for you"). The same five switches as the web app; each stands for
 * tags. With none on, every event shows but those for newcomers ("New to Switzerland" off).
 */
data class EventFilters(
    val newcomer: Boolean = false,
    val lowVision: Boolean = false,
    val freeFood: Boolean = false,
    val women: Boolean = false,
    val adaptiveSport: Boolean = false,
    /** Kinds (EventKind.key) picked as a filter in the sheet; none = all. */
    val kinds: Set<String> = emptySet(),
    /** Only the "Language courses" category of the search (events tagged "language"). */
    val languageCourses: Boolean = false,
) {
    /** The tags the switches stand for; none = no preference. */
    fun tags(): List<String> = buildList {
        if (newcomer) addAll(NEWCOMER_TAGS)
        if (lowVision) add("blind-low-vision")
        if (freeFood) add("free-food")
        if (women) add("women")
        if (adaptiveSport) add("adaptive-sport")
    }

    val anyPreference: Boolean
        get() = newcomer || lowVision || freeFood || women || adaptiveSport

    companion object {
        val NEWCOMER_TAGS = listOf("newcomers", "language")
    }
}

internal object EventRules {
    /** Is the event still on, and does it have one of the tags asked for? (events/index.ts matches()) */
    fun matches(event: CommunityEvent, preferences: List<String>, now: Long): Boolean =
        (event.through == null || event.through >= now) &&
            (preferences.isEmpty() || preferences.any { it in event.tags })

    /** What the map and the list show: the events for you, minus newcomer ones unless "New to Switzerland" is on. */
    fun visible(events: List<CommunityEvent>, filters: EventFilters, now: Long): List<CommunityEvent> {
        val preferences = filters.tags()
        return events.filter { event ->
            if (filters.languageCourses) {
                // the search category: every language course still on, whatever the switches say
                matches(event, emptyList(), now) && "language" in event.tags
            } else {
                matches(event, preferences, now) &&
                    (filters.newcomer || event.tags.none { it in EventFilters.NEWCOMER_TAGS }) &&
                    (filters.kinds.isEmpty() || event.kind.key in filters.kinds)
            }
        }
    }

    private val supportTags =
        setOf("newcomers", "language", "free-food", "blind-low-vision", "deaf", "wheelchair", "adaptive-sport")

    /**
     * Local support programmes first, exact venues before town areas, soonest end first, then by id (the web cards'
     * order).
     */
    val priority: Comparator<CommunityEvent> = Comparator { a, b ->
        val support = (b.tags.any { it in supportTags }).compareTo(a.tags.any { it in supportTags })
        if (support != 0) return@Comparator support
        val area = a.areaOnly.compareTo(b.areaOnly)
        if (area != 0) return@Comparator area
        val deadline = (a.through ?: Long.MAX_VALUE).compareTo(b.through ?: Long.MAX_VALUE)
        if (deadline != 0) return@Comparator deadline
        a.id.compareTo(b.id)
    }

    /** "21 Nov 2026 · 13:00" → "21 Nov · 13:00" in the current year; a range across years keeps both. */
    fun shortWhen(text: String, year: Int = Calendar.getInstance().get(Calendar.YEAR)): String {
        val years = Regex("\\b(?:19|20)\\d\\d\\b").findAll(text).map { it.value.toInt() }.toList()
        if (years.any { it != year }) return text
        return text.replace(Regex("(\\d{1,2}\\.? [^\\s\\d·–-]+) $year\\b"), "$1")
    }

    /** The events at one door (the map shows them as one pin; the page lists them, soonest end first). */
    fun atPin(events: List<CommunityEvent>, event: CommunityEvent): List<CommunityEvent> =
        events
            .filter { it.lon == event.lon && it.lat == event.lat }
            .sortedBy { it.through ?: Long.MAX_VALUE }
            .let { if (event in it) it else listOf(event) + it }

    // ---------- search ----------

    /** "Language courses" and what means it (events/index.ts languageCourses.words). */
    private val languageWords =
        listOf(
            "language course",
            "language courses",
            "language cafe",
            "german course",
            "german courses",
            "learn german",
            "learn french",
            "deutschkurs",
            "deutschkurse",
            "sprachkurs",
            "sprachkurse",
            "cours de francais",
            "corso di italiano",
            "integration course",
        )

    fun normalise(text: String): String =
        Normalizer.normalize(text.lowercase().replace("ß", "ss"), Normalizer.Form.NFD)
            .replace(Regex("\\p{Mn}+"), "")
            .replace(Regex("[^a-z0-9]+"), " ")
            .trim()

    /** Does the query name the language-courses category? */
    fun isLanguageQuery(query: String): Boolean {
        val q = normalise(query)
        return q.isNotEmpty() &&
            languageWords.any { word -> normalise(word).let { it == q || (q.length >= 4 && it.startsWith(q)) } }
    }

    /** Events that have every word of the query in their title, town, venue, kind, tags, text or audience. */
    fun search(
        events: List<CommunityEvent>,
        query: String,
        translated: Map<String, String> = emptyMap(),
    ): List<CommunityEvent> {
        val q = normalise(query)
        if (q.isEmpty()) return events
        val language = isLanguageQuery(query)
        val words = q.split(' ')
        return events.filter { event ->
            if (language && "language" in event.tags) return@filter true
            val local = translated[event.id].orEmpty()
            words.all { event.haystack.contains(it) || local.contains(it) }
        }
    }

    /** Add the words shown in the chosen language. The query never reaches a translator. */
    fun translatedIndex(events: List<CommunityEvent>, words: Map<String, String>): Map<String, String> {
        if (words.isEmpty()) return emptyMap()
        return events.associate { e ->
            val text =
                listOf(e.title, e.kind.label, e.about, e.audience, e.cost, e.attendance).mapNotNull {
                    app.omniroute.santiago.i18n.TranslateRules.resolveTranslation(it, words)
                }
            e.id to normalise(text.joinToString(" "))
        }
    }

    fun haystackOf(event: CommunityEvent): String =
        normalise(
            listOf(
                    event.title,
                    event.city,
                    event.venue,
                    event.kind.label,
                    event.tags.joinToString(" "),
                    event.about,
                    event.audience,
                )
                .joinToString(" "),
        )
}

/** A door with events: its place, and the events there, the most important first. */
internal class Venue(val lon: Double, val lat: Double, val events: List<CommunityEvent>) {
    val top: CommunityEvent
        get() = events.first()
}

internal fun venuesOf(events: List<CommunityEvent>): List<Venue> =
    events
        .groupBy { it.lon to it.lat }
        .map { (at, list) -> Venue(at.first, at.second, list.sortedWith(EventRules.priority)) }
