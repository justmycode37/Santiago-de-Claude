package app.omniroute.santiago.incoming

import app.omniroute.santiago.BuildConfig
import app.omniroute.santiago.SITE
import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import java.math.BigDecimal
import java.net.URI
import java.net.URLEncoder
import kante.v1.Place
import org.json.JSONObject

private const val HTTPS_PORT = 443
private const val MAX_PAGE = MAX_FIELD * 9 * 3 + 256

internal fun incoming(key: String, value: Any): Any? = Rules.ask(RuleName.INCOMING, JSONObject().put(key, value))

internal fun origins() = JSONObject().put("site", SITE).put("server", BuildConfig.SHARE_SERVER)

internal fun JSONObject.fields() = SharedFields(opt("title") as? String, opt("text") as? String, opt("url") as? String)

fun sharedIn(hash: String, search: String = ""): SharedFields? =
    (incoming("fields", JSONObject().put("hash", hash.bounded(MAX_PAGE)).put("search", search.bounded(MAX_PAGE)))
            as? JSONObject)
        ?.fields()

fun withoutShare(search: String): String = incoming("withoutShare", search) as? String ?: search

internal fun previewKey(url: String): String? =
    incoming("preview", JSONObject().put("server", BuildConfig.SHARE_SERVER).put("url", url)) as? String

internal fun appFragment(raw: String): String? =
    if (raw.length > MAX_PAGE || !raw.wellFormed()) null else incoming("fragment", origins().put("url", raw)) as? String

internal fun approvedLink(raw: String): AppLink? {
    if (raw.length > MAX_PAGE || !raw.startsWith("https://", true) || !raw.wellFormed()) return null
    return (incoming("link", origins().put("url", raw).put("asset", true)) as? JSONObject)?.link()
}

fun sharedInApprovedLink(link: String): SharedFields? = approvedLink(link)?.fields

private fun embedded(text: String): AppLink? {
    val bounded = text.bounded(MAX_FIELD).takeIf { it.wellFormed() } ?: return null
    return (incoming("embedded", origins().put("text", bounded)) as? JSONObject)?.link()
}

internal fun embeddedJourney(text: String): String? = embedded(text)?.takeIf { it.kind == "journey" }?.id

internal fun containsJourney(text: String) = embeddedJourney(text) != null

internal fun embeddedPlace(text: String): SharedFields? = embedded(text)?.fields

private fun String.formEncoded() = URLEncoder.encode(this, Charsets.UTF_8.name())

/**
 * URI parsing and authority checks only. Never ask a browser or a resolver to open an intent. Validate the same
 * authority OkHttp will see, with no user info, escapes or alternate ports.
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
    if (parsed.rawUserInfo != null || parsed.port != -1 && parsed.port != HTTPS_PORT) return null
    if (!parsed.rawAuthority.equals(host, true) && !parsed.rawAuthority.equals("$host:${parsed.port}", true))
        return null
    return parsed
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
    val label = (incoming("label", place.name.takeIf { it.wellFormed() }.orEmpty()) as? String).orEmpty()
    val geo = if (label.isEmpty()) "geo:$point" else "geo:0,0?q=" + "$point($label)".formEncoded()
    return SITE + "#go=share&text=" + geo.formEncoded()
}
