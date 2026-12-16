package app.omniroute.santiago.transfers

import app.omniroute.santiago.journeys.swissDate
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.stations.Station3D
import app.omniroute.santiago.stations.StationCatalog
import app.omniroute.santiago.stations.StationRouter
import app.omniroute.santiago.stations.StationRouter.Endpoint
import app.omniroute.santiago.stations.StationRouter.StopRef
import app.omniroute.santiago.stations.XYL
import app.omniroute.santiago.stations.route
import kante.v1.Coord
import kante.v1.PlanOptions
import kante.v1.Quay
import kante.v1.Stairs
import kante.v1.StopCall
import kante.v1.Walk
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlin.math.abs

internal fun PlanOptions.stationPrefs(departure: Int) = StationRouter.Prefs(
    stepFree = stairs == Stairs.STAIRS_NEVER || wheelchair,
    fewerStairs = stairs == Stairs.STAIRS_AVOID,
    noEscalators = hasEscalators() && !escalators,
    wheelchair = wheelchair,
    walkKmh = walkSpeed.takeIf { hasWalkSpeed() && it in 0.4f..3f }?.let { it * 3.6 } ?: StationRouter.Time.WALK_KMH,
    day = swissDate(departure).toString(),
)

internal sealed interface StationDecision
internal data class StationPath(val walk: Walk, val notice: String? = null) : StationDecision
internal data class StationWarning(val text: String) : StationDecision
internal data class StationApproach(val inside: StationPath, val incoming: Boolean) : StationDecision

/**
 * Resolve the *current* boarding points from the rides on either side of a
 * walk. Both UICs can be different, e.g. the railway station and its tram stop.
 * A similar name at a different station is never enough to select its graph.
 */
internal class StationPaths(
    private val byUic: Map<String, String>,
    private val load: suspend (String) -> Station3D.Model?,
) {
    private data class Query(val key: String, val from: Endpoint, val to: Endpoint, val prefs: StationRouter.Prefs)

    // A single response often lists the same change on several departures.
    // Scope this to that batch, so a GPS location is never kept in a global cache.
    private val routes = mutableMapOf<Query, StationDecision?>()

    suspend fun find(
        original: Walk,
        before: StopCall?,
        after: StopCall?,
        prefs: StationRouter.Prefs,
        allowStreet: Boolean,
    ): StationDecision? {
        val from = before?.quay
        val to = after?.quay
        val ka = from?.uic()?.let(byUic::get)
        val kb = to?.uic()?.let(byUic::get)
        val key = kb ?: ka ?: return null
        val a = if (ka == key) platform(from ?: return null) ?: return null else null
        val b = if (kb == key) platform(to ?: return null) ?: return null else null
        if (a == b) return null
        // A platform pair occurs repeatedly in a batch. A cache hit avoids
        // even loading the model, which may already have been evicted.
        if (a != null && b != null) {
            val query = Query(key, Endpoint.Stop(a), Endpoint.Stop(b), prefs)
            if (query in routes) return routes[query]
            val model = load(key)?.takeIf { it.key == key } ?: return null
            currentCoroutineContext().ensureActive()
            return route(model, query)
        }

        // Of the two ends, exactly one lies outside this model. It is a
        // place or a stop on a separate network, e.g. the bus down the road.
        val incoming = a == null
        val outer = if (incoming) original.from else original.to
        val call = if (incoming) before else after
        val outerMoved = outer.changed(call)
        val point = call?.quay?.takeIf { it.hasPos() }?.pos
            ?: outer.pos.takeIf { outer.hasPos() && !outerMoved } ?: return null
        val stop = if (incoming) to else from
        val near = stop?.hasPos() != true || point.near(stop.pos)
        if (!near && !original.hasNetwork() && !allowStreet) return null
        val model = load(key)?.takeIf { it.key == key } ?: return null
        currentCoroutineContext().ensureActive()
        fun via(entry: Endpoint) = route(model, Query(key,
            a?.let { Endpoint.Stop(it) } ?: entry, b?.let { Endpoint.Stop(it) } ?: entry, prefs))

        // Preserve existing, complete directions ending at a known entrance.
        val join = if (outerMoved) null else StationEntrance.find(model, original, incoming, prefs)
        var warning: StationWarning? = null
        if (join != null) {
            when (val result = via(join.endpoint)) {
                is StationPath -> join.section.join(result.walk)?.let { return StationPath(it, result.notice) }
                is StationWarning -> warning = result
                else -> Unit
            }
        }
        // A position already on a mapped indoor path needs no outside link.
        // Never snap places with doors, guessed ends, or other platforms.
        val exact = !original.approximate && if (incoming)
            !original.hasApproxStart() && !original.hasStartDoor()
        else !original.hasApproxEnd() && !original.hasDoor() && !original.noStepFreeDoor
        if (call == null && near && exact && !outer.hasQuay()) {
            via(model.position(point, original, incoming))?.let { return it }
        }
        if (!allowStreet) return warning

        // PlanWalk's exact point is at street level. Pick a surveyed, open
        // entrance with a real graph node. If it cannot be reached under this
        // profile, try the next closest before falling back to the old walk.
        val at = model.toLocal(point.lat, point.lon)
        val day = prefs.day ?: StationRouter.today()
        val entries = model.entrances.asSequence().filter { e ->
            val node = model.graph.nodes.getOrNull(e.node) ?: return@filter false
            e.level == 0.0 && node.level == 0.0 && (node.xy - e.xy).length <= 2.0 &&
                e.closed?.active(day) != true
        }.sortedBy { (it.xy - at).length }.distinctBy { it.node }.take(3)
        for (entry in entries) {
            currentCoroutineContext().ensureActive()
            when (val result = via(Endpoint.Node(entry.node))) {
                is StationPath -> return StationApproach(result, incoming)
                is StationWarning -> if (warning == null) warning = result
                else -> Unit
            }
        }
        return warning
    }

    private fun route(model: Station3D.Model, query: Query): StationDecision? =
        if (query in routes) routes[query] else resolve(model, query).also {
            if (routes.size < 60) routes[query] = it
        }

    private fun resolve(model: Station3D.Model, query: Query): StationDecision? {
        val route = StationRouter.route(model, query.from, query.to, query.prefs) ?: return null
        // An incomplete route can end before the actual platform, so read
        // its warning before requiring both graph endpoints to be present.
        if (route.incomplete || route.throughClosed || route.closed.any { it.what == "stop" || it.what == "entrance" }) {
            return StationWarning(route.notice ?: "A closure affects this station walk.")
        }
        if (route.relaxed.isNotEmpty()) return StationWarning(when {
            query.prefs.wheelchair -> "No wheelchair route confirmed in the station model. Check the suggested walk."
            query.prefs.stepFree -> "No step-free route confirmed in the station model. Check the suggested walk."
            else -> "The station model has no route without escalators. Check the suggested walk."
        })
        if (route.points.isEmpty() ||
            !query.from.matches(model, route.fromStop, route.points.first()) ||
            !query.to.matches(model, route.toStop, route.points.last())) return null
        val walk = stationWalk(model, route) ?: return null
        return StationPath(walk, route.notice)
    }

    private fun Quay.uic() = StationCatalog.uicOf(stationId) ?: StationCatalog.uicOf(sloid) ?: StationCatalog.uicOf(id)

    private fun platform(q: Quay): StopRef? {
        val uic = q.uic() ?: return null
        if (StationRouter.platformKey(q.label).isEmpty()) return null
        return StopRef(uic, q.label, q.sectors.takeIf { it.isNotBlank() })
    }

    private fun Coord.near(other: Coord) = abs(lat - other.lat) < 0.01 && abs(lon - other.lon) < 0.015

    private fun Station3D.Model.position(point: Coord, walk: Walk, start: Boolean): Endpoint.Position {
        val floor = if (start) walk.levelsList.firstOrNull() else walk.levelsList.lastOrNull()
        return Endpoint.Position(toLocal(point.lat, point.lon), floor?.takeIf { it.hasLevel() }?.level?.toDouble())
    }

    // StationRouter also supports an approximate search in the 3D explorer.
    // For a timed transfer use only a verified platform or a position within
    // the web planner's 2 m join tolerance, on its actual floor if supplied.
    private fun Endpoint.matches(model: Station3D.Model, stop: Station3D.Stop?, at: XYL): Boolean = when (this) {
        is Endpoint.Stop -> stop != null && stop.uic == ref.uic &&
            StationRouter.platformKey(stop.ref) == StationRouter.platformKey(ref.ref)
        is Endpoint.Position -> (at.xy - xy).length <= 2.0 && abs(at.level - (level ?: 0.0)) < .01
        is Endpoint.Node -> model.graph.nodes.getOrNull(index)?.let {
            at.level == it.level && (at.xy - it.xy).length < .05
        } == true
        else -> false
    }
}
