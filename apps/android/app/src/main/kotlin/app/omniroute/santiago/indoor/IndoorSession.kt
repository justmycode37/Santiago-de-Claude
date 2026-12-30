package app.omniroute.santiago.indoor

import app.omniroute.santiago.camera.Sight
import kotlin.math.max
import org.json.JSONArray
import org.json.JSONObject

/**
 * One station's indoor position, a port of the glue in src/indoornav.ts: GPS fixes, signs, the journey's start, steps,
 * heading and the barometer go into an [IndoorFilter]; [shown] is what the station view may draw.
 *
 * Rules kept from the web app (docs/indoor-positioning.md):
 * - nothing is shown until something says you are really there: a GPS fix near the station taken less than a minute
 *   ago, a sign that matched, or your own "I am here". The journey's start alone (a trip that may be tomorrow) seeds
 *   the filter but shows nothing;
 * - a fix more than 300 m outside the model (beyond its accuracy) means you are not at this station: nothing shown;
 * - the same sign text again within 15 s is the same sign, not new evidence;
 * - the floor is given only when one floor clearly wins; otherwise a wide circle and the two likeliest floors.
 *
 * Everything runs on the device and nothing is stored: no fix, sign or estimate is written anywhere. All times are
 * milliseconds on one monotonic clock that the caller passes in (tests use their own). Not thread-safe: call it from
 * one thread (or under one lock).
 */
class IndoorSession(val model: IndoorModel, opts: IndoorFilter.Options = IndoorFilter.Options(), seed: Int? = null) :
    java.io.Closeable {
    val filter: IndoorFilter = if (seed != null) IndoorFilter(model, opts, seed) else IndoorFilter(model, opts)

    override fun close() {
        filter.close()
        live = false
        detach()
    }

    internal fun detach() {
        lastFix = null
        usedRecent.clear()
        recentSigns = JSONObject()
    }

    /**
     * What the view may draw. [level] null: the floor is not sure. [accuracy]: metres, already widened when hesitant.
     */
    data class Shown(
        val lat: Double,
        val lng: Double,
        val level: Double?,
        val levelSure: Boolean,
        val accuracy: Double,
        /** Level id → probability, likeliest first. */
        val levelProbs: List<Pair<Double, Double>>,
        val levelProb: Double,
    )

    /** What a sign did: the match, and whether it counted ([repeated]: the same text within 15 s). */
    data class SignResult(val match: SignMatch.Match, val repeated: Boolean)

    /** Something says you are really here (a recent fix near the station, a sign, your own word). */
    var live = false
        private set

    /** The last fix put you away from this station. */
    var away = false
        private set

    private var recentSigns = JSONObject()
    private var fromKey: String? = null
    private var lastFixMs: Long? = null

    /**
     * The last fix that counted: when it was taken, its accuracy (null: unknown) and how far outside the model it lay.
     */
    private class Fix(val takenMs: Long, val accuracy: Double?, val outside: Double)

    private var lastFix: Fix? = null
    /** When the last fix that put you clearly away from the station was taken: readings before it are not from here. */
    private var lastFarMs: Long? = null
    /** Earlier readings already counted (normalised text, read time): each counts once. */
    private val usedRecent = HashMap<Pair<String, Long>, Long>()

    private fun sec(ms: Long) = ms / 1000.0

    /**
     * A GPS fix. [takenMs]: when it was taken on the same clock (a cached fix can be minutes old); a fix older than the
     * last one is dropped, so the position never steps back.
     */
    fun gps(lat: Double, lng: Double, accuracy: Double?, nowMs: Long, takenMs: Long = nowMs) {
        val last = lastFixMs
        if (!filter.available || takenMs > nowMs || (last != null && takenMs < last)) return
        lastFixMs = takenMs
        val xy = model.fromLatLng(lat, lng)
        val out = model.outside(xy.x, xy.y)
        lastFix = Fix(takenMs, accuracy, out)
        admission(emptyList(), nowMs)
        away = out - (accuracy ?: 0.0) > FAR_M
        if (away) return
        if (nowMs - takenMs < GPS_FRESH_MS) live = true
        filter.gps(sec(takenMs), lat, lng, accuracy ?: 30.0)
    }

    /**
     * The journey starts on platform [ref] (you just got off there): a prior around it, unless GPS says you are away, a
     * sure estimate puts you elsewhere, or real evidence (a recent fix, a sign, your word) already placed you: a
     * planned walk is not where you are. Does not make the position [live]. Each start counts once.
     */
    fun journeyStart(ref: String, nowMs: Long): Boolean {
        if (!filter.available || away || live) return false
        val key = "platform:$ref"
        if (key == fromKey) return false
        val stops = model.landmarks.filter { it.kind == IndoorModel.LandmarkKind.PLATFORM && it.text == ref }
        val p = stops.firstOrNull() ?: return false
        fromKey = key
        val est = filter.estimate()
        if (
            est is IndoorFilter.Tracking &&
                est.confident &&
                (est.li != p.li || kotlin.math.hypot(est.x - p.x, est.y - p.y) > 80)
        )
            return false
        filter.prior(p.li, p.x, p.y, 60.0)
        filter.tick(sec(nowMs))
        return filter.initialised
    }

    /** You say where you are: on floor [level] (OSM id), maybe at (x, y) in model metres. */
    fun here(level: Double, x: Double? = null, y: Double? = null, nowMs: Long) {
        val li = model.levelIndex(level) ?: model.floorOf(level)
        filter.prior(li, x, y, if (x != null) 15.0 else 60.0)
        filter.tick(sec(nowMs))
        live = filter.initialised
    }

    private fun repeated(key: String, atMs: Long, nowMs: Long): Boolean {
        val input = JSONObject().put("key", key).put("at", sec(atMs)).put("now", sec(nowMs)).put("seen", recentSigns)
        val answer = Sight.stateless("repeatSign", input) ?: return true
        recentSigns = answer.getJSONObject("seen")
        return answer.getBoolean("repeated")
    }

    /** Text read from one sign (OCR or typed). */
    fun sign(text: String, nowMs: Long, departures: List<SignMatch.Departure> = emptyList()): SignResult? {
        if (text.isBlank()) return null
        val r = SignMatch.match(text, model, departures)
        if (repeated(r.parsed.text, nowMs, nowMs)) return SignResult(r, true)
        if (r.observations.isNotEmpty()) {
            SignMatch.apply(filter, r, sec(nowMs))
            live = filter.initialised
        }
        return SignResult(r, false)
    }

    /** Rust only needs timestamps and distances from the station, never the GPS coordinates or the pending text. */
    private fun admission(signs: List<RecentSign>, nowMs: Long): JSONObject? {
        val fix = lastFix?.let { f ->
            JSONObject().put("at", sec(f.takenMs)).put("outside", f.outside).put("accuracy", f.accuracy)
        }
        val input =
            JSONObject()
                .put("now", sec(nowMs))
                .put("times", JSONArray(signs.map { sec(it.readMs) }))
                .put("fix", fix)
                .put("far", lastFarMs?.let(::sec))
        val answer = Sight.stateless("pendingSigns", input) ?: return null
        if (!answer.isNull("far")) lastFarMs = kotlin.math.round(answer.getDouble("far") * 1000).toLong()
        return answer
    }

    fun nearNow(nowMs: Long): Boolean = !away && admission(emptyList(), nowMs)?.getBoolean("near") == true

    /** A confirmed reading from before this view needs GPS evidence, counts once and never makes the view live. */
    fun recentSigns(
        signs: List<RecentSign>,
        nowMs: Long,
        departures: List<SignMatch.Departure> = emptyList(),
    ): List<SignResult> {
        usedRecent.entries.removeAll { nowMs - it.value > RecentStationSigns.TTL_MS }
        if (signs.isEmpty() || away) return emptyList()
        val ordered = signs.filter { it.text.isNotBlank() }.sortedBy { it.readMs }
        val answer = admission(ordered, nowMs) ?: return emptyList()
        val take = answer.getJSONArray("take")
        val weight = answer.getDouble("weight")
        val res = ArrayList<SignResult>()
        for (i in 0 until take.length()) {
            val s = ordered[take.getInt(i)]
            val r = SignMatch.match(s.text, model, departures)
            val key = r.parsed.text
            val id = key to s.readMs
            if (usedRecent.containsKey(id)) continue
            usedRecent[id] = s.readMs
            if (repeated(key, s.readMs, nowMs)) {
                res.add(SignResult(r, true))
                continue
            }
            if (r.observations.isNotEmpty()) {
                SignMatch.apply(
                    filter,
                    SignMatch.Match(r.parsed, r.observations.map { it.copy(strength = it.strength * weight) }),
                    sec(nowMs),
                )
            }
            res.add(SignResult(r, false))
        }
        return res
    }

    fun step(nowMs: Long, length: Double?, heading: Double?, headingSigma: Double?) {
        filter.step(sec(nowMs), length, heading, headingSigma)
    }

    fun pressure(nowMs: Long, hPa: Double) {
        filter.pressure(sec(nowMs), hPa)
    }

    fun tick(nowMs: Long) {
        filter.tick(sec(nowMs))
    }

    /** The app was in the background for [dtMs]. */
    fun gap(nowMs: Long, dtMs: Long) {
        if (dtMs > 3000) filter.gap(sec(nowMs), dtMs / 1000.0)
    }

    /** The position for the view, or null: not placed, not live, or away. */
    fun shown(): Shown? {
        if (!live || away) return null
        val e = filter.estimate() as? IndoorFilter.Tracking ?: return null
        val acc = max(3.0, e.sigma * if (e.confident) 1.5 else 2.5)
        return Shown(
            e.lat,
            e.lng,
            if (e.confident) e.level else null,
            e.confident,
            acc,
            e.levelProbs.entries.sortedByDescending { it.value }.map { it.key to it.value },
            e.levelProb,
        )
    }

    companion object {
        const val FAR_M = 300.0
        const val GPS_FRESH_MS = 60_000L
    }
}
