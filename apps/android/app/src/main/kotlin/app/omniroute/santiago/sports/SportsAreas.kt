package app.omniroute.santiago.sports

import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import org.json.JSONArray
import org.json.JSONObject

internal fun LngLat.trailPoint() = JSONArray().put(lon).put(lat)

internal fun AreaInfo.trailBounds() = JSONArray().put(west).put(south).put(east).put(north)

internal fun <T> List<T>.trailOrder(key: String, request: Any): List<T> {
    val indices = Rules.ask(RuleName.TRAILS, JSONObject().put(key, request)) as JSONArray
    return List(indices.length()) { get(indices.getInt(it)) }
}

internal fun List<Route>.routeOptions(ski: Boolean): List<Route> {
    val routes = JSONArray(map { JSONArray().put(it.s).put(it.hardest) })
    return trailOrder("options", JSONObject().put("ski", ski).put("routes", routes))
}

/** The areas whose boxes, widened by REACH_M, hold a point: those a route to it is planned in, once loaded. */
internal fun areasHolding(list: List<AreaInfo>, at: LngLat, marginM: Double = REACH_M): List<AreaInfo> = list.filter {
    it.contains(at.lon, at.lat, marginM)
}

/**
 * The areas a route is planned in, once those named have been asked for: `near`, the loaded ones of those holding the
 * end (`at`, best first), the one tapped first (also when its box misses the end); `lost`, those that did not load.
 */
internal fun <A> loadedThere(
    named: List<A>,
    has: (A) -> Boolean,
    at: List<A>,
    tapped: A? = null,
): Pair<List<A>, List<A>> {
    val near = (listOfNotNull(tapped) + at.filter { it != tapped }).filter(has)
    return near to named.filter { !has(it) }
}

private fun attempts(
    near: List<AreaInfo>,
    lost: List<AreaInfo>,
    start: LngLat?,
    you: LngLat?,
    marginM: Double,
): JSONObject {
    val request =
        JSONObject()
            .put("near", JSONArray(near.map { it.trailBounds() }))
            .put("lost", JSONArray(lost.map { it.trailBounds() }))
            .put("start", start?.trailPoint())
            .put("you", you?.trailPoint())
            .put("margin", marginM / M_PER_DEG)
    return Rules.ask(RuleName.TRAILS, JSONObject().put("areas", request)) as JSONObject
}

internal fun triedIn(near: List<AreaInfo>, start: LngLat?, you: LngLat?, marginM: Double = REACH_M): List<AreaInfo> {
    val order = attempts(near, emptyList(), start, you, marginM).getJSONArray("order")
    return List(order.length()) { near[order.getInt(it)] }
}

/**
 * Where a route asked now starts is outside the areas there: the journey there first; on the slopes only from a start
 * in them.
 */
internal data class StartOn(val outside: Boolean, val on: Boolean)

internal fun startOn(
    list: List<AreaInfo>,
    start: LngLat?,
    tripStart: LngLat?,
    you: LngLat?,
    marginM: Double = REACH_M,
): StartOn {
    val request =
        JSONObject()
            .put("bounds", JSONArray(list.map { it.trailBounds() }))
            .put("start", start?.trailPoint())
            .put("trip", tripStart?.trailPoint())
            .put("you", you?.trailPoint())
            .put("margin", marginM / M_PER_DEG)
    val choice = Rules.ask(RuleName.TRAILS, JSONObject().put("start", request)) as JSONObject
    return StartOn(choice.getBoolean("outside"), choice.getBoolean("on"))
}

/** The area a route was found in, where it starts (null: no start there) and its options. */
internal class Picked<R>(val area: AreaInfo, val from: Endpoint?, val options: List<R>)

/**
 * Of the areas loaded at the end (`near`, best first), the first with a way there, those holding the start (else your
 * position) before the others. A start picked is the start: only the areas holding it are tried, never your position in
 * its place. Null when no area is loaded, or one that failed to load (`lost`) holds the start: the connection or the
 * files are to blame, not the runs.
 */
internal fun <R> pickArea(
    near: List<AreaInfo>,
    lost: List<AreaInfo>,
    start: Endpoint?,
    you: LngLat?,
    marginM: Double = REACH_M,
    route: (AreaInfo, LngLat) -> List<R>,
): Picked<R>? {
    val plan = attempts(near, lost, start?.at, you, marginM)
    val order = plan.getJSONArray("order")
    val from = start ?: you?.takeIf { plan.getBoolean("from") }?.let { Endpoint("Your position", it, null, you = true) }
    if (from != null) {
        for (i in 0 until plan.getInt("attempts")) {
            val area = near[order.getInt(i)]
            val options = route(area, from.at)
            if (options.isNotEmpty()) return Picked(area, from, options)
        }
    }
    return if (plan.isNull("fallback")) null else Picked(near[plan.getInt("fallback")], from, emptyList())
}
