package app.omniroute.santiago.indoor

import kotlin.math.max

/**
 * One station's indoor position, a port of the glue in src/indoornav.ts: GPS fixes, signs, the journey's start,
 * steps, heading and the barometer go into an [IndoorFilter]; [shown] is what the station view may draw.
 *
 * Rules kept from the web app (docs/indoor-positioning.md):
 *  - nothing is shown until something says you are really there: a GPS fix near the station taken less than a
 *    minute ago, a sign that matched, or your own "I am here". The journey's start alone (a trip that may be
 *    tomorrow) seeds the filter but shows nothing;
 *  - a fix more than 300 m outside the model (beyond its accuracy) means you are not at this station: nothing shown;
 *  - the same sign text again within 15 s is the same sign, not new evidence;
 *  - the floor is given only when one floor clearly wins; otherwise a wide circle and the two likeliest floors.
 *
 * Everything runs on the device and nothing is stored: no fix, sign or estimate is written anywhere. All times are
 * milliseconds on one monotonic clock that the caller passes in (tests use their own).
 * Not thread-safe: call it from one thread (or under one lock).
 */
class IndoorSession(val model: IndoorModel, opts: IndoorFilter.Options = IndoorFilter.Options(), seed: Int? = null) {
    val filter: IndoorFilter = if (seed != null) IndoorFilter(model, opts, seed) else IndoorFilter(model, opts)

    /** What the view may draw. [level] null: the floor is not sure. [accuracy]: metres, already widened when hesitant. */
    data class Shown(
        val lat: Double, val lng: Double, val level: Double?, val levelSure: Boolean, val accuracy: Double,
        /** Level id → probability, likeliest first. */
        val levelProbs: List<Pair<Double, Double>>, val levelProb: Double,
    )

    /** What a sign did: the match, and whether it counted ([repeated]: the same text within 15 s). */
    data class SignResult(val match: SignMatch.Match, val repeated: Boolean)

    /** Something says you are really here (a recent fix near the station, a sign, your own word). */
    var live = false
        private set
    /** The last fix put you away from this station. */
    var away = false
        private set
    private val recentSigns = HashMap<String, Long>()
    private var fromKey: String? = null
    private var lastFixMs: Long? = null

    private fun sec(ms: Long) = ms / 1000.0

    /**
     * A GPS fix. [takenMs]: when it was taken on the same clock (a cached fix can be minutes old); a fix older than
     * the last one is dropped, so the position never steps back.
     */
    fun gps(lat: Double, lng: Double, accuracy: Double?, nowMs: Long, takenMs: Long = nowMs) {
        val last = lastFixMs
        if (last != null && takenMs < last) return
        lastFixMs = takenMs
        val xy = model.fromLatLng(lat, lng)
        away = model.outside(xy.x, xy.y) - (accuracy ?: 0.0) > FAR_M
        if (away) return
        if (nowMs - takenMs < GPS_FRESH_MS) live = true
        filter.gps(sec(takenMs.coerceAtMost(nowMs)), lat, lng, accuracy ?: 30.0)
    }

    /**
     * The journey starts on platform [ref] (you just got off there): a prior around it, unless GPS says you are away,
     * a sure estimate puts you elsewhere, or real evidence (a recent fix, a sign, your word) already placed you: a
     * planned walk is not where you are. Does not make the position [live]. Each start counts once.
     */
    fun journeyStart(ref: String, nowMs: Long): Boolean {
        if (away || live) return false
        val key = "platform:$ref"
        if (key == fromKey) return false
        val stops = model.landmarks.filter { it.kind == IndoorModel.LandmarkKind.PLATFORM && it.text == ref }
        val p = stops.firstOrNull() ?: return false
        fromKey = key
        val est = filter.estimate()
        if (est is IndoorFilter.Tracking && est.confident && (est.li != p.li || kotlin.math.hypot(est.x - p.x, est.y - p.y) > 80)) return false
        filter.prior(p.li, p.x, p.y, 60.0)
        filter.tick(sec(nowMs))
        return true
    }

    /** You say where you are: on floor [level] (OSM id), maybe at (x, y) in model metres. */
    fun here(level: Double, x: Double? = null, y: Double? = null, nowMs: Long) {
        val li = model.levelIndex(level) ?: model.floorOf(level)
        filter.prior(li, x, y, if (x != null) 15.0 else 60.0)
        filter.tick(sec(nowMs))
        live = true
    }

    /** Text read from one sign (OCR or typed). */
    fun sign(text: String, nowMs: Long, departures: List<SignMatch.Departure> = emptyList()): SignResult? {
        if (text.isBlank()) return null
        val key = SignMatch.norm(text)
        recentSigns.entries.removeAll { nowMs - it.value > SIGN_REPEAT_MS }
        val r = SignMatch.match(text, model, departures)
        if (recentSigns.containsKey(key)) return SignResult(r, true)
        recentSigns[key] = nowMs
        if (r.observations.isNotEmpty()) {
            SignMatch.apply(filter, r, sec(nowMs))
            live = true
        }
        return SignResult(r, false)
    }

    fun step(nowMs: Long, length: Double?, heading: Double?, headingSigma: Double?) {
        filter.step(sec(nowMs), length, heading, headingSigma)
    }

    fun pressure(nowMs: Long, hPa: Double) { filter.pressure(sec(nowMs), hPa) }
    fun tick(nowMs: Long) { filter.tick(sec(nowMs)) }

    /** The app was in the background for [dtMs]. */
    fun gap(nowMs: Long, dtMs: Long) { if (dtMs > 3000) filter.gap(sec(nowMs), dtMs / 1000.0) }

    /** The position for the view, or null: not placed, not live, or away. */
    fun shown(): Shown? {
        if (!live || away) return null
        val e = filter.estimate() as? IndoorFilter.Tracking ?: return null
        val acc = max(3.0, e.sigma * if (e.confident) 1.5 else 2.5)
        return Shown(e.lat, e.lng, if (e.confident) e.level else null, e.confident, acc,
            e.levelProbs.entries.sortedByDescending { it.value }.map { it.key to it.value }, e.levelProb)
    }

    companion object {
        const val FAR_M = 300.0
        const val GPS_FRESH_MS = 60_000L
        const val SIGN_REPEAT_MS = 15_000L
    }
}
