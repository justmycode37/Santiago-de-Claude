package app.omniroute.santiago.community

import java.net.URI

/**
 * A line of a place's or event's card: "Address", "Opening hours"… with a link when it is one (tel:, https:).
 * [translate]: the value is the app's own wording ("Day and night", an event's date or cost), not a name or an address:
 * it is shown in the app's language. An empty [label] is a line without a caption.
 */
internal data class PlaceLine(
    val label: String,
    val value: String,
    val link: String? = null,
    val translate: Boolean = false,
)

private val dayCodes = listOf("Mo", "Tu", "We", "Th", "Fr", "Sa", "Su", "PH", "off", "closed")
private val dayTranslations =
    mapOf(
        "fr" to listOf("Lu", "Ma", "Me", "Je", "Ve", "Sa", "Di", "Jours fériés", "fermé", "fermé"),
        "de" to listOf("Mo", "Di", "Mi", "Do", "Fr", "Sa", "So", "Feiertage", "geschlossen", "geschlossen"),
        "it" to listOf("Lu", "Ma", "Me", "Gi", "Ve", "Sa", "Do", "Festivi", "chiuso", "chiuso"),
    )
private val dayToken = Regex(""""[^"]*"|\b(?:Mo|Tu|We|Th|Fr|Sa|Su|PH|off|closed)\b""")

/** Translate just OSM day codes. Times, holiday offsets and quoted notes are copied as mapped. */
internal fun displayMappedHours(hours: String, language: String): String {
    val names = dayTranslations[language.substringBefore('-').substringBefore('_')] ?: return hours
    return dayToken.replace(hours) { names.getOrNull(dayCodes.indexOf(it.value)) ?: it.value }
}

/** What a place's card shows (apps/web/src/app/map-places.ts openPlace). */
internal data class PlaceCard(
    val title: String,
    /** The kind of place, under a name; null when the title is the kind itself. */
    val subtitle: String?,
    val label: String,
    val group: String,
    val glyph: String,
    val lon: Double,
    val lat: Double,
    val tags: List<String>,
    val lines: List<PlaceLine>,
    val source: String,
)

private val nonDialChars = Regex("[^\\d+]")
private val wheelchair =
    mapOf(
        "yes" to "Wheelchair accessible",
        "limited" to "Partly wheelchair accessible",
        "no" to "Not wheelchair accessible",
    )
private val access =
    mapOf(
        "customers" to "Customers only",
        "private" to "Private",
        "permit" to "Permit needed",
        "key" to "Key needed",
        "permissive" to "Open to the public",
        "wheelchair" to "Wheelchair users only",
        "unsure" to "May be closed or locked",
    )

internal fun placeCard(place: LocatedPlace, source: String): PlaceCard {
    val row = place.row
    fun s(key: String) = row.text(key)
    val title = row.name ?: place.category.label
    val tags = ArrayList<String>()
    when (s("f")) {
        "no" -> tags += "Free"
        "yes" -> tags += s("pr")?.let { "Fee $it" } ?: "Fee"
        "mixed" -> tags += "Partly free"
    }
    val w = s("w")
    val tw = s("tw")
    if (w != null || (tw != null && tw != "yes")) wheelchair[w ?: tw]?.let { tags += it }
    if (tw == "yes") tags += "Wheelchair toilet"
    if (tw == "no" && w != null && w != "no") tags += "No wheelchair toilet"
    if (row.flag("e")) tags += "Eurokey"
    if (row.flag("c")) tags += "Baby changing"
    s("k")?.let { access[it] }?.let { tags += it }

    val lines = ArrayList<PlaceLine>()
    s("a")?.let { lines += PlaceLine("Address", it) }
    s("h")?.let {
        lines +=
            if (it == "24/7") PlaceLine("Open", "Day and night", translate = true) else PlaceLine("Opening hours", it)
    }
    val feeText = s("ft") ?: if (s("f") == "mixed" && s("pr") != null) "${s("pr")} for some of the toilets" else null
    feeText?.let { lines += PlaceLine("Fee", it) }
    s("l")?.let { lines += PlaceLine("Floor", it) }
    s("d")?.let { lines += PlaceLine("About", it) }
    s("o")?.let { lines += PlaceLine("Run by", it) }
    s("p")?.let { lines += PlaceLine("Phone", it, "tel:" + it.replace(nonDialChars, "")) }
    s("u")?.let { url ->
        val host = runCatching { URI(url).host?.removePrefix("www.") }.getOrNull() ?: url
        lines += PlaceLine("Website", host, url.takeIf { it.startsWith("http://") || it.startsWith("https://") })
    }
    return PlaceCard(
        title = title,
        subtitle = if (row.name != null) place.category.label else null,
        label = place.category.label,
        group = place.category.group,
        glyph = place.category.glyph,
        lon = row.lon,
        lat = row.lat,
        tags = tags,
        lines = lines,
        source = source,
    )
}
