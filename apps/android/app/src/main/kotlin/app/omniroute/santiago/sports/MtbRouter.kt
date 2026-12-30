package app.omniroute.santiago.sports

import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import kotlin.math.max
import org.json.JSONArray
import org.json.JSONObject

/**
 * The mountain biking router (apps/web/src/extensions/mtb/route.ts, docs/mtb.md): the quickest way from one point of a
 * bike area to another, along its trails and up its lifts, for the rider's speed and climbing rate and the hardest
 * trails they ride.
 *
 * The shared Rust network builds and searches the trails, lifts and transfer walks.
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

    /** Pushing the bike: on joins, to and from the trails and up climbs too steep to ride. */
    const val WALK_MS = .9

    val RIDE_MAX = doubleArrayOf(.2, .15, .12, .05, 0.0, 0.0)

    private fun prices(prefs: Prefs, segments: JSONArray): JSONArray? {
        val request = JSONObject().put("kmh", prefs.kmh).put("climb", prefs.climb).put("segments", segments)
        return Rules.ask(RuleName.TRAILS, JSONObject().put("bike", request)) as? JSONArray
    }

    private fun segment(m: Double, dz: Double, grade: Int) =
        JSONArray().put(m).put(if (dz.isFinite()) dz else 0.0).put(grade)

    fun segmentSeconds(m: Double, dz: Double, d: Int, prefs: Prefs): Double =
        prices(prefs, JSONArray().put(segment(m, dz, d)))?.getDouble(0) ?: Double.POSITIVE_INFINITY

    fun pushSeconds(m: Double, dz: Double, prefs: Prefs): Double = segmentSeconds(m, dz, -1, prefs)

    /** Untagged: tracks, roads and cycleways S0, paths S1. */
    fun difficultyOf(t: Track) = if (t.grade >= 0) t.grade else if (t.kind == "path") 1 else 0

    /**
     * Each vertex's height as the mean height of the trail's line within 50 m along it either side (less near its ends,
     * as much each side): whole metres on 10 m edges are ±10 % of grade, smoothed ~0.5 %.
     */
    fun profile(t: Track): DoubleArray {
        val lines = JSONArray().put(t.line.coordinates(true))
        val result = Rules.ask(RuleName.TRAILS, JSONObject().put("smooth", lines)) as JSONArray
        val heights = result.getJSONArray(0)
        return DoubleArray(heights.length()) { heights.getDouble(it) }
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
        return sportPaths(area, from, to, listOf(prefs.max), prefs.kmh, prefs.noLiftDown, climb = prefs.climb)
            .singleOrNull()
            ?.let { build(area, it) }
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
        return sportPaths(area, from, to, (1..5).toList(), kmh, noLiftDown, climb = climb)
            .map { build(area, it) }
            .routeOptions(ski = false)
    }

    private fun build(area: Area, search: Search): Route {
        val legs = ArrayList<Leg>()
        var lastF = Int.MIN_VALUE
        var hardest = -1
        for (e in search.edges) {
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
                e.f < area.lifts.size -> {
                    val l = area.lifts[e.f]
                    legs.add(Leg(LegKind.LIFT, l.name, l.kind, -1, e.m, e.s, up, down, e.points()))
                }
                else -> {
                    val tr = area.tracks[e.f - area.lifts.size]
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
        return Route(
            search.seconds,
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
        return sportStations(area, LngLat(area.west, area.south), null).map { it.at }
    }
}
