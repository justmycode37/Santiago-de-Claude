package app.omniroute.santiago.sports

import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min

/**
 * The mountain biking router (apps/web/src/extensions/mtb/route.ts, docs/mtb.md): the quickest way from one point of a
 * bike area to another, along its trails and up its lifts, for the rider's speed and climbing rate and the hardest
 * trails they ride.
 *
 * Trails go both ways unless one way; the two ends of a lift are vertices (no getting on or off halfway; gondolas,
 * cable cars and funiculars also ride down). Vertices of different trails and lifts within JOIN_M are joined by a short
 * push of the bike, and the start and the end to every vertex within REACH_M and to the nearest point of each trail
 * there.
 */
object MtbRouter {
    class Preset(val name: String, val kmh: Double, val climb: Double)

    /** The speed presets (stops included): speed on the flat on easy gravel, and metres climbed an hour. */
    val PRESETS = listOf(Preset("Relaxed", 12.0, 400.0), Preset("Steady", 16.0, 600.0), Preset("Fast", 22.0, 900.0))

    data class Prefs(
        val kmh: Double = 16.0,
        val climb: Double = 600.0,
        /** The hardest trail ridden, 0..5. */
        val max: Int = 2,
        /** Down by bike only: no lift ridden down. */
        val noLiftDown: Boolean = false,
    )

    private val LIFT_MS =
        mapOf("chair_lift" to 4.0, "gondola" to 5.5, "cable_car" to 8.0, "mixed_lift" to 5.0, "funicular" to 6.0)
    val RIDE_DOWN = setOf("gondola", "cable_car", "mixed_lift", "funicular")

    /** Waiting for a lift and loading the bike. */
    const val LIFT_WAIT_S = 240.0

    /** Pushing the bike: on joins, to and from the trails and up climbs too steep to ride. */
    const val WALK_MS = .9

    // flat speed and best descending speed as a share of kmh, by grade S0..S5; the share of kmh·F and climb kept
    // climbing
    // (S0..S3); the steepest climb ridden (steeper is pushed)
    private val F = doubleArrayOf(1.0, .8, .6, .4, .25, .2)
    private val D = doubleArrayOf(1.8, 1.3, .9, .55, .3, .2)
    private val U = doubleArrayOf(1.0, .85, .7, .5)
    val RIDE_MAX = doubleArrayOf(.2, .15, .12, .05, 0.0, 0.0)
    private const val MAX_MS = 50 / 3.6

    /** Seconds to ride `m` horizontal metres rising `dz` (smoothed heights) on a trail of grade `d`. */
    fun segmentSeconds(m: Double, dz: Double, d: Int, prefs: Prefs): Double {
        if (!(m > 0)) return 0.0
        val g = max(-.4, min(.4, dz / m))
        val v = prefs.kmh / 3.6
        val c = prefs.climb / 3600
        if (g <= 0) {
            val a = -g
            // quicker as it tips down, then braking: 75 % at −25 %, 50 % from −35 %
            val f =
                if (a < .06) F[d] + (D[d] - F[d]) * a / .06
                else if (a <= .15) D[d] else D[d] * max(.5, 1 - 2.5 * (a - .15))
            return m / min(MAX_MS, max(WALK_MS, v * f))
        }
        // flat it is distance over speed, steep it is the climbing rate
        return if (g <= RIDE_MAX[d]) hypot(m / (v * F[d] * u(d)), g * m / (c * u(d))) else pushSeconds(m, g * m, prefs)
    }

    private fun u(d: Int) = U[min(d, U.size - 1)]

    /**
     * Seconds to push the bike `m` horizontal metres rising `dz` (none or NaN: on the flat), at 60 % of the climbing
     * rate.
     */
    fun pushSeconds(m: Double, dz: Double, prefs: Prefs): Double =
        if (dz > 0) hypot(m / WALK_MS, min(dz, .4 * m) / (.6 * prefs.climb / 3600)) else m / WALK_MS

    /** Untagged: tracks, roads and cycleways S0, paths S1. */
    fun difficultyOf(t: Track) = if (t.grade >= 0) t.grade else if (t.kind == "path") 1 else 0

    /**
     * Each vertex's height as the mean height of the trail's line within 50 m along it either side (less near its ends,
     * as much each side): whole metres on 10 m edges are ±10 % of grade, smoothed ~0.5 %.
     */
    fun profile(t: Track): DoubleArray {
        val ln = t.line
        val n = ln.size
        val z = ln.z ?: DoubleArray(n)
        val at = DoubleArray(n)
        for (i in 1 until n) at[i] = at[i - 1] + distM(ln.lon[i - 1], ln.lat[i - 1], ln.lon[i], ln.lat[i])
        fun piece(j: Int, lo: Double, hi: Double): Double {
            val x0 = max(at[j - 1], lo)
            val x1 = min(at[j], hi)
            if (!(x1 > x0)) return 0.0
            fun zx(x: Double) = z[j - 1] + (z[j] - z[j - 1]) * (x - at[j - 1]) / (at[j] - at[j - 1])
            return (x1 - x0) * (zx(x0) + zx(x1)) / 2
        }
        return DoubleArray(n) { i ->
            val a = at[i]
            val r = min(50.0, min(a, at[n - 1] - a))
            val lo = a - r
            val hi = a + r
            if (!(r > 0)) z[i]
            else {
                var s = 0.0
                var j = i
                while (j > 0 && at[j] > lo) s += piece(j--, lo, hi)
                j = i + 1
                while (j < n && at[j - 1] < hi) s += piece(j++, lo, hi)
                s / (2 * r)
            }
        }
    }

    /**
     * The nearest point to a spot where a route can start or end: on a trail, or a lift's end, within REACH_M; or null.
     */
    fun nearestOn(area: Area, lon: Double, lat: Double, onlyRated: Boolean = false): Pair<Double, LngLat>? {
        var best: Pair<Double, LngLat>? = null
        fun take(m: Double, p: LngLat) {
            if (m <= REACH_M && (best == null || m < best!!.first)) best = m to p
        }
        for (t in area.tracks) {
            if (onlyRated && t.grade < 0 && t.ref.isEmpty()) continue
            val b = beside(t.line, lon, lat)
            if (b.d <= REACH_M) take(b.d, pointAt(t.line, b.i, b.t))
        }
        for (l in area.lifts) {
            take(distM(l.line.firstLon, l.line.firstLat, lon, lat), LngLat(l.line.firstLon, l.line.firstLat))
            take(distM(l.line.lastLon, l.line.lastLat, lon, lat), LngLat(l.line.lastLon, l.line.lastLat))
        }
        return best
    }

    fun route(area: Area, from: LngLat, to: LngLat, prefs: Prefs): Route? {
        val g = graph(area, from, to, prefs) ?: return null
        return search(area, g, prefs.max)
    }

    /**
     * The routes to offer, easiest first: the quickest on S1 and easier, then up to S2, S3, S4, S5, each only when it
     * is at least a minute quicker than the one before and takes harder trails.
     */
    fun options(
        area: Area,
        from: LngLat,
        to: LngLat,
        kmh: Double,
        climb: Double,
        noLiftDown: Boolean = false,
    ): List<Route> {
        val out = ArrayList<Route>()
        val g = graph(area, from, to, Prefs(kmh, climb, 5, noLiftDown)) ?: return out
        for (maxGrade in 1..5) {
            val r = search(area, g, maxGrade) ?: continue
            val last = out.lastOrNull()
            if (last == null || (r.s < last.s - 60 && r.hardest > last.hardest)) out.add(r)
        }
        return out
    }

    private class Graph(val out: ArrayList<ArrayList<Edge>>, val s: Int, val t: Int, val nl: Int, val direct: Double)

    private class Snap(val v: Int, val j: Int, val i: Int, val t: Double, val p: LngLat, val z: Double)

    private fun graph(area: Area, from: LngLat, to: LngLat, prefs: Prefs): Graph? {
        val vs = Vertices()
        val owner = IntList()
        fun vertex(lon: Double, lat: Double, f: Int): Int {
            val before = vs.size
            val i = vs.at(lon, lat)
            if (vs.size != before) owner.add(f) else if (owner[i] != f) owner[i] = -2
            return i
        }
        val nl = area.lifts.size
        val lifts = area.lifts
        val ends = lifts.mapIndexed { f, l ->
            if (l.line.size < 2) null
            else intArrayOf(vertex(l.line.firstLon, l.line.firstLat, f), vertex(l.line.lastLon, l.line.lastLat, f))
        }
        val trailV =
            area.tracks.mapIndexed { j, t ->
                IntArray(t.line.size) { i -> vertex(t.line.lon[i], t.line.lat[i], nl + j) }
            }
        val n = vs.size
        val xs = vs.xs
        val ys = vs.ys
        val s = n
        val t = n + 1
        val foot = n + 2
        val out = ArrayList<ArrayList<Edge>>(2 * n + 2 + 32)
        repeat(2 * n + 2) { out.add(ArrayList(2)) }
        fun extra(): Int {
            out.add(ArrayList(2))
            return out.size - 1
        }

        // A lift drawn in pieces (`j`: going on from the piece below) is ridden on without a wait only from the piece
        // before
        // it, the same way: a piece another goes on from arrives at a copy of its end, with the next piece and 0 s to
        // the station.
        fun same(x: Lift, y: Lift) = x.name == y.name && x.kind == y.kind
        fun nextUp(f: Int): List<Int> =
            lifts.indices.filter { i ->
                val g = lifts[i]
                ends[i] != null &&
                    g.joined &&
                    same(g, lifts[f]) &&
                    g.line.firstLon == lifts[f].line.lastLon &&
                    g.line.firstLat == lifts[f].line.lastLat
            }
        fun nextDown(f: Int): List<Int> =
            if (lifts[f].joined && lifts[f].kind in RIDE_DOWN)
                lifts.indices.filter { i ->
                    val g = lifts[i]
                    ends[i] != null &&
                        i != f &&
                        same(g, lifts[f]) &&
                        g.line.lastLon == lifts[f].line.firstLon &&
                        g.line.lastLat == lifts[f].line.firstLat
                }
            else emptyList()
        val upTo = IntArray(nl)
        val downTo = IntArray(nl)
        val nextUps = HashMap<Int, List<Int>>()
        val nextDowns = HashMap<Int, List<Int>>()
        for ((f, e) in ends.withIndex()) {
            if (e == null) continue
            nextUps[f] = nextUp(f)
            nextDowns[f] = nextDown(f)
            upTo[f] = if (nextUps[f]!!.isNotEmpty()) extra() else e[1]
            downTo[f] = if (nextDowns[f]!!.isNotEmpty()) extra() else e[0]
        }
        // (a time that is not a positive number, from bad data, would be a loop that is quicker each time round)
        fun ride(l: Lift) = if (l.seconds > 0) l.seconds.toDouble() else l.line.lengthM() / (LIFT_MS[l.kind] ?: 4.0)
        fun liftEdge(to: Int, sec: Double, l: Lift, f: Int, rev: Boolean, j: Boolean = false): Edge {
            val ln = l.line
            val x0 = if (rev) ln.lastLon else ln.firstLon
            val y0 = if (rev) ln.lastLat else ln.firstLat
            val x1 = if (rev) ln.firstLon else ln.lastLon
            val y1 = if (rev) ln.firstLat else ln.lastLat
            return Edge(to, sec, ln.lengthM(), 0.0, f, x0, y0, x1, y1, ln, rev, j = j)
        }
        for ((f, e) in ends.withIndex()) {
            if (e == null) continue
            val l = lifts[f]
            out[e[0]].add(liftEdge(upTo[f], ride(l) + LIFT_WAIT_S, l, f, false))
            if (l.kind in RIDE_DOWN && !prefs.noLiftDown)
                out[e[1]].add(liftEdge(downTo[f], ride(l) + LIFT_WAIT_S, l, f, true))
            if (upTo[f] != e[1]) {
                out[upTo[f]].add(
                    Edge(e[1], 0.0, 0.0, 0.0, f, l.line.lastLon, l.line.lastLat, l.line.lastLon, l.line.lastLat),
                )
                for (g in nextUps[f]!!) out[upTo[f]].add(liftEdge(upTo[g], ride(lifts[g]), lifts[g], g, false, true))
            }
            if (downTo[f] != e[0]) {
                out[downTo[f]].add(
                    Edge(e[0], 0.0, 0.0, 0.0, f, l.line.firstLon, l.line.firstLat, l.line.firstLon, l.line.firstLat),
                )
                for (g in nextDowns[f]!!) out[downTo[f]].add(
                    liftEdge(downTo[g], ride(lifts[g]), lifts[g], g, true, true),
                )
            }
        }
        // the trails: a to b along trail f, rising dz, and back unless one way
        val zs = area.tracks.map { profile(it) }
        fun along(f: Int, a: Int, b: Int, ax: Double, ay: Double, bx: Double, by: Double, dz: Double) {
            val tr = area.tracks[f - nl]
            val d = difficultyOf(tr)
            val m = distM(ax, ay, bx, by)
            // (a vertex drawn twice: no edge, or riding nothing would take the walker back on foot)
            if (a == b || !(m > 0)) return
            out[a].add(Edge(b, segmentSeconds(m, dz, d, prefs), m, dz, f, ax, ay, bx, by, d = d))
            if (!tr.oneWay) out[b].add(Edge(a, segmentSeconds(m, -dz, d, prefs), m, -dz, f, bx, by, ax, ay, d = d))
        }
        // each trail vertex's height (smoothed), for the walks; lift ends have none
        val hz = DoubleArray(n) { Double.NaN }
        for ((j, v) in trailV.withIndex()) {
            val z = zs[j]
            for (i in v.indices) if (hz[v[i]].isNaN()) hz[v[i]] = z[i]
            for (i in 1 until v.size) along(
                nl + j,
                v[i - 1],
                v[i],
                xs[v[i - 1]],
                ys[v[i - 1]],
                xs[v[i]],
                ys[v[i]],
                z[i] - z[i - 1],
            )
        }

        val grid = VertexGrid(JOIN_M, xs, ys)
        for (i in 0 until n) grid.add(i)
        // (pushed up by the heights at both ends, where both have one: else as on the flat)
        fun walk(to: Int, m: Double, ax: Double, ay: Double, bx: Double, by: Double, dz: Double) =
            Edge(to, pushSeconds(m, dz, prefs), m, 0.0, -1, ax, ay, bx, by)
        for (i in 0 until n) {
            grid.within(xs[i], ys[i], JOIN_M) { j, m ->
                if (j != i && (owner[i] != owner[j] || owner[i] == -2))
                    out[i].add(walk(foot + j, m, xs[i], ys[i], xs[j], ys[j], hz[j] - hz[i]))
            }
        }
        // the start and the end: on foot to and from the vertices within REACH_M, and the nearest point of each trail
        // taken there,
        // a vertex splitting its edge (a long road's vertices can be far apart)
        fun snap(ll: LngLat): List<Snap> {
            val found = ArrayList<Snap>()
            for ((j, tr) in area.tracks.withIndex()) {
                val z = zs[j]
                val b = beside(tr.line, ll.lon, ll.lat)
                if (b.d > REACH_M) continue
                val len = distM(tr.line.lon[b.i - 1], tr.line.lat[b.i - 1], tr.line.lon[b.i], tr.line.lat[b.i])
                // (within 1 m of a vertex: walked to as one)
                if (b.t * len < 1 || (1 - b.t) * len < 1) continue
                val v = extra()
                val i = b.i
                val a = trailV[j][i - 1]
                val c = trailV[j][i]
                val p = pointAt(tr.line, i, b.t)
                val zp = z[i - 1] + (z[i] - z[i - 1]) * b.t
                along(nl + j, a, v, xs[a], ys[a], p.lon, p.lat, zp - z[i - 1])
                along(nl + j, v, c, p.lon, p.lat, xs[c], ys[c], z[i] - zp)
                found.add(Snap(v, j, i, b.t, p, zp))
            }
            return found
        }
        val starts = snap(from)
        val stops = snap(to)
        // shortcut: the start's and the end's heights are the nearest trail point's (the data has no terrain between
        // trails)
        fun heightAt(ll: LngLat, snaps: List<Snap>): Double {
            var d = Double.POSITIVE_INFINITY
            var z = Double.NaN
            fun take(m: Double, h: Double) {
                if (!h.isNaN() && m < d) {
                    d = m
                    z = h
                }
            }
            for (sn in snaps) take(distM(ll, sn.p), sn.z)
            grid.within(ll.lon, ll.lat, REACH_M) { i, m -> take(m, hz[i]) }
            return z
        }
        val zFrom = heightAt(from, starts)
        val zTo = heightAt(to, stops)
        for (st in starts) {
            out[s].add(walk(st.v, distM(from, st.p), from.lon, from.lat, st.p.lon, st.p.lat, st.z - zFrom))
            // both on one edge: from one to the other along it (not at one point: walking across the trail is not
            // riding it)
            for (en in stops) {
                if (en.j != st.j || en.i != st.i || distM(st.p, en.p) < 1) continue
                if (st.t < en.t) along(nl + st.j, st.v, en.v, st.p.lon, st.p.lat, en.p.lon, en.p.lat, en.z - st.z)
                else along(nl + st.j, en.v, st.v, en.p.lon, en.p.lat, st.p.lon, st.p.lat, st.z - en.z)
            }
        }
        for (en in stops) out[en.v].add(walk(t, distM(en.p, to), en.p.lon, en.p.lat, to.lon, to.lat, zTo - en.z))
        grid.within(from.lon, from.lat, REACH_M) { i, m ->
            out[s].add(walk(foot + i, m, from.lon, from.lat, xs[i], ys[i], hz[i] - zFrom))
        }
        grid.within(to.lon, to.lat, REACH_M) { i, m ->
            out[i].add(walk(t, m, xs[i], ys[i], to.lon, to.lat, zTo - hz[i]))
        }
        val direct = distM(from, to)
        if (direct <= REACH_M) out[s].add(walk(t, direct, from.lon, from.lat, to.lon, to.lat, zTo - zFrom))
        if (out[s].isEmpty()) return null
        for (i in 0 until n) out[foot + i] = ArrayList(out[i].filter { it.f >= 0 })
        return Graph(out, s, t, nl, direct)
    }

    /** The quickest route in `g` on trails up to grade `maxGrade`. */
    private fun search(area: Area, g: Graph, maxGrade: Int): Route? {
        val search = dijkstra(g.out, g.s, g.t) { it.d < 0 || it.d <= maxGrade }
        if (search.best[g.t] == Double.POSITIVE_INFINITY) return null
        val legs = ArrayList<Leg>()
        var lastF = Int.MIN_VALUE
        var hardest = -1
        for (e in pathEdges(search, g.s, g.t)) {
            val leg = legs.lastOrNull()
            val up = max(0.0, e.dz)
            val down = max(0.0, -e.dz)
            // (on through the next piece of a lift: the same ride)
            if (leg != null && (e.f == lastF || e.j)) {
                lastF = e.f
                leg.m += e.m
                leg.s += e.s
                leg.up += up
                leg.down += down
                leg.points.addAll(e.points().drop(1))
                continue
            }
            lastF = e.f
            when {
                e.f < 0 -> legs.add(Leg(LegKind.WALK, "", null, -1, e.m, e.s, up, down, e.points()))
                e.f < g.nl -> {
                    val l = area.lifts[e.f]
                    legs.add(Leg(LegKind.LIFT, l.name, l.kind, -1, e.m, e.s, up, down, e.points()))
                }
                else -> {
                    val tr = area.tracks[e.f - g.nl]
                    hardest = max(hardest, difficultyOf(tr))
                    legs.add(
                        Leg(
                            LegKind.TRACK,
                            tr.label,
                            if (tr.grade >= 0) tr.grade.toString() else null,
                            tr.grade,
                            e.m,
                            e.s,
                            up,
                            down,
                            e.points(),
                        ),
                    )
                }
            }
        }
        val merged = mergeLegs(legs)
        // (riding nothing: only a walk of REACH_M at most is a route)
        if (g.direct > REACH_M && merged.none { it.kind != LegKind.WALK && it.m > 0 }) return null
        return Route(
            search.best[g.t],
            merged.sumOf { it.m },
            merged.sumOf { it.up },
            merged.sumOf { it.down },
            merged,
            hardest,
        )
    }

    /**
     * The default speed (Steady) and the climbing rate a measured speed is paired with when no climbing is measured,
     * m/h per km/h.
     */
    const val DEFAULT_KMH = 16.0
    const val CLIMB_PER_KMH = 37.5

    /**
     * Where to leave the journeys to a place in a bike area (Ride there): the top stations of the lifts the timetable
     * runs (those that also ride down: cable cars, gondolas, funiculars; a lift drawn in pieces, each piece's top too)
     * that carry bikes for sure (not `unconfirmed`), a station once.
     */
    fun stations(area: Area): List<LngLat> {
        val out = ArrayList<LngLat>()
        for (l in area.lifts) {
            val top = LngLat(l.line.lastLon, l.line.lastLat)
            if (
                l.kind in RIDE_DOWN &&
                    !l.unconfirmed &&
                    l.line.size > 1 &&
                    out.none { distM(it, top) < SkiRouter.STATION_M }
            )
                out.add(top)
        }
        return out
    }
}
