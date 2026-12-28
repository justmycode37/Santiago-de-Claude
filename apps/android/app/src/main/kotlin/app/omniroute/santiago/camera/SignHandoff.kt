package app.omniroute.santiago.camera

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

internal const val LIVE_SIGN_MAX_AGE_MS = 8_000L

/** The reading the user may review, or null when it is not fresh live evidence of a sign. */
internal fun liveSignReading(
    sign: SignFrame?,
    use: SignUse?,
    live: Boolean,
    still: Boolean,
    readingVehicles: Boolean,
    now: Long,
): String? {
    if (use == null || !live || still || sign == null) return null
    // Vehicle display text is never a sign, so the general scan offers nothing while it reads vehicles.
    if (use == SignUse.GENERAL && readingVehicles) return null
    if (now - sign.at !in 0..LIVE_SIGN_MAX_AGE_MS) return null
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
