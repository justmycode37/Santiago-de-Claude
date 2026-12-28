package app.omniroute.santiago.incoming

import app.omniroute.santiago.kante.coord
import java.nio.charset.CharacterCodingException
import kante.v1.Coord

/** Raw share-target fields, as supplied by Android or the published site's #go=share link. */
data class SharedFields(val title: String? = null, val text: String? = null, val url: String? = null)

/** A coordinate can be used immediately. A text query needs a choice in search. */
internal data class SharedPlace(val at: Coord? = null, val name: String? = null, val query: String? = null)

internal const val MAX_FIELD = 4_000
private const val MAX_QUERY = 120

/** Limit work before any regular expressions and don't split a UTF-16 surrogate pair at the cut. */
internal fun String.bounded(limit: Int): String {
    if (length <= limit) return this
    return take(if (this[limit - 1].isHighSurrogate()) limit - 1 else limit)
}

// An Intent can carry an isolated surrogate. URI accepts one but may fail when converting it
// to ASCII for the HTTP client. Reject malformed input before constructing a request or place.
internal fun String.wellFormed(): Boolean {
    var i = 0
    while (i < length) {
        val next = this[i++]
        if (next.isLowSurrogate()) return false
        if (next.isHighSurrogate() && (i == length || !this[i++].isLowSurrogate())) return false
    }
    return true
}

private val control = Regex("""[\x00-\x08\x0B\x0C\x0E-\x1F\x7F-\x9F\u202A-\u202E\u2066-\u2069]""")
private val whitespace = Regex("""[\s\p{Z}\uFEFF]+""")
private val country =
    Regex("""(?:^|,)\s*(?:Switzerland|Schweiz|Suisse|Svizzera|Svizra|CH)\s*$""", RegexOption.IGNORE_CASE)
private val label =
    Regex(
        """^(?:(?:my |current |live |shared )?location|dropped pin|pin|(?:mein )?standort|ort|adresse|address|position|lieu|emplacement|posizione|indirizzo|luogo|coordinates|koordinaten|treffpunkt|meeting point|here|hier|map|karte|link)\s*(?::\s*|$)""",
        RegexOption.IGNORE_CASE,
    )
private val letter = Regex("""\p{L}""")
private val decimalInName = Regex("""\d\.\d""")
private val unsafeScheme =
    Regex(
        """^(?:[a-z][a-z0-9+.-]*://|(?:intent|android-app|android.resource|javascript|data|file|content|mailto|tel|sms|market|blob|about):)""",
        RegexOption.IGNORE_CASE,
    )

private fun String.unsupportedLink(): Boolean =
    !startsWith("http://", true) && !startsWith("https://", true) && unsafeScheme.containsMatchIn(this)

/** Preserve line breaks for addresses. Text from an app-specific URI isn't a search term. */
internal fun cleanField(value: String?): String =
    value
        .orEmpty()
        .bounded(MAX_FIELD)
        .takeIf { it.wellFormed() }
        .orEmpty()
        .replace(control, " ")
        .lineSequence()
        .filterNot {
            val start = it.trimStart()
            start.unsupportedLink() || start.replaceFirst(label, "").unsupportedLink()
        }
        .joinToString("\n")
        .trim()

internal fun tidy(value: String): String =
    value
        .replace(control, " ")
        .replace(whitespace, " ")
        .trimEnd(' ', ':', ';', ',', '–', '-')
        .replace(country, "")
        .trim()
        .bounded(MAX_QUERY)
        .trimEnd(' ', ':', ';', ',', '–', '-')
        .trim()

/**
 * As in src/shared-place.ts, decode a whole run of %XX as UTF-8 or preserve that run verbatim. A malformed byte
 * elsewhere should not prevent a valid umlaut from being decoded.
 */
internal fun decodeShareField(value: String): String {
    if ('%' !in value) return value.replace('+', ' ')
    val bytes = ByteArray(value.length / 3)
    return buildString(value.length) {
        var i = 0
        while (i < value.length) {
            val start = i
            var length = 0
            while (i + 2 < value.length && value[i] == '%') {
                val a = value[i + 1].digitToIntOrNull(16) ?: break
                val b = value[i + 2].digitToIntOrNull(16) ?: break
                bytes[length++] = (a * 16 + b).toByte()
                i += 3
            }
            if (length == 0) {
                val ch = value[i++]
                append(if (ch == '+') ' ' else ch)
            } else
                try {
                    append(bytes.decodeToString(0, length, throwOnInvalidSequence = true))
                } catch (_: CharacterCodingException) {
                    append(value, start, i)
                }
        }
    }
}

private const val NUMBER = """(-?\d{1,3}(?:\.\d+)?)"""
private const val DECIMAL = """(-?\d{1,3}\.\d+)"""
private const val END = """(?![\d.])(?=\s*(?:$|[,&#/;?(]))"""
private val geo = Regex("""geo:$NUMBER,$NUMBER[^?\s]*(?:\?([^\n]*))?""", RegexOption.IGNORE_CASE)
private val geoQ = Regex("""(?:^|&)q=([^&]*)""")
private val geoPoint = Regex("""^$NUMBER\s*,\s*$NUMBER\s*(?:\((.*)\))?$""")
private val linkPoint =
    Regex(
        """[?&](?:q|ll|query|destination|daddr|center|coordinate|pin)=(?:loc:\s*)?$DECIMAL(?:\s*,\s*|\s+)$DECIMAL$END""",
        RegexOption.IGNORE_CASE,
    )
private val pinPoint = Regex("""!3d$DECIMAL!4d$DECIMAL(?![\d.])""")
private val osmMap = Regex("""#map=\d{1,2}(?:\.\d+)?/$DECIMAL/$DECIMAL$END""", RegexOption.IGNORE_CASE)
private val osmPin = Regex("""[?&]m?lat=$DECIMAL&m?(?:lon|lng)=$DECIMAL$END""", RegexOption.IGNORE_CASE)
private val viewPoint = Regex("""@$DECIMAL,\s*$DECIMAL$END""")
private val linkNames =
    listOf(
        Regex("""[?&]name=([^&#\s]+)""", RegexOption.IGNORE_CASE),
        Regex("""/maps/place/([^/@?#\s]+)""", RegexOption.IGNORE_CASE),
        Regex("""[?&](?:q|query)=([^&#\s]+)""", RegexOption.IGNORE_CASE),
    )
private val linkQuery =
    Regex(
        """[?&](?:q|query|destination|daddr|address)=([^&#\s]+)|/maps/search/([^/@?#\s]+)""",
        RegexOption.IGNORE_CASE,
    )
private val textPoint = Regex("""(?<![\d.])(-?\d{1,2}\.\d{3,})\s*[,;]\s*(-?\d{1,3}\.\d{3,})(?![\d.])""")
private val dms =
    Regex(
        """(\d{1,2})°\s*(\d{1,2})['′’‘]\s*(\d{1,2}(?:\.\d+)?)(?:["″”“]|['’]{2})?\s*([NS])[\s,]+(\d{1,3})°\s*(\d{1,2})['′’‘]\s*(\d{1,2}(?:\.\d+)?)(?:["″”“]|['’]{2})?\s*([EW])""",
        RegexOption.IGNORE_CASE,
    )
private val urlTokens = Regex("""https?://\S+|geo:[^\s?]*(?:\?[^\n]*)?""", RegexOption.IGNORE_CASE)

// A map's q or title can itself contain another URL. Avoid forwarding that URL or its query
// string to search, even if the first 120 characters look like a place name.
private fun String.isPlaceText() =
    isNotBlank() && !unsafeScheme.containsMatchIn(this) && !urlTokens.containsMatchIn(this)

private fun point(lat: Double, lon: Double): Coord? {
    if (lat !in -90.0..90.0 || lon !in -180.0..180.0 || lat == 0.0 && lon == 0.0) return null
    return coord(lat, lon)
}

private fun MatchResult.point(): Coord? =
    point(
        groupValues[1].toDoubleOrNull() ?: Double.NaN,
        groupValues[2].toDoubleOrNull() ?: Double.NaN,
    )

private fun MatchResult.degrees(offset: Int): Double {
    val degrees = groupValues[offset].toDoubleOrNull() ?: return Double.NaN
    val minutes = groupValues[offset + 1].toDoubleOrNull() ?: return Double.NaN
    val seconds = groupValues[offset + 2].toDoubleOrNull() ?: return Double.NaN
    if (minutes >= 60 || seconds >= 60) return Double.NaN
    val sign = if (groupValues[offset + 3].uppercase() in setOf("S", "W")) -1 else 1
    return sign * (degrees + minutes / 60 + seconds / 3600)
}

private fun geoPlace(match: MatchResult, fallback: String?): SharedPlace? {
    val base = match.point()
    val query = geoQ.find(match.groupValues[3])?.groupValues?.get(1)?.let(::decodeShareField)?.trim().orEmpty()
    val named = geoPoint.matchEntire(query)
    if (named != null) {
        val pos = named.point()
        if (pos != null) return SharedPlace(pos, tidy(named.groupValues[3]).ifBlank { fallback })
    }
    val text = tidy(query).takeIf { it.isPlaceText() }
    return when {
        base != null -> SharedPlace(base, text ?: fallback)
        text != null -> SharedPlace(query = text)
        else -> null
    }
}

/**
 * The pin in a Google place URL is more precise than the viewport. A search's viewport is not its result. OSM's marker
 * wins over its map centre. Reading coordinates makes no HTTP request.
 */
private fun placeInLink(raw: String): SharedPlace? {
    val link = decodeShareField(raw)
    val at =
        pinPoint.find(link)?.point()
            ?: linkPoint.find(link)?.point()
            ?: osmPin.find(link)?.point()
            ?: osmMap.find(link)?.point()
            ?: (if (link.contains("/maps/search/", ignoreCase = true)) null else viewPoint.find(link)?.point())
            ?: return null
    for (pattern in linkNames) {
        val value = pattern.find(raw)?.groupValues?.get(1) ?: continue
        val name = tidy(decodeShareField(value))
        if (letter.containsMatchIn(name) && !decimalInName.containsMatchIn(name) && name.isPlaceText()) {
            return SharedPlace(at, name)
        }
    }
    return SharedPlace(at)
}

/**
 * Mirrors the web parser's priority. The caller may search only the extracted query, never the unbounded message. A
 * bare short link cannot name a destination until it has been resolved.
 */
internal fun sharedPlace(fields: SharedFields): SharedPlace? {
    val title = cleanField(fields.title)
    val text = cleanField(fields.text)
    val url = cleanField(fields.url)
    val all = listOf(text, url, title).filter { it.isNotBlank() }.joinToString("\n")
    if (all.isEmpty()) return null
    val lines =
        urlTokens
            .replace("$text\n$title", " ")
            .lineSequence()
            .map { tidy(it).replaceFirst(label, "") }
            .filter { letter.containsMatchIn(it) && !dms.containsMatchIn(it) && !it.unsupportedLink() }
            .toList()
    val (address, name) = findAddress(lines)
    val fallback = name ?: address
    geo.find(all)
        ?.let { geoPlace(it, fallback) }
        ?.let {
            return it
        }
    for (token in urlTokens.findAll(all)) {
        val place = placeInLink(token.value.trimEnd('.', ',', ';', ':', '!', '?', '"', '\'')) ?: continue
        return place.copy(name = name ?: place.name ?: address)
    }
    val prose = urlTokens.replace(all, " ")
    textPoint.find(prose)?.point()?.let {
        return SharedPlace(it, fallback)
    }
    dms.find(all)
        ?.let { d -> point(d.degrees(1), d.degrees(5)) }
        ?.let {
            return SharedPlace(it, fallback)
        }
    val query =
        address
            ?: sequenceOf(url, all)
                .flatMap { urlTokens.findAll(it) }
                .filter { !it.value.startsWith("geo:", true) }
                .mapNotNull { linkQuery.find(it.value) }
                .map { tidy(decodeShareField(it.groupValues[1].ifEmpty { it.groupValues[2] })) }
                .firstOrNull { it.isPlaceText() }
    if (query != null) return SharedPlace(name = name?.takeIf { it != query }, query = query)
    return name?.let { SharedPlace(query = it) }
}
