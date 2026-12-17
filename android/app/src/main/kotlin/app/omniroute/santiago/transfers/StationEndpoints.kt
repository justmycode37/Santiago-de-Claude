package app.omniroute.santiago.transfers

import android.content.Context
import app.omniroute.santiago.journeys.swissDate
import app.omniroute.santiago.kante.decodePath
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.stations.Station3D
import app.omniroute.santiago.stations.StationCatalog
import app.omniroute.santiago.stations.StationPoint
import app.omniroute.santiago.stations.StationRouter
import kante.v1.Quay
import kante.v1.QuayPrecision
import kante.v1.Walk
import kante.v1.WalkKind
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlin.math.abs

internal fun Quay.stationUic() =
    StationCatalog.uicOf(stationId) ?: StationCatalog.uicOf(sloid) ?: StationCatalog.uicOf(id)

internal fun Quay.stationRef(): StationRouter.StopRef? {
    val uic = stationUic() ?: return null
    if (StationRouter.platformKey(label).isEmpty()) return null
    return StationRouter.StopRef(uic, label, sectors.takeIf { it.isNotBlank() })
}

private fun Quay.bayTolerance(): Double? {
    if (!hasPos() || label.trim() !in setOf("", "-", "–", "—")) return null
    return when (precision) {
        QuayPrecision.QUAY_PRECISION_EDGE -> 3.0
        QuayPrecision.QUAY_PRECISION_UNSPECIFIED -> .25
        else -> null
    }
}

/** Many bus bays have no number. Use the surveyed timetable point
 * (`at`) as in the station router. The graph node itself may be some
 * distance away on the pavement. Never substitute a station centroid. */
internal fun Station3D.Model.unnumberedStop(q: Quay): Station3D.Stop? {
    val tolerance = q.bayTolerance() ?: return null
    val uic = q.stationUic() ?: return null
    val point = toLocal(q.pos.lat, q.pos.lon)
    return stops.singleOrNull {
        it.uic == uic && it.ref.isEmpty() && it.at != null && (it.at - point).length <= tolerance &&
            (!q.hasLevel() || abs(q.level - it.level) < .01)
    }
}

/** Pass each end separately to the 3D viewer. Two different stops can
 * share a concourse, but their platform labels are only unique per UIC. */
fun Quay.stationPoint(): StationPoint? {
    stationRef()?.let { return StationPoint.Platform(it.ref, it.uic, it.sector) }
    if (stationUic() == null || bayTolerance() == null || stationName.isBlank()) return null
    return StationPoint.Coordinate(pos.lat, pos.lon, level.takeIf { hasLevel() && it.isFinite() }?.toDouble(),
        label = stationName)
}

internal fun Station3D.Model.hasEndpoint(q: Quay): Boolean = when (val point = q.stationPoint()) {
    is StationPoint.Platform -> {
        val key = StationRouter.platformKey(point.ref)
        stops.any { it.uic == point.uic && StationRouter.platformKey(it.ref) == key }
    }
    is StationPoint.Coordinate -> {
        val stop = unnumberedStop(q)
        val at = toLocal(point.latitude, point.longitude)
        // The viewer takes a coordinate without a UIC, so check also for
        // nearby bays belonging to another stop before opening the route.
        stop != null && stops.singleOrNull {
            it.ref.isEmpty() && it.at != null && (it.at - at).length <= 3.0
        } == stop
    }
    else -> false
}

internal suspend fun canViewTransfer(context: Context, a: Quay, b: Quay): Boolean =
    withContext(Dispatchers.Default) {
        val index = StationCatalog.index(context)
        val key = a.stationUic()?.let(index.byUic::get) ?: return@withContext false
        if (index.key(a.stationId) != key || b.stationUic()?.let(index.byUic::get) != key)
            return@withContext false
        val model = StationCatalog.load(context, key).model
        model.hasEndpoint(a) && model.hasEndpoint(b)
    }

internal data class StationSection(val id: String, val from: StationPoint, val to: StationPoint)

/** Only the indoor part of a longer street walk belongs in the station
 * viewer. Never project a distant address onto a station floor. */
internal suspend fun stationSection(context: Context, walk: Walk): StationSection? =
    withContext(Dispatchers.Default) {
        val q = when (walk.kind) {
            WalkKind.WALK_KIND_ACCESS -> walk.to.quay
            WalkKind.WALK_KIND_EGRESS -> walk.from.quay
            else -> return@withContext null
        }
        val index = StationCatalog.index(context)
        val key = q.stationUic()?.let(index.byUic::get) ?: return@withContext null
        if (index.key(q.stationId) != key) return@withContext null
        StationCatalog.load(context, key).model.stationSection(walk)
    }

internal fun Station3D.Model.stationSection(walk: Walk): StationSection? {
    val incoming = when (walk.kind) {
        WalkKind.WALK_KIND_ACCESS -> true
        WalkKind.WALK_KIND_EGRESS -> false
        else -> return null
    }
    if (!walk.hasNetwork() || walk.approximate || walk.hasApproxStart() || walk.hasApproxEnd() ||
        walk.unmappedLevelChanges > 0 || walk.closedM > 0) return null
    val q = if (incoming) walk.to.quay else walk.from.quay
    if (q.stationId.isBlank() || !hasEndpoint(q)) return null
    val platform = q.stationPoint() ?: return null
    val day = swissDate(walk.dep).toString()
    val position = onGraph(walk, incoming, day) ?: approachOnGraph(walk, incoming, day)
        ?: entranceOn(walk, incoming, day) ?: return null
    return if (incoming) StationSection(q.stationId, position, platform)
        else StationSection(q.stationId, platform, position)
}

private fun Station3D.Model.onGraph(walk: Walk, incoming: Boolean, day: String): StationPoint? {
    if (if (incoming) walk.hasStartDoor() else walk.hasDoor()) return null
    val points = decodePath(walk.geometry)
    if (points.size < 2 || points.size != walk.levelsCount) return null
    val index = if (incoming) 0 else points.lastIndex
    val p = points[index]
    val end = if (incoming) walk.from else walk.to
    if (!end.hasPos() || !p.withinMetres(end.pos, 2.0)) return null
    val floor = walk.getLevels(index).takeIf { it.hasLevel() }?.level?.toDouble() ?: return null
    if (levels.none { it.id == floor }) return null
    val at = toLocal(p.lat, p.lon)
    val graph = StationRouter.prepare(this)
    val hit = StationRouter.snapToGraph(graph, at.x, at.y, floor, graph.closed(day).mask) ?: return null
    if (hit.dist > .25 || abs(hit.point.level - floor) > .01) return null
    val label = end.name.ifBlank { if (incoming) "Start" else "Destination" }
    return StationPoint.Coordinate(p.lat, p.lon, floor, label)
}

/** Reopen the actual start of an indoor leg when an exact street walk reached an
 * open platform path instead of a named entrance. Require a matching step boundary. */
private fun Station3D.Model.approachOnGraph(walk: Walk, incoming: Boolean, day: String): StationPoint? {
    if (!incoming || !walk.from.hasPos() || walk.hasStartDoor() || walk.from.hasQuay()) return null
    val entry = streetJoin(walk.from.pos, day) ?: return null
    val points = decodePath(walk.geometry)
    if (points.size != walk.levelsCount || points.size < 3) return null
    val cut = walk.stepsList.firstOrNull {
        val i = it.from
        if (i <= 0 || i >= points.lastIndex) return@firstOrNull false
        val level = walk.getLevels(i)
        level.hasLevel() && abs(level.level) < .01 &&
            (toLocal(points[i].lat, points[i].lon) - entry.xy).length < .25
    }?.from ?: return null
    return StationPoint.Coordinate(points[cut].lat, points[cut].lon, walk.getLevels(cut).level.toDouble(),
        label = "Start")
}

private fun Station3D.Model.entranceOn(walk: Walk, incoming: Boolean, day: String): StationPoint? {
    val join = StationEntrance.find(this, walk, incoming, StationRouter.Prefs(day = day), forViewer = true)
        ?: return null
    val entrance = entrances.firstOrNull { it.node == join.endpoint.index && it.closed?.active(day) != true }
        ?: return null
    if (entrance.name.isNotBlank() && entrances.count { it.name.equals(entrance.name, ignoreCase = true) } == 1)
        return StationPoint.Entrance(entrance.name)
    val node = graph.nodes[entrance.node]
    val (lat, lon) = toLatLng(node.xy)
    return StationPoint.Coordinate(lat, lon, node.level, entrance.name.ifBlank { "Entrance" })
}
