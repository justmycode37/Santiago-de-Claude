package app.omniroute.santiago.sports

/**
 * The ski router (apps/web/src/extensions/ski/route.ts, docs/ski.md): the quickest way from one point of a ski area to
 * another, down its runs and up its lifts, for the skier's speed and the hardest runs they take.
 *
 * The shared Rust network builds and searches the runs, lifts and transfer walks.
 */
object SkiRouter {
    /** novice, easy, intermediate, advanced, expert, freeride */
    val GRADE_NAMES = listOf("novice", "easy", "intermediate", "advanced", "expert", "freeride")

    /** Slower on harder runs: shorter turns, more stops. */
    internal val PACE = doubleArrayOf(1.0, 1.0, .9, .75, .65, .6)
    val RIDE_DOWN = setOf("gondola", "cable_car", "mixed_lift", "funicular")

    /** The skier's speeds on an easy run, km/h (docs/ski.md): Relaxed, Steady, Fast. */
    val SPEEDS = listOf(15.0, 25.0, 40.0)
    const val DEFAULT_KMH = 25.0

    data class Prefs(
        /** The skier's speed on an easy run, stops included. */
        val kmh: Double = DEFAULT_KMH,
        /** The hardest run taken: an index into GRADE_NAMES. */
        val max: Int = 3,
        /** Each lift's wait, s, by its index (Infinity: closed); null: use the default wait. */
        val waits: DoubleArray? = null,
        /** Down on skis only: no lift ridden down (Ski down: riding down is what the journeys do already). */
        val skisDown: Boolean = false,
    )

    /**
     * A run's grade for routing: a missing difficulty counts as red, a connection (no difficulty, both ways) as blue.
     */
    fun gradeOf(t: Track) = if (t.grade >= 0) t.grade else if (t.twoWay) 1 else 2

    fun takes(t: Track, max: Int) = gradeOf(t) <= max

    fun route(area: Area, from: LngLat, to: LngLat, prefs: Prefs): Route? =
        sportPaths(area, from, to, listOf(prefs.max), prefs.kmh, prefs.skisDown, prefs.waits).singleOrNull()?.let {
            build(area, it)
        }

    private fun build(area: Area, search: Search): Route {
        val legs = ArrayList<Leg>()
        var lastF = Int.MIN_VALUE
        var hardest = -1
        for (e in search.edges) {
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
                e.f < area.lifts.size -> {
                    val l = area.lifts[e.f]
                    legs.add(Leg(LegKind.LIFT, l.name, l.kind, -1, e.m, e.s, 0.0, 0.0, e.points()))
                }
                else -> {
                    val p = area.tracks[e.f - area.lifts.size]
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
        return Route(search.seconds, merged.sumOf { it.m }, 0.0, 0.0, merged, hardest)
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
        return sportPaths(area, from, to, (1..5).toList(), kmh, skisDown, waits)
            .map { build(area, it) }
            .routeOptions(ski = true)
    }

    /**
     * The quickest time from each of `froms` to `to`, s (Infinity: no way), as route() finds it: one search back from
     * the end for them all (a route() for each of an area's top stations is too slow for a list).
     */
    fun times(area: Area, froms: List<LngLat>, to: LngLat, prefs: Prefs): DoubleArray {
        return timesTo(area, froms, to, prefs)
    }

    /** Top stations this close are one (two lifts that meet there): the journeys to either get off at the same stop. */
    internal const val STATION_M = 100.0

    internal data class Reach(val lift: Int, val km: Double, val down: Double)

    /** Measure run length reached with and without boarding a lift, using the same directed graph as a route. */
    internal fun reach(area: Area, feet: List<Int>, retired: Set<Int>): List<Reach> {
        if (feet.isEmpty()) return emptyList()
        val waits = DoubleArray(area.lifts.size) { if (it in retired) Double.POSITIVE_INFINITY else 0.0 }
        val starts = feet.map { i ->
            val line = area.lifts[i].line
            LngLat(line.firstLon, line.firstLat)
        }
        return feet.zip(skiReachFrom(area, starts, Prefs(waits = waits))) { i, distance ->
            Reach(i, distance.first, distance.second)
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
        return sportStations(area, to, prefs, n)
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
