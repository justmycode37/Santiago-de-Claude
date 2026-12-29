package app.omniroute.santiago.sports

/** What a stretch of a route is. */
enum class LegKind {
    TRACK,
    LIFT,
    WALK,
}

/**
 * One stretch of a route: a run or trail, a lift, or a walk (sidestepping, or pushing the bike). `what`: the run's
 * difficulty name or the trail's grade ("0".."5"), or the lift's kind (chair_lift …). `grade`: the same as a number, -1
 * for none.
 */
class Leg(
    val kind: LegKind,
    val name: String,
    val what: String?,
    val grade: Int,
    var m: Double,
    var s: Double,
    var up: Double,
    var down: Double,
    val points: MutableList<LngLat>,
)

/** A route: seconds, metres, metres up and down (bike), legs, and the hardest run or trail it takes (-1: none). */
class Route(
    val s: Double,
    val m: Double,
    val up: Double,
    val down: Double,
    val legs: List<Leg>,
    val hardest: Int,
) {
    val liftCount
        get() = legs.count { it.kind == LegKind.LIFT }

    val points: List<LngLat>
        get() = legs.flatMap { it.points }
}

/**
 * An edge of the routing graph. Geometry: a lift's whole line (`lift`, reversed when `rev`), else the two points
 * (x0,y0)–(x1,y1) (equal for the zero-length hop a lift station takes). `d`: a trail's difficulty so one graph serves
 * every option (-1: a lift or a walk). `j`: on through the next piece of a lift.
 */
internal class Edge(
    val to: Int,
    val s: Double,
    val m: Double,
    val dz: Double,
    val f: Int,
    val x0: Double,
    val y0: Double,
    val x1: Double,
    val y1: Double,
    val lift: Line? = null,
    val rev: Boolean = false,
    val d: Int = -1,
    val j: Boolean = false,
) {
    fun points(): MutableList<LngLat> =
        if (lift != null) lift.points(rev).toMutableList()
        else if (x0 == x1 && y0 == y1) mutableListOf(LngLat(x0, y0)) else mutableListOf(LngLat(x0, y0), LngLat(x1, y1))
}

internal class Search(val best: DoubleArray, val via: Array<Edge?>, val from: IntArray)

/** Dijkstra with a binary heap of (seconds, vertex), from `src` until `stop`, over the edges `allow` lets through. */
internal fun dijkstra(out: List<List<Edge>>, src: Int, stop: Int = -1, allow: (Edge) -> Boolean = { true }): Search {
    val n = out.size
    val best = DoubleArray(n) { Double.POSITIVE_INFINITY }
    val via = arrayOfNulls<Edge>(n)
    val from = IntArray(n) { -1 }
    var keys = DoubleArray(64)
    var vals = IntArray(64)
    var size = 0
    fun push(k: Double, v: Int) {
        if (size == keys.size) {
            keys = keys.copyOf(size * 2)
            vals = vals.copyOf(size * 2)
        }
        var i = size++
        keys[i] = k
        vals[i] = v
        while (i > 0) {
            val p = (i - 1) shr 1
            if (keys[p] <= keys[i]) break
            val tk = keys[p]
            keys[p] = keys[i]
            keys[i] = tk
            val tv = vals[p]
            vals[p] = vals[i]
            vals[i] = tv
            i = p
        }
    }
    best[src] = 0.0
    push(0.0, src)
    while (size > 0) {
        val s = keys[0]
        val v = vals[0]
        size--
        if (size > 0) {
            keys[0] = keys[size]
            vals[0] = vals[size]
            var i = 0
            while (true) {
                val l = 2 * i + 1
                val r = l + 1
                var m = i
                if (l < size && keys[l] < keys[m]) m = l
                if (r < size && keys[r] < keys[m]) m = r
                if (m == i) break
                val tk = keys[m]
                keys[m] = keys[i]
                keys[i] = tk
                val tv = vals[m]
                vals[m] = vals[i]
                vals[i] = tv
                i = m
            }
        }
        if (s > best[v]) continue
        if (v == stop) break
        for (e in out[v]) {
            if (!allow(e)) continue
            val t = s + e.s
            if (t < best[e.to]) {
                best[e.to] = t
                via[e.to] = e
                from[e.to] = v
                push(t, e.to)
            }
        }
    }
    return Search(best, via, from)
}

/** The edges back from `t` to `s`, in travel order. */
internal fun pathEdges(search: Search, s: Int, t: Int): List<Edge> {
    val edges = ArrayList<Edge>()
    var v = t
    while (v != s) {
        edges.add(search.via[v] ?: return emptyList())
        v = search.from[v]
    }
    edges.reverse()
    return edges
}

/** Two legs of the same run or lift (one cut into ways) in a row are one; zero-length walks are dropped. */
internal fun mergeLegs(legs: List<Leg>): List<Leg> {
    val merged = ArrayList<Leg>()
    for (l in legs) {
        val prev = merged.lastOrNull()
        // (unnamed runs and trails of one grade in a row are one too: a step a person can follow)
        if (
            prev != null &&
                l.kind != LegKind.WALK &&
                l.kind == prev.kind &&
                l.name == prev.name &&
                l.what == prev.what &&
                (l.name.isNotEmpty() || l.kind == LegKind.TRACK)
        ) {
            prev.m += l.m
            prev.s += l.s
            prev.up += l.up
            prev.down += l.down
            prev.points.addAll(l.points.drop(1))
        } else merged.add(l)
    }
    // (a zero-length walk where the start or the end is on a vertex says nothing)
    return merged.filter { !(it.kind == LegKind.WALK && it.m < 1.0) }
}

/** The area's vertices: points keyed by exact coordinates, so runs that share a node share a vertex. */
internal class Vertices {
    val xs = DoubleList()
    val ys = DoubleList()
    private val ids = HashMap<Long, Int>()
    val size
        get() = xs.size

    private fun key(lon: Double, lat: Double): Long =
        (Math.round(lon * 1e7) shl 32) xor (Math.round(lat * 1e7) and 0xffffffffL)

    /** The vertex at a point, and whether it is new. */
    fun at(lon: Double, lat: Double): Int {
        val k = key(lon, lat)
        ids[k]?.let {
            return it
        }
        val i = xs.size
        ids[k] = i
        xs.add(lon)
        ys.add(lat)
        return i
    }
}

/** How far a walk reaches to and from a route's ends, and joins one run or lift to another, metres. */
internal const val JOIN_M = 40.0
internal const val REACH_M = 300.0
