package app.omniroute.santiago.incoming

import app.omniroute.santiago.SITE
import app.omniroute.santiago.kante.ENGINE
import java.math.BigDecimal
import java.net.URI
import java.net.URLEncoder
import kante.v1.Place

private val shareKeys = setOf("title", "text", "url")
private val published = URI(SITE)
private val engine = URI(ENGINE)
private const val HTTPS_PORT = 443
private val shortJourney = Regex("""/s/[0-9A-Za-z]{10}/?""")
private val journeyHash = Regex("""^(?:s|r|journey)=""")
private val httpsToken = Regex("""https://[^\s<>"]+""", RegexOption.IGNORE_CASE)

// A field can use nine characters per BMP character after being percent-encoded. Bound the
// entire parameter list too, even if a caller passes an unbounded ACTION_VIEW URL.
private const val MAX_PAGE = MAX_FIELD * 9 * 3 + 256

private fun String.formEncoded() = URLEncoder.encode(this, Charsets.UTF_8.name())

private fun params(raw: String) =
    raw.bounded(MAX_PAGE)
        .splitToSequence('&')
        .filter { it.isNotEmpty() }
        .map { pair ->
            decodeShareField(pair.substringBefore('=')) to decodeShareField(pair.substringAfter('=', ""))
        }

/**
 * Parse the published app's fragment or PWA share target after validating the incoming site. The fragment wins. As with
 * URLSearchParams.get, only the first value for a key is used.
 */
fun sharedIn(hash: String, search: String = ""): SharedFields? {
    val fragment = hash.removePrefix("#")
    val isShare = fragment == "go=share" || fragment.startsWith("go=share&")
    val fields = mutableMapOf<String, String>()
    val raw = if (isShare) fragment else search.removePrefix("?")
    for ((name, value) in params(raw)) {
        if (name in shareKeys && name !in fields) fields[name] = value.bounded(MAX_FIELD)
        if (fields.size == shareKeys.size) break
    }
    if (!isShare && fields.isEmpty()) return null
    return SharedFields(fields["title"], fields["text"], fields["url"])
}

/**
 * Remove consumed share fields if retaining a share-target query for a subsequent launch. An unrelated query is
 * returned byte-for-byte, including flags without '='.
 */
fun withoutShare(search: String): String {
    if (search.length > MAX_PAGE) return ""
    val entries = params(search.removePrefix("?")).toList()
    if (entries.none { it.first in shareKeys }) return search
    val kept =
        entries
            .filterNot { it.first in shareKeys }
            .joinToString("&") { (k, v) ->
                k.formEncoded() + "=" + v.formEncoded()
            }
    return if (kept.isEmpty()) "" else "?$kept"
}

internal fun String.stripTrailingPunctuation() = trimEnd('.', ',', ';', ':', '!', '?', ')', '\'', '"', ']')

/** An https address is the server's: its host and its port (-1: none named). */
internal fun isServers(host: String, port: Int): Boolean {
    fun known(port: Int) = if (port == -1) HTTPS_PORT else port
    return host.equals(engine.host, true) && known(port) == known(engine.port)
}

/**
 * URI parsing and authority checks only. Never ask a browser or a resolver to open an intent. Validate the same
 * authority OkHttp will see, with no user info, escapes or alternate ports; only the server may have a port of its own.
 */
internal fun approvedHttps(raw: String): URI? {
    if (raw.length > MAX_PAGE || !raw.startsWith("https://", true) || !raw.wellFormed()) return null
    val parsed =
        try {
            URI(raw)
        } catch (_: java.net.URISyntaxException) {
            return null
        }
    val host = parsed.host ?: return null
    if (parsed.rawUserInfo != null || parsed.port != -1 && parsed.port != HTTPS_PORT && !isServers(host, parsed.port))
        return null
    if (!parsed.rawAuthority.equals(host, true) && !parsed.rawAuthority.equals("$host:${parsed.port}", true))
        return null
    return parsed
}

private fun URI.publishedSite(): Boolean {
    val base = published.rawPath.trimEnd('/')
    return host.equals(published.host, true) &&
        (rawPath == base || rawPath == "$base/" || rawPath == "$base/index.html")
}

/**
 * Keep shortcuts and journeys with their own handlers. Only the app's published URL may supply share-target fields.
 * Unrelated sites' title/text/url parameters stay private.
 */
fun sharedInApprovedLink(link: String): SharedFields? {
    val parsed = approvedHttps(link) ?: return null
    if (!parsed.publishedSite()) return null
    val fragment = parsed.rawFragment.orEmpty()
    if (fragment.startsWith("go=") && fragment != "go=share" && !fragment.startsWith("go=share&")) return null
    if (journeyHash.containsMatchIn(fragment)) return null
    return sharedIn(fragment, parsed.rawQuery.orEmpty())
}

/** The app accepts only its own published paths, even in text sent by another app. */
internal fun appFragment(raw: String): String? {
    val link = approvedHttps(raw) ?: return null
    return when {
        link.publishedSite() -> link.rawFragment.orEmpty()
        isServers(link.host, link.port) && shortJourney.matches(link.rawPath) ->
            "s=" + link.rawPath.removePrefix("/s/").trimEnd('/')
        else -> null
    }
}

internal fun embeddedJourney(text: String): String? =
    httpsToken
        .findAll(text)
        .mapNotNull { appFragment(it.value.stripTrailingPunctuation()) }
        .firstOrNull { journeyHash.containsMatchIn(it) }

internal fun containsJourney(text: String) = embeddedJourney(text) != null

internal fun embeddedPlace(text: String): SharedFields? {
    for (token in httpsToken.findAll(text)) {
        sharedInApprovedLink(token.value.stripTrailingPunctuation())?.let {
            return it
        }
    }
    return null
}

/**
 * A name and a pin only. No origin, private search history, engine IDs or tracking data. Nest the label in geo:'s q
 * field so words like "Location" and address punctuation survive.
 */
fun placeShareUrl(place: Place): String? {
    if (!place.hasPos()) return null
    val at = place.pos
    if (
        at.latE7 !in -900_000_000..900_000_000 ||
            at.lonE7 !in -1_800_000_000..1_800_000_000 ||
            at.latE7 == 0 && at.lonE7 == 0
    )
        return null
    fun degrees(e7: Int) = BigDecimal.valueOf(e7.toLong(), 7).stripTrailingZeros().toPlainString()
    val point = degrees(at.latE7) + "," + degrees(at.lonE7)
    val label = tidy(place.name).takeIf { it.wellFormed() }.orEmpty()
    val geo = if (label.isEmpty()) "geo:$point" else "geo:0,0?q=" + "$point($label)".formEncoded()
    return SITE + "#go=share&text=" + geo.formEncoded()
}
