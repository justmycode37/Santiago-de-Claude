package app.omniroute.santiago.community

import java.time.Instant
import java.time.OffsetDateTime
import org.json.JSONArray
import org.json.JSONObject

private const val NAVY = 0xFF344D77L
private const val TANG = 0xFFFF7241L
private const val ROSE = 0xFFC55A82L
private const val SUN = 0xFFFFD34BL
private const val WHITE = 0xFFFFFFFFL

/**
 * The kinds of community event, with the colour, glyph and name the web app gives them
 * (apps/web/src/extensions/events/index.ts CATEGORIES and GLYPHS). Colours are ARGB; glyphs are SVG path data on a
 * 24×24 grid, stroked.
 */
enum class EventKind(val key: String, val label: String, val fill: Long, val ink: Long, val glyph: String) {
    LANGUAGE(
        "language",
        "Language",
        NAVY,
        WHITE,
        "M5 5h14a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2h-8l-4 3.5V17H5a2 2 0 0 1-2-2V7a2 2 0 0 1 2-2z",
    ),
    FOOD("food", "Community meal", TANG, WHITE, "M7 3v7a2 2 0 0 0 4 0V3M9 10v11M16 21V3c-2 1.5-3 4-3 7h3"),
    LEGAL(
        "legal",
        "Advice",
        NAVY,
        WHITE,
        "M12 4v16M7 20h10M5 7h14M5 7l-2.5 6a2.5 2.5 0 0 0 5 0zM19 7l-2.5 6a2.5 2.5 0 0 0 5 0z",
    ),
    JOBS("jobs", "Work & training", NAVY, WHITE, "M4 8h16v11H4zM9 8V5.5h6V8M4 13h16"),
    WORKSHOP("workshop", "Creative workshop", ROSE, WHITE, "M4 16l-1 5 5-1L20 8l-4-4zM13 7l4 4"),
    COMMUNITY(
        "community",
        "Meetup",
        ROSE,
        WHITE,
        "M12 20s-7.5-4.6-7.5-10.2A4.2 4.2 0 0 1 12 7.3a4.2 4.2 0 0 1 7.5 2.5C19.5 15.4 12 20 12 20z",
    ),
    SPORT("sport", "Sport", SUN, NAVY, "M12 3a9 9 0 1 0 0 18a9 9 0 1 0 0-18zM12 8l3.8 2.8-1.5 4.5H9.7L8.2 10.8z"),
    KIDS(
        "kids",
        "Kids & learning",
        SUN,
        NAVY,
        "M3 6h6a3 3 0 0 1 3 3v11a2.5 2.5 0 0 0-2.5-2.5H3zM21 6h-6a3 3 0 0 0-3 3v11a2.5 2.5 0 0 1 2.5-2.5H21z",
    ),
    HEALTH("health", "Health", TANG, WHITE, "M12 5v14M5 12h14");

    companion object {
        fun of(key: String): EventKind? = entries.firstOrNull { it.key == key }
    }
}

/** A community event or programme, as the web app's listings have it (src/types/events.d.ts). */
data class CommunityEvent(
    val id: String,
    val kind: EventKind,
    val title: String,
    val lon: Double,
    val lat: Double,
    val city: String,
    /** Name and street: "PBZ Oerlikon, Hofwiesenstrasse 379". */
    val venue: String,
    /** In words: "Tuesdays, 09:30–11:30", "23 Nov 2026 · 14 - 19 Uhr". */
    val whenText: String,
    /** Epoch milliseconds after which it is over; null = it goes on. */
    val through: Long?,
    val cost: String,
    val attendance: String,
    val about: String,
    val audience: String,
    val tags: List<String>,
    val url: String,
    /** A picture of the app's own assets (public/event-images/…), never an address. */
    val image: String?,
    /** Where the picture was taken from: a credit, never loaded. */
    val imageSource: String?,
    /** Only the town is known: the point is in the town, not at the venue. */
    val areaOnly: Boolean,
) {
    val category: String
        get() = kind.label

    /** What the search looks through, normalised once. */
    internal val haystack: String by lazy(LazyThreadSafetyMode.PUBLICATION) { EventRules.haystackOf(this) }
}

internal const val DEFAULT_COST = "Check fees with the organizer"
internal const val DEFAULT_ATTENDANCE = "Contact the organizer for registration details"

internal fun parseThrough(text: String?): Long? {
    if (text.isNullOrBlank()) return null
    return runCatching { OffsetDateTime.parse(text).toInstant().toEpochMilli() }
        .recoverCatching { Instant.parse(text).toEpochMilli() }
        .getOrNull()
}

private fun JSONObject.text(name: String): String? = optString(name, "").takeIf { it.isNotEmpty() }

/**
 * Reads <assets>/community/events.json (apps/android/tools/community.mjs); a record that does not make sense is left
 * out.
 */
internal fun parseEvents(json: String): List<CommunityEvent> {
    val list = JSONObject(json).optJSONArray("events") ?: return emptyList()
    val out = ArrayList<CommunityEvent>(list.length())
    for (i in 0 until list.length()) {
        val o = list.optJSONObject(i) ?: continue
        val id = o.text("id") ?: continue
        val kind = EventKind.of(o.optString("cat")) ?: continue
        val lon = o.optDouble("lon", Double.NaN)
        val lat = o.optDouble("lat", Double.NaN)
        if (lon.isNaN() || lat.isNaN() || lat !in -90.0..90.0 || lon !in -180.0..180.0) continue
        val tags = o.optJSONArray("tags").strings()
        out +=
            CommunityEvent(
                id = id,
                kind = kind,
                title = o.text("title") ?: continue,
                lon = lon,
                lat = lat,
                city = o.optString("city"),
                venue = o.optString("venue"),
                whenText = o.optString("when"),
                through = parseThrough(o.text("through")),
                cost = o.text("cost") ?: DEFAULT_COST,
                attendance = o.text("attendance") ?: DEFAULT_ATTENDANCE,
                about = o.optString("about"),
                audience = o.optString("audience"),
                tags = tags,
                url = o.optString("url"),
                image = o.text("image")?.takeIf { !it.contains(':') && !it.contains("..") },
                imageSource = o.text("imageSource"),
                areaOnly = o.optBoolean("areaOnly", false),
            )
    }
    return out
}

private fun JSONArray?.strings(): List<String> {
    if (this == null) return emptyList()
    return (0 until length()).mapNotNull { optString(it, "").takeIf { s -> s.isNotEmpty() } }
}

/** A map group of places (the switches of Settings › Events and places), generated into [PlaceCatalog]. */
internal data class PlaceGroup(
    val key: String,
    val label: String,
    val color: String,
    val glyph: String,
    val note: String?,
)

/** The kinds of place the map can show besides events: everything in map-layers.ts' GROUPS but "events". */
internal val placeGroups: List<PlaceGroup>
    get() = PlaceCatalog.groups.filter { it.key != EVENTS_GROUP }
internal const val EVENTS_GROUP = "events"
