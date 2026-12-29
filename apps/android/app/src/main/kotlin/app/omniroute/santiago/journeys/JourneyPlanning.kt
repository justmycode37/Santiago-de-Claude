package app.omniroute.santiago.journeys

import android.content.Context
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.kante.asOriginRef
import app.omniroute.santiago.transfers.stationTransfers
import kante.v1.Choice
import kante.v1.Journey
import kante.v1.Place
import kante.v1.PlaceRef
import kante.v1.PlanRequest
import kante.v1.PlanResponse
import kante.v1.Via
import kante.v1.WalkKind
import kante.v1.Wanted
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

internal class FlexiblePlanningUnavailable : java.io.IOException()

/**
 * The engine chooses which journeys are shown, in what order and which one first, alike in every app
 * (docs/journeys.md): its answer has a `choice`. [wanted]: the rides of a journey to show again (docs/shared-trips.md).
 * [shown]: the choice so far, for a further page.
 */
suspend fun KanteClient.planJourneys(
    request: PlanRequest,
    lessOutside: Boolean = false,
    wanted: String? = null,
    shown: Choice? = null,
    context: Context? = null,
    cacheOnly: Boolean = false,
): PlanResponse =
    withContext(Dispatchers.Default) {
        val local = cacheOnly || request.viaList.any { !it.place.id.startsWith("st:") }
        val query = choosing(request.forPlanning(local), lessOutside, wanted, shown)
        val answer = (if (local) cachedPlan(query) else plan(query)).asked(request.viaList)
        val c = request.choose
        if ((c.windowS > 0 || c.lessWalking || c.fewerChanges || c.flatter) && !answer.choice.ranked)
            throw FlexiblePlanningUnavailable()
        context?.let { stationTransfers(it, if (local) null else this@planJourneys) }?.refine(answer, request.options)
            ?: answer
    }

/** The engine can start the walk to the platform at the station's canonical point. */
internal fun Place.publicOriginRef(): PlaceRef =
    if (id.startsWith("st:")) PlaceRef.newBuilder().setId(id).setExact(hasPos()).build() else asOriginRef()

internal fun PlaceRef.stationIdOnly(): PlaceRef =
    if (id.startsWith("st:")) PlaceRef.newBuilder().setId(id).build() else this

/** Display names and the precise positions that accompany public station IDs stay on the phone. */
private fun PlanRequest.forPlanning(cacheOnly: Boolean): PlanRequest {
    fun PlaceRef.endpoint(start: Boolean = false): PlaceRef {
        if (cacheOnly || !id.startsWith("st:")) return if (hasName()) toBuilder().clearName().build() else this
        return if (start && (exact || hasPos())) PlaceRef.newBuilder().setId(id).setExact(true).build()
        else stationIdOnly()
    }
    val request = toBuilder()
    if (hasFrom()) request.from = from.endpoint(start = true)
    if (hasTo()) request.to = to.endpoint()
    viaList.forEachIndexed { index, via -> request.setVia(index, via.toBuilder().setPlace(via.place.endpoint())) }
    return request.build()
}

/** The engine does not say of a journey where it was asked to go through. */
private fun PlanResponse.asked(vias: List<Via>): PlanResponse {
    if (vias.isEmpty()) return this
    fun Journey.withVias() = toBuilder().clearVia().addAllVia(vias)
    val answer = toBuilder()
    journeysList.forEachIndexed { index, journey -> answer.setJourneys(index, journey.withVias()) }
    if (hasWalkOnly()) answer.setWalkOnly(walkOnly.withVias())
    return answer.build()
}

/** [request] with what the engine chooses by. */
internal fun choosing(
    request: PlanRequest,
    lessOutside: Boolean,
    wanted: String? = null,
    shown: Choice? = null,
): PlanRequest {
    val choose = request.choose.toBuilder().setLessOutside(lessOutside)
    if (shown != null) choose.setShown(shown)
    if (wanted != null) choose.setWanted(Wanted.newBuilder().setRides(wanted))
    return request.toBuilder().setChoose(choose).build()
}

/** One change less is worth three minutes, as in the engine. */
private fun quickest(rides: List<Journey>, arriveBy: Boolean): Journey? = rides.minByOrNull {
    (if (arriveBy) -it.dep.toLong() else it.arr.toLong()) + it.transfers * 180L
}

/**
 * The journey to show first: the one the engine chose, unless this phone's own station times found that a change in it
 * is missed and another one can be made.
 */
fun preferredJourney(plan: PlanResponse, arriveBy: Boolean = false): Journey? {
    val best =
        (plan.journeysList + listOfNotNull(plan.walkOnly.takeIf { plan.hasWalkOnly() })).find {
            plan.choice.hasBest() && it.id == plan.choice.best
        }
    if (best?.missed != true) return best
    return quickest(plan.journeysList.filterNot { it.missed || it.cancelled }, arriveBy) ?: best
}

/** A live update may change a journey id. Identify the same rides by service day and the calls used. */
internal fun Journey.rideKey(): String =
    legsList
        .asSequence()
        .filter { it.hasRide() }
        .joinToString(" ") {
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

private fun PlanResponse.directWalk(): Journey? = walkOnly.takeIf {
    hasWalkOnly() && it.legsCount == 1 && it.getLegs(0).hasWalk() && it.runsForward()
}

/**
 * A further page: listed as the engine chose of both. The other direction's cursor, the direct walk and the journey
 * already on the map ([selected]) stay.
 */
fun mergeJourneyPage(
    current: PlanResponse,
    page: PlanResponse,
    earlier: Boolean,
    selected: Journey? = null,
): PlanResponse {
    val known = (current.journeysList + page.journeysList).associateBy { it.id }
    val listed = page.choice.offersList.mapNotNull { known[it.id] }
    val kept = selected?.takeIf { s -> current.journeysList.any { it.sameAs(s) } && listed.none { it.sameAs(s) } }
    val result =
        current
            .toBuilder()
            .setChoice(page.choice)
            .clearJourneys()
            .addAllJourneys(if (kept == null) listed else (listed + kept).sortedBy { it.dep })
    if (earlier) {
        if (page.hasEarlier()) result.setEarlier(page.earlier) else result.clearEarlier()
    } else {
        if (page.hasLater()) result.setLater(page.later) else result.clearLater()
    }
    return result.build()
}

internal enum class JourneyCannotStartReason {
    NONE,
    CANCELLED,
    MISSED,
    LEFT_OUT,
    ENDED,
}

/** Classifies why a journey cannot be started so headers, recovery cards, and footer actions agree. */
internal fun journeyCannotStartReason(
    journey: Journey,
    changes: List<Transfer>,
    now: Long,
): JourneyCannotStartReason =
    when {
        now > journey.arr + 120 -> JourneyCannotStartReason.ENDED
        journey.cancelled -> JourneyCannotStartReason.CANCELLED
        journey.missed -> JourneyCannotStartReason.MISSED
        journey.leftOut != null -> JourneyCannotStartReason.LEFT_OUT
        else -> JourneyCannotStartReason.NONE
    }

internal fun PlanResponse.lists(journey: Journey): Boolean =
    journeysList.any { it.sameAs(journey) } || (hasWalkOnly() && walkOnly.sameAs(journey))

internal fun Journey.firstDepartureEpoch(): Int =
    legsList.firstOrNull()?.let {
        if (it.hasRide()) it.ride.from.departure ?: dep else dep
    } ?: dep

/**
 * Picks the best startable alternative already loaded in [plan] while preserving the user's constraints (every ride in
 * [plan] was planned under the user's PlanOptions; a direct walk is only offered when it stays within [maxWalkMin], and
 * a long-walk option never displaces a compliant ride).
 */
internal fun findViableAlternative(
    plan: PlanResponse?,
    current: Journey,
    now: Long,
    arriveBy: Boolean = false,
    lessOutside: Boolean = false,
    maxWalkMin: Float = 20f,
): Journey? {
    if (plan == null) return null
    val allViable =
        plan.journeysList.filter { alt ->
            if (alt.sameAs(current) || !alt.runsForward()) return@filter false
            val parts = alt.parts()
            if (journeyCannotStartReason(alt, transfers(parts), now) != JourneyCannotStartReason.NONE)
                return@filter false
            val onboard = alt.legsList.firstOrNull()?.let { it.hasRide() && it.ride.onboard } == true
            onboard || alt.firstDepartureEpoch() >= now - DEPARTURE_GRACE_S
        }
    val compliant = allViable.filterNot { it.longWalk }.ifEmpty { allViable }
    if (compliant.isNotEmpty()) {
        val currentEnded = now > current.arr + 120
        val pool =
            when {
                currentEnded -> compliant
                arriveBy -> compliant.filter { it.arr <= current.arr }.ifEmpty { compliant }
                else -> compliant.filter { it.dep >= current.dep - 300 }.ifEmpty { compliant }
            }
        // (all of the pool get there in time, or none does)
        val byDeparture = arriveBy && !currentEnded && pool.first().arr <= current.arr
        val best = quickest(pool, byDeparture) ?: return null
        if (!lessOutside) return best
        val outside = plan.choice.offersList.associate { it.id to it.outsideMs / 1000.0 }
        if (pool.any { it.id !in outside }) return best
        // As the engine: ten minutes more at most, and a minute in the open is worth two
        return pool
            .filter { if (byDeparture) it.dep >= best.dep - 600 else it.arr <= best.arr + 600 }
            .minByOrNull {
                (if (byDeparture) -it.dep else it.arr + maxOf(0, best.dep - it.dep)) + 2 * outside.getValue(it.id)
            }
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
