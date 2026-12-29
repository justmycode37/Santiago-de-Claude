package app.omniroute.santiago.sports

import org.json.JSONArray
import org.json.JSONObject

/** Pass the area and the chosen preferences to the local router in kante-rules. */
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

    val RIDE_DOWN = SkiRouter.RIDE_DOWN

    /** Waiting for a lift and loading the bike. */
    const val LIFT_WAIT_S = 240.0

    /** Pushing the bike: on joins, to and from the trails and up climbs too steep to ride. */
    const val WALK_MS = .9

    val RIDE_MAX = doubleArrayOf(.2, .15, .12, .05, 0.0, 0.0)

    fun segmentSeconds(m: Double, dz: Double, d: Int, prefs: Prefs): Double =
        (sportRule(
                "segment",
                JSONObject().put("m", m).put("dz", dz).put("grade", d).put("kmh", prefs.kmh).put("climb", prefs.climb),
            )
                as? Number)
            ?.toDouble() ?: 0.0

    fun pushSeconds(m: Double, dz: Double, prefs: Prefs): Double =
        (sportRule(
                "push",
                JSONObject().put("m", m).put("dz", dz).put("climb", prefs.climb),
            )
                as? Number)
            ?.toDouble() ?: 0.0

    /** Untagged: tracks, roads and cycleways S0, paths S1. */
    fun difficultyOf(t: Track) = if (t.grade >= 0) t.grade else if (t.kind == "path") 1 else 0

    /**
     * Each vertex's height as the mean height of the trail's line within 50 m along it either side (less near its ends,
     * as much each side): whole metres on 10 m edges are ±10 % of grade, smoothed ~0.5 %.
     */
    fun profile(t: Track): DoubleArray {
        val z =
            sportRule("profile", t.way(true).put("android", true)) as? JSONArray
                ?: return t.line.z ?: DoubleArray(t.line.size)
        return DoubleArray(z.length()) { z.getDouble(it) }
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

    fun route(area: Area, from: LngLat, to: LngLat, prefs: Prefs): Route? =
        area
            .routes(area.plan(prefs.kmh, prefs.max, prefs.noLiftDown, climb = prefs.climb), from, to, false)
            .firstOrNull()

    fun options(
        area: Area,
        from: LngLat,
        to: LngLat,
        kmh: Double,
        climb: Double,
        noLiftDown: Boolean = false,
    ): List<Route> = area.routes(area.plan(kmh, 5, noLiftDown, climb = climb), from, to, true)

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
        val tops =
            area.lifts
                .filter { it.kind in RIDE_DOWN && !it.unconfirmed && it.line.size > 1 }
                .map { LngLat(it.line.lastLon, it.line.lastLat) }
        val order = sportRule("bikeStations", JSONArray(tops.map { it.point() })) as? JSONArray ?: return emptyList()
        return List(order.length()) { tops[order.getInt(it)] }
    }
}
