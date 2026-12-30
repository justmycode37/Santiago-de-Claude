package app.omniroute.santiago.incoming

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
import org.json.JSONObject

sealed interface Incoming {
    /** Preserve the actual pin, even when reverse lookup finds a slightly different point. */
    data class Destination(val place: Place, val inside: Boolean) : Incoming

    /** Pre-fill the destination search and let the traveller choose a result, as on the web. */
    data class Query(val text: String, val name: String? = null) : Incoming
}

/**
 * Call after the activity has handled validated journey links and shortcuts. For ACTION_SEND, pass EXTRA_TEXT and
 * EXTRA_SUBJECT. For geo: pass the URI intact. For the app's #go=share, use [sharedIn] or [sharedInApprovedLink]. Only
 * ACTION_SEND needs Maps short-link resolution.
 *
 * Run in a job cancelled on a newer intent. Check Destination.inside before choosing it, so an out-of-bounds pin can
 * show the same explanation as the website. Null means the share named no place. The search panel applies its own near
 * bias to Query, so neither the device location nor the original message is sent to a link shortener or to reverse
 * lookup.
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
    fun resolve(expanded: String? = null) =
        incoming("resolve", origins().put("fields", raw.json()).put("expanded", expanded)) as? JSONObject
    val first = resolve() ?: return null
    val short = first.opt("expand") as? String
    val expanded = if (expand != null && short != null) expand(short) else null
    val result = expanded?.let { resolve(it) } ?: first
    val place = result.optJSONObject("place")?.place() ?: return null
    val pos = place.at ?: return Incoming.Query(place.query!!, place.name)
    val inside = result.getBoolean("inside")
    // The destination's label is optional. Don't block the journey on a slow or missing lookup.
    val name =
        place.name
            ?: if (inside) {
                try {
                    withTimeoutOrNull(1_250L) { reverse(pos) }?.takeIf { it.isNotBlank() }
                } catch (_: IOException) {
                    null
                }
            } else null
    val detail = String.format(Locale.ROOT, "%.5f, %.5f", pos.lat, pos.lon)
    return Incoming.Destination(coordinatePlace(pos, name ?: "Dropped pin", detail), inside)
}
