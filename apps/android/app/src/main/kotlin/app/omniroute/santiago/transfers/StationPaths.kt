package app.omniroute.santiago.transfers

import app.omniroute.santiago.journeys.swissDate
import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.stations.Station3D
import app.omniroute.santiago.stations.StationRouter
import app.omniroute.santiago.stations.StationRouter.Endpoint
import app.omniroute.santiago.stations.XYL
import app.omniroute.santiago.stations.route
import kante.v1.Coord
import kante.v1.PlanOptions
import kante.v1.Quay
import kante.v1.QuayPrecision
import kante.v1.Stairs
import kante.v1.StopCall
import kante.v1.Walk
import kotlin.math.abs
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import org.json.JSONObject

internal fun PlanOptions.stationPrefs(departure: Int): StationRouter.Prefs {
    val speed = walkSpeed.takeIf { hasWalkSpeed() && it in 0.4f..3f }
    val raw =
        JSONObject()
            .put("walkKmh", speed?.let { it * 3.6 })
            .put("stepFree", stairs == Stairs.STAIRS_NEVER)
            .put("fewerStairs", stairs == Stairs.STAIRS_AVOID)
            .put("noEscalators", hasEscalators() && !escalators)
            .put("wheelchair", wheelchair)
    val resolved =
        checkNotNull(Rules.ask(RuleName.PREFERENCES, JSONObject().put("saved", raw)) as? JSONObject) {
            "Station routing requires the local Rust preferences"
        }
    val effective = resolved.getJSONObject("effective")
    // Recover the exact pace behind a rounded PlanOptions speed, keeping custom speeds intact.
    val preset = resolved.getJSONObject("options").getDouble("walkSpeed").toFloat()
    return StationRouter.Prefs(
        stepFree = effective.getBoolean("stepFree"),
        fewerStairs = effective.getBoolean("fewerStairs"),
        noEscalators = effective.getBoolean("noEscalators"),
        wheelchair = wheelchair,
        walkKmh =
            if (speed != null && speed != preset) speed * 3.6 else resolved.getJSONObject("saved").getDouble("walkKmh"),
        day = swissDate(departure).toString(),
    )
}

internal sealed interface StationDecision

internal data class StationPath(val walk: Walk, val notice: String? = null) : StationDecision

internal data class StationWarning(val text: String) : StationDecision

internal data class StationApproach(
    val inside: StationPath,
    val incoming: Boolean,
    val onPath: Boolean = false,
) : StationDecision

/**
 * Match the street-level point used by the station viewer for a free position. This is a candidate for an exact
 * connecting walk, never a replacement for one.
 */
internal fun Station3D.Model.streetJoin(point: Coord, day: String): Endpoint.Position? {
    val at = toLocal(point.lat, point.lon)
    val prepared = StationRouter.prepare(this)
    val hit = prepared.rules.snap(at, null, day) ?: return null
    if (prepared.kind[hit.edge] != StationRouter.WALK || abs(hit.point.level) >= .01) return null
    val link = JSONObject().put("platform", false).put("gapM", hit.dist)
    if ((Rules.ask(RuleName.WAYS, JSONObject().put("street", link)) as? JSONObject)?.optBoolean("join") != true)
        return null
    return Endpoint.Position(hit.point.xy, hit.point.level)
}

/**
 * Resolve the *current* boarding points from the rides on either side of a walk. Both UICs can be different, e.g. the
 * railway station and its tram stop. A similar name at a different station is never enough to select its graph.
 */
internal class StationPaths(
    private val byUic: Map<String, String>,
    private val load: suspend (String) -> Station3D.Model?,
) {
    private data class End(val point: Endpoint, val unnumberedUic: String? = null, val spot: Coord? = null) {
        fun inModel(model: Station3D.Model): Endpoint {
            if (point !is Endpoint.Stop || spot == null) return point
            return point.copy(ref = point.ref.copy(at = model.toLocal(spot.lat, spot.lon)))
        }
    }

    private fun facts(q: Quay?, outside: Boolean) =
        JSONObject()
            .put("key", q?.stationUic()?.let(byUic::get))
            .put("platform", q?.stationRef() != null)
            .put("position", q?.hasPos() == true)
            .put("edge", q?.precision == QuayPrecision.QUAY_PRECISION_EDGE)
            .put("outside", outside || q?.hasPos() == true)

    private fun Quay.numbered(source: String) =
        stationRef()?.let { End(Endpoint.Stop(it), spot = pos.takeIf { source == "spot" }) }

    private data class Query(val key: String, val from: End, val to: End, val prefs: StationRouter.Prefs)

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
        val ends =
            JSONObject().put("from", facts(from, original.from.hasPos())).put("to", facts(to, original.to.hasPos()))
        val selection = Rules.ask(RuleName.WAYS, JSONObject().put("transfer", ends)) as? JSONObject ?: return null
        val key = selection.getString("key")
        val a = from.takeUnless { selection.getString("from") == "outside" }
        val b = to.takeUnless { selection.getString("to") == "outside" }
        val start = a?.numbered(selection.getString("from"))
        val finish = b?.numbered(selection.getString("to"))
        // A platform pair occurs repeatedly in a batch. A cache hit avoids
        // even loading the model, which may already have been evicted.
        if (start != null && finish != null) {
            if (start == finish) return null
            val known = Query(key, start, finish, prefs)
            if (known in routes) return routes[known]
        }
        val model = load(key)?.takeIf { it.key == key } ?: return null
        currentCoroutineContext().ensureActive()
        val first = start ?: a?.let { model.unnumbered(it) ?: return null }
        val last = finish ?: b?.let { model.unnumbered(it) ?: return null }
        if (first == last) return null
        if (first != null && last != null) return route(model, Query(key, first, last, prefs))

        // Of the two ends, exactly one lies outside this model. It is a
        // place or a stop on a separate network, e.g. the bus down the road.
        val incoming = a == null
        val outer = if (incoming) original.from else original.to
        val call = if (incoming) before else after
        val outerMoved = outer.changed(call)
        val point =
            call?.quay?.takeIf { it.hasPos() }?.pos ?: outer.pos.takeIf { outer.hasPos() && !outerMoved } ?: return null
        val stop = if (incoming) to else from
        val near = stop?.hasPos() != true || point.near(stop.pos)
        if (!near && !original.hasNetwork() && !allowStreet) return null
        fun via(entry: Endpoint) = route(model, Query(key, first ?: End(entry), last ?: End(entry), prefs))

        // Preserve existing, complete directions ending at a known entrance.
        val join = if (outerMoved) null else StationEntrance.find(model, original, incoming, prefs)
        var warning: StationWarning? = null
        if (join != null) {
            when (val result = via(join.endpoint)) {
                is StationPath ->
                    join.section.join(result.walk)?.let {
                        return StationPath(it, result.notice)
                    }
                is StationWarning -> warning = result
                else -> Unit
            }
        }
        // A position already on a mapped indoor path needs no outside link.
        // Never snap places with doors, guessed ends, or other platforms.
        val exact =
            !original.approximate &&
                if (incoming) !original.hasApproxStart() && !original.hasStartDoor()
                else !original.hasApproxEnd() && !original.hasDoor() && !original.noStepFreeDoor
        val day = prefs.day ?: StationRouter.today()
        if (call == null && near && exact && !outer.hasQuay()) {
            model
                .position(point, original, incoming, day)
                ?.let { via(it) }
                ?.let {
                    return it
                }
        }
        if (!allowStreet) return warning

        // A station search point can be above a concourse. Forcing the walk
        // through a named door can send someone out of the station and back in.
        // PlanWalk must actually reach the model path on the same level.
        if (incoming && call == null && near && exact && !outer.hasQuay()) {
            val entry = model.streetJoin(point, day)
            if (entry != null) {
                when (val result = via(entry)) {
                    is StationPath -> return StationApproach(result, incoming = true, onPath = true)
                    is StationWarning -> if (warning == null) warning = result
                    else -> Unit
                }
            }
        }

        // PlanWalk's exact point is at street level. Pick a surveyed, open
        // entrance with a real graph node. If it cannot be reached under this
        // profile, try the next closest before falling back to the old walk.
        val at = model.toLocal(point.lat, point.lon)
        val entries =
            model.entrances
                .asSequence()
                .filter { e ->
                    val node = model.graph.nodes.getOrNull(e.node) ?: return@filter false
                    e.level == 0.0 &&
                        node.level == 0.0 &&
                        (node.xy - e.xy).length <= 2.0 &&
                        e.closed?.active(day) != true
                }
                .sortedBy { (it.xy - at).length }
                .distinctBy { it.node }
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
        if (query in routes) routes[query]
        else
            resolve(model, query).also {
                if (routes.size < 60) routes[query] = it
            }

    private fun resolve(model: Station3D.Model, query: Query): StationDecision? {
        val route =
            StationRouter.route(model, query.from.inModel(model), query.to.inModel(model), query.prefs) ?: return null
        // An incomplete route can end before the actual platform, so read
        // its warning before requiring both graph endpoints to be present.
        val path =
            JSONObject()
                .put("blocked", route.blocked)
                .put("same", route.same)
                .put("points", route.points.size)
                .put("relaxed", route.relaxed.isNotEmpty())
                .put("withNotice", false)
        val choice = Rules.ask(RuleName.WAYS, JSONObject().put("path", path))
        if (choice == "closed") {
            // A route notice can describe a partial path through closed
            // space. Only its closure facts apply to the engine walk kept.
            val facts =
                route.closed.mapNotNull { it.note?.takeIf(String::isNotBlank) }.distinct().take(2).joinToString(" ")
            return StationWarning(facts.ifBlank { "A closure affects this station walk." })
        }
        if (choice == "warning")
            return StationWarning(
                when {
                    query.prefs.wheelchair ->
                        "No wheelchair route confirmed in the station model. Check the suggested walk."
                    query.prefs.stepFree ->
                        "No step-free route confirmed in the station model. Check the suggested walk."
                    else -> "The station model has no route without escalators. Check the suggested walk."
                },
            )
        if (
            choice != "walk" ||
                !query.from.matches(model, route.fromStop, route.points.first()) ||
                !query.to.matches(model, route.toStop, route.points.last())
        )
            return null
        val walk = stationWalk(model, route) ?: return null
        val timing =
            when {
                query.from.point.requiresSector() && route.fromSectors.isNullOrEmpty() ||
                    query.to.point.requiresSector() && route.toSectors.isNullOrEmpty() ->
                    "The exact platform sector is not mapped. Allow extra time on the platform."
                route.fromAssumed?.sector != null -> "Walking time is measured ${route.fromAssumed.text}."
                else -> null
            }
        val notice = listOfNotNull(route.notice, timing).joinToString(" ").ifBlank { null }
        return StationPath(walk, notice)
    }

    private fun Station3D.Model.unnumbered(q: Quay): End? {
        val bay = unnumberedStop(q) ?: return null
        return End(Endpoint.Position(requireNotNull(bay.at), bay.level), bay.uic)
    }

    private fun Endpoint.requiresSector() = this is Endpoint.Stop && !ref.sector.isNullOrBlank()

    private fun Coord.near(other: Coord) = abs(lat - other.lat) < 0.01 && abs(lon - other.lon) < 0.015

    private fun Station3D.Model.position(point: Coord, walk: Walk, start: Boolean, day: String): Endpoint? {
        val floor = if (start) walk.levelsList.firstOrNull() else walk.levelsList.lastOrNull()
        val at = toLocal(point.lat, point.lon)
        if (floor != null && floor.hasLevel()) {
            val level = levels.firstOrNull { abs(it.id - floor.level) < .01 } ?: return null
            return Endpoint.Position(at, level.id)
        }
        // An address pin could be above an underpass or below a platform.
        // With no floor information, only start at a surveyed street entrance.
        val entrance =
            entrances.firstOrNull { e ->
                val node = graph.nodes.getOrNull(e.node) ?: return@firstOrNull false
                e.level == 0.0 &&
                    node.level == e.level &&
                    e.closed?.active(day) != true &&
                    (e.xy - at).length <= 2.0 &&
                    (node.xy - at).length <= 2.0
            } ?: return null
        return Endpoint.Node(entrance.node)
    }

    // StationRouter also supports an approximate search in the 3D explorer.
    // For a timed transfer use only a verified platform or a position within
    // the web planner's 2 m join tolerance, on its actual floor if supplied.
    private fun End.matches(model: Station3D.Model, stop: Station3D.Stop?, at: XYL): Boolean =
        when (point) {
            is Endpoint.Stop ->
                stop != null &&
                    stop.uic == point.ref.uic &&
                    StationRouter.platformKey(stop.ref) == StationRouter.platformKey(point.ref.ref)
            is Endpoint.Position ->
                if (unnumberedUic != null)
                    stop?.uic == unnumberedUic && stop.ref.isEmpty() && stop.at == point.xy && stop.level == point.level
                else (at.xy - point.xy).length <= 2.0 && point.level?.let { abs(at.level - it) < .01 } == true
            is Endpoint.Node ->
                model.graph.nodes.getOrNull(point.index)?.let {
                    at.level == it.level && (at.xy - it.xy).length < .05
                } == true
            else -> false
        }
}
