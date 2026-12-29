package app.omniroute.santiago.sports

import org.json.JSONArray

/** Pass the area and the chosen preferences to the local router in kante-rules. */
object SkiRouter {
    /** novice, easy, intermediate, advanced, expert, freeride */
    val GRADE_NAMES = listOf("novice", "easy", "intermediate", "advanced", "expert", "freeride")

    val RIDE_DOWN = setOf("gondola", "cable_car", "mixed_lift", "funicular")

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

    private fun Area.request(p: Prefs) = plan(p.kmh, p.max, p.skisDown, p.waits)

    fun route(area: Area, from: LngLat, to: LngLat, prefs: Prefs): Route? =
        area.routes(area.request(prefs), from, to, false).firstOrNull()

    fun options(
        area: Area,
        from: LngLat,
        to: LngLat,
        kmh: Double,
        waits: DoubleArray? = null,
        skisDown: Boolean = false,
    ): List<Route> = area.routes(area.plan(kmh, 5, skisDown, waits), from, to, true)

    fun times(area: Area, froms: List<LngLat>, to: LngLat, prefs: Prefs): DoubleArray {
        val answer = sportRule("times", area.request(prefs).starts(froms, to)) as? JSONArray
        return DoubleArray(froms.size) { answer?.optDouble(it, Double.POSITIVE_INFINITY) ?: Double.POSITIVE_INFINITY }
    }

    internal data class Reach(val lift: Int, val km: Double, val down: Double)

    /** Measure run length reached with and without boarding a lift, using the same directed graph as a route. */
    internal fun reach(area: Area, feet: List<Int>, retired: Set<Int>): List<Reach> {
        if (feet.isEmpty()) return emptyList()
        val waits = DoubleArray(area.lifts.size) { if (it in retired) Double.POSITIVE_INFINITY else 0.0 }
        val starts = feet.map { area.lifts[it].line.let { line -> LngLat(line.firstLon, line.firstLat) } }
        val input = area.request(Prefs(waits = waits)).starts(starts)
        val rows = sportRule("reach", input) as? JSONArray ?: return emptyList()
        return feet.mapIndexed { i, f ->
            val row = rows.getJSONObject(i)
            Reach(f, row.getDouble("km"), row.getDouble("downKm"))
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
        val ranked = sportRule("skiStations", area.request(prefs).starts(tops, to)) as? JSONArray ?: return emptyList()
        return List(n.coerceIn(0, ranked.length())) { i ->
            val row = ranked.getJSONObject(i)
            Station(tops[row.getInt("i")], row.getDouble("s"))
        }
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
