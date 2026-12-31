package app.omniroute.santiago.transfers

import android.content.Context
import app.omniroute.santiago.journeys.arrival
import app.omniroute.santiago.journeys.departure
import app.omniroute.santiago.journeys.held
import app.omniroute.santiago.journeys.saidChanges
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.kante.TimelineWire as Wire
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.stations.Station3D
import app.omniroute.santiago.stations.StationCatalog
import kante.v1.Coord
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.PlanOptions
import kante.v1.PlanResponse
import kante.v1.Quay
import kante.v1.QuayPrecision
import kante.v1.SaidChange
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
 * Re-apply after updating a journey's live ride calls, including their quays. Tracking passes the active leg as
 * [firstLeg] and disables [allowInsert] so that completed walks and the indices used by reminders stay stable.
 */
suspend fun refineTransfers(
    context: Context,
    journey: Journey,
    options: PlanOptions,
    client: KanteClient? = null,
    allowInsert: Boolean = true,
    firstLeg: Int = 0,
    localOnly: Boolean = false,
): Journey =
    withContext(Dispatchers.Default) {
        stationTransfers(context, client, liveOnly = true, localOnly = localOnly)
            .refine(journey, options, allowInsert, firstLeg)
    }

internal suspend fun stationTransfers(
    context: Context,
    client: KanteClient? = null,
    liveOnly: Boolean = false,
    localOnly: Boolean = false,
): StationTransfers {
    val models = optionalModel { StationCatalog.index(context).byUic }.orEmpty()
    val streets = client?.let { engine ->
        StreetRequests(liveOnly) { query ->
            // Only a platform or a model entrance is public. Either end of a journey can be a private point.
            if (!localOnly && (query.from.hasQuay() || query.from.exact) && (query.to.hasQuay() || query.to.exact))
                engine.planWalk(query)
            else engine.cachedWalk(query)
        }
    }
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

    suspend fun refine(
        journey: Journey,
        options: PlanOptions,
        allowInsert: Boolean = true,
        firstLeg: Int = 0,
    ): Journey {
        val legs = journey.legsList
        if (firstLeg >= legs.size) return journey
        val out = ArrayList<Leg>(legs.size)
        val indices = IntArray(legs.size)
        val changes = mutableMapOf<Int, TimedWalk>()
        val said = journey.saidChanges()
        var rides = 0
        for ((i, leg) in legs.withIndex()) {
            currentCoroutineContext().ensureActive()
            if (leg.hasRide() && !(leg.ride.stayOnBoard && i > 0)) rides++
            val change = said.getOrNull(rides - 1) // (of the change after the ride one has been on)
            indices[i] = out.size
            if (i < firstLeg) {
                out.add(leg)
                continue
            }
            val previous = legs.getOrNull(i - 1)?.takeIf { it.hasRide() }?.ride?.to
            val next = legs.getOrNull(i + 1)?.takeIf { it.hasRide() }?.ride
            val timed =
                if (leg.hasWalk() && next?.stayOnBoard != true) {
                    replace(leg.walk, previous, next?.from, options, change)
                } else null
            if (timed != null) {
                changes[out.size] = timed
                out.add(Leg.newBuilder().setWalk(timed.walk).build())
            } else out.add(leg)

            // Kante can omit a zero-metre change. Live platform moves can
            // turn that gap into a real walk, even at the same map position.
            if (allowInsert && leg.hasRide() && next != null && !next.stayOnBoard) {
                val missing = Walk.newBuilder().setKind(WalkKind.WALK_KIND_TRANSFER).build()
                val added = replace(missing, leg.ride.to, next.from, options, change) ?: continue
                if (added.keepEnginePath || added.walk.isNone) continue // No walk to retain here.
                changes[out.size] = added
                out.add(Leg.newBuilder().setWalk(added.walk).build())
            }
        }
        // (what the engine is asked with is kept first: our own walks are not to be in it)
        return if (changes.isEmpty()) journey else journey.held().retimed(out, indices, changes, options)
    }

    private suspend fun replace(
        original: Walk,
        before: StopCall?,
        after: StopCall?,
        options: PlanOptions,
        change: SaidChange?,
    ): TimedWalk? {
        when (original.kind) {
            WalkKind.WALK_KIND_TRANSFER -> if (before == null || after == null) return null
            WalkKind.WALK_KIND_ACCESS -> if (before != null || after == null) return null
            WalkKind.WALK_KIND_EGRESS -> if (before == null || after != null) return null
            else -> return null
        }
        // The GPS rerouter may already have replaced the platform endpoint
        // with a new start partway through this walk. Keep it from there.
        val underway = before != null && original.from.hasPos() && !original.from.hasQuay()
        val start = before?.arrival ?: original.dep
        val again = original.movedBy(before, after)
        val moved = again != null && !again.none
        val canRequest = streets != null && (!streets.liveOnly || moved)
        val found =
            if (underway) null
            else
                optionalModel {
                    paths.find(original, before, after, options.stationPrefs(start), canRequest)
                }
        suspend fun StationPath.whole() =
            if (gaps.isEmpty()) this
            else if (canRequest) streets.toPlatforms(this, original, before, after, options) else null
        val path =
            when (found) {
                is StationPath -> found.whole()
                is StationApproach -> found.inside.whole()?.let { found.copy(inside = it) }
                else -> found
            }
        currentCoroutineContext().ensureActive()
        if (path is StationPath)
            path.timed(original, before, after, options, change)?.let {
                return it
            }
        if (again?.none == true)
            samePlatform.timed(original, before, after, options, change)?.let {
                return it
            }
        if (canRequest && !underway) {
            // Prefer the measured indoor route. If an old platform has
            // disappeared, a new, complete Kante route is also acceptable.
            if (path is StationApproach) {
                streets
                    .connect(path, original, before, after, options)
                    ?.timed(original, before, after, options, change)
                    ?.let {
                        return it
                    }
            }
            if (moved && path !is StationWarning) {
                streets
                    .connect(null, original, before, after, options)
                    ?.timed(original, before, after, options, change)
                    ?.let {
                        return it
                    }
            }
        }
        if (again != null) {
            // A straight line between new end points is only a hint. Never
            // advise the old stairs, platform or arrival time as a known fact.
            val unknown =
                Walk.newBuilder().setApproximate(true).setDurationS(original.durationS.coerceAtLeast(0)).build()
            return StationPath(unknown, if (again.platform) PLATFORM_CHANGED else (path as? StationWarning)?.text)
                .timed(original, before.takeUnless { underway }, after, options, change)
        }
        val warning = (path as? StationWarning)?.text
        // A delay alone changes how much time is left, even at an unmodelled
        // station. Keep the street path and its own access warnings untouched.
        val dep = after?.departure
        if (
            !underway &&
                before?.arrival != null &&
                dep != null &&
                original.hasFrom() &&
                !original.directionsUnavailable &&
                (original.dep != start ||
                    original.hasSlackS() &&
                        original.slackS !=
                            dep - start - (change?.stayS ?: 0) - original.durationS - options.transferMarginS)
        ) {
            return StationPath(original, warning)
                .timed(original, before, after, options, change)
                ?.copy(keepEnginePath = true)
        }
        return warning?.let { TimedWalk(original, null, it, keepEnginePath = true) }
    }
}

/** This walk where the shared rules want it routed again, because of where the rides beside it stop now. */
internal fun Walk.movedBy(before: StopCall?, after: StopCall?): Wire.Rewalk? {
    val walked = before != null && isUnderway
    val off = before?.quay?.placeBeside(after?.quay)
    val on = after?.quay?.placeBeside(before?.quay)
    val foot =
        Wire.Link(
            from = if (walked) from.pos.point() else off,
            kind = if (kind == WalkKind.WALK_KIND_TRANSFER) Wire.Kind.CHANGE else Wire.Kind.WALK,
            to = on,
            walked = walked,
        )
    // (where they stopped before is left out: the directions name their platform, so another one there is news, too)
    fun WalkPoint.end(call: StopCall, at: Wire.Point?) = halt(call).copy(floor = call.quay.level.toDouble(), nowAt = at)
    val steps =
        listOf(
            Wire.Link(kind = Wire.Kind.RIDE, alight = before?.let { from.end(it, off) }),
            foot,
            Wire.Link(kind = Wire.Kind.RIDE, board = after?.let { to.end(it, on) }),
        )
    return Wire.moved(Wire.Moved(steps))?.walks?.firstOrNull()
}

private fun Coord.point() = Wire.Point(lat, lon)

/** Where it is, as far as that tells it from [other]: many platforms have only their station's place. */
private fun Quay.placeBeside(other: Quay?): Wire.Point? {
    val same = id.isNotEmpty() && id == other?.id && sectors == other.sectors
    return if (hasPos() && (same || precision == QuayPrecision.QUAY_PRECISION_EDGE)) pos.point() else null
}

/** From one ride to the next where both stop at the same platform now. */
internal val samePlatform = StationPath(Walk.getDefaultInstance(), null)

private val Walk.isNone: Boolean
    get() = durationS == 0 && !approximate

// The GPS rerouter replaces the platform it began at by a place on the way.
private val Walk.isUnderway: Boolean
    get() = from.hasPos() && !from.hasQuay()

/**
 * An answer that comes now, where the rides beside it stop at [before] and [after]: does it lead to the right places?
 */
internal fun Walk.stillFits(before: StopCall?, after: StopCall?): Boolean =
    Wire.late(
        Wire.Late(from = before?.let(from::halt), to = after?.let(to::halt), walked = before != null && isUnderway),
    ) == Wire.Fit.KEEP

/** Does it lead to another place than the one [call] is at now? */
internal fun WalkPoint.changed(call: StopCall?): Boolean {
    val halt = halt(call ?: return false)
    val ride = Wire.Link(kind = Wire.Kind.RIDE, board = halt)
    return Wire.moved(Wire.Moved(listOf(ride)))?.rides?.isNotEmpty() ?: (halt.was != halt.now)
}

private fun WalkPoint.halt(call: StopCall): Wire.Halt {
    // A walk without its own quay can still carry turn-by-turn directions
    // to the timetabled platform. Trust an explicit change on the ride.
    if (!hasQuay()) {
        val now = Wire.Platform(label = call.quay.label)
        return Wire.Halt(now = now, was = if (call.hasPlannedLabel()) Wire.Platform(label = call.plannedLabel) else now)
    }
    return Wire.Halt(now = call.quay.platform(), was = quay.platform())
}

private fun Quay.platform() =
    Wire.Platform(
        id = id,
        label = label,
        level = if (hasLevel()) level.toDouble() else null,
        pos = if (hasPos() && precision == QuayPrecision.QUAY_PRECISION_EDGE) pos.point() else null,
        sectors = sectors,
        sloid = sloid,
        stationId = stationId,
    )

internal const val PLATFORM_CHANGED = "Platform changed. Check the station signs for the new walking route."

internal val Walk.directionsUnavailable: Boolean
    get() = approximate && geometry.isEmpty() && distanceM == 0 && stepsCount == 0
