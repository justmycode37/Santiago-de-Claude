package app.omniroute.santiago.sports

/**
 * The ski router (apps/web/src/extensions/ski/route.ts, docs/ski.md): the quickest way from one point of a ski area to
 * another, down its runs and up its lifts, for the skier's speed and the hardest runs they take.
 *
 * The graph: every vertex of a run (runs are drawn downhill, so one way unless the data says both) and the two ends of
 * a lift (no getting on or off halfway; gondolas and cable cars also ride down). Runs and lifts seldom share a node
 * where you go from one to the other, so vertices of different runs and lifts within JOIN_M are joined by a short walk,
 * and the start and the end are joined to every vertex within REACH_M.
 */
object SkiRouter {
    /** novice, easy, intermediate, advanced, expert, freeride */
    val GRADE_NAMES = listOf("novice", "easy", "intermediate", "advanced", "expert", "freeride")

    /** Slower on harder runs: shorter turns, more stops. */
    internal val PACE = doubleArrayOf(1.0, 1.0, .9, .75, .65, .6)
    private val LIFT_MS =
        mapOf(
            "chair_lift" to 4.0,
            "gondola" to 5.5,
            "cable_car" to 8.0,
            "mixed_lift" to 5.0,
            "funicular" to 6.0,
            "drag_lift" to 2.8,
            "t-bar" to 2.8,
            "j-bar" to 2.8,
            "platter" to 2.8,
            "rope_tow" to 2.0,
            "magic_carpet" to .6,
        )
    val RIDE_DOWN = setOf("gondola", "cable_car", "mixed_lift", "funicular")
    const val DEFAULT_WAIT_S = 120.0
    private const val WALK_MS = 1.0

    /** The skier's speeds on an easy run, km/h (docs/ski.md): Relaxed, Steady, Fast. */
    val SPEEDS = listOf(15.0, 25.0, 40.0)
    const val DEFAULT_KMH = 25.0

    data class Prefs(
        /** The skier's speed on an easy run, stops included. */
        val kmh: Double = DEFAULT_KMH,
        /** The hardest run taken: an index into GRADE_NAMES. */
        val max: Int = 3,
        /** Each lift's wait, s, by its index (Infinity: closed); null: DEFAULT_WAIT_S for all. */
        val waits: DoubleArray? = null,
        /** Down on skis only: no lift ridden down (Ski down: riding down is what the journeys do already). */
        val skisDown: Boolean = false,
    )

    /**
     * A run's grade for routing: a missing difficulty counts as red, a connection (no difficulty, both ways) as blue.
     */
    fun gradeOf(t: Track) = if (t.grade >= 0) t.grade else if (t.twoWay) 1 else 2

    fun takes(t: Track, max: Int) = gradeOf(t) <= max

    private class Graph(
        val xs: DoubleList,
        val ys: DoubleList,
        val out: ArrayList<ArrayList<Edge>>,
        val nl: Int,
        val s: Int,
        val t: Int,
        val grid: VertexGrid,
    )

    private fun graph(area: Area, toLon: Double, toLat: Double, prefs: Prefs): Graph {
        val v = Vertices()
        val out = ArrayList<ArrayList<Edge>>()
        val owner = IntList()
        fun vertex(lon: Double, lat: Double): Int {
            val before = v.size
            val i = v.at(lon, lat)
            if (v.size != before) {
                out.add(ArrayList(2))
                owner.add(NO_OWNER)
            }
            return i
        }
        fun own(i: Int, f: Int) {
            if (owner[i] == NO_OWNER) owner[i] = f else if (owner[i] != f) owner[i] = -2
        }
        val nl = area.lifts.size
        // a piece another goes on from is boarded at its top only when none goes on from it
        val goneOn = HashSet<String>()
        for (l in area.lifts) if (l.joined) goneOn.add(liftKey(l, l.line.firstLon, l.line.firstLat))
        for ((f, l) in area.lifts.withIndex()) {
            val wait = prefs.waits?.getOrNull(f) ?: DEFAULT_WAIT_S
            if (l.line.size < 2 || wait == Double.POSITIVE_INFINITY) continue
            val a = vertex(l.line.firstLon, l.line.firstLat)
            val b = vertex(l.line.lastLon, l.line.lastLat)
            own(a, f)
            own(b, f)
            val m = l.line.lengthM()
            val ride = if (l.seconds > 0) l.seconds.toDouble() else m / (LIFT_MS[l.kind] ?: 4.0)
            out[a].add(
                Edge(
                    b,
                    ride + (if (l.joined) 0.0 else wait),
                    m,
                    0.0,
                    f,
                    l.line.firstLon,
                    l.line.firstLat,
                    l.line.lastLon,
                    l.line.lastLat,
                    l.line,
                ),
            )
            if (l.kind in RIDE_DOWN && !prefs.skisDown) {
                val down = ride + (if (liftKey(l, l.line.lastLon, l.line.lastLat) in goneOn) 0.0 else wait)
                out[b].add(
                    Edge(
                        a,
                        down,
                        m,
                        0.0,
                        f,
                        l.line.lastLon,
                        l.line.lastLat,
                        l.line.firstLon,
                        l.line.firstLat,
                        l.line,
                        rev = true,
                    ),
                )
            }
        }
        for ((j, p) in area.tracks.withIndex()) {
            if (!takes(p, prefs.max)) continue
            val f = nl + j
            val grade = gradeOf(p)
            val ms = (prefs.kmh / 3.6) * PACE[grade]
            val ln = p.line
            for (i in 1 until ln.size) {
                val a = vertex(ln.lon[i - 1], ln.lat[i - 1])
                val b = vertex(ln.lon[i], ln.lat[i])
                val m = distM(ln.lon[i - 1], ln.lat[i - 1], ln.lon[i], ln.lat[i])
                own(a, f)
                own(b, f)
                out[a].add(Edge(b, m / ms, m, 0.0, f, ln.lon[i - 1], ln.lat[i - 1], ln.lon[i], ln.lat[i], d = grade))
                if (p.twoWay)
                    out[b].add(
                        Edge(a, m / ms, m, 0.0, f, ln.lon[i], ln.lat[i], ln.lon[i - 1], ln.lat[i - 1], d = grade),
                    )
            }
        }
        val n = v.size
        val grid = VertexGrid(JOIN_M, v.xs, v.ys)
        for (i in 0 until n) grid.add(i)
        // a join leads to the vertex's copy n + 2 + j, which has no joins: one walk at a time
        val s = n
        val t = n + 1
        val foot = n + 2
        for (i in 0 until n) {
            grid.within(v.xs[i], v.ys[i], JOIN_M) { j, m ->
                if (j != i && (owner[i] != owner[j] || owner[i] == -2)) {
                    out[i].add(Edge(foot + j, m / WALK_MS, m, 0.0, -1, v.xs[i], v.ys[i], v.xs[j], v.ys[j]))
                }
            }
        }
        out.add(ArrayList()) // the start: its walks are the caller's
        out.add(ArrayList()) // the end
        grid.within(toLon, toLat, REACH_M) { i, m ->
            out[i].add(Edge(t, m / WALK_MS, m, 0.0, -1, v.xs[i], v.ys[i], toLon, toLat))
        }
        for (i in 0 until n) out.add(ArrayList(out[i].filter { it.f >= 0 || it.to == t }))
        return Graph(v.xs, v.ys, out, nl, s, t, grid)
    }

    private const val NO_OWNER = Int.MIN_VALUE

    private fun liftKey(l: Lift, lon: Double, lat: Double) = "${l.name}|${l.kind}|$lon|$lat"

    /**
     * The quickest route from → to, or null when either is not near a run or a lift, or the runs the skier takes do not
     * lead there.
     */
    fun route(area: Area, from: LngLat, to: LngLat, prefs: Prefs): Route? {
        val g = graph(area, to.lon, to.lat, prefs)
        g.grid.within(from.lon, from.lat, REACH_M) { i, m ->
            g.out[g.s].add(Edge(i, m / WALK_MS, m, 0.0, -1, from.lon, from.lat, g.xs[i], g.ys[i]))
        }
        val direct = distM(from, to)
        if (direct <= REACH_M)
            g.out[g.s].add(Edge(g.t, direct / WALK_MS, direct, 0.0, -1, from.lon, from.lat, to.lon, to.lat))
        if (g.out[g.s].isEmpty()) return null
        val search = dijkstra(g.out, g.s, g.t)
        if (search.best[g.t] == Double.POSITIVE_INFINITY) return null
        return build(area, g, search)
    }

    private fun build(area: Area, g: Graph, search: Search): Route {
        val legs = ArrayList<Leg>()
        var lastF = Int.MIN_VALUE
        var hardest = -1
        for (e in pathEdges(search, g.s, g.t)) {
            val prev = legs.lastOrNull()
            if (prev != null && e.f == lastF) {
                prev.m += e.m
                prev.s += e.s
                prev.points.addAll(e.points().drop(1))
                continue
            }
            lastF = e.f
            when {
                e.f < 0 -> legs.add(Leg(LegKind.WALK, "", null, -1, e.m, e.s, 0.0, 0.0, e.points()))
                e.f < g.nl -> {
                    val l = area.lifts[e.f]
                    legs.add(Leg(LegKind.LIFT, l.name, l.kind, -1, e.m, e.s, 0.0, 0.0, e.points()))
                }
                else -> {
                    val p = area.tracks[e.f - g.nl]
                    val d = gradeOf(p)
                    if (d > hardest) hardest = d
                    legs.add(
                        Leg(
                            LegKind.TRACK,
                            p.label,
                            if (p.grade >= 0) GRADE_NAMES[p.grade] else null,
                            p.grade,
                            e.m,
                            e.s,
                            0.0,
                            0.0,
                            e.points(),
                        ),
                    )
                }
            }
        }
        val merged = mergeLegs(legs)
        return Route(search.best[g.t], merged.sumOf { it.m }, 0.0, 0.0, merged, hardest)
    }

    /**
     * The routes to offer, easiest first: the quickest on blue runs only, then with red, black, expert runs, ski
     * routes, each only when it is at least a minute quicker than the one before and takes harder runs (else the easier
     * one is as good).
     */
    fun options(
        area: Area,
        from: LngLat,
        to: LngLat,
        kmh: Double,
        waits: DoubleArray? = null,
        skisDown: Boolean = false,
    ): List<Route> {
        val out = ArrayList<Route>()
        for (max in 1..5) {
            val r = route(area, from, to, Prefs(kmh, max, waits, skisDown)) ?: continue
            val last = out.lastOrNull()
            if (last == null || (r.s < last.s - 60 && r.hardest != last.hardest)) out.add(r)
        }
        return out
    }

    /**
     * The quickest time from each of `froms` to `to`, s (Infinity: no way), as route() finds it: one search back from
     * the end for them all (a route() for each of an area's top stations is too slow for a list).
     */
    fun times(area: Area, froms: List<LngLat>, to: LngLat, prefs: Prefs): DoubleArray {
        val g = graph(area, to.lon, to.lat, prefs)
        val back = ArrayList<ArrayList<Edge>>(g.out.size)
        repeat(g.out.size) { back.add(ArrayList(2)) }
        for ((v, es) in g.out.withIndex()) for (e in es) back[e.to].add(
            Edge(v, e.s, e.m, e.dz, e.f, e.x1, e.y1, e.x0, e.y0),
        )
        val best = dijkstra(back, g.t).best
        return DoubleArray(froms.size) { k ->
            val from = froms[k]
            val direct = distM(from, to)
            var s = if (direct <= REACH_M) direct / WALK_MS else Double.POSITIVE_INFINITY
            g.grid.within(from.lon, from.lat, REACH_M) { i, m -> s = minOf(s, m / WALK_MS + best[i]) }
            s
        }
    }

    /** Top stations this close are one (two lifts that meet there): the journeys to either get off at the same stop. */
    internal const val STATION_M = 100.0

    internal data class Reach(val lift: Int, val km: Double, val down: Double)

    /** Measure run length reached with and without boarding a lift, using the same directed graph as a route. */
    internal fun reach(area: Area, feet: List<Int>, retired: Set<Int>): List<Reach> {
        if (feet.isEmpty()) return emptyList()
        val waits = DoubleArray(area.lifts.size) { if (it in retired) Double.POSITIVE_INFINITY else 0.0 }
        val g = graph(area, area.west, area.south, Prefs(waits = waits))
        val foot = g.s + 2
        // A connecting lift can be a walk across the village from a gondola's top.
        for ((i, lift) in area.lifts.withIndex()) {
            if (i in retired || lift.kind !in RIDE_DOWN) continue
            val x = lift.line.lastLon
            val y = lift.line.lastLat
            g.grid.within(x, y, 1.0) { v, _ ->
                g.grid.within(x, y, REACH_M) { j, m ->
                    g.out[v].add(Edge(foot + j, m, m, 0.0, -1, x, y, g.xs[j], g.ys[j]))
                }
            }
        }
        // Only connectivity matters here. Reuse the queue for every foot and count each directed edge once.
        val seen = BooleanArray(g.out.size)
        val queue = IntArray(g.out.size)
        fun measure(line: Line, board: Boolean): Double {
            seen.fill(false)
            var size = 0
            fun visit(v: Int) {
                if (!seen[v]) {
                    seen[v] = true
                    queue[size++] = v
                }
            }
            g.grid.within(line.firstLon, line.firstLat, STATION_M) { v, _ -> visit(v) }
            var head = 0
            while (head < size) {
                for (e in g.out[queue[head++]]) {
                    if (board || e.f < 0 || e.f >= g.nl) visit(e.to)
                }
            }
            var metres = 0.0
            for (i in 0 until g.s) {
                if (seen[i] || seen[foot + i]) for (e in g.out[i]) if (e.f >= g.nl) metres += e.m
            }
            return metres / 1000.0
        }
        return feet.map { i ->
            val line = area.lifts[i].line
            Reach(i, measure(line, true), measure(line, false))
        }
    }

    /** A top station and the time on skis from it. */
    class Station(val at: LngLat, val s: Double)

    /**
     * Where to leave the journeys to a place on the slopes (Ski there): the top stations of the lifts the timetable
     * runs (those that also ride down: cable cars, gondolas, funiculars; a lift drawn in pieces, each piece's top too;
     * not one closed), the `n` quickest to `to` on skis, a station once.
     */
    fun stations(area: Area, to: LngLat, prefs: Prefs, n: Int = 3): List<Station> {
        val tops =
            area.lifts
                .withIndex()
                .filter { (f, l) ->
                    l.kind in RIDE_DOWN && l.line.size > 1 && prefs.waits?.getOrNull(f) != Double.POSITIVE_INFINITY
                }
                .map { LngLat(it.value.line.lastLon, it.value.line.lastLat) }
        val s = times(area, tops, to, prefs)
        val out = ArrayList<Station>()
        for (i in tops.indices.sortedBy { s[it] }) {
            if (out.size < n && s[i] < Double.POSITIVE_INFINITY && out.none { distM(it.at, tops[i]) < STATION_M })
                out.add(Station(tops[i], s[i]))
        }
        return out
    }

    /** Whether a point is where the router walks to within REACH_M: a run's point or a lift's end. */
    fun onSlopes(area: Area, at: LngLat): Boolean {
        for (l in area.lifts) if (
            distM(l.line.firstLon, l.line.firstLat, at.lon, at.lat) <= REACH_M ||
                distM(l.line.lastLon, l.line.lastLat, at.lon, at.lat) <= REACH_M
        )
            return true
        for (t in area.tracks) for (i in 0 until t.line.size) if (
            distM(t.line.lon[i], t.line.lat[i], at.lon, at.lat) <= REACH_M
        )
            return true
        return false
    }
}
