package app.omniroute.santiago.tracking

import app.omniroute.santiago.journeys.endsWithSteps
import app.omniroute.santiago.kante.FollowWire
import app.omniroute.santiago.kante.LiveWire
import app.omniroute.santiago.kante.StartupPolicy
import app.omniroute.santiago.live.livePoll
import app.omniroute.santiago.transfers.directionsUnavailable

/** What a session knows beside the model and the tracker. */
internal data class Extras(
    val from: String = "",
    val to: String = "",
    val startedAt: Long = 0,
    val rerouting: Boolean = false,
    val liveAt: Long? = null,
    val offline: Boolean = false,
    /**
     * A confirmed other vehicle with a journey from on board it (shown instead of the plain "other vehicle" notice).
     */
    val rideOffer: RideOffer? = null,
)

/** A fix older than this no longer says where you are (ms). */
internal const val FIX_STALE_MS = StartupPolicy.trackingFreshMs.toLong()

/** The state shown, from the model, what the rules say of it and the newest fix. Pure. */
internal fun describe(m: TripModel, view: FollowWire.Show?, fix: Fix?, now: Long, x: Extras): FollowState {
    if (view == null) return FollowState(m.journey, 0, null, null, from = x.from, to = x.to)
    val freshFix = fix?.takeIf { view.usable }
    val t = view.track
    val gps = view.gps
    val arrived = view.arrived || view.ended
    val i = view.i
    val step = m.steps[i]
    val kmIn = view.kmIn
    // (nobody knows how far along a guessed stretch they are)
    val isGuess = t?.walkedKmIn != null
    val position = view.position?.ll()
    val moving = freshFix?.speed?.let { it >= 1f } == true && freshFix.bearing != null
    val bearing: Float? =
        when {
            moving -> freshFix.bearing
            (t == null || (!t.off && !isGuess && !t.arrived)) -> Geo.bearingAlong(step.line, step.cum, kmIn)?.toFloat()
            else -> null
        }

    val onBoard = view.aboard
    var vehicle: LL? = null
    var nextStop: String? = null
    var nextStopAt: Long? = null
    var stopsToGo: Int? = null
    val legEnd = view.legEnd?.toLong()
    var nextDep: Long? = null
    var guidance: WalkGuidance? = null
    when (step) {
        is RideStep -> {
            vehicleKm(step, now)?.let { vehicle = Geo.pointAtKm(step.line, step.cum, it) }
            if (onBoard) {
                val next = view.ahead.firstOrNull()?.let { (m.steps[it.step] as RideStep).stops[it.call] }
                nextStop = next?.let(::stopName)
                nextStopAt = next?.let { it.arrMs() ?: it.depMs() }
                stopsToGo = view.ahead.size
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
            if (!arrived && (!isGuess)) {
                // The engine can name the nearest entrance instead of the pin the user chose.
                guidance = walkGuidance(step, kmIn, x.to.takeIf { step.index == m.steps.lastIndex })
                if (guidance != null && gps && freshFix != null && atHillStart(step, freshFix, now, kmIn)) {
                    guidance = guidance.copy(atHillStart = true)
                }
            }
        }
    }

    val notices = view.notices.mapTo(HashSet(), FollowNotice::valueOf)
    if (!arrived && view.other && x.rideOffer == null) notices += FollowNotice.OTHER_VEHICLE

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
        accuracyM = view.fix?.takeIf { view.usable }?.acc?.toFloat(),
        legProgress = view.fraction.toFloat(),
        tripProgress = view.share.toFloat(),
        upcoming = view.upcoming,
        arrived = arrived,
        offRoute = view.off,
        rerouting = x.rerouting,
        missedLeg = view.missed,
        onBoard = onBoard,
        vehicle = vehicle?.coord(),
        nextStop = nextStop,
        nextStopAtMs = nextStopAt,
        stopsToGo = stopsToGo,
        getOffNext = view.getOffNext,
        getOffNow = onBoard && view.getOff == i,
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
        riding = view.riding.toSet(),
    )
}

/** To the nearest minute where one walks at the end, as the trip itself says it ([shownArr]). */
private fun shownArrivalMs(m: TripModel, end: Long): Long {
    val last = m.steps.lastOrNull() as? FootStep
    if (m.steps.size < 2 || last == null) return end
    if (last.etaMs == null && m.journey.endsWithSteps) return last.t0 ?: end
    return (end + 30_000) / 60_000 * 60_000
}

internal fun stopName(c: kante.v1.StopCall): String = c.quay.stationName
