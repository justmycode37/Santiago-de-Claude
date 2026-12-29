package app.omniroute.santiago.sports

/**
 * Routing where area boxes overlap (src/extensions/mtb/plan.ts, ski/index.ts plan()): a hut in two areas, a start at a
 * lift top of only one of them. The route is looked for in every loaded area that holds the end, the one it was tapped
 * in first, and the first with a way there wins.
 */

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

/**
 * The areas of `near` pickArea() tries, in turn: with a start picked, only those holding it; else those holding you
 * first.
 */
internal fun triedIn(near: List<AreaInfo>, start: LngLat?, you: LngLat?, marginM: Double = REACH_M): List<AreaInfo> {
    val begin = start ?: you
    fun holds(a: AreaInfo) = begin != null && a.contains(begin.lon, begin.lat, marginM)
    return if (start != null) near.filter(::holds) else near.filter(::holds) + near.filter { !holds(it) }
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
    fun held(p: LngLat?) = p != null && list.any { it.contains(p.lon, p.lat, marginM) }
    val from = start ?: tripStart ?: you
    val outside = from != null && !held(from)
    return StartOn(outside, !outside && held(start ?: you))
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
    val begin = start?.at ?: you
    fun holds(a: AreaInfo) = begin != null && a.contains(begin.lon, begin.lat, marginM)
    val tries = triedIn(near, start?.at, you, marginM)
    var best: Picked<R>? = (tries.firstOrNull() ?: near.firstOrNull())?.let { Picked(it, start, emptyList()) }
    for ((k, a) in tries.withIndex()) {
        val f =
            start
                ?: you?.takeIf { a.contains(it.lon, it.lat, marginM) }
                    ?.let { Endpoint("Your position", it, null, you = true) }
        val options = if (f != null) route(a, f.at) else emptyList()
        if (k == 0 || options.isNotEmpty()) best = Picked(a, f, options)
        if (options.isNotEmpty()) return best
    }
    return if (near.isEmpty() || lost.any(::holds)) null else best
}
