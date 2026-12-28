package app.omniroute.santiago.incoming

import app.omniroute.santiago.network.SharedHttp
import java.io.IOException
import java.net.URI
import java.net.URISyntaxException
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resume
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withTimeoutOrNull
import okhttp3.Call
import okhttp3.Callback
import okhttp3.CookieJar
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response

private const val DEADLINE_MS = 2_500L
private const val MAX_HOPS = 4
private val links = Regex("""https?://[^\s<>"]+""", RegexOption.IGNORE_CASE)
private val googleHost =
    Regex("""(?:www\.|maps\.|consent\.)?google\.[a-z]{2,3}(?:\.[a-z]{2})?""", RegexOption.IGNORE_CASE)
private val shortCode = Regex("""[A-Za-z0-9_-]+/?""")
// Country-specific destination links are parsed locally. A hostname merely shaped like a
// Google domain must not authorize a DNS lookup. Only these origins can be intermediate hops.
private val intermediateDomains =
    setOf(
        "google.com",
        "google.ch",
        "google.at",
        "google.de",
        "google.fr",
        "google.it",
        "google.co.uk",
    )

private fun URI.shortMaps(): Boolean =
    when (host.lowercase()) {
        "maps.app.goo.gl" -> rawPath.startsWith("/") && shortCode.matches(rawPath.removePrefix("/"))
        "goo.gl" -> rawPath.startsWith("/maps/") && shortCode.matches(rawPath.removePrefix("/maps/"))
        else -> false
    }

/**
 * No DNS lookup or redirect for arbitrary map links. Only the two Maps shorteners used by the Android wrapper may start
 * a request, and only when shared as a link in the message.
 */
internal fun shortMapsUrl(text: String): URI? {
    for (token in links.findAll(text.bounded(MAX_FIELD))) {
        val start = approvedHttps(token.value.stripTrailingPunctuation()) ?: continue
        if (start.shortMaps()) return start
    }
    return null
}

private fun URI.allowedGoogle(): Boolean {
    if (!googleHost.matches(host)) return false
    // A string matching google.xx.yy can be a subdomain of somebody else's xx.yy. OkHttp's
    // bundled public suffix list distinguishes that case locally, before any network access.
    val domain =
        try {
            toASCIIString().toHttpUrlOrNull()?.topPrivateDomain()
        } catch (_: IllegalStateException) {
            null
        }
    return domain?.substringBefore('.') == "google"
}

private fun URI.mapsPage(): Boolean =
    allowedGoogle() && (host.startsWith("maps.", true) || rawPath == "/maps" || rawPath.startsWith("/maps/"))

private fun URI.canFetch(): Boolean {
    if (shortMaps()) return true
    val domain = host.lowercase().removePrefix("www.").removePrefix("maps.")
    if (domain !in intermediateDomains || !mapsPage()) return false
    // OkHttp normalizes escaped dot segments. Check the path to be requested, too.
    val path = toASCIIString().toHttpUrlOrNull()?.encodedPath ?: return false
    return host.startsWith("maps.", true) || path == "/maps" || path.startsWith("/maps/")
}

private fun URI.mapsRedirect(location: String): URI? {
    if (location.isBlank() || location.length > MAX_FIELD) return null
    val resolved =
        try {
            resolve(URI(location))
        } catch (_: URISyntaxException) {
            return null
        }
    val next = approvedHttps(resolved.toString()) ?: return null
    return next.takeIf { it.shortMaps() || it.allowedGoogle() }
}

private fun URI.consentDestination(): URI? {
    val param = rawQuery?.splitToSequence('&')?.firstOrNull { it.startsWith("continue=") } ?: return null
    val value = decodeShareField(param.substringAfter('='))
    return approvedHttps(value)?.takeIf { !it.host.startsWith("consent.", true) && it.mapsPage() }
}

/**
 * As in WebActivity, share no cookies, don't load HTML, cap all hops together at 2.5 s, and never follow a redirect
 * automatically. Consent is a wrapper around a destination, not a page to visit. The injected Location reader makes the
 * full chain testable without hitting a host.
 */
internal suspend fun expandShortMap(
    text: String,
    location: suspend (URI) -> String? = ::readLocation,
): String? {
    val first = shortMapsUrl(text) ?: return null
    return withTimeoutOrNull(DEADLINE_MS) {
        var current = first
        val seen = hashSetOf<String>()
        repeat(MAX_HOPS) {
            if (!current.canFetch() || !seen.add(current.toASCIIString())) return@withTimeoutOrNull null
            val header =
                try {
                    location(current)
                } catch (_: IOException) {
                    null
                }
            val next = current.mapsRedirect(header ?: return@withTimeoutOrNull null) ?: return@withTimeoutOrNull null
            if (next.host.startsWith("consent.", true)) {
                return@withTimeoutOrNull next.consentDestination()?.toASCIIString()
            }
            if (!next.shortMaps()) {
                if (!next.mapsPage()) return@withTimeoutOrNull null
                val raw = next.toASCIIString()
                if (sharedPlace(SharedFields(url = raw)) != null || next.rawPath.contains("/maps/place/")) {
                    return@withTimeoutOrNull raw
                }
            }
            current = next
        }
        null
    }
}

private val redirects by lazy {
    SharedHttp.newBuilder()
        .followRedirects(false)
        .followSslRedirects(false)
        .retryOnConnectionFailure(false)
        .cookieJar(CookieJar.NO_COOKIES)
        .cache(null)
        .connectTimeout(2, TimeUnit.SECONDS)
        .readTimeout(2, TimeUnit.SECONDS)
        .callTimeout(DEADLINE_MS, TimeUnit.MILLISECONDS)
        .build()
}

private suspend fun readLocation(target: URI): String? = suspendCancellableCoroutine { continuation ->
    val url = target.toASCIIString().toHttpUrlOrNull()
    if (url == null || !url.isHttps || url.port != 443 || !url.host.equals(target.host, true)) {
        continuation.resume(null)
        return@suspendCancellableCoroutine
    }
    val request =
        Request.Builder().url(url).get().header("User-Agent", "Mozilla/5.0").header("Cache-Control", "no-store").build()
    val call = redirects.newCall(request)
    continuation.invokeOnCancellation { call.cancel() }
    call.enqueue(
        object : Callback {
            override fun onFailure(call: Call, e: IOException) {
                continuation.resume(null)
            }

            override fun onResponse(call: Call, response: Response) {
                val result = response.use {
                    if (it.code in 300..399) it.headers("Location").singleOrNull() else null
                }
                continuation.resume(result)
            }
        },
    )
}
