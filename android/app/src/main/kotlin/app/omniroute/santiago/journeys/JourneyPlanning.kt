package app.omniroute.santiago.journeys

import android.content.Context
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.transfers.stationTransfers
import kante.v1.Journey
import kante.v1.PlanRequest
import kante.v1.PlanResponse
import kante.v1.WalkKind
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.withContext

/** When less outside is on, also ask for rides nearer the door with a little more time to change.
 * Page cursors belong to the original request. Failure of the extra call never hides its answer.
 * A shared connection can still be opened even if another journey beats it on all counts. */
suspend fun KanteClient.planJourneys(
    request: PlanRequest, lessOutside: Boolean = false, keep: ((Journey) -> Boolean)? = null,
    context: Context? = null,
): PlanResponse =
    withContext(Dispatchers.Default) {
        val extra = if (lessOutside && request.page.isEmpty() && !request.hasOnboard()) {
            async {
                try {
                    plan(closerRequest(request))
                } catch (e: CancellationException) {
                    throw e
                } catch (_: Exception) {
                    null
                }
            }
        } else null
        val raw = plan(request)
        // Apply station times before pruning. Otherwise an impossible short
        // transfer could displace an alternative that can actually be made.
        val stations = context?.let { stationTransfers(it, this@planJourneys) }
        suspend fun timed(plan: PlanResponse) = stations?.refine(plan, request.options) ?: plan
        val answer = timed(raw)
        val closer = extra?.await()?.let { timed(it) }
        if (lessOutside) JourneyData.await()
        preparePlan(answer, request, lessOutside, closer, keep)
    }

internal fun closerRequest(request: PlanRequest): PlanRequest {
    val options = request.options
    val maxWalk = if (options.hasMaxWalkMin()) minOf(options.maxWalkMin, 8f) else 8f
    return request.toBuilder().setOptions(options.toBuilder()
        .setMaxWalkMin(maxWalk).setTransferMarginS(options.transferMarginS + 120)).build()
}

/** A live update may change a journey id. Identify the same rides by service day and the calls used. */
internal fun Journey.rideKey(): String = legsList.asSequence().filter { it.hasRide() }.joinToString(" ") {
    val r = it.ride
    r.tripId + "|" + r.serviceDate + "|" + r.from.seq + "|" + r.to.seq
}

internal fun Journey.sameAs(other: Journey?): Boolean {
    if (other == null) return false
    if (this === other || id.isNotEmpty() && other.id == id) return true
    val key = rideKey()
    return if (key.isNotEmpty()) key == other.rideKey() else this == other
}

// A bad realtime observation can put an arrival before departure. A transfer walk that finishes
// too late for the next vehicle is different: Kante can report a missed connection explicitly.
internal fun Journey.runsForward(): Boolean {
    if (arr < dep || legsCount == 0) return false
    var previous = 0
    fun accept(time: Int): Boolean {
        if (time < previous) return false
        previous = time
        return true
    }
    for (leg in legsList) {
        if (leg.hasWalk()) {
            val w = leg.walk
            if (w.dep < previous || w.arr < w.dep) return false
            if (w.kind != WalkKind.WALK_KIND_TRANSFER) previous = w.arr
        } else if (leg.hasRide()) {
            val r = leg.ride
            if (!r.onboard && r.from.hasDep() && !accept(r.from.dep)) return false
            for (call in r.intermediateList) {
                if (call.skipped) continue
                if (call.hasArr() && !accept(call.arr)) return false
                if (call.hasDep() && !accept(call.dep)) return false
            }
            if (r.to.hasArr() && !accept(r.to.arr)) return false
        } else return false
    }
    return true
}

private fun Iterable<Journey>.usable(): List<Journey> {
    val forward = filter { it.runsForward() }
    return if (forward.any { !it.cancelled && !it.missed }) forward.filter { it.cancelled || !it.missed }
        else forward
}

private fun PlanResponse.directWalk(): Journey? = walkOnly.takeIf {
    hasWalkOnly() && it.legsCount == 1 && it.getLegs(0).hasWalk() && it.runsForward()
}

private fun Journey.endingAt(time: Int): Journey {
    val start = time - durationS
    val leg = getLegs(0)
    return toBuilder().setDep(start).setArr(time).setLegs(0, leg.toBuilder()
        .setWalk(leg.walk.toBuilder().setDep(start).setArr(time))).build()
}

private fun prefer(
    rides: List<Journey>,
    walk: Journey?,
    arriveBy: Boolean,
    maxWalkMin: Float,
    outside: Map<Journey, Exposure>?,
): Journey? {
    val running = rides.filterNot { it.cancelled }
    if (running.none { !it.missed } && walk != null) return walk
    val best = running.ifEmpty { rides }.minByOrNull {
        (if (arriveBy) -it.dep.toLong() else it.arr.toLong()) + it.transfers * 180L
    } ?: return walk

    if (walk != null && (walk.durationS <= maxWalkMin * 60 || best.longWalk) &&
        (if (arriveBy) walk.dep >= best.dep else walk.arr <= best.arr)) return walk
    if (outside == null) return best
    // No more than ten minutes later (or ten minutes earlier when planning by arrival time).
    // One minute in the open is worth two minutes of travel. Tight changes carry a risk cost.
    return running.filter {
        !it.missed && (if (arriveBy) it.dep >= best.dep - 600 else it.arr <= best.arr + 600)
    }.minByOrNull {
        val cold = outside.getValue(it)
        val time = if (arriveBy) -it.dep else it.arr + maxOf(0, best.dep - it.dep)
        time + cold.riskSeconds + 2 * (cold.cost + cold.riskCost)
    } ?: best
}

fun preferredJourney(
    plan: PlanResponse,
    arriveBy: Boolean = false,
    lessOutside: Boolean = false,
    maxWalkMin: Float = 20f,
): Journey? {
    val rides = plan.journeysList.usable()
    return prefer(rides, plan.directWalk(), arriveBy, maxWalkMin,
        if (lessOutside) outsideOf(rides) else null)
}

/** Minutes outside for ranking, or null while the shelter table is not read: ranking every stop as
 * open would put the wrong journey first and keep it there. The answer is then ranked as without less outside. */
internal fun outsideOf(
    rides: List<Journey>, shelters: Map<String, Shelter>? = JourneyData.knownShelters,
): Map<Journey, Exposure>? = shelters?.let { known -> rides.associateWith { exposure(it, known) } }

// A cancelled train should remain visible with its cancellation. An option beyond the maximum
// walking time must not displace an option that respected it.
private fun prune(
    rides: List<Journey>, preferred: Journey?, outside: Map<Journey, Exposure>?,
    keep: ((Journey) -> Boolean)? = null,
): List<Journey> {
    val cancelled = rides.filterTo(hashSetOf()) { it.cancelled }
    val long = rides.filterTo(hashSetOf()) { it.longWalk }
    return rides.filter { a ->
        a in cancelled || a.sameAs(preferred) || keep?.invoke(a) == true || rides.none { b ->
            b !== a && b !in cancelled && (!b.missed || a.missed) && (b !in long || a in long) &&
                b.dep >= a.dep && b.arr <= a.arr && b.transfers <= a.transfers &&
                (b.dep > a.dep || b.arr < a.arr || b.transfers < a.transfers) &&
                (outside == null || outside.getValue(b).cost <= outside.getValue(a).cost + 30)
        }
    }.sortedBy { it.dep }
}

internal fun preparePlan(
    answer: PlanResponse, request: PlanRequest, lessOutside: Boolean, extra: PlanResponse? = null,
    keep: ((Journey) -> Boolean)? = null,
): PlanResponse {
    val offers = answer.journeysList + extra?.journeysList.orEmpty()
    val rides = offers.usable().distinctBy { it.rideKey().ifEmpty { it.id } }
    val walk = answer.directWalk()?.let {
        if (request.arriveBy && request.hasTime()) it.endingAt(request.time) else it
    }
    val outside = if (lessOutside) outsideOf(rides) else null
    val maxWalk = if (request.options.hasMaxWalkMin()) request.options.maxWalkMin else 20f
    val preferred = prefer(rides, walk, request.arriveBy, maxWalk, outside)
    val result = answer.toBuilder().clearJourneys().addAllJourneys(prune(rides, preferred, outside, keep))
    if (walk != null) result.setWalkOnly(walk) else result.clearWalkOnly()
    return result.build()
}

/** Preserve the other direction's cursor, the direct walk and the option already on the map.
 * If a service's times changed as the new page came in, show that service only once. */
fun mergeJourneyPage(
    current: PlanResponse, page: PlanResponse, earlier: Boolean, selected: Journey? = null,
    lessOutside: Boolean = false,
): PlanResponse {
    val seen = current.journeysList.mapNotNull { it.id.takeIf(String::isNotEmpty) }.toHashSet()
    val fresh = page.journeysList.usable().filter { it.id !in seen }
    val rides = (fresh + current.journeysList).distinctBy { it.rideKey().ifEmpty { it.id } }
    val outside = if (lessOutside) outsideOf(rides) else null
    val result = current.toBuilder().clearJourneys().addAllJourneys(prune(rides, selected, outside))
    if (earlier) {
        if (page.hasEarlier()) result.setEarlier(page.earlier) else result.clearEarlier()
    } else {
        if (page.hasLater()) result.setLater(page.later) else result.clearLater()
    }
    return result.build()
}

internal enum class JourneyCannotStartReason { NONE, CANCELLED, MISSED, ENDED }

/** Classifies why a journey cannot be started so headers, recovery cards, and footer actions agree. */
internal fun journeyCannotStartReason(
    journey: Journey,
    changes: List<Transfer>,
    now: Long,
): JourneyCannotStartReason = when {
    now > journey.arr + 120 -> JourneyCannotStartReason.ENDED
    journey.cancelled -> JourneyCannotStartReason.CANCELLED
    journey.missed || changes.any { it.missed } -> JourneyCannotStartReason.MISSED
    else -> JourneyCannotStartReason.NONE
}

internal fun PlanResponse.lists(journey: Journey): Boolean =
    journeysList.any { it.sameAs(journey) } || (hasWalkOnly() && walkOnly.sameAs(journey))

internal fun Journey.firstDepartureEpoch(): Int = legsList.firstOrNull()?.let {
    if (it.hasRide()) it.ride.from.departure ?: dep else dep
} ?: dep

/**
 * Picks the best startable alternative already loaded in [plan] while preserving the user's constraints
 * (every ride in [plan] was planned under the user's PlanOptions; a direct walk is only offered when it
 * stays within [maxWalkMin], and a long-walk option never displaces a compliant ride).
 */
internal fun findViableAlternative(
    plan: PlanResponse?,
    current: Journey,
    now: Long,
    arriveBy: Boolean = false,
    lessOutside: Boolean = false,
    maxWalkMin: Float = 20f,
    shelters: Map<String, Shelter>? = JourneyData.knownShelters,
): Journey? {
    if (plan == null) return null
    val allViable = plan.journeysList.filter { alt ->
        if (alt.sameAs(current) || !alt.runsForward()) return@filter false
        val parts = alt.parts()
        if (journeyCannotStartReason(alt, transfers(parts), now) != JourneyCannotStartReason.NONE) return@filter false
        val onboard = alt.legsList.firstOrNull()?.let { it.hasRide() && it.ride.onboard } == true
        onboard || alt.firstDepartureEpoch() >= now - DEPARTURE_GRACE_S
    }
    val compliant = allViable.filterNot { it.longWalk }.ifEmpty { allViable }
    if (compliant.isNotEmpty()) {
        val currentEnded = now > current.arr + 120
        val pool = when {
            currentEnded -> compliant
            arriveBy -> compliant.filter { it.arr <= current.arr }.ifEmpty { compliant }
            else -> compliant.filter { it.dep >= current.dep - 300 }.ifEmpty { compliant }
        }
        val best = pool.minByOrNull { alt ->
            val timeScore = if (arriveBy && !currentEnded && alt.arr <= current.arr) -alt.dep.toLong()
            else alt.arr.toLong()
            timeScore + alt.transfers * 180L
        } ?: return null
        val outside = if (lessOutside) outsideOf(pool, shelters) else null
        if (outside == null) return best
        val window = pool.filter { alt ->
            if (arriveBy && !currentEnded && best.arr <= current.arr) alt.dep >= best.dep - 600
            else alt.arr <= best.arr + 600
        }
        return window.minByOrNull { alt ->
            val cold = outside.getValue(alt)
            val time = if (arriveBy && !currentEnded && best.arr <= current.arr) -alt.dep
            else alt.arr + maxOf(0, best.dep - alt.dep)
            time + cold.riskSeconds + 2 * (cold.cost + cold.riskCost)
        } ?: best
    }
    val walk = plan.directWalk() ?: return null
    if (walk.sameAs(current) || now > walk.arr + 120) return null
    // Match transit departure grace so an already-departed walk — or an arrive-by walk whose required
    // start time has passed — is not offered with an unreachable arrival time.
    if (walk.dep < now - DEPARTURE_GRACE_S) return null
    return walk.takeIf { it.durationS <= maxWalkMin * 60 }
}

/** A ride or direct walk whose departure passed within this grace window is still considered startable. */
private const val DEPARTURE_GRACE_S = 45L
