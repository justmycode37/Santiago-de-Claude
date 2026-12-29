package app.omniroute.santiago.search

import app.omniroute.santiago.community.EventRules
import java.time.Instant
import java.time.ZoneId

// What the empty search offers ("New to Switzerland" and "Nearby"), as the web's categoriesForYou() orders it
// (apps/web/src/app/categories.ts): with "New to Switzerland" on, the categories for newcomers first (language courses
// with
// the events add-on, town halls and migration offices), then an add-on's own category for everyone (Hikes), then
// what people look for at this time of day in Switzerland, then the rest. No Android here: the JVM tests run it as is.

/** One entry of the explore list: a kind of place (its places are listed), or what an add-on has (its sheet opens). */
internal sealed interface ExploreItem {
    val label: String
    val newcomer: Boolean
    val key: String

    data class Places(val category: Category, override val newcomer: Boolean = false) : ExploreItem {
        override val label
            get() = category.label

        override val key
            get() = "cat:" + category.id
    }

    data class Addon(
        val id: String,
        override val label: String,
        val addon: String,
        val subtitle: String,
        val words: List<String>,
        override val newcomer: Boolean = false,
    ) : ExploreItem {
        override val key
            get() = "addon:$id"
    }
}

/** The add-ons' categories (events/index.ts languageCourses, hiking/index.ts category), with the add-on they need. */
internal val LANGUAGE_COURSES =
    ExploreItem.Addon(
        "language",
        "Language courses",
        "events",
        "Show them on the map",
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
            .map(::foldFast),
        newcomer = true,
    )

internal val HIKES =
    ExploreItem.Addon(
        "hikes",
        "Hikes",
        "hiking",
        "Hiking routes and your GPX tracks",
        listOf(
                "hike",
                "hikes",
                "hiking",
                "wandern",
                "wanderung",
                "wanderungen",
                "wanderweg",
                "randonnee",
                "randonnees",
                "escursione",
                "escursioni",
                "trail",
                "gpx",
            )
            .map(::foldFast),
    )

/**
 * The add-on categories of the add-ons switched on (keys of Settings › Add-ons), the newcomers' first, as on the web.
 */
internal fun addonCategories(addons: Map<String, Boolean>): List<ExploreItem.Addon> =
    listOf(LANGUAGE_COURSES, HIKES).filter { addons[it.addon] == true }

/**
 * The web's category keys (categories.ts CORE_CATEGORIES) and what they are called here: a bundled label
 * (categories.json, from places.ts) or, failing that, one of its words.
 */
internal val PLACE_ALIASES: Map<String, List<String>> =
    mapOf(
            "offices" to
                listOf("Town halls & migration offices", "Town halls & migration", "immigration office", "town hall"),
            "restaurants" to listOf("Restaurants", "restaurant"),
            "cafes" to listOf("Cafés", "Cafes", "cafe"),
            "supermarkets" to listOf("Supermarkets", "supermarket"),
            "hotels" to listOf("Hotels", "hotel"),
            "bars" to listOf("Bars", "bar"),
            "bakeries" to listOf("Bakeries", "bakery"),
            "pharmacies" to listOf("Pharmacies", "pharmacy"),
            "museums" to listOf("Museums", "museum"),
            "parks" to listOf("Parks", "park"),
            "atms" to listOf("Cash machines", "atm"),
            "gyms" to listOf("Gyms", "gym"),
        )
        .mapValues { (_, aliases) -> aliases.map(::foldFast) }

/** The bundled category a web key names (by label, else by a word), or null when it is not bundled. */
internal fun placeCategory(categories: List<Category>, key: String): Category? {
    val aliases = PLACE_ALIASES[key] ?: return null
    return aliases.firstNotNullOfOrNull { a -> categories.firstOrNull { it.index().foldedLabel == a } }
        ?: aliases.firstNotNullOfOrNull { a -> categories.firstOrNull { a in it.index().wordSet } }
}

private val SWISS_ZONE: ZoneId = ZoneId.of("Europe/Zurich")

/** The hour of the day in Switzerland (swiss-time.ts swissParts().hour), whatever the phone's own time zone. */
internal fun swissHour(nowMs: Long): Int = Instant.ofEpochMilli(nowMs).atZone(SWISS_ZONE).hour

/** What people look for at this hour, the web's order (categories.ts categoriesForYou()). */
internal fun timeOfDayOrder(hour: Int): List<String> =
    when (hour) {
        in 5..9 ->
            listOf("cafes", "bakeries", "supermarkets", "restaurants", "pharmacies", "parks", "hotels", "museums")
        in 10..14 -> listOf("restaurants", "cafes", "supermarkets", "museums", "parks", "pharmacies", "hotels", "bars")
        in 15..20 -> listOf("restaurants", "supermarkets", "bars", "cafes", "hotels", "pharmacies", "gyms", "museums")
        else -> listOf("bars", "restaurants", "hotels", "atms", "pharmacies", "supermarkets", "cafes", "parks")
    }

internal data class ForYou(
    /** Shown at first: the newcomers' (when on), the add-ons', and the eight of this hour. */
    val first: List<ExploreItem>,
    /** Every other bundled category, for "Show all". */
    val rest: List<ExploreItem>,
) {
    val all: List<ExploreItem>
        get() = first + rest
}

/** The explore list for you (categories.ts categoriesForYou()): `newcomer` is Settings › "New to Switzerland". */
internal fun categoriesForYou(
    categories: List<Category>,
    addons: Map<String, Boolean>,
    newcomer: Boolean,
    hour: Int,
): ForYou {
    val offices = placeCategory(categories, "offices")
    val addonItems = addonCategories(addons)
    val newcomers =
        if (!newcomer) emptyList()
        else addonItems.filter { it.newcomer } + listOfNotNull(offices?.let { ExploreItem.Places(it, newcomer = true) })
    val forAll = addonItems.filterNot { it.newcomer }
    val hourly =
        timeOfDayOrder(hour)
            .mapNotNull { placeCategory(categories, it) }
            .filterNot { newcomer && it == offices }
            .distinct()
            .map { ExploreItem.Places(it) }
    val first = newcomers + forAll + hourly
    val taken = first.mapNotNullTo(HashSet()) { (it as? ExploreItem.Places)?.category }
    // the town halls stay among the rest when "New to Switzerland" is off, as on the web ("Show all")
    val rest = categories.filterNot { it in taken }.map { ExploreItem.Places(it) }
    return ForYou(first, rest)
}

/**
 * An add-on category the text names (categories.ts categoryForText()): its label or a word, or the start of a word from
 * five letters ("wande" → Hikes); the language courses also by EventRules' own words.
 */
internal fun addonForText(addons: Map<String, Boolean>, text: String): ExploreItem.Addon? {
    val q = stripNear(text).first
    if (q.length < 3) return null
    return addonCategories(addons).firstOrNull { c ->
        foldFast(c.label) == q ||
            c.words.any { it == q || (q.length >= 5 && it.startsWith(q)) } ||
            (c == LANGUAGE_COURSES && EventRules.isLanguageQuery(text))
    }
}

/** Whether the text is the add-on category's very name or word, not only its start (Enter picks it then). */
internal fun ExploreItem.Addon.namedBy(text: String): Boolean {
    val q = stripNear(text).first
    return q.isNotEmpty() && (foldFast(label) == q || q in words)
}
