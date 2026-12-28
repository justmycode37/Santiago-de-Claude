package app.omniroute.santiago.live

import app.omniroute.santiago.journeys.arrival
import app.omniroute.santiago.journeys.departure
import app.omniroute.santiago.journeys.parts
import app.omniroute.santiago.journeys.sameAs
import app.omniroute.santiago.journeys.transfers
import app.omniroute.santiago.tracking.LiveTrip
import app.omniroute.santiago.tracking.applyTrips
import app.omniroute.santiago.tracking.key
import app.omniroute.santiago.tracking.tripKey
import app.omniroute.santiago.transfers.directionsUnavailable
import java.io.IOException
import kante.v1.AlertKind
import kante.v1.Journey
import kante.v1.PlanOptions
import kante.v1.PlanResponse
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

/** One request per distinct trip, even where alternative journeys share a train.
 * A deep page of results must not multiply polling without bound. */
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

internal data class LiveResult(
    val plan: PlanResponse?,
    val selected: Journey,
    val failed: Set<String>,
    val count: Int,
)

/** One reader per open plan. A brief return from a trip sheet reuses a recent
 * answer, but never masks errors with stale forecast data. */
internal class PlanLive(
    private val get: suspend (TripRequest) -> Trip,
    private val refine: suspend (Journey, PlanOptions) -> Journey,
) {
    private val recent = mutableMapOf<String, LiveTrip>()

    suspend fun update(
        plan: PlanResponse?,
        active: Journey,
        options: PlanOptions,
        nowMs: Long,
        alternatives: Boolean,
        force: Boolean = false,
    ): LiveResult = withContext(Dispatchers.Default) {
        val requests = tripsToRefresh(active, if (alternatives) plan?.journeysList.orEmpty() else emptyList(), nowMs / 1000)
        if (requests.isEmpty()) return@withContext LiveResult(plan, active, emptySet(), 0)
        recent.entries.removeAll { nowMs - it.value.at !in 0L..100_000L }
        val known = recent.toMap()
        val permits = Semaphore(4)
        val updates = coroutineScope {
            requests.map { (key, req) ->
                async {
                    val saved = known[key]
                    if (!force && saved != null && nowMs - saved.at < 23_000L) return@async key to saved
                    permits.withPermit {
                        try {
                            val trip = get(req)
                            if (tripKey(trip.tripId, trip.serviceDate) == key && (trip.callsCount > 0 || trip.cancelled))
                                key to LiveTrip(trip, nowMs) else null
                        } catch (_: IOException) { null }
                    }
                }
            }.awaitAll().filterNotNull().toMap()
        }
        recent.putAll(updates)
        val failed = requests.keys - updates.keys
        suspend fun fresh(journey: Journey): Journey {
            val rides = applyTrips(journey, updates)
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

/** The walk to the first ride moves with its departure, by as much as it moved since [old]: one sets out later for a late
 * train (never for a cancelled one). Time changes and the last walk from the new arrival. The station router then rechecks the geometry
 * against the updated platforms, including a possible inserted transfer. */
internal fun Journey.retimeWalks(old: Journey, options: PlanOptions, refreshed: Set<String>): Journey {
    val out = toBuilder()
    var begin = dep
    var end = arr
    for ((i, leg) in legsList.withIndex()) {
        if (!leg.hasWalk()) continue
        val walk = leg.walk
        val before = legsList.getOrNull(i - 1)?.takeIf { it.hasRide() }?.ride?.to?.arrival
        val after = legsList.getOrNull(i + 1)?.takeIf { it.hasRide() }?.ride?.from?.departure
        if (before == null && after == null) continue
        val moved = if (before != null || after == null) 0 else {
            val by = after - (old.legsList.getOrNull(i + 1)?.takeIf { it.hasRide() }?.ride?.from?.departure ?: after)
            if (getLegs(i + 1).ride.cancelled) minOf(0, by) else by
        }
        val start = before ?: (walk.dep + moved)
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
        val obsolete = when (alert.kind) {
            AlertKind.ALERT_KIND_MISSED_CONNECTION -> changes.isNotEmpty() && changes.none { it.missed }
            AlertKind.ALERT_KIND_TIGHT_CHANGE -> changes.isNotEmpty() && changes.none {
                it.spare < maxOf(120, options.transferMarginS) || (it.officialSeconds ?: 0) > it.gap
            }
            AlertKind.ALERT_KIND_CANCELLED -> if (ride == null) allRidesUpdated && legsList.none { it.hasRide() && it.ride.cancelled }
                else ride.key in refreshed && !ride.cancelled
            // The row and ride now state these directly. Don't retain text that
            // mentions a previous delay or the platform before the change.
            AlertKind.ALERT_KIND_DELAY, AlertKind.ALERT_KIND_PLATFORM_CHANGE -> ride != null && ride.key in refreshed
            else -> false
        }
        if (!obsolete) out.addAlerts(alert)
    }
    return out.build()
}
