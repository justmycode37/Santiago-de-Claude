package app.omniroute.santiago.transfers

import android.content.Context
import app.omniroute.santiago.journeys.Part
import app.omniroute.santiago.journeys.swissDate
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.kante.StationIdentity
import app.omniroute.santiago.kante.StationWire
import app.omniroute.santiago.kante.decodePath
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.stations.Station3D
import app.omniroute.santiago.stations.StationCatalog
import app.omniroute.santiago.stations.StationJourneyWalk
import app.omniroute.santiago.stations.StationPoint
import app.omniroute.santiago.stations.StationRouter
import app.omniroute.santiago.stations.StationViewState
import kante.v1.Coord
import kante.v1.Mode
import kante.v1.PlaceRef
import kante.v1.PlanOptions
import kante.v1.Quay
import kante.v1.QuayPrecision
import kante.v1.Walk
import kante.v1.WalkKind
import kante.v1.WalkRequest
import kante.v1.WalkStepKind
import kotlin.math.abs
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

internal fun Quay.stationUic() = StationIdentity.uic(stationId, sloid, id)

internal fun Quay.evidence(key: String? = null, outside: StationWire.Position? = null) =
    evidence(key, outside, stationUic())

internal fun Quay.evidence(key: String?, outside: StationWire.Position?, uic: String?) =
    StationWire.Evidence(
        key = key,
        uic = uic,
        reference = label,
        sector = sectors,
        edge = precision == QuayPrecision.QUAY_PRECISION_EDGE,
        unspecified = precision == QuayPrecision.QUAY_PRECISION_UNSPECIFIED,
        position = if (hasPos()) StationWire.Position(pos.lat, pos.lon) else null,
        level = if (hasLevel()) level.toDouble() else null,
        outside = outside,
    )

fun Quay.stationPoint(): StationPoint? {
    val end = StationWire.endpoint(evidence()) ?: return null
    val uic = end.uic ?: return null
    end.reference?.let {
        return StationPoint.Platform(it, uic, end.sector, pos.takeIf { end.spot })
    }
    if (end.tolerance == null || stationName.isBlank()) return null
    val point = end.position ?: return null
    return StationPoint.Coordinate(
        point.lat,
        point.lon,
        label = stationName,
        number = end.number,
        uic = uic,
        tolerance = end.tolerance,
    )
}

internal fun Station3D.Model.hasEndpoint(q: Quay): Boolean {
    val end = StationWire.endpoint(q.evidence()) ?: return false
    if (end.reference == null && q.stationName.isBlank()) return false
    return rules.has(end)
}

internal suspend fun canViewTransfer(context: Context, a: Quay, b: Quay): Boolean =
    withContext(Dispatchers.Default) {
        val index = StationCatalog.index(context)
        val key = a.stationUic()?.let(index.byUic::get) ?: return@withContext false
        if (index.key(a.stationId) != key || b.stationUic()?.let(index.byUic::get) != key) return@withContext false
        val model = StationCatalog.load(context, key).model
        model.hasEndpoint(a) && model.hasEndpoint(b)
    }

/** A railway station of a walk that has a layout only, and the walk as the journey has it, to be drawn there. */
data class LayoutWalk(val quay: Quay, val walk: StationJourneyWalk)

/** The layout at the end of a walk or a change: where the train leaves, else where one got off. */
internal suspend fun layoutWalk(
    context: Context,
    before: Part.Ride?,
    after: Part.Ride?,
    walks: List<Walk>,
): LayoutWalk? = layoutWalk(StationCatalog.index(context), before, after, walks)

internal fun layoutWalk(
    index: StationCatalog.Index,
    before: Part.Ride?,
    after: Part.Ride?,
    walks: List<Walk>,
): LayoutWalk? =
    sequenceOf(after to true, before to false).firstNotNullOfOrNull { (ride, boarding) ->
        val leg = (if (boarding) ride?.first else ride?.legs?.last()) ?: return@firstNotNullOfOrNull null
        val quay = (if (boarding) leg.from else leg.to).quay
        val drawn = index.key(quay.stationId) == null && quay.stationUic()?.let(index::layout) != null
        val isRail = leg.line.mode == Mode.MODE_RAIL || leg.line.mode == Mode.MODE_RACK
        LayoutWalk(quay, StationJourneyWalk(walks, boarding)).takeIf { isRail && drawn }
    }

/** The engine's walk from where you are to a platform nearby, in a station that has a layout only. */
internal suspend fun layoutWalkFrom(
    context: Context,
    client: KanteClient,
    here: Coord?,
    quay: Quay?,
    options: PlanOptions,
): StationJourneyWalk? {
    if (here == null || quay == null || !quay.hasPos() || !here.withinMetres(quay.pos, PLATFORM_NEAR_M)) return null
    val index = StationCatalog.index(context)
    if (index.key(quay.stationId) != null || quay.stationUic()?.let(index::layout) == null) return null
    val query =
        WalkRequest.newBuilder()
            .setFrom(PlaceRef.newBuilder().setPos(here))
            .setTo(PlaceRef.newBuilder().setPos(quay.pos))
            .setOptions(options)
            .build()
    val walk =
        try {
            client.planWalk(query)
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            return null
        }
    return if (walk.approximate) null else StationJourneyWalk(listOf(walk), boarding = true)
}

private const val PLATFORM_NEAR_M = 800.0

/** The journey's walk at a platform, to the train there or else from it. */
internal fun List<Part>.walkAt(quay: Quay): StationJourneyWalk? {
    for (boarding in listOf(true, false)) for ((i, part) in withIndex()) {
        if (part !is Part.Ride || (if (boarding) part.from else part.to).quay != quay) continue
        val walks =
            if (boarding) take(i).takeLastWhile { it is Part.Foot } else drop(i + 1).takeWhile { it is Part.Foot }
        if (walks.isNotEmpty()) return StationJourneyWalk(walks.map { (it as Part.Foot).walk }, boarding)
    }
    return null
}

internal data class StationSection(val id: String, val from: StationPoint, val to: StationPoint)

/**
 * Only the indoor part of a longer street walk belongs in the station viewer. Never project a distant address onto a
 * station floor.
 */
internal suspend fun stationSection(
    context: Context,
    walk: Walk,
    prefs: StationRouter.Prefs? = null,
): StationSection? =
    withContext(Dispatchers.Default) {
        val q =
            when (walk.kind) {
                WalkKind.WALK_KIND_ACCESS -> walk.to.quay
                WalkKind.WALK_KIND_EGRESS -> walk.from.quay
                else -> return@withContext null
            }
        val index = StationCatalog.index(context)
        val key = q.stationUic()?.let(index.byUic::get) ?: return@withContext null
        if (index.key(q.stationId) != key) return@withContext null
        StationCatalog.load(context, key).model.stationSection(walk, prefs)
    }

internal fun Station3D.Model.stationSection(
    walk: Walk,
    prefs: StationRouter.Prefs? = null,
): StationSection? {
    val incoming =
        when (walk.kind) {
            WalkKind.WALK_KIND_ACCESS -> true
            WalkKind.WALK_KIND_EGRESS -> false
            else -> return null
        }
    if (
        !walk.hasNetwork() ||
            walk.approximate ||
            walk.hasApproxStart() ||
            walk.hasApproxEnd() ||
            walk.unmappedLevelChanges > 0 ||
            walk.closedM > 0
    )
        return null
    val q = if (incoming) walk.to.quay else walk.from.quay
    if (q.stationId.isBlank() || !hasEndpoint(q)) return null
    val platform = q.stationPoint() ?: return null
    val day = swissDate(walk.dep).toString()
    val routePrefs =
        prefs?.let { if (it.day == null) it.copy(day = day) else it }
            ?: StationRouter.Prefs(stepFree = walk.isStepFree(), day = day)
    val candidates =
        sequenceOf(
            { onPath(walk, incoming, day) },
            { approachOnPath(walk, incoming, day) },
            { entranceOn(walk, incoming, routePrefs) },
            { inHall(walk, incoming, day) },
        )
    for (candidate in candidates) {
        val position = candidate() ?: continue
        val from = if (incoming) position else platform
        val to = if (incoming) platform else position
        if (rules.isSection(endpoint(from), endpoint(to), routePrefs)) {
            return StationSection(q.stationId, from, to)
        }
    }
    return null
}

private fun Walk.isStepFree(): Boolean =
    stepFree &&
        stairsUp == 0 &&
        stairsDown == 0 &&
        escalators == 0 &&
        stepsList.none {
            it.kind == WalkStepKind.WALK_STEP_KIND_STAIRS_UP ||
                it.kind == WalkStepKind.WALK_STEP_KIND_STAIRS_DOWN ||
                it.kind == WalkStepKind.WALK_STEP_KIND_ESCALATOR_UP ||
                it.kind == WalkStepKind.WALK_STEP_KIND_ESCALATOR_DOWN
        }

private fun Station3D.Model.endpoint(point: StationPoint) = StationViewState.endpoint(this, point, withUic = true)

/** The end of a walk with the number of its floor, when it lies where the walk does. */
private class IndoorEnd(val label: String, val number: Double, val walk: Coord, val place: Coord)

private fun Walk.indoorEnd(incoming: Boolean): IndoorEnd? {
    if (if (incoming) hasStartDoor() else hasDoor()) return null
    val points = decodePath(geometry)
    if (points.size < 2 || points.size != levelsCount) return null
    val index = if (incoming) 0 else points.lastIndex
    val end = if (incoming) from else to
    val floor = getLevels(index)
    if (!end.hasPos() || !points[index].withinMetres(end.pos, 2.0) || !floor.hasLevel()) return null
    val label = end.name.ifBlank { if (incoming) "Start" else "Destination" }
    return IndoorEnd(label, floor.level.toDouble(), points[index], end.pos)
}

private fun Station3D.Model.onPath(walk: Walk, incoming: Boolean, day: String): StationPoint? {
    val end = walk.indoorEnd(incoming) ?: return null
    val at = StationRouter.Endpoint.Position(toLocal(end.walk.lat, end.walk.lon), number = end.number)
    return StationPoint.Coordinate(end.walk.lat, end.walk.lon, rules.path(at, day) ?: return null, end.label)
}

/**
 * Reopen the actual start of an indoor leg when an exact street walk reached an open platform path instead of a named
 * entrance. Require a matching step boundary.
 */
private fun Station3D.Model.approachOnPath(walk: Walk, incoming: Boolean, day: String): StationPoint? {
    if (!incoming || !walk.from.hasPos() || walk.hasStartDoor() || walk.from.hasQuay()) return null
    val entry = streetJoin(walk.from.pos, day) ?: return null
    val points = decodePath(walk.geometry)
    if (points.size != walk.levelsCount || points.size < 3) return null
    val cut =
        walk.stepsList
            .firstOrNull {
                val i = it.from
                if (i <= 0 || i >= points.lastIndex) return@firstOrNull false
                val level = walk.getLevels(i)
                level.hasLevel() &&
                    abs(level.level) < .01 &&
                    (toLocal(points[i].lat, points[i].lon) - entry.xy).length < .25
            }
            ?.from ?: return null
    return StationPoint.Coordinate(points[cut].lat, points[cut].lon, entry.level, "Start")
}

private fun Station3D.Model.entranceOn(walk: Walk, incoming: Boolean, prefs: StationRouter.Prefs): StationPoint? {
    val join = StationEntrance.find(this, walk, incoming, prefs, forViewer = true) ?: return null
    val name = join.entrance.name
    if (name.isNotBlank() && entrances.count { it.name.equals(name, ignoreCase = true) } == 1)
        return StationPoint.Entrance(name)
    val node = graph.nodes[join.endpoint.index]
    val (lat, lon) = toLatLng(node.xy)
    return StationPoint.Coordinate(lat, lon, node.level, name.ifBlank { "Entrance" })
}

/** Reopen an indoor start or destination in a hall whose walking graph is nearby in the same area. */
private fun Station3D.Model.inHall(walk: Walk, incoming: Boolean, day: String): StationPoint? {
    if ((if (incoming) walk.from else walk.to).hasQuay()) return null
    val end = walk.indoorEnd(incoming) ?: return null
    for (place in listOf(end.place, end.walk)) {
        val at = StationRouter.Endpoint.Position(toLocal(place.lat, place.lon), number = end.number)
        val level = rules.hall(at, day) ?: continue
        return StationPoint.Coordinate(place.lat, place.lon, level, end.label)
    }
    return null
}
