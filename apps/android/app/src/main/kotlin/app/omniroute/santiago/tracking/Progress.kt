package app.omniroute.santiago.tracking

import app.omniroute.santiago.journeys.endsWithSteps
import app.omniroute.santiago.journeys.parts
import app.omniroute.santiago.journeys.transfers
import app.omniroute.santiago.transfers.directionsUnavailable
import kante.v1.StopCall
import kante.v1.WalkKind
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToLong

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
internal const val FIX_STALE_MS = 120_000L

internal data class StopsAhead(val next: StopCall?, val remaining: Int, val exit: StopCall, val available: Boolean)

/**
 * One stop count for Follow and the camera. Stay aboard when the service number changes and keep the actual exit
 * visible while pulling into the platform. A plan made on board can start at a stop we have not reached yet. Include
 * that stop until arrival, without prompting boarding.
 */
internal fun TripModel.stopsAhead(current: RideStep, kmIn: Double, gps: Boolean, now: Long): StopsAhead {
    val end = journey.exitIndex(current.index)
    val exit = steps[end] as RideStep
    var next: StopCall? = null
    var count = 0
    for (j in current.index..end) {
        val ride = steps[j] as RideStep
        val approaching = j == 0 && ride.leg.onboard && (ride.leg.from.arrMs() ?: 0) > now
        for (k in (if (approaching) 0 else 1) until ride.stops.size) {
            val stop = ride.stops[k]
            if (stop.skipped) continue
            if (j == current.index && k > 0 && !(j == end && k == ride.stops.lastIndex)) {
                val at = stop.arrMs() ?: stop.depMs()
                val passed = if (!gps && at != null) now >= at else ride.stopKm[k] <= kmIn + 0.03
                if (passed) continue
            }
            if (next == null) next = stop
            count++
        }
    }
    return StopsAhead(next, count, exit.leg.to, canAlight(exit))
}

/** The state shown, from the model, the tracker and the newest fix. Pure. */
internal fun describe(m: TripModel, tracker: Tracker, fix: Fix?, now: Long, x: Extras): FollowState {
    val freshFix = fix?.takeIf { now - it.t < FIX_STALE_MS && it.acc < Tracker.POOR_GPS }
    val t = tracker.track?.takeIf { freshFix != null && it.version == m.version }
    val gps = t != null && !t.off
    val tp =
        timeProgress(m, now).let { at ->
            if (at != null && at.i <= x.passed && x.passed < m.steps.lastIndex) TimedPlace(x.passed + 1, 0.0) else at
        }
    val place: Place =
        when {
            t != null && gps -> tracker.ridingPlace(m, t, freshFix!!.t, now)
            t != null -> t.snap
            else -> tp ?: Place(0, 0.0)
        }
    val arrived =
        x.arrived || t?.arrived == true || (t == null && tp?.ended == true && (m.end?.let { now > it } ?: false))
    val i = place.i.coerceIn(0, max(0, m.steps.size - 1))
    val step = m.steps.getOrNull(i)
    val kmIn = place.kmIn.coerceIn(0.0, step?.lengthKm ?: 0.0)
    val boarded = t != null && tracker.boarded(m, t, now)

    // where you are: on the walking route or the ride's line where GPS puts you near it, else GPS as it is; without
    // GPS on the trip, where the timetable places you
    val position: LL? =
        when {
            step == null -> freshFix?.ll
            t != null &&
                gps &&
                step is FootStep &&
                step.routed &&
                !t.snap.guess &&
                t.snap.d <= max(12.0, min(freshFix!!.acc, 50.0)) -> Geo.pointAtKm(step.line, step.cum, kmIn)
            t != null && boarded && t.snap.d <= max(30.0, min(1.5 * freshFix!!.acc, 120.0)) ->
                Geo.pointAtKm(step.line, step.cum, kmIn)
            freshFix != null -> freshFix.ll
            else -> Geo.pointAtKm(step.line, step.cum, kmIn)
        }
    val moving = freshFix?.speed?.let { it >= 1f } == true && freshFix.bearing != null
    val bearing: Float? =
        when {
            moving -> freshFix.bearing
            step != null && (t == null || (!t.off && !t.snap.guess && !t.arrived)) ->
                Geo.bearingAlong(step.line, step.cum, kmIn)?.toFloat()
            else -> null
        }

    var onBoard = false
    var vehicle: LL? = null
    var nextStop: String? = null
    var nextStopAt: Long? = null
    var stopsToGo: Int? = null
    var legEnd: Long? = step?.t1
    var nextDep: Long? = null
    var guidance: WalkGuidance? = null
    when (step) {
        is RideStep -> {
            val continuing = m.journey.exitIndex(i) > i
            val acrossBoundary =
                continuing &&
                    step.t1?.let { now >= it } == true &&
                    m.steps.getOrNull(i + 1)?.t0?.let { now < it } == true
            onBoard =
                when {
                    step.leg.onboard && step.index == 0 && step.t1?.let { now < it } == true -> true
                    step.leg.stayOnBoard && !arrived && t?.off != true && t?.missed == null -> true
                    acrossBoundary && t == null -> true
                    t != null && gps -> boarded || (step.t0 != null && now >= step.t0!! && kmIn > 0.05)
                    else -> step.t0 != null && step.t1 != null && now >= step.t0!! && now < step.t1!!
                }
            vehicleKm(step, now)?.let { vehicle = Geo.pointAtKm(step.line, step.cum, it) }
            if (onBoard) {
                val ahead = m.stopsAhead(step, kmIn, gps, now)
                nextStop = ahead.next?.let(::stopName)
                nextStopAt = ahead.next?.let { it.arrMs() ?: it.depMs() }
                stopsToGo = ahead.remaining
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
            val leftM = max(0.0, (step.lengthKm - kmIn) * 1000)
            legEnd =
                when {
                    step.walk.directionsUnavailable -> null
                    step.etaMs != null -> step.etaMs
                    t != null && gps -> {
                        val sPerM =
                            if (step.walk.distanceM > 0) step.walk.durationS.toDouble() / step.walk.distanceM
                            else 1 / 1.3
                        now + (leftM * sPerM * 1000).roundToLong()
                    }
                    else -> step.t0?.let { it + step.walkMs }
                }
            if (!arrived && (t == null || !t.snap.guess)) {
                // The engine can name the nearest entrance instead of the pin the user chose.
                guidance = walkGuidance(step, kmIn, x.to.takeIf { step.index == m.steps.lastIndex })
                if (guidance != null && gps && freshFix != null && atHillStart(step, freshFix, now, kmIn)) {
                    guidance = guidance.copy(atHillStart = true)
                }
            }
        }
        null -> {}
    }

    val notices = HashSet<FollowNotice>()
    if (t?.off == true) notices += FollowNotice.OFF_ROUTE
    if (t?.missed != null) notices += FollowNotice.MISSED
    if (m.rides.any { it.index >= i && it.cancelled }) notices += FollowNotice.CANCELLED
    if (m.rides.any { it.index >= i && m.skipsEndpoint(it) }) notices += FollowNotice.STOP_SKIPPED
    if (m.steps.drop(i).any { s -> s is FootStep && s.nextRide != null && s.index > 0 && tooTight(m, s) })
        notices += FollowNotice.CHANGE_TOO_TIGHT
    if (x.otherVehicle && x.rideOffer == null) notices += FollowNotice.OTHER_VEHICLE
    if (arrived) notices.clear()

    val len = step?.lengthKm ?: 0.0
    return FollowState(
        journey = m.journey,
        legIndex = i,
        position = position?.coord(),
        bearing = bearing,
        from = x.from,
        to = x.to,
        gps = gps,
        accuracyM = freshFix?.acc?.toFloat(),
        legProgress =
            if (arrived) 1f
            else if (len > 0) (kmIn / len).toFloat().coerceIn(0f, 1f)
            else if (step?.t1?.let { now >= it } == true) 1f else 0f,
        tripProgress =
            if (arrived) 1f
            else if (m.total > 0) ((m.km0.getOrElse(i) { 0.0 } + kmIn) / m.total).toFloat().coerceIn(0f, 1f) else 0f,
        upcoming = !gps && !onBoard && !arrived && (m.first?.let { now < it - 60_000 } ?: false),
        arrived = arrived,
        offRoute = t?.off == true,
        rerouting = x.rerouting,
        missedLeg = t?.missed,
        onBoard = onBoard && !arrived,
        vehicle = vehicle?.coord(),
        nextStop = nextStop,
        nextStopAtMs = nextStopAt,
        stopsToGo = stopsToGo,
        getOffNext =
            onBoard &&
                !arrived &&
                t?.off != true &&
                t?.missed == null &&
                stopsToGo == 1 &&
                step is RideStep &&
                m.canAlight(step),
        legEndMs = legEnd,
        nextDepMs = nextDep,
        arrivalMs =
            m.end
                ?.takeUnless { (m.steps.lastOrNull() as? FootStep)?.walk?.directionsUnavailable == true }
                ?.let { shownArrivalMs(m, it) },
        walk = guidance,
        liveAtMs = x.liveAt,
        liveStale = x.offline || (x.liveAt != null && now - x.liveAt > 75_000),
        offline = x.offline,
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
