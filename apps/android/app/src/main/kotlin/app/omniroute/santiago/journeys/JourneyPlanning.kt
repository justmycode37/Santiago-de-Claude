package app.omniroute.santiago.journeys

import android.content.Context
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.kante.KanteException
import app.omniroute.santiago.kante.PlanSource
import app.omniroute.santiago.kante.PublicPlan
import app.omniroute.santiago.kante.asOriginRef
import app.omniroute.santiago.storage.Preferences
import app.omniroute.santiago.transfers.stationTransfers
import kante.v1.Choice
import kante.v1.Choose
import kante.v1.Coord
import kante.v1.Journey
import kante.v1.OnboardRef
import kante.v1.Place
import kante.v1.PlaceRef
import kante.v1.PlanOptions
import kante.v1.PlanRequest
import kante.v1.PlanResponse
import kante.v1.Via
import kante.v1.WalkKind
import kante.v1.Wanted
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

internal class FlexiblePlanningUnavailable : java.io.IOException()

private fun Choose.preferences() =
    JSONObject()
        .put("windowS", windowS)
        .put("lessWalking", lessWalking)
        .put("flatter", flatter)
        .put("fewerChanges", fewerChanges)
        .put("strictWalk", strictWalk)

private fun point(id: String, positioned: Boolean) = JSONObject().put("id", id).put("positioned", positioned)

private fun List<Via>.points() = JSONArray(map { point(it.place.id, it.place.hasPos()).put("stayS", it.stayS) })

private fun JSONObject.ref(position: Coord, original: PlaceRef = PlaceRef.getDefaultInstance()): PlaceRef =
    // Preserve unknown fields so the privacy gate can reject unrecognized payloads.
    original
        .toBuilder()
        .clearName()
        .clearPos()
        .clearId()
        .apply {
            (opt("id") as? String)?.let { setId(it) }
            if (getBoolean("positioned")) setPos(position)
            setExact(getBoolean("exact"))
        }
        .build()

/** Bind references to the exact place objects that provided their provenance. */
internal fun planRequest(
    from: Place?,
    to: Place,
    onboard: OnboardRef?,
    vias: List<Via>,
    options: PlanOptions,
    prefs: Preferences,
    time: Int?,
    arriveBy: Boolean,
    windowS: Int,
    directory: Boolean,
    wanted: String?,
): PlanRequest? {
    val input =
        JSONObject()
            .put("from", from?.let { point(it.id, it.hasPos()) })
            .put("to", point(to.id, to.hasPos()))
            .put("via", vias.points())
            .put("onboard", onboard != null)
            .put("directory", directory)
            .put("time", time)
            .put("arriveBy", arriveBy)
    val recipe = planDecision("prepare", input) as? JSONObject ?: return null
    val request = PlanRequest.newBuilder().setOptions(options).setTo(recipe.getJSONObject("to").ref(to.pos))
    if (onboard != null) request.setOnboard(onboard)
    else request.setFrom(recipe.getJSONObject("from").ref(requireNotNull(from).pos))
    // Keep the original vias (including local names) in the snapshot. The query adapter strips names.
    request.addAllVia(vias)
    (recipe.opt("time") as? Number)?.let { request.setTime(it.toInt()).setArriveBy(recipe.getBoolean("arriveBy")) }
    val preferences =
        Choose.newBuilder()
            .setWindowS(if (time == null) 0 else windowS)
            .setLessWalking(prefs.lessWalking)
            .setFlatter(prefs.avoidHills)
            .setFewerChanges(prefs.fewerChanges)
            .setStrictWalk(true)
    return choosing(request.setChoose(preferences).build(), prefs.lessOutside, wanted)
}

/**
 * The engine chooses which journeys are shown, in what order and which one first, alike in every app
 * (docs/journeys.md): its answer has a `choice`. [wanted]: the rides of a journey to show again (docs/shared-trips.md).
 * [shown]: the choice so far, for a further page.
 */
internal class JourneyQuery(
    private val request: PlanRequest,
    lessOutside: Boolean = false,
    wanted: String? = null,
    shown: Choice? = null,
    cacheOnly: Boolean,
    private val source: PlanSource = PlanSource.STATIONS,
) {
    private val query = choosing(request, lessOutside, wanted, shown)
    private val approved =
        when {
            cacheOnly || request.viaList.any { !it.place.id.startsWith("st:") } -> null
            source == PlanSource.STATIONS -> PublicPlan.check(query, source)
            else -> query.forDirectory()?.let { PublicPlan.check(it, source) }
        }

    /** The caller retains this decision for live refresh and retries, even when the request fails. */
    val publicTrip: Boolean
        get() = approved != null

    var leftOut = false
        private set

    suspend fun ask(client: KanteClient, context: Context? = null, remote: Boolean = publicTrip): PlanResponse =
        withContext(Dispatchers.Default) {
            val grant = approved?.takeIf { remote }
            var local = grant?.request ?: query.withoutLabels()
            leftOut = false
            var answer: PlanResponse
            while (true) {
                ensureActive()
                try {
                    val access = if (leftOut && grant != null) PublicPlan.check(local, source) else grant
                    answer = if (access == null) client.cachedPlan(local) else client.plan(access)
                    break
                } catch (error: KanteException) {
                    val review =
                        JSONObject()
                            .put("viaCount", local.viaCount)
                            .put("error", error.message.orEmpty())
                            .put("refused", error.refused)
                            .put("outside", error.code == 11)
                    when (planDecision("review", review)) {
                        "omitVia" -> {
                            local = local.toBuilder().clearVia().build()
                            leftOut = true
                        }
                        "noRoute" -> return@withContext PlanResponse.getDefaultInstance()
                        else -> throw error
                    }
                }
            }
            val review = JSONObject().put("preferences", query.choose.preferences()).put("ranked", answer.choice.ranked)
            if (planDecision("review", review) != "accept") throw FlexiblePlanningUnavailable()
            if (!leftOut) answer = answer.asked(request.viaList)
            context?.let { stationTransfers(it, client.takeIf { grant != null }) }?.refine(answer, request.options)
                ?: answer
        }
}

internal suspend fun KanteClient.planJourneys(
    request: PlanRequest,
    lessOutside: Boolean = false,
    wanted: String? = null,
    cacheOnly: Boolean,
    source: PlanSource = PlanSource.STATIONS,
): PlanResponse = JourneyQuery(request, lessOutside, wanted, cacheOnly = cacheOnly, source = source).ask(this)

/** The engine can start the walk to the platform at the station's canonical point. */
internal fun Place.publicOriginRef(): PlaceRef =
    if (id.startsWith("st:")) PlaceRef.newBuilder().setId(id).setExact(hasPos()).build() else asOriginRef()

internal fun PlaceRef.stationIdOnly(): PlaceRef =
    if (id.startsWith("st:")) PlaceRef.newBuilder().setId(id).build() else this

/** Display names and the precise positions that accompany public station IDs stay on the phone. */
private fun PlanRequest.forDirectory(): PlanRequest? {
    val input =
        JSONObject()
            .put("directory", true)
            .put("from", if (hasFrom()) point(from.id, from.hasPos()).put("exact", from.exact) else null)
            .put("to", point(to.id, to.hasPos()))
            .put("via", viaList.points())
    val recipe = planDecision("prepare", input) as? JSONObject ?: return null
    val request = toBuilder()
    if (hasFrom()) request.from = recipe.getJSONObject("from").ref(from.pos, from)
    if (hasTo()) request.to = recipe.getJSONObject("to").ref(to.pos, to)
    val points = recipe.getJSONArray("via")
    viaList.forEachIndexed { index, via ->
        val ref = points.getJSONObject(index).ref(via.place.pos, via.place)
        request.setVia(index, via.toBuilder().setPlace(ref))
    }
    return request.build()
}

private fun PlanRequest.withoutLabels(): PlanRequest {
    val request = toBuilder()
    if (from.hasName()) request.setFrom(from.toBuilder().clearName())
    if (to.hasName()) request.setTo(to.toBuilder().clearName())
    viaList.forEachIndexed { index, via ->
        if (via.place.hasName()) request.setVia(index, via.toBuilder().setPlace(via.place.toBuilder().clearName()))
    }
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
    val facts =
        JSONObject()
            .put("preferences", request.choose.preferences())
            .put("lessOutside", lessOutside)
            .put("wanted", wanted ?: request.choose.wanted.rides.takeIf { request.choose.hasWanted() })
            .put("page", request.page)
            .put("shown", shown != null)
            .put("onboard", request.hasOnboard())
    val recipe = planDecision("choose", facts) as? JSONObject ?: return request
    val prefs = recipe.getJSONObject("preferences")
    val choose =
        request.choose
            .toBuilder()
            .setWindowS(prefs.getInt("windowS"))
            .setLessWalking(prefs.getBoolean("lessWalking"))
            .setFlatter(prefs.getBoolean("flatter"))
            .setFewerChanges(prefs.getBoolean("fewerChanges"))
            .setStrictWalk(prefs.getBoolean("strictWalk"))
            .setLessOutside(recipe.getBoolean("lessOutside"))
    if (recipe.getBoolean("shown") && shown != null) choose.setShown(shown)
    (recipe.opt("wanted") as? String)?.let { choose.setWanted(Wanted.newBuilder().setRides(it)) }
    return request.toBuilder().setChoose(choose).build()
}

/**
 * The journey to show first: the one the engine chose, unless this phone's own station times found that a change in it
 * is missed and another one can be made.
 */
fun preferredJourney(plan: PlanResponse, arriveBy: Boolean = false): Journey? =
    plan.reconcile(arriveBy = arriveBy)?.selected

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

internal enum class JourneyCannotStartReason {
    NONE,
    CANCELLED,
    MISSED,
    LEFT_OUT,
    ENDED,
}

private fun Journey.recoveryFacts() =
    JSONObject()
        .put("dep", dep)
        .put("arr", arr)
        .put("cancelled", cancelled)
        .put("missed", missed)
        .put("leftOut", leftOut != null)

internal fun Journey.recovery(now: Long, context: JSONObject = JSONObject()): JSONObject? =
    planDecision("recover", context.put("now", now).put("current", recoveryFacts())) as? JSONObject

internal fun journeyCannotStartReason(
    journey: Journey,
    changes: List<Transfer>,
    now: Long,
): JourneyCannotStartReason =
    journey.recovery(now)?.getString("reason")?.let { JourneyCannotStartReason.valueOf(it) }
        ?: JourneyCannotStartReason.NONE

internal fun PlanResponse.lists(journey: Journey): Boolean =
    journeysList.any { it.sameAs(journey) } || (hasWalkOnly() && walkOnly.sameAs(journey))

internal fun Journey.firstDepartureEpoch(): Int =
    legsList.firstOrNull()?.let {
        if (it.hasRide()) it.ride.from.departure ?: dep else dep
    } ?: dep

internal fun findViableAlternative(
    plan: PlanResponse?,
    current: Journey,
    now: Long,
    arriveBy: Boolean = false,
    lessOutside: Boolean = false,
    maxWalkMin: Float = 20f,
): Journey? {
    if (plan == null) return null
    val outside = plan.choice.offersList.associate { it.id to it.outsideMs }
    val candidates = plan.journeysList + listOfNotNull(plan.directWalk())
    val facts = candidates.map { alt ->
        alt.recoveryFacts()
            .put("first", alt.firstDepartureEpoch())
            .put("same", alt.sameAs(current))
            .put("invalid", !alt.runsForward())
            .put("aboard", alt.legsList.firstOrNull()?.ride?.onboard == true)
            .put("transfers", alt.transfers)
            .put("longWalk", alt.longWalk)
            .put("walkS", alt.durationS.takeIf { alt === plan.walkOnly })
            .put("outsideMs", outside[alt.id])
    }
    val input =
        JSONObject()
            .put("alternatives", JSONArray(facts))
            .put("lessOutside", lessOutside)
            .put("arriveBy", arriveBy)
            .put("maxWalkMin", maxWalkMin.toDouble())
    val index = current.recovery(now, input)?.opt("alternative") as? Number ?: return null
    return candidates[index.toInt()]
}
