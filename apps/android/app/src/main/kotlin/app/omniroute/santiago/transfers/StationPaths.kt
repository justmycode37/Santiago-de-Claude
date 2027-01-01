package app.omniroute.santiago.transfers

import app.omniroute.santiago.journeys.swissDate
import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.StationWire
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.decodePath
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.stations.Station3D
import app.omniroute.santiago.stations.StationRouter
import app.omniroute.santiago.stations.StationRouter.Endpoint
import kante.v1.Coord
import kante.v1.PlanOptions
import kante.v1.Stairs
import kante.v1.StopCall
import kante.v1.Walk
import kante.v1.WalkPoint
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

/**
 * [gaps]: ends at a platform that the model does not have. Only a street walk from there to the platform completes it.
 */
internal data class StationPath(val walk: Walk, val notice: String? = null, val gaps: List<PlatformGap> = emptyList()) :
    StationDecision

/** Where the way inside a station begins ([before]) or ends, short of the platform. */
internal data class PlatformGap(val before: Boolean, val edge: Coord)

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
    return rules.access(Endpoint.Position(at), day)?.join
}

/**
 * Resolve the *current* boarding points from the rides on either side of a walk. Both UICs can be different, e.g. the
 * railway station and its tram stop. A similar name at a different station is never enough to select its graph.
 */
internal class StationPaths(
    private val byUic: Map<String, String>,
    private val load: suspend (String) -> Station3D.Model?,
) {
    private data class End(val point: Endpoint, val spot: Coord? = null) {
        fun inModel(model: Station3D.Model): Endpoint {
            if (point !is Endpoint.Stop || spot == null) return point
            val at = model.toLocal(spot.lat, spot.lon)
            return point.copy(ref = point.ref.copy(at = at), fallback = at)
        }
    }

    private fun StopCall?.modelUic(): String? {
        val q = this?.takeIf { it.hasQuay() }?.quay ?: return null
        if (q.stationId.isBlank() && q.sloid.isBlank() && q.id.isBlank()) return null
        return q.stationUic()
    }

    private fun facts(call: StopCall?, uic: String?, key: String?, outer: WalkPoint): StationWire.Evidence {
        val q = call?.quay
        val p = q?.pos?.takeIf { q.hasPos() } ?: outer.pos.takeIf { outer.hasPos() && !outer.changed(call) }
        val outside = p?.let { StationWire.Position(it.lat, it.lon) }
        return q?.evidence(key, outside, uic) ?: StationWire.Evidence(outside = outside)
    }

    private fun StationWire.Endpoint.numbered(): End? {
        val ref = reference ?: return null
        val spot = position?.takeIf { spot }?.let { coord(it.lat, it.lon) }
        return End(Endpoint.Stop(StationRouter.StopRef(uic, ref, sector), number = number), spot = spot)
    }

    private data class Query(val key: String, val from: End, val to: End, val prefs: StationRouter.Prefs)

    // A single response often lists the same change on several departures.
    // Scope this to that batch, so a GPS location is never kept in a global cache.
    private val routes = mutableMapOf<Query, StationDecision?>()

    suspend fun find(
        original: Walk,
        before: StopCall?,
        after: StopCall?,
        options: PlanOptions,
        departure: Int,
        allowStreet: Boolean,
    ): StationDecision? {
        if (byUic.isEmpty()) return null
        val fromUic = before.modelUic()
        val toUic = after.modelUic()
        val fromKey = fromUic?.let(byUic::get)?.takeIf { it.isNotEmpty() }
        val toKey = toUic?.let(byUic::get)?.takeIf { it.isNotEmpty() }
        // StationWire.transfer returns null unless at least one end maps to a model key.
        if (fromKey == null && toKey == null) return null
        val from = before?.quay
        val to = after?.quay
        val selection =
            StationWire.transfer(
                StationWire.Transfer(
                    change = before != null && after != null,
                    from = facts(before, fromUic, fromKey, original.from),
                    to = facts(after, toUic, toKey, original.to),
                ),
            ) ?: return null
        val key = selection.key
        val prefs = options.stationPrefs(departure)
        val a = selection.from.takeUnless { it.outside }
        val b = selection.to.takeUnless { it.outside }
        val start = a?.numbered()
        val finish = b?.numbered()
        // A platform pair occurs repeatedly in a batch. A cache hit avoids
        // even loading the model, which may already have been evicted.
        if (start != null && finish != null) {
            if (start == finish) return null
            val known = Query(key, start, finish, prefs)
            if (known in routes) return routes[known]
        }
        val model = load(key)?.takeIf { it.key == key } ?: return null
        currentCoroutineContext().ensureActive()
        val first = start ?: a?.let { model.bay(it) ?: return null }
        val last = finish ?: b?.let { model.bay(it) ?: return null }
        if (first == last) return null
        if (first != null && last != null) return route(model, Query(key, first, last, prefs))

        // Of the two ends, exactly one lies outside this model. It is a
        // place or a stop on a separate network, e.g. the bus down the road.
        val incoming = a == null
        val outer = if (incoming) original.from else original.to
        val call = if (incoming) before else after
        val outerMoved = outer.changed(call)
        val outerPoint = (if (incoming) selection.from else selection.to).position ?: return null
        val point = coord(outerPoint.lat, outerPoint.lon)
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
                        return result.copy(walk = it)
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
        val floor = if (incoming) original.levelsList.firstOrNull() else original.levelsList.lastOrNull()
        val access =
            model.rules.access(
                Endpoint.Position(
                    model.toLocal(point.lat, point.lon),
                    number = floor?.takeIf { it.hasLevel() }?.level?.toDouble(),
                ),
                day,
            ) ?: return warning
        val direct = call == null && near && exact && !outer.hasQuay()
        if (direct) {
            access.direct
                ?.let { via(it) }
                ?.let {
                    return it
                }
        }
        if (!allowStreet) return warning

        // A station search point can be above a concourse. Forcing the walk
        // through a named door can send someone out of the station and back in.
        // PlanWalk must actually reach the model path on the same level.
        if (incoming && direct) {
            val entry = access.join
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
        for (node in access.doors) {
            currentCoroutineContext().ensureActive()
            when (val result = via(Endpoint.Node(node))) {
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
            model.rules.route(query.from.inModel(model), query.to.inModel(model), query.prefs.copy(timed = true))
                ?: return null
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
        if (choice != "walk") return null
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
        return StationPath(walk, notice, gaps(query, route, walk))
    }

    private fun gaps(query: Query, route: StationRouter.Route, walk: Walk): List<PlatformGap> {
        val line = decodePath(walk.geometry)
        fun gap(before: Boolean, end: End, found: Boolean): PlatformGap? {
            val spot = end.spot?.takeUnless { found } ?: return null
            val edge = if (before) line.first() else line.last()
            val platform = StationWire.Position(spot.lat, spot.lon)
            val link =
                StationWire.link(
                    StationWire.Link(
                        before = before,
                        edge = StationWire.Position(edge.lat, edge.lon),
                        engine = platform,
                        place = false,
                        platform = false,
                        ride = platform,
                    ),
                )
            return if (link?.join == false) null else PlatformGap(before, edge)
        }
        return listOfNotNull(
            gap(true, query.from, route.fromStop != null),
            gap(false, query.to, route.toStop != null),
        )
    }

    private fun Station3D.Model.bay(q: StationWire.Endpoint): End? {
        if (!rules.has(q)) return null
        val at = q.position?.let { toLocal(it.lat, it.lon) } ?: return null
        return End(Endpoint.Position(at, number = q.number, uic = q.uic, tolerance = q.tolerance))
    }

    private fun Endpoint.requiresSector() = this is Endpoint.Stop && !ref.sector.isNullOrBlank()

    private fun Coord.near(other: Coord) = abs(lat - other.lat) < 0.01 && abs(lon - other.lon) < 0.015
}
