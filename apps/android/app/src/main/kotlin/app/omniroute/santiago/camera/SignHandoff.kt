package app.omniroute.santiago.camera

import org.json.JSONObject

/**
 * Rules for handing a read sign to the caller. Only a fresh live camera frame qualifies: never a gallery photo, never
 * vehicle display text. The text stays in memory and is passed once, after the user confirms it; nothing here logs,
 * sends or saves it.
 */
internal enum class SignUse {
    STATION,
    GENERAL,
}

/** A station sign moves the indoor position, so it must come from the live camera. */
internal fun galleryAllowed(stationSign: Boolean): Boolean = !stationSign

internal fun signUse(stationSign: Boolean, general: Boolean): SignUse? =
    when {
        stationSign -> SignUse.STATION
        general -> SignUse.GENERAL
        else -> null
    }

/** The reading the user may review, or null when it is not fresh live evidence of a sign. */
internal fun liveSignReading(
    sign: SignFrame?,
    use: SignUse?,
    live: Boolean,
    still: Boolean,
    readingVehicles: Boolean,
    now: Long,
): String? {
    if (use == null || sign == null) return null
    val frame =
        JSONObject()
            .put("live", live)
            .put("still", still)
            .put("vehicles", readingVehicles)
            .put("age", (now - sign.at) / 1000.0)
    if (Sight.stateless("cameraSign", frame)?.getBoolean("accept") != true) return null
    return sign.text.trim().takeIf { text -> text.any(Char::isLetterOrDigit) }
}

/** Frozen at review time, so a later frame cannot change the text under the button. */
internal data class SignReview(val text: String, val use: SignUse)

/** Hands the confirmed text to the matching callback, but only while the view is still live. */
internal fun confirmSign(
    review: SignReview,
    liveNow: Boolean,
    onStation: ((String) -> Unit)?,
    onGeneral: ((String) -> Unit)?,
): Boolean {
    if (!liveNow) return false
    val target =
        when (review.use) {
            SignUse.STATION -> onStation
            SignUse.GENERAL -> onGeneral
        } ?: return false
    target(review.text)
    return true
}
