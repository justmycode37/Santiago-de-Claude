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
        from: Quay?,
        to: Quay?,
        prefs: StationRouter.Prefs,
    ): StationDecision? {
        val a = from?.let { platform(it) ?: return null }
        val b = to?.let { platform(it) ?: return null }
        val key = byUic[b?.uic ?: a?.uic ?: return null] ?: return null
        if (a != null && (byUic[a.uic] != key || a == b)) return null
        // A position between stations is not an entrance. Do not route across
        // missing pieces by joining a faraway point to the closest graph edge.
        val start = if (a == null) original.from.pos.takeIf { original.from.hasPos() } ?: return null else null
        val finish = if (b == null) original.to.pos.takeIf { original.to.hasPos() } ?: return null else null
        val near = when {
            start != null && to != null && to.hasPos() -> start.near(to.pos)
            finish != null && from != null && from.hasPos() -> finish.near(from.pos)
            else -> true
        }
        if (!near && !original.hasNetwork()) return null
        val model = load(key) ?: return null
        if (model.key != key) return null
        currentCoroutineContext().ensureActive()
        val join = if (a == null || b == null) StationEntrance.find(model, original, a == null, prefs) else null
        // Do not drop a building entrance or turn an unverified stretch at
        // the traveller's end into an apparently confirmed accessible route.
        if (join == null && (!near || start != null && (original.approximate || original.hasApproxStart() ||
                original.hasStartDoor()) || finish != null && (original.approximate || original.hasApproxEnd() ||
                original.hasDoor() || original.noStepFreeDoor))) return null
        val first = a?.let { Endpoint.Stop(it) } ?: join?.endpoint ?: model.position(requireNotNull(start), original, true)
        val last = b?.let { Endpoint.Stop(it) } ?: join?.endpoint ?: model.position(requireNotNull(finish), original, false)
        val query = Query(key, first, last, prefs)
        val result = if (query in routes) routes[query] else resolve(model, query).also {
            if (routes.size < 60) routes[query] = it
        }
        if (join != null && result is StationPath)
            return join.join(result.walk)?.let { StationPath(it, result.notice) }
        return result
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
            !query.from.matches(route.fromStop, route.points.first()) ||
            !query.to.matches(route.toStop, route.points.last())) return null
        val walk = stationWalk(model, route) ?: return null
        return StationPath(walk, route.notice)
    }

    private fun platform(q: Quay): StopRef? {
        val uic = StationCatalog.uicOf(q.stationId) ?: StationCatalog.uicOf(q.sloid)
            ?: StationCatalog.uicOf(q.id) ?: return null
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
    private fun Endpoint.matches(stop: Station3D.Stop?, at: XYL): Boolean = when (this) {
        is Endpoint.Stop -> stop != null && stop.uic == ref.uic &&
            StationRouter.platformKey(stop.ref) == StationRouter.platformKey(ref.ref)
        is Endpoint.Position -> (at.xy - xy).length <= 2.0 && abs(at.level - (level ?: 0.0)) < .01
        else -> false
    }
}
