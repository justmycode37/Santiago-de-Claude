package app.omniroute.santiago.incoming

import app.omniroute.santiago.inSwitzerland
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.search.coordinatePlace
import java.io.IOException
import java.util.Locale
import kante.v1.Coord
import kante.v1.Place
import kante.v1.ReverseRequest
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

sealed interface Incoming {
    /** Preserve the actual pin, even when reverse lookup finds a slightly different point. */
    data class Destination(val place: Place) : Incoming

    /** Pre-fill the destination search and let the traveller choose a result, as on the web. */
    data class Query(val text: String, val name: String? = null) : Incoming
}

/**
 * Call after the activity has handled validated journey links and shortcuts. For ACTION_SEND, pass EXTRA_TEXT and
 * EXTRA_SUBJECT. For geo: pass the URI intact. For the app's #go=share, use [sharedIn] or [sharedInApprovedLink]. Only
 * ACTION_SEND needs Maps short-link resolution.
 *
 * Run in a job cancelled on a newer intent. Check Destination.place.pos.inSwitzerland() before choosing it, so an
 * out-of-bounds pin can show the same explanation as the website. Null means the share named no place. The search panel
 * applies its own near bias to Query, so neither the device location nor the original message is sent to a link
 * shortener or to reverse lookup.
 */
@Suppress("UNUSED_PARAMETER")
suspend fun resolveIncoming(
    client: KanteClient,
    text: String,
    subject: String? = null,
    near: Coord? = null,
    url: String? = null,
    allowShortLinks: Boolean = true,
): Incoming? =
    withContext(Dispatchers.Default) {
        resolveFields(
            SharedFields(subject?.bounded(500), text, url),
            expand = if (allowShortLinks) { raw -> expandShortMap(raw) } else null,
            reverse = { pos -> client.reverse(ReverseRequest.newBuilder().setPos(pos).build()).name },
        )
    }

internal suspend fun resolveFields(
    raw: SharedFields,
    expand: (suspend (String) -> String?)?,
    reverse: suspend (Coord) -> String?,
): Incoming? {
    val text = cleanField(raw.text)
    val url = cleanField(raw.url)
    if (containsJourney(text) || containsJourney(url)) return null
    // Unwrap only once. A nested share target cannot make the phone follow another link.
    val inner = embeddedPlace(text) ?: embeddedPlace(url)
    val fields = inner ?: SharedFields(cleanField(raw.title), text, url)
    var parsed = sharedPlace(fields)
    if (inner == null && parsed?.at == null && expand != null) {
        val expanded = shortMapsUrl(text)?.let { expand(it.toASCIIString()) }
        if (expanded != null) {
            // Put coordinates before the 4000-character cut, just as the Android wrapper does.
            parsed = sharedPlace(fields.copy(text = "$expanded\n$text")) ?: parsed
        }
    }
    val place = parsed ?: return null
    val pos = place.at ?: return place.query?.let { Incoming.Query(it, place.name) }
    // The destination's label is optional. Don't block the journey on a slow or missing lookup.
    val name =
        place.name
            ?: if (pos.inSwitzerland()) {
                try {
                    withTimeoutOrNull(1_250L) { reverse(pos) }?.takeIf { it.isNotBlank() }
                } catch (_: IOException) {
                    null
                }
            } else null
    val detail = String.format(Locale.ROOT, "%.5f, %.5f", pos.lat, pos.lon)
    return Incoming.Destination(coordinatePlace(pos, name ?: "Dropped pin", detail))
}
