package app.omniroute.santiago.tracking

import app.omniroute.santiago.journeys.endsWithSteps
import app.omniroute.santiago.journeys.parts
import app.omniroute.santiago.journeys.transfers
import app.omniroute.santiago.kante.LiveWire
import app.omniroute.santiago.kante.StartupPolicy
import app.omniroute.santiago.live.livePoll
import app.omniroute.santiago.transfers.directionsUnavailable
import kante.v1.WalkKind
import org.json.JSONObject

/** What a session knows beside the model and the tracker. */
internal data class Extras(
    val from: String = "",
    val to: String = "",
    val startedAt: Long = 0,
    val rerouting: Boolean = false,
    val liveAt: Long? = null,
    val offline: Boolean = false,
    val otherVehicle: Boolean = false,
    /** Arrived earlier (restored after process death). */
    val arrived: Boolean = false,
    /**
     * A confirmed other vehicle with a journey from on board it (shown instead of the plain "other vehicle" notice).
     */
    val rideOffer: RideOffer? = null,
    /** The step they have got off from by the vehicle's place, however long its times still have them on it. */
    val passed: Int = -1,
)

/** A fix older than this no longer says where you are (ms). */
internal const val FIX_STALE_MS = StartupPolicy.trackingFreshMs.toLong()

/** The state shown, from the model, the tracker and the newest fix. Pure. */
internal fun describe(
    m: TripModel,
    tracker: Tracker,
    fix: Fix?,
    now: Long,
    x: Extras,
    current: JSONObject? = null,
): FollowState {
    if (current == null) tracker.update(m, fix, now, restored = x.arrived || tracker.arrivedForGood, exit = x.passed)
    val view = current ?: tracker.view ?: return FollowState(m.journey, 0, null, null, from = x.from, to = x.to)
    val freshFix = fix?.takeIf { view.getBoolean("usable") }
    val t = tracker.track
    val gps = view.getBoolean("gps")
    val arrived = view.getBoolean("arrived") || view.getBoolean("ended")
    val i = view.getInt("i")
    val step = m.steps[i]
    val kmIn = view.getDouble("kmIn")
    val position = view.optJSONArray("position")?.let { LL(it.getDouble(0), it.getDouble(1)) }
    val moving = freshFix?.speed?.let { it >= 1f } == true && freshFix.bearing != null
    val bearing: Float? =
        when {
            moving -> freshFix.bearing
            (t == null || (!t.off && !t.snap.guess && !t.arrived)) ->
                Geo.bearingAlong(step.line, step.cum, kmIn)?.toFloat()
            else -> null
        }

    val onBoard = view.getBoolean("aboard")
    var vehicle: LL? = null
    var nextStop: String? = null
    var nextStopAt: Long? = null
    var stopsToGo: Int? = null
    val legEnd = if (view.isNull("legEnd")) null else view.getLong("legEnd")
    var nextDep: Long? = null
    var guidance: WalkGuidance? = null
    when (step) {
        is RideStep -> {
            vehicleKm(step, now)?.let { vehicle = Geo.pointAtKm(step.line, step.cum, it) }
            if (onBoard) {
                val ahead = view.getJSONArray("ahead")
                val next =
                    ahead.optJSONArray(0)?.let { p ->
                        (m.steps[p.getInt(0)] as RideStep).stops[p.getInt(1)]
                    }
                nextStop = next?.let(::stopName)
                nextStopAt = next?.let { it.arrMs() ?: it.depMs() }
                stopsToGo = ahead.length()
            } else {
                nextStop = stopName(step.stops.first())
                nextStopAt = step.t0
                nextDep = step.t0
            }
        }
        is FootStep -> {
            val next = step.nextRide?.let { m.steps[it] as? RideStep }
            nextDep = next?.t0
            next?.let { r -> vehicleKm(r, now)?.let { vehicle = Geo.pointAtKm(r.line, r.cum, it) } }
            if (!arrived && (t == null || !t.snap.guess)) {
                // The engine can name the nearest entrance instead of the pin the user chose.
                guidance = walkGuidance(step, kmIn, x.to.takeIf { step.index == m.steps.lastIndex })
                if (guidance != null && gps && freshFix != null && atHillStart(step, freshFix, now, kmIn)) {
                    guidance = guidance.copy(atHillStart = true)
                }
            }
        }
    }

    val flags = view.getJSONArray("notices")
    val notices = (0 until flags.length()).mapTo(HashSet()) { FollowNotice.valueOf(flags.getString(it)) }
    if (!arrived && x.otherVehicle && x.rideOffer == null) notices += FollowNotice.OTHER_VEHICLE

    val notice =
        LiveWire.poll(
                m.journey
                    .livePoll(now, liveAtMs = x.liveAt, startMs = m.first ?: now, endMs = m.end ?: now)
                    .copy(followed = true, offline = x.offline, arrived = arrived),
            )
            ?.notice
    return FollowState(
        journey = m.journey,
        legIndex = i,
        position = position?.coord(),
        bearing = bearing,
        from = x.from,
        to = x.to,
        gps = gps,
        accuracyM = freshFix?.acc?.toFloat(),
        legProgress = view.getDouble("fraction").toFloat(),
        tripProgress = view.getDouble("share").toFloat(),
        upcoming = view.getBoolean("upcoming"),
        arrived = arrived,
        offRoute = view.getBoolean("off"),
        rerouting = x.rerouting,
        missedLeg = if (view.isNull("missed")) null else view.getInt("missed"),
        onBoard = onBoard,
        vehicle = vehicle?.coord(),
        nextStop = nextStop,
        nextStopAtMs = nextStopAt,
        stopsToGo = stopsToGo,
        getOffNext = view.getBoolean("getOffNext"),
        legEndMs = legEnd,
        nextDepMs = nextDep,
        arrivalMs =
            m.end
                ?.takeUnless { (m.steps.lastOrNull() as? FootStep)?.walk?.directionsUnavailable == true }
                ?.let { shownArrivalMs(m, it) },
        walk = guidance,
        liveAtMs = x.liveAt,
        liveStale = notice == LiveWire.Notice.STALE || notice == LiveWire.Notice.OFFLINE,
        offline = notice == LiveWire.Notice.OFFLINE,
        notices = notices,
        startedAtMs = x.startedAt,
        rideOffer = if (arrived) null else x.rideOffer,
    )
}

/** To the nearest minute where one walks at the end, as the trip itself says it ([shownArr]). */
private fun shownArrivalMs(m: TripModel, end: Long): Long {
    val last = m.steps.lastOrNull() as? FootStep
    if (m.steps.size < 2 || last == null) return end
    if (last.etaMs == null && m.journey.endsWithSteps) return last.t0 ?: end
    return (end + 30_000) / 60_000 * 60_000
}

/** A change the live times leave no time for: the walk ends after the next ride leaves. */
internal fun tooTight(m: TripModel, s: FootStep): Boolean {
    if (s.walk.directionsUnavailable) return false
    val r = s.nextRide?.let { m.steps[it] as? RideStep } ?: return false
    val dep = r.t0 ?: return false
    val prev = m.steps.subList(0, s.index).lastOrNull { it is RideStep } ?: return false
    val inAt = prev.t1 ?: return false
    val change =
        transfers(m.journey.parts()).find { t -> t.walks.any { it.index == s.index } } ?: return inAt + s.walkMs > dep
    val stayMs = change.stayS * 1000L
    val walks = m.steps.subList(prev.index, r.index).filterIsInstance<FootStep>()
    if (walks.any { it.walk.directionsUnavailable }) return inAt + stayMs > dep
    if (s.etaMs != null) { // from where the traveller is, too little is too little
        val later = walks.filter { it.index > s.index }.sumOf { it.walkMs }
        val stayAhead = if (s.walk.kind == WalkKind.WALK_KIND_TO_VIA) stayMs else 0
        return inAt + s.walkMs + stayAhead + later > dep || inAt + stayMs > dep
    }
    return change.isMissedWith(((dep - inAt - stayMs) / 1000).toInt(), (walks.sumOf { it.walkMs } / 1000).toInt())
}

internal fun stopName(c: kante.v1.StopCall): String = c.quay.stationName
