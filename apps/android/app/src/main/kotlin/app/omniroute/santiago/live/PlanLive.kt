package app.omniroute.santiago.live

import app.omniroute.santiago.journeys.arrival
import app.omniroute.santiago.journeys.asHeld
import app.omniroute.santiago.journeys.departure
import app.omniroute.santiago.journeys.rideKey
import app.omniroute.santiago.journeys.sameAs
import app.omniroute.santiago.journeys.saying
import app.omniroute.santiago.map.hasLiveForecast
import app.omniroute.santiago.tracking.LiveTrip
import app.omniroute.santiago.tracking.applyTrips
import app.omniroute.santiago.tracking.key
import app.omniroute.santiago.tracking.tripKey
import app.omniroute.santiago.transfers.directionsUnavailable
import java.io.IOException
import kante.v1.AlertKind
import kante.v1.HeldJourney
import kante.v1.Journey
import kante.v1.JourneySaid
import kante.v1.PlanOptions
import kante.v1.PlanResponse
import kante.v1.RefreshResponse
import kante.v1.RideLeg
import kante.v1.WalkKind
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** A request may be of so many legs. */
private const val MAX_LEGS = 100

/** It was there already when it was heard of last ([seen], as the engine has it): nothing new is expected of it. */
internal fun RideLeg.isOver(seen: Map<String, Long>): Boolean {
    val at = seen[key] ?: return false
    return (to.arrival ?: return false) + 120 <= at
}

/**
 * On, or in half an hour, with a ride that is not over: the others say what they said. By the times known last, which
 * may be old ones: a train can have become late since.
 */
internal fun Journey.isOpen(now: Long, seen: Map<String, Long>): Boolean =
    now in dep.toLong() - 1800..arr.toLong() + 1800 && legsList.any { it.hasRide() && !it.ride.isOver(seen) }

/** [answered]: with live data. Null: nothing was to be asked. */
internal data class LiveResult(val plan: PlanResponse?, val selected: Journey, val answered: Boolean?)

/**
 * What the engine answered of open journeys: their trips, what each says now ([Journey.rideKey]) and whether with live
 * data.
 */
internal class Refreshed(
    val trips: Map<String, LiveTrip>,
    val said: Map<String, JourneySaid>,
    val realtime: Boolean,
) {
    /** A live feed can omit an unfinished ride whose last forecast still stands. */
    fun freshFor(journey: Journey, nowMs: Long): Boolean =
        realtime &&
            journey.legsList.none { leg ->
                leg.hasRide() &&
                    leg.ride.key !in trips &&
                    (leg.ride.to.arrival?.toLong() ?: Long.MAX_VALUE) >= nowMs / 1000 &&
                    (leg.ride.cancelled || leg.ride.hasLiveForecast())
            }

    /** Only changed trips come back. Keep the previous calls for every other ride. */
    fun updated(journey: Journey, options: PlanOptions): Journey? {
        val words = said[journey.rideKey()] ?: return null
        val rides = applyTrips(journey, trips).saying(words)
        return if (rides === journey) journey else rides.retimeWalks(options, trips.keys)
    }
}

/**
 * Asks the engine for [journeys] as they are now, with as few questions as may be. [seen] is brought up to date: a ride
 * one is there with already, and the engine has nothing more of, is over (if it has live data at all).
 */
internal suspend fun askRefresh(
    journeys: List<Journey>,
    seen: MutableMap<String, Long>,
    nowMs: Long,
    ask: suspend (List<HeldJourney>) -> RefreshResponse,
): Refreshed {
    val questions = mutableListOf<MutableList<Journey>>()
    var legs = 0
    for (journey in journeys) {
        legs += journey.legsCount
        if (questions.isEmpty() || legs > MAX_LEGS) {
            questions += mutableListOf<Journey>()
            legs = journey.legsCount
        }
        questions.last() += journey
    }
    val answers = buildList {
        for (some in questions) try {
            add(ask(some.map { it.asHeld(seen) }))
        } catch (e: IOException) {
            // (what was answered already counts: the first question has the trip that is chosen)
            if (isEmpty()) throw e else break
        }
    }
    val realtime = answers.all { it.realtime }
    val trips = answers.flatMap { it.tripsList }.associate { tripKey(it.tripId, it.serviceDate) to LiveTrip(it, nowMs) }
    val now = nowMs / 1000
    // (what got no answer is asked for as before the next time)
    for (leg in questions.take(answers.size).flatten().flatMap { it.legsList }) {
        if (!leg.hasRide()) continue
        val arrival = leg.ride.to.arrival ?: continue
        // (without live data an arrival by the timetable says nothing of when it is over)
        if (realtime && (leg.ride.key in trips || arrival < now)) seen[leg.ride.key] = now
    }
    val said =
        questions.zip(answers).flatMap { (some, answer) ->
            some.zip(answer.saidList).filter { it.second.leave != 0 }.map { (journey, it) -> journey.rideKey() to it }
        }
    return Refreshed(trips, said.toMap(), realtime)
}

/**
 * One reader per open plan. A brief return from a trip sheet reuses a recent answer, but never masks errors with stale
 * forecast data.
 */
internal class PlanLive(
    private val ask: suspend (List<HeldJourney>) -> RefreshResponse,
    private val refine: suspend (Journey, PlanOptions) -> Journey,
) {
    private val seen = mutableMapOf<String, Long>()
    private var last: Pair<Refreshed, Long>? = null

    /** Null: no answer. */
    private suspend fun refreshed(journeys: List<Journey>, nowMs: Long, force: Boolean): Refreshed? {
        last?.let { (answer, at) ->
            if (
                !force &&
                    nowMs - at in 0L until 23_000L &&
                    journeys.all { it.rideKey() in answer.said && answer.freshFor(it, nowMs) }
            )
                return answer
        }
        last = null
        return try {
            askRefresh(journeys, seen, nowMs, ask).also { if (it.realtime) last = it to nowMs }
        } catch (_: IOException) {
            null
        }
    }

    suspend fun update(
        plan: PlanResponse?,
        active: Journey,
        options: PlanOptions,
        nowMs: Long,
        alternatives: Boolean,
        force: Boolean = false,
    ): LiveResult =
        withContext(Dispatchers.Default) {
            val others = if (alternatives) plan?.journeysList.orEmpty().filterNot { it.sameAs(active) } else emptyList()
            val open = (listOf(active) + others).filter { it.isOpen(nowMs / 1000, seen) }
            if (open.isEmpty()) return@withContext LiveResult(plan, active, null)
            val answer = refreshed(open, nowMs, force) ?: return@withContext LiveResult(plan, active, false)
            suspend fun fresh(journey: Journey): Journey {
                val updated = answer.updated(journey, options) ?: return journey
                return if (updated === journey) journey else refine(updated, options)
            }
            val selected = fresh(active)
            var changed: PlanResponse.Builder? = null
            if (plan != null) {
                for ((i, j) in plan.journeysList.withIndex()) {
                    val result = if (active.sameAs(j)) selected else fresh(j)
                    if (result !== j && result != j) {
                        if (changed == null) changed = plan.toBuilder()
                        changed.setJourneys(i, result)
                    }
                }
            }
            LiveResult(changed?.build() ?: plan, selected, open.all { answer.freshFor(it, nowMs) })
        }
}

/**
 * The walk to the first ride, as long as it is measured here, gets there when the engine says: later for a late train,
 * never for a cancelled one.
 */
internal fun Journey.withFirstWalkMoved(): Journey {
    val walk = legsList.firstOrNull()?.takeIf { it.hasWalk() }?.walk ?: return this
    if (walk.kind == WalkKind.WALK_KIND_TO_VIA || walk.dep <= 0 || said.leave == 0) return this
    // (of some steps along the platform it says no more than when to set out)
    val steps = if (hasHeld()) held.getLegs(0).walk.durationS else walk.durationS
    val arrival = if (said.hasBeThere()) said.beThere else said.leave + steps
    val moved = walk.toBuilder().setDep(arrival - walk.durationS).setArr(arrival)
    val departure = legsList.getOrNull(1)?.takeIf { it.hasRide() }?.ride?.from?.departure
    if (walk.hasSlackS() && departure != null) moved.slackS = departure - arrival
    val next = moved.build()
    return if (next == walk) this
    else
        toBuilder()
            .setLegs(0, getLegs(0).toBuilder().setWalk(next))
            .setDep(next.dep)
            .setDurationS(maxOf(0, arr - next.dep))
            .build()
}

/**
 * The first walk moves with its ride. Time changes and the last walk from the new arrival. The station router then
 * rechecks the geometry against the updated platforms, including a possible inserted transfer.
 */
internal fun Journey.retimeWalks(options: PlanOptions, refreshed: Set<String>): Journey =
    withFirstWalkMoved().retimeChanges(options, refreshed)

private fun Journey.retimeChanges(options: PlanOptions, refreshed: Set<String>): Journey {
    val out = toBuilder()
    var begin = dep
    var end = arr
    for ((i, leg) in legsList.withIndex()) {
        if (!leg.hasWalk()) continue
        val walk = leg.walk
        val before = legsList.getOrNull(i - 1)?.takeIf { it.hasRide() }?.ride?.to?.arrival
        val after = legsList.getOrNull(i + 1)?.takeIf { it.hasRide() }?.ride?.from?.departure
        val free = if (i == legsCount - 1 && said.hasFreeAt()) said.freeAt else null
        if (before == null && after == null && free == null) continue
        // (the walk at the end begins when the engine says: after a stay on the way)
        val start = free ?: before ?: walk.dep
        val finish = start + walk.durationS
        if (start <= 0 || finish < start) continue
        val timed = walk.toBuilder().setDep(start).setArr(finish)
        if (after != null && !walk.directionsUnavailable) {
            val margin = if (walk.kind == WalkKind.WALK_KIND_TRANSFER) options.transferMarginS else 0
            timed.slackS = after - finish - margin
        }
        out.setLegs(i, leg.toBuilder().setWalk(timed))
        if (i == 0) begin = start
        if (i == legsCount - 1) end = finish
    }
    if (end >= begin) out.setDep(begin).setArr(end).setDurationS(end - begin)
    val allRidesUpdated = legsList.filter { it.hasRide() }.all { it.ride.key in refreshed }
    out.clearAlerts()
    for (alert in alertsList) {
        val ride = if (alert.hasLeg()) legsList.getOrNull(alert.leg)?.takeIf { it.hasRide() }?.ride else null
        val obsolete =
            when (alert.kind) {
                // The change itself states these.
                AlertKind.ALERT_KIND_MISSED_CONNECTION,
                AlertKind.ALERT_KIND_TIGHT_CHANGE -> true
                AlertKind.ALERT_KIND_CANCELLED ->
                    if (ride == null) allRidesUpdated && legsList.none { it.hasRide() && it.ride.cancelled }
                    else ride.key in refreshed && !ride.cancelled
                // The row and ride now state these directly. Don't retain text that
                // mentions a previous delay or the platform before the change.
                AlertKind.ALERT_KIND_DELAY,
                AlertKind.ALERT_KIND_PLATFORM_CHANGE -> ride != null && ride.key in refreshed
                else -> false
            }
        if (!obsolete) out.addAlerts(alert)
    }
    return out.build()
}
