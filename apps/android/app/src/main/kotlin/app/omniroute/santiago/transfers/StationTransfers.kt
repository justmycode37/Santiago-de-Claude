package app.omniroute.santiago.transfers

import android.content.Context
import app.omniroute.santiago.journeys.arrival
import app.omniroute.santiago.journeys.ends
import app.omniroute.santiago.journeys.going
import app.omniroute.santiago.journeys.laid
import app.omniroute.santiago.journeys.relaid
import app.omniroute.santiago.journeys.walkOf
import app.omniroute.santiago.journeys.wayOf
import app.omniroute.santiago.journeys.written
import app.omniroute.santiago.kante.FollowWire
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.stations.Station3D
import app.omniroute.santiago.stations.StationCatalog
import kante.v1.Journey
import kante.v1.PlanOptions
import kante.v1.PlanResponse
import kante.v1.StopCall
import kante.v1.Walk
import kante.v1.WalkKind
import kante.v1.WalkPoint
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext

/**
 * Route before ranking the rows so that a walk to the lift counts against the same departure and change margin as in
 * the opened journey. This is a core feature, independent of whether the 3D viewer is switched on.
 */
suspend fun refineTransfers(context: Context, plan: PlanResponse, options: PlanOptions): PlanResponse =
    withContext(Dispatchers.Default) { stationTransfers(context).refine(plan, options) }

/**
 * Re-apply after updating a journey's live ride calls, including their quays. [opened]: they look at this one, and the
 * engine is asked for a better walk too where there is another time for a change.
 */
suspend fun refineTransfers(
    context: Context,
    journey: Journey,
    options: PlanOptions,
    client: KanteClient? = null,
    opened: Boolean = false,
): Journey =
    withContext(Dispatchers.Default) {
        stationTransfers(context, client, liveOnly = true).refine(journey, options, opened)
    }

internal suspend fun stationTransfers(
    context: Context,
    client: KanteClient? = null,
    liveOnly: Boolean = false,
): StationTransfers {
    val models = optionalModel { StationCatalog.index(context).byUic }.orEmpty()
    val streets = client?.let { StreetRequests(liveOnly, request = it::planWalk) }
    return StationTransfers(models, streets) { key -> StationCatalog.load(context, key).model }
}

// Missing or unreadable optional station assets must not lose a plan. A
// cancelled search, on the other hand, must not publish its old answer.
private suspend inline fun <T> optionalModel(block: () -> T): T? =
    try {
        block()
    } catch (e: CancellationException) {
        throw e
    } catch (_: Exception) {
        currentCoroutineContext().ensureActive()
        null
    }

internal class StationTransfers(
    byUic: Map<String, String>,
    private val streets: StreetRequests? = null,
    load: suspend (String) -> Station3D.Model?,
) {
    private val paths = StationPaths(byUic, load)

    suspend fun refine(plan: PlanResponse, options: PlanOptions): PlanResponse {
        var updated: PlanResponse.Builder? = null
        for ((i, original) in plan.journeysList.withIndex()) {
            val journey = refine(original, options)
            if (journey !== original) {
                if (updated == null) updated = plan.toBuilder()
                updated.setJourneys(i, journey)
            }
        }
        return updated?.build() ?: plan
    }

    suspend fun refine(journey: Journey, options: PlanOptions, opened: Boolean = false): Journey {
        val laid = journey.laid(options) ?: return journey
        return ways(journey, laid, options, opened).let {
            if (it.isEmpty()) journey else journey.going(it).relaid(options)
        }
    }

    /**
     * The ways of its walks that a station's model or the engine has now, from step [first] on, and what is to be said
     * of them. [again]: also of those that have the model's already, as with other settings.
     */
    suspend fun ways(
        journey: Journey,
        laid: FollowWire.Laid,
        options: PlanOptions,
        opened: Boolean = true,
        first: Int = 0,
        again: Boolean = false,
    ): List<Journey.Way> {
        val legs = (journey.written(laid)?.journey ?: journey).legsList
        return laid.steps.withIndex().drop(first).mapNotNull { (i, step) ->
            currentCoroutineContext().ensureActive()
            // (one of several legs is the engine's alone)
            val ends = step.ends?.takeIf { step.legs.size < 2 } ?: return@mapNotNull null
            val old = journey.wayOf(i)
            val known = old?.takeIf { it.station && it.ends == ends }
            if (!again && !step.due && (step.way != null || known != null)) return@mapNotNull null
            val (before, after) = ends(legs, laid, step)
            val found = way(journey.walkOf(step), step, before, after, options, opened)
            // (nothing is known or to be said any more)
            (found ?: known?.let { Journey.Way.newBuilder().setStation(true) })
                ?.setStep(i)
                ?.setEnds(ends)
                ?.build()
                ?.takeIf { it != old }
        }
    }

    /** Null: it stays as it is. */
    private suspend fun way(
        original: Walk,
        step: FollowWire.Stage,
        before: StopCall?,
        after: StopCall?,
        options: PlanOptions,
        opened: Boolean,
    ): Journey.Way.Builder? {
        when (original.kind) {
            WalkKind.WALK_KIND_TRANSFER -> if (before == null || after == null) return null
            WalkKind.WALK_KIND_ACCESS -> if (before != null || after == null) return null
            WalkKind.WALK_KIND_EGRESS -> if (before == null || after != null) return null
            else -> return null
        }
        val asks = step.lost || step.due && (opened || original.kind != WalkKind.WALK_KIND_TRANSFER)
        val street = streets?.takeIf { asks || !it.liveOnly }
        val prefs = options.stationPrefs(before?.arrival ?: original.dep)
        val found = optionalModel { paths.find(original, before, after, prefs, street != null) }
        suspend fun StationPath.whole() =
            if (gaps.isEmpty()) this else street?.toPlatforms(this, original, before, after, options)
        val path =
            when (found) {
                is StationPath -> found.whole()
                // Prefer the measured indoor route.
                is StationApproach ->
                    found.inside.whole()?.let {
                        street?.connect(found.copy(inside = it), original, before, after, options, step.room)
                    }
                else -> null
            }
        currentCoroutineContext().ensureActive()
        val way = Journey.Way.newBuilder()
        if (path != null) return way.setStation(true).setWalk(path.walk).setNotice(path.notice.orEmpty())
        // If an old platform has disappeared, a new, complete Kante route is also acceptable.
        val warning = (found as? StationWarning)?.text
        if (warning == null && asks)
            street?.connect(null, original, before, after, options, step.room)?.let {
                return way.setWalk(it.walk)
            }
        // (nobody has one: its time is reckoned from the distance, until there is)
        if (step.lost) return way
        return warning?.let { way.setStation(true).setNotice(it) }
    }
}

/** Does it lead to another boarding point than the one [call] is at now? */
internal fun WalkPoint.changed(call: StopCall?): Boolean {
    val now = call?.quay ?: return false
    // A walk without its own quay can still carry turn-by-turn directions
    // to the timetabled platform. Trust an explicit change on the ride.
    if (!hasQuay()) return call.hasPlannedLabel() && call.plannedLabel != now.label
    fun differ(a: String, b: String) = a.isNotBlank() && b.isNotBlank() && a != b
    return quay.label != now.label ||
        differ(quay.id, now.id) ||
        differ(quay.sectors, now.sectors) ||
        quay.hasLevel() && now.hasLevel() && quay.level != now.level
}
