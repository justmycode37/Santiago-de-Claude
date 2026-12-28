package app.omniroute.santiago.hiking

import androidx.compose.runtime.Composable
import app.omniroute.santiago.ui.currentTranslationSnapshot
import app.omniroute.santiago.ui.tr
import java.util.Locale
import kotlin.math.roundToInt

private data class Words3(val de: String, val fr: String, val it: String)

private val ROUTE_KIND_WORDS: Map<String, Words3> =
    mapOf(
        // SchweizMobil's own words for the three tiers
        "National" to Words3("Nationale Route", "Itinéraire national", "Percorso nazionale"),
        "Regional" to Words3("Regionale Route", "Itinéraire régional", "Percorso regionale"),
        "Local" to Words3("Lokale Route", "Itinéraire local", "Percorso locale"),
    )

/**
 * A route's sign spoken and written as one phrase in German, French or Italian ("Nationale Route 2", "Itinéraire
 * national 2", "Percorso nazionale 2"); null for any other language, which composes it from tr(). The number comes last
 * in all three, as it does on the signposts.
 */
internal fun localizedRouteLabel(sign: RouteSign, language: String): String? {
    val words = ROUTE_KIND_WORDS[sign.kind.label] ?: return null
    val phrase =
        when (language) {
            "de" -> words.de
            "fr" -> words.fr
            "it" -> words.it
            else -> return null
        }
    return "$phrase ${sign.number}"
}

/** "National route 2": the English phrase and the one other languages translate word by word. */
internal fun englishRouteLabel(sign: RouteSign): String = "${sign.kind.label} route ${sign.number}"

/**
 * One spoken line for a list row, parts in reading order: "National route 2, Trans Swiss Trail, Laupen – Bern". Blank
 * parts and a part that repeats an earlier one (a stretch equal to the name) are left out, and the " · " that separates
 * visual pieces becomes a pause, so a screen reader never says "middle dot".
 */
internal fun spokenLine(vararg parts: String?): String {
    val out = ArrayList<String>(parts.size)
    for (raw in parts) {
        val part = raw?.replace(" · ", ", ")?.trim().orEmpty()
        if (part.isEmpty()) continue
        if (out.any { it.equals(part, ignoreCase = true) }) continue
        out.add(part)
    }
    return out.joinToString(", ")
}

/** A route's sign in the app language, from the bundled dictionaries (never from the route's own name). */
@Composable
internal fun routeSignLabel(sign: RouteSign): String {
    val language = currentTranslationSnapshot().language
    localizedRouteLabel(sign, language)?.let {
        return it
    }
    return "${tr(sign.kind.label)} ${tr("route")} ${sign.number}"
}

/** Spoken value for a stat cell ("…" -> loading word, "–" -> unavailable word). */
internal fun spokenStatLine(
    label: String,
    value: String,
    loadingWord: String,
    unavailableWord: String,
): String {
    val spoken =
        when (value) {
            "…" -> loadingWord
            "–" -> unavailableWord
            else -> value
        }
    return "$label: $spoken"
}

/** Accessible summary of a hike's elevation profile range ("Height profile: 540 m – 1420 m"). */
internal fun profileAccessibilitySummary(heightProfileWord: String, minEle: Double, maxEle: Double): String =
    "$heightProfileWord: ${minEle.roundToInt()} m – ${maxEle.roundToInt()} m"

/** Spoken state description announced while scrubbing along the elevation profile ("1420 m, 6.4 km"). */
internal fun profileScrubAnnouncement(eleMetres: Double, distanceKm: Double): String =
    String.format(Locale.US, "%d m, %.1f km", eleMetres.roundToInt(), distanceKm.coerceAtLeast(0.0))
