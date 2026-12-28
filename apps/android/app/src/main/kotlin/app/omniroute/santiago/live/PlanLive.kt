package app.omniroute.santiago.live

import app.omniroute.santiago.journeys.arrival
import app.omniroute.santiago.journeys.asHeld
import app.omniroute.santiago.journeys.departure
import app.omniroute.santiago.journeys.parts
import app.omniroute.santiago.journeys.rideKey
import app.omniroute.santiago.journeys.sameAs
import app.omniroute.santiago.journeys.saying
import app.omniroute.santiago.journeys.transfers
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
import kante.v1.Trip
import kante.v1.TripRequest
import kante.v1.WalkKind
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext

/**
 * One request per distinct trip, even where alternative journeys share a train. A deep page of results must not
 * multiply polling without bound.
 */
internal fun tripsToRefresh(active: Journey, other: List<Journey>, now: Long): Map<String, TripRequest> {
    val requested = linkedMapOf<String, TripRequest>()
    for (journey in sequenceOf(active) + other.asSequence().filterNot { it.sameAs(active) }) {
        if (now < journey.dep.toLong() - 1800 || now > journey.arr.toLong() + 1800) continue
        for (leg in journey.legsList) {
            if (!leg.hasRide()) continue
            val ride = leg.ride
            if (ride.tripId.isBlank() || ride.serviceDate.isBlank() || ride.key in requested) continue
            if ((ride.to.arrival ?: ride.to.departure ?: journey.arr) < now - 120) continue
            requested[ride.key] = TripRequest.newBuilder().setId(ride.tripId).setDate(ride.serviceDate).build()
            if (requested.size >= 16) return requested
        }
    }
    return requested
}

/** A request may be of so many legs, and as many trips as [tripsToRefresh] asks for one by one. */
private const val MAX_LEGS = 100

internal data class LiveResult(
    val plan: PlanResponse?,
    val selected: Journey,
    val failed: Set<String>,
    val count: Int,
)

/**
 * What the engine answered of open journeys: their trips, what each says now ([Journey.rideKey]) and, in seconds, when
 * each trip was heard of last.
 */
internal class Refreshed(val trips: Map<String, LiveTrip>, val said: Map<String, JourneySaid>)

/**
 * Asks the engine for [journeys] as they are now, all at once. Null: they came without what it is asked with. [seen] is
 * brought up to date: a ride one is there with already, and the engine has nothing more of, is over (if it has live
 * data at all).
 */
internal suspend fun askRefresh(
    journeys: List<Journey>,
    seen: MutableMap<String, Long>,
    nowMs: Long,
    ask: suspend (List<HeldJourney>) -> RefreshResponse,
): Refreshed? {
    val held = journeys.map { it.asHeld(seen) ?: return null }
    val answer = ask(held)
    val trips = answer.tripsList.associate { tripKey(it.tripId, it.serviceDate) to LiveTrip(it, nowMs) }
    val now = nowMs / 1000
    for (leg in journeys.flatMap { it.legsList }) {
        if (!leg.hasRide()) continue
        val arrival = leg.ride.to.arrival ?: continue
        if (leg.ride.key in trips || answer.realtime && arrival < now) seen[leg.ride.key] = now
    }
    val said =
        journeys.indices.mapNotNull { i ->
            answer.saidList.getOrNull(i)?.takeIf { it.leave != 0 }?.let { journeys[i].rideKey() to it }
        }
    return Refreshed(trips, said.toMap())
}

/**
 * One reader per open plan. A brief return from a trip sheet reuses a recent answer, but never masks errors with stale
 * forecast data.
 */
internal class PlanLive(
    private val get: suspend (TripRequest) -> Trip,
    /** One question for all of them; null: the engine does not know it, and is asked for each trip. */
    private val ask: () -> (suspend (List<HeldJourney>) -> RefreshResponse)? = { null },
    private val refine: suspend (Journey, PlanOptions) -> Journey,
) {
    private val recent = mutableMapOf<String, LiveTrip>()
    private val seen = mutableMapOf<String, Long>()
    private var last: Pair<Refreshed, Long>? = null

    /** By one question. Null: not to be had so. */
    private suspend fun refreshed(
        journeys: List<Journey>,
        requested: Set<String>,
        nowMs: Long,
        force: Boolean,
    ): Refreshed? {
        val ask = ask() ?: return null
        var legs = 0
        val open =
            journeys
                .filter { j ->
                    val keys = j.legsList.filter { it.hasRide() }.map { it.ride.key }
                    keys.any { it in requested } && keys.all { it in requested || it in seen }
                }
                .takeWhile { j ->
                    legs += j.legsCount
                    legs <= MAX_LEGS
                }
        if (open.isEmpty()) return null
        last?.let { (answer, at) ->
            if (!force && nowMs - at in 0L until 23_000L && open.all { it.rideKey() in answer.said }) return answer
        }
        return try {
            askRefresh(open, seen, nowMs, ask)?.also { last = it to nowMs }
        } catch (_: IOException) {
            Refreshed(emptyMap(), emptyMap())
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
            val requests =
                tripsToRefresh(active, if (alternatives) plan?.journeysList.orEmpty() else emptyList(), nowMs / 1000)
            if (requests.isEmpty()) return@withContext LiveResult(plan, active, emptySet(), 0)
            val others = if (alternatives) plan?.journeysList.orEmpty().filterNot { it.sameAs(active) } else emptyList()
            val answer = refreshed(listOf(active) + others, requests.keys, nowMs, force)
            recent.entries.removeAll { nowMs - it.value.at !in 0L..100_000L }
            val known = recent.toMap()
            val permits = Semaphore(4)
            val updates =
                answer?.trips
                    ?: coroutineScope {
                        requests
                            .map { (key, req) ->
                                async {
                                    val saved = known[key]
                                    if (!force && saved != null && nowMs - saved.at < 23_000L) return@async key to saved
                                    permits.withPermit {
                                        try {
                                            val trip = get(req)
                                            if (
                                                tripKey(trip.tripId, trip.serviceDate) == key &&
                                                    (trip.callsCount > 0 || trip.cancelled)
                                            )
                                                key to LiveTrip(trip, nowMs)
                                            else null
                                        } catch (_: IOException) {
                                            null
                                        }
                                    }
                                }
                            }
                            .awaitAll()
                            .filterNotNull()
                            .toMap()
                    }
            recent.putAll(updates)
            val over = if (answer == null) emptySet() else seen.filterValues { it == nowMs / 1000 }.keys
            val failed = requests.keys - updates.keys - over
            suspend fun fresh(journey: Journey): Journey {
                val said = answer?.said?.get(journey.rideKey())
                val rides = applyTrips(journey, updates).let { if (said != null) it.saying(said) else it }
                if (rides === journey) return journey
                return refine(rides.retimeWalks(journey, options, updates.keys), options)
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
            LiveResult(changed?.build() ?: plan, selected, failed, requests.size)
        }
}

/**
 * The walk to the first ride moves with its departure, by as much as that moved since the trip was offered ([old]:
 * before these live times): one sets out later for a late train, never for a cancelled one. By the engine's word where
 * there is one, else worked out here.
 */
internal fun Journey.withFirstWalkMoved(old: Journey): Journey {
    val walk = legsList.firstOrNull()?.takeIf { it.hasWalk() }?.walk ?: return this
    if (walk.kind == WalkKind.WALK_KIND_TO_VIA || walk.dep <= 0) return this
    if (said.hasBeThere()) return withFirstWalkAt(said.beThere)
    fun Journey.next() = legsList.getOrNull(1)?.takeIf { it.hasRide() }?.ride
    val ride = next() ?: return this
    val departure = ride.from.departure ?: return this
    val end = walk.dep + walk.durationS
    val offered = if (walk.hasOfferedArr()) walk.offeredArr else end
    val lead = if (walk.hasOfferedLeadS()) walk.offeredLeadS else (old.next()?.from?.departure ?: departure) - end
    val by = departure - lead - offered
    val arrival = offered + if (ride.cancelled) minOf(0, by) else by
    // (what was offered is kept as soon as the ride moved, also while the walk stays: a cancelled train can run again)
    if (by == 0 && arrival == end || arrival <= walk.durationS) return this
    val kept = walk.toBuilder().setOfferedArr(offered).setOfferedLeadS(lead)
    return toBuilder().setLegs(0, getLegs(0).toBuilder().setWalk(kept)).build().withFirstWalkAt(arrival)
}

/** The first walk, as long as it is measured here, gets to its stop at [arrival]. */
private fun Journey.withFirstWalkAt(arrival: Int): Journey {
    val walk = getLegs(0).walk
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
internal fun Journey.retimeWalks(old: Journey, options: PlanOptions, refreshed: Set<String>): Journey =
    withFirstWalkMoved(old).retimeChanges(options, refreshed)

private fun Journey.retimeChanges(options: PlanOptions, refreshed: Set<String>): Journey {
    val out = toBuilder()
    var begin = dep
    var end = arr
    for ((i, leg) in legsList.withIndex()) {
        if (!leg.hasWalk()) continue
        val walk = leg.walk
        val before = legsList.getOrNull(i - 1)?.takeIf { it.hasRide() }?.ride?.to?.arrival
        val after = legsList.getOrNull(i + 1)?.takeIf { it.hasRide() }?.ride?.from?.departure
        if (before == null && after == null) continue
        val start = before ?: walk.dep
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
    val changes = transfers(out.build().parts())
    val allRidesUpdated = legsList.filter { it.hasRide() }.all { it.ride.key in refreshed }
    out.clearAlerts()
    for (alert in alertsList) {
        val ride = if (alert.hasLeg()) legsList.getOrNull(alert.leg)?.takeIf { it.hasRide() }?.ride else null
        val obsolete =
            when (alert.kind) {
                AlertKind.ALERT_KIND_MISSED_CONNECTION -> changes.isNotEmpty() && changes.none { it.missed }
                AlertKind.ALERT_KIND_TIGHT_CHANGE ->
                    changes.isNotEmpty() &&
                        changes.none {
                            it.spare < maxOf(120, options.transferMarginS) || (it.officialSeconds ?: 0) > it.gap
                        }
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
