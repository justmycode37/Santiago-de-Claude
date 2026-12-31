package app.omniroute.santiago.tracking

import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.transfers.directionsUnavailable
import kante.v1.Mode
import org.json.JSONArray
import org.json.JSONObject

internal fun trackingRule(name: String, input: JSONObject): Any? =
    Rules.ask(RuleName.TRACKING, JSONObject().put(name, input))

/**
 * A GPS fix as the phone gave it: where, how accurate (m), when (ms), and its course (deg) and speed (m/s) if any.
 * [speedAccuracy]: how far off that speed may be (m/s), where the phone says so.
 */
data class Fix(
    val ll: LL,
    val acc: Double,
    val t: Long,
    val bearing: Float? = null,
    val speed: Float? = null,
    val speedAccuracy: Float? = null,
)

/** A GPS position snapped onto the trip. */
internal data class Snap(
    val i: Int,
    val kmIn: Double,
    /** km into the whole trip. */
    val km: Double,
    /** Metres off the line. */
    val d: Double,
    /** On a walk's guessed stretch. */
    val guess: Boolean = false,
)

/** GPS progress: the last fix snapped onto the trip, and what it says. */
internal data class Track(
    val snap: Snap,
    val version: Int,
    /** Consecutive fixes away from the line, and the timestamp of the first one. */
    val offCount: Int,
    val offAt: Long?,
    /** Off the route, fixes in a row back near it. */
    val backCount: Int,
    val off: Boolean,
    /** You have been on the route at some fix. */
    val onRoute: Boolean,
    val arrived: Boolean,
    /** The step of the ride that has left without you. */
    val missed: Int?,
)

private fun TripModel.layout() =
    JSONArray().also { layout ->
        steps.forEachIndexed { i, step ->
            val mode =
                when ((step as? RideStep)?.leg?.line?.mode) {
                    null -> "foot"
                    Mode.MODE_RAIL,
                    Mode.MODE_RACK -> "train"
                    Mode.MODE_BUS,
                    Mode.MODE_TRAM,
                    Mode.MODE_BOAT,
                    Mode.MODE_CABLEWAY,
                    Mode.MODE_FUNICULAR -> "local"
                    else -> "other"
                }
            val points = JSONArray()
            step.line.forEachIndexed { j, p -> points.put(JSONArray().put(p.lat).put(p.lon).put(step.cum[j])) }
            val row = JSONObject().put("start", km0[i]).put("mode", mode).put("points", points)
            if (step is FootStep) {
                val guesses = JSONArray()
                step.guessed.forEach { guesses.put(JSONArray().put(it.start).put(it.endInclusive)) }
                row.put("walked", step.walkedPoints)
                    .put("guesses", guesses)
                    .put("levels", JSONArray(step.walk.levelsList.map { it.level }))
            } else if (step is RideStep) row.put("stops", JSONArray(step.stopKm.toList()))
            layout.put(row)
        }
    }

private fun LL.wire() = JSONArray().put(lat).put(lon)

private fun TripModel.stepInputs(now: Long, reroutes: Map<Int, Reroute>) =
    JSONArray().also { rows ->
        for (step in steps) {
            val row = JSONObject().put("t0", step.t0).put("t1", step.t1)
            when (step) {
                is RideStep -> {
                    val calls = JSONArray()
                    for (call in step.stops) calls.put(
                        JSONObject()
                            .put("at", call.arrMs() ?: call.depMs())
                            .put("dep", call.depMs())
                            .put("skipped", call.skipped),
                    )
                    val leg = step.leg
                    // (a leg is a ride of its own here: its calls by their numbers in the trip)
                    val seqs = JSONArray()
                    step.stops.forEachIndexed { k, call -> seqs.put(JSONArray().put(call.seq).put(k)) }
                    row.put("calls", calls)
                        .put("sequences", JSONArray().put(seqs))
                        .put("vehicleKm", vehicleKm(step, now))
                        .put("measured", rideGoneMeasured(step))
                        .put("forecast", hasForecast(step.stops.first()) && step.live != null)
                        .put("onboard", leg.onboard)
                        .put("through", leg.stayOnBoard)
                        .put("cancelled", step.cancelled)
                        .put("skipFrom", leg.from.skipped)
                        .put("skipTo", leg.to.skipped)
                        .put("key", "${step.index}|${leg.from.quay.id}")
                        .put("departureKey", leg.from.quay.id.takeIf { it.isNotEmpty() })
                        .put("arrivalKey", leg.to.quay.id.takeIf { it.isNotEmpty() })
                        .put("from", leg.from.quay.takeIf { it.hasPos() }?.pos?.ll()?.wire())
                        .put("to", leg.to.quay.takeIf { it.hasPos() }?.pos?.ll()?.wire())
                }
                is FootStep ->
                    row.put("walkMs", step.walkMs)
                        .put("routed", step.routed)
                        .put("change", step.walk.kind == kante.v1.WalkKind.WALK_KIND_TRANSFER)
                        .put("finalWalk", step.final)
                        .put("next", step.nextRide)
                        .put("to", step.line.lastOrNull()?.wire())
                        .put(
                            "walkRate",
                            if (step.walk.distanceM > 0) step.walk.durationS.toDouble() / step.walk.distanceM
                            else 1 / 1.3,
                        )
                        .put("unavailable", step.walk.directionsUnavailable)
                        .put("rate", reroutes[step.index]?.sPerM)
                        .put("eta", step.etaMs)
                        .put("tight", step.index > 0 && step.nextRide != null && step.missed)
            }
            rows.put(row)
        }
    }

private fun JSONObject.intOrNull(name: String) = if (isNull(name)) null else getInt(name)

private fun JSONObject.track(): Track {
    val p = getJSONObject("snap")
    return Track(
        Snap(
            p.getInt("i"),
            p.getDouble("kmIn"),
            p.getDouble("km"),
            p.getDouble("d"),
            p.getBoolean("guess"),
        ),
        getInt("version"),
        getInt("offCount"),
        if (isNull("offAt")) null else getLong("offAt"),
        getInt("backCount"),
        getBoolean("off"),
        getBoolean("onRoute"),
        getBoolean("arrived"),
        intOrNull("missed"),
    )
}

/**
 * Only immutable geometry has a token. Every session keeps its own evidence in memory. [startsElsewhere]: the start was
 * picked, so the trip leaves them alone until they are on its way.
 */
internal class Tracker(private val startsElsewhere: Boolean = true, known: Known = Known()) {
    /**
     * What has come of the rides, by their steps: the one that left without them, the one they got off before their
     * stop, the last they got off where they were to and those they have been on. It holds whatever the clock says, and
     * after the app was closed.
     */
    data class Known(
        val gone: Int? = null,
        val early: Int? = null,
        val passed: Int? = null,
        val riding: Set<Int> = emptySet(),
        val arrived: Boolean = false,
    ) {
        fun json(): JSONObject =
            JSONObject()
                .put("gone", gone)
                .put("early", early)
                .put("passed", passed)
                .put("riding", JSONArray(riding))
                .put("arrived", arrived)

        companion object {
            fun of(o: JSONObject, arrived: Boolean) =
                Known(
                    o.intOrNull("gone"),
                    o.intOrNull("early"),
                    o.intOrNull("passed"),
                    o.optJSONArray("riding")?.let { a -> List(a.length(), a::getInt).toSet() }.orEmpty(),
                    arrived,
                )

            fun parse(s: String?): Known =
                s?.let { runCatching { JSONObject(it).let { o -> of(o, o.optBoolean("arrived")) } }.getOrNull() }
                    ?: Known()
        }
    }

    var known = known
        private set

    var track: Track? = null
        private set

    /** The step they have got off from; -1: none. */
    val passed: Int
        get() = known.passed ?: -1

    val arrivedForGood: Boolean
        get() = known.arrived

    var view: JSONObject? = null
        private set

    /** A position tells where on the trip they are, so another vehicle than planned may be looked for. */
    val watches: Boolean
        get() = view?.getBoolean("watch") == true

    var effects: JSONObject? = null
        private set

    private var state: String? = null
    private var layoutVersion: Int? = null
    private var layoutId: Long? = null

    /** Nothing measured by the old clock counts any more. What is [known] of the rides stays. */
    fun clockChanged() {
        track = null
        view = null
        effects = null
        state = null
        layoutId = null
        layoutVersion = null
    }

    fun lineChanged(m: TripModel, first: Int, fix: Fix?, now: Long) {
        update(m, fix, now, changedFrom = first)
    }

    fun update(
        m: TripModel,
        fix: Fix?,
        now: Long,
        raw: Fix? = fix,
        recent: Collection<Fix> = emptyList(),
        own: OwnStatus = OwnStatus(),
        rerouter: WalkRerouter? = null,
        reroutes: Map<Int, Reroute> = emptyMap(),
        marginS: Int = 0,
        pace: Double? = null,
        changedFrom: Int? = null,
        restored: Boolean = false,
        watched: Boolean = false,
    ): Track? {
        fun ride(key: String?) = key?.let { m.rides.firstOrNull { it.leg.key == key }?.index }
        val carrier = ride(own.id)
        val early = own.gotOffEarly
        val off = own.gotOff
        val left = off?.let { a ->
            m.rides
                .firstOrNull {
                    it.leg.key == a.id && it.leg.to.seq == a.seq && m.journey.exitIndex(it.index) == it.index
                }
                ?.index
        }
        val vehicle =
            JSONObject()
                .put("carriedOn", carrier.takeIf { own.isAboard })
                .put("underWay", carrier.takeIf { own.isUnderWay })
                .put("standing", m.rides.firstOrNull { it.leg.key == own.id && it.leg.to.seq == own.standsAt }?.index)
                .put("detected", own.id != null)
                .put("watched", watched && own.id == null)
                .put("gotOff", left)
                .put("offAt", off?.t?.times(1000))
                .put("offPlace", off?.at?.wire())
                .put("early", ride(early?.first))
                .put("earlyAt", early?.second?.times(1000))
        val q =
            JSONObject()
                .put("state", state)
                .put("steps", m.stepInputs(now, reroutes))
                .put("now", now)
                .put("end", m.end)
                .put("version", m.version)
                .put("changedFrom", changedFrom)
                .put("destination", m.destination?.wire())
                .put("startsElsewhere", startsElsewhere)
                .put("pace", pace)
                .put("recent", JSONArray(recent.map { it.sensorFix() }))
                .put("vehicle", vehicle)
                .put("reroute", rerouter?.input(marginS))
        if (state == null || restored && !known.arrived) {
            q.put("restore", known.copy(arrived = known.arrived || restored).json())
        }
        if (fix != null && raw != null && fix.validSensorReading() && raw.validSensorReading()) {
            q.put("fix", JSONObject().put("point", fix.ll.wire()).put("acc", fix.acc).put("raw", raw.sensorFix()))
        }
        val cached =
            layoutId
                ?.takeIf { layoutVersion == m.version }
                ?.let {
                    trackingRule("follow", q.put("id", it)) as? JSONObject
                }
        val out = cached ?: trackingRule("follow", q.put("layout", m.layout())) as? JSONObject
        if (out == null) {
            rerouter?.reset()
            view = null
            effects = null
            track = null
            return null
        }
        layoutVersion = m.version
        layoutId = out.getLong("id")
        state = out.getString("state")
        view = out.getJSONObject("view")
        effects = out.getJSONObject("effects")
        track = out.optJSONObject("track")?.track()
        known = Known.of(out, out.getBoolean("permanent"))
        rerouter?.accept(effects?.optJSONObject("walk"), m, track, fix, raw, now)
        return track
    }
}
