package app.omniroute.santiago.places

import java.net.URI
import java.util.Locale

// What the place sheet shows of a place, as the web's card (apps/web/src/app/place-sheet.ts) does: its kind, distance
// and
// address; open state and the week; a photo or the brand's logo with its attribution; phone, website and wheelchair
// access. Every part the data does not have is left out. Nothing here loads anything or touches the UI.

/** A photo of the place, or the brand's logo (shown whole, not cut to fill). Wikimedia's are credited. */
internal data class PlacePhoto(val url: String, val logo: Boolean, val host: String) {
    val fromCommons
        get() = host == "wikimedia.org" || host.endsWith(".wikimedia.org")
}

/** An https URL and its host, or null (http, other schemes, no host, spaces). */
private fun httpsHost(raw: String): String? {
    val url = raw.trim()
    if (!url.startsWith("https://", ignoreCase = true) || url.any { it.isWhitespace() }) return null
    return runCatching { URI(url).host?.lowercase(Locale.ROOT) }.getOrNull()?.takeIf { it.contains('.') }
}

/** The photo to offer: OpenStreetMap's or Wikidata's image, else the brand's logo; https only. */
internal fun placePhoto(image: String, logo: String): PlacePhoto? {
    httpsHost(image)?.let {
        return PlacePhoto(image.trim(), false, it)
    }
    httpsHost(logo)?.let {
        return PlacePhoto(logo.trim(), true, it)
    }
    return null
}

/** The place's own website (OpenStreetMap may list several, ';'-separated: the first), http or https, or null. */
internal fun websiteUrl(raw: String): String? {
    val url = raw.split(';').first().trim()
    if (!(url.startsWith("https://", true) || url.startsWith("http://", true)) || url.any { it.isWhitespace() })
        return null
    val host = runCatching { URI(url).host }.getOrNull()
    return url.takeIf { !host.isNullOrBlank() && host.contains('.') }
}

/** The website as the row shows it: its host without "www.". */
internal fun websiteHost(url: String): String =
    runCatching { URI(url).host }.getOrNull()?.removePrefix("www.")?.takeIf { it.isNotBlank() } ?: url

/** The first phone number as dialled ("tel:+41441234567"), or null when it has too few digits to be one. */
internal fun phoneUri(raw: String): String? {
    val first = raw.split(';', ',').first().trim()
    val dial =
        first
            .filter { it.isDigit() || it == '+' }
            .let { if (it.startsWith('+')) "+" + it.drop(1).replace("+", "") else it.replace("+", "") }
    return if (dial.count(Char::isDigit) >= 3) "tel:$dial" else null
}

/** The first phone number as written. */
internal fun phoneText(raw: String): String = raw.split(';', ',').first().trim()

/** OpenStreetMap's wheelchair tag as the sheet says it, or null when it says nothing known. */
internal fun wheelchairLabel(tag: String): String? =
    when (tag.trim().lowercase(Locale.ROOT)) {
        "yes",
        "designated" -> "Accessible"
        "limited" -> "Limited access"
        "no" -> "Not accessible"
        else -> null
    }

/** Its kind and its address apart: the engine's detail is "Restaurant · Bahnhofstrasse 1, Bern". */
internal data class KindAndAddress(val kind: String, val address: String)

internal fun kindAndAddress(name: String, category: String, detail: String): KindAndAddress {
    val parts = detail.split(" · ").map(String::trim).filter { it.isNotEmpty() && it != name }
    val kind = category.trim().ifEmpty { if (parts.size > 1) parts.first() else "" }
    val rest = if (parts.firstOrNull()?.equals(kind, ignoreCase = true) == true) parts.drop(1) else parts
    return KindAndAddress(kind, rest.joinToString(" · "))
}

/** The line under the name: kind, cuisine, diet, stars, distance; each once, none the same as the name. */
internal fun summaryLine(
    name: String,
    kind: String,
    cuisine: String,
    diet: String,
    stars: String,
    distance: String,
): String =
    listOf(kind, cuisine, diet, stars.trim().takeIf(String::isNotEmpty)?.let { "$it ★" }.orEmpty(), distance)
        .map(String::trim)
        .filter { it.isNotEmpty() && !it.equals(name, ignoreCase = true) }
        .distinctBy { it.lowercase(Locale.ROOT) }
        .joinToString(" · ")

/** Distances as the web's list writes them: 10 m steps under 950 m, then 0.1 km, then whole km. */
internal fun placeDistance(metres: Int): String =
    when {
        metres < 950 -> "${maxOf(10, Math.round(metres / 10.0).toInt() * 10)} m"
        metres < 9950 -> String.format(Locale.ROOT, "%.1f km", Math.round(metres / 100.0) / 10.0)
        else -> "${Math.round(metres / 1000.0)} km"
    }

/** The credit under the sheet: OpenStreetMap's for the place's data, Wikimedia Commons' for a photo shown from it. */
internal fun attributionLine(photo: PlacePhoto?, photoShown: Boolean): String =
    "Places © OpenStreetMap contributors" +
        if (photoShown && photo?.fromCommons == true) " · Photo: Wikimedia Commons" else ""
