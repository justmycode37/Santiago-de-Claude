package app.omniroute.santiago.incoming

import app.omniroute.santiago.kante.coord
import kante.v1.Coord
import org.json.JSONObject

/** Raw share-target fields, as supplied by Android or the published site's #go=share link. */
data class SharedFields(val title: String? = null, val text: String? = null, val url: String? = null)

/** A coordinate can be used immediately. A text query needs a choice in search. */
internal data class SharedPlace(val at: Coord? = null, val name: String? = null, val query: String? = null)

internal const val MAX_FIELD = 4_000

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

internal fun SharedFields.json(): JSONObject {
    fun String?.field() = this?.bounded(MAX_FIELD)?.takeIf { it.wellFormed() }
    return JSONObject().put("title", title.field()).put("text", text.field()).put("url", url.field())
}

internal fun JSONObject.place(): SharedPlace {
    val at = optJSONArray("at")?.let { coord(it.getDouble(1), it.getDouble(0)) }
    return SharedPlace(at, opt("name") as? String, opt("q") as? String)
}

internal fun sharedPlace(fields: SharedFields): SharedPlace? =
    (incoming("place", fields.json()) as? JSONObject)?.place()

internal fun decodeShareField(value: String): String = incoming("decode", value) as? String ?: ""
