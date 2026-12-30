package app.omniroute.santiago.sports

import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import org.json.JSONArray
import org.json.JSONObject

/**
 * The journey list's Ski down / Ride down and Ski there / Ride there rows, the part that reads journeys
 * (journey-rows.ts and the downRow() / thereRow() of apps/web/src/extensions/ski/index.ts and mtb/index.ts): which
 * sport may offer one, which journey of a list it names, and whether it wins. Journeys come in as [Conn]
 * (SportsConnections.kt reads Kante's), so this stays plain Kotlin and is tested on the JVM.
 */
object SportsRows {
    /** A stop a journey's last ride gets off at: its name, where its platform is, and the platform as a key. */
    data class Stop(val name: String, val at: LngLat, val key: String)

    /**
     * A journey as the rows read it: `index` into its list (-1: the walk all the way), when it leaves and arrives and
     * when its last ride gets there (live, ms), whether it is sound (no ride cancelled, no change missed), its parts,
     * its last ride's stop.
     */
    data class Conn(
        val index: Int,
        val depMs: Long,
        val arrMs: Long,
        val rideEndMs: Long,
        val sound: Boolean,
        val parts: List<SportsTrips.Part>,
        val lastStop: Stop?,
        val walkOnly: Boolean = false,
    ) {
        /** The walk at the end, s (0: it ends with a ride). */
        val lastWalkS: Double
            get() = parts.lastOrNull()?.takeIf { it.walk }?.seconds ?: 0.0
    }

    /**
     * Which sport's rows the trip may have: with both add-ons on, ski in ski season and bike outside it; null: none.
     */
    fun sportFor(ski: Boolean, bike: Boolean, askedMs: Long): Sport? =
        when {
            ski && bike -> if (SportsTrips.skiSeason(askedMs)) Sport.SKI else Sport.BIKE
            ski -> Sport.SKI
            bike -> Sport.BIKE
            else -> null
        }

    /**
     * Of `list` (`ok`: of these only), the one that arrives first of those sound that leave at `atMs` or later (on foot
     * all the way: leaving at `atMs`, at any time), with when it arrives, ms.
     */
    fun firstIn(list: List<Conn>, atMs: Long, ok: (Conn) -> Boolean = { true }): Pair<Conn, Long>? {
        val journeys =
            JSONArray(
                list.map { c ->
                    JSONObject()
                        .put("departure", c.depMs)
                        .put("arrival", c.arrMs)
                        .put("walk", (c.arrMs - c.depMs).takeIf { c.walkOnly })
                        .put("eligible", c.sound && ok(c))
                },
            )
        val request = JSONObject().put("at", atMs).put("journeys", journeys)
        val best = Rules.ask(RuleName.TRAILS, JSONObject().put("first", request)) as? JSONObject ?: return null
        return list[best.getInt("index")] to best.getLong("arrival")
    }

    /**
     * The time Ski there compares from: the start of the minute asked (a journey leaving in it is one to compare with),
     * ms.
     */
    fun thereAt(askedMs: Long?, nowMs: Long): Long = SportsTrips.downAt(askedMs, nowMs - 59_999, 0.0)

    /** The walk at the end of the first direct journey, s, for [SportsTrips.there]; null: no direct journey. */
    fun lastWalkS(direct: List<Conn>, askedMs: Long?, nowMs: Long): Double? =
        firstIn(direct, thereAt(askedMs, nowMs))?.first?.lastWalkS

    /**
     * The Ski down row's journey: of those from the valley, the first that arrives of those you are down for; null: no
     * row.
     */
    fun downFirst(d: SportsTrips.Down, on: List<Conn>, askedMs: Long?, nowMs: Long): Pair<Conn, Long>? =
        firstIn(on, SportsTrips.downAt(askedMs, nowMs, d.s))

    /**
     * A top with the journeys to it and the way on from each stop they get off at (key → time with its buffer, as
     * shown).
     */
    class TopPlan(val top: SportsTrips.Top, val on: List<Conn>, val from: Map<String, Pair<Double, Double>>)

    /** The Ski there row: to a top, then on, arriving at `arriveMs`; `moving`: the time on skis (bike) as shown. */
    data class There(val top: SportsTrips.Top, val conn: Conn, val moving: Double, val arriveMs: Long)

    /**
     * The quickest way to a top and on from the stop its journey gets off at (each stop's own time), when that arrives
     * a minute or more before the direct journeys (`direct`) do; null otherwise (a lift that goes there already wins).
     */
    fun bestThere(plans: List<TopPlan>, direct: List<Conn>, askedMs: Long?, nowMs: Long): There? {
        val at = thereAt(askedMs, nowMs)
        var best: There? = null
        for (p in plans) for ((k, f) in p.from) {
            val got = firstIn(p.on, at) { it.lastStop?.key == k }?.first ?: continue
            val arr = got.rideEndMs + (f.first * 1000).toLong()
            if (best == null || arr < best.arriveMs) best = There(p.top, got, f.second, arr)
        }
        val d = firstIn(direct, at)
        if (best == null || (d != null && d.second - best.arriveMs < 60_000)) return null
        return best
    }

    /** The stops the journeys to a top get off at within REACH_M of it, a key once. */
    fun stopsNear(top: SportsTrips.Top, on: List<Conn>): List<Stop> =
        on.mapNotNull { it.lastStop }.filter { distM(it.at, top.at) <= REACH_M }.distinctBy { it.key }

    /** The time on skis (bike) with its buffer, whole minutes, s: as the row counts it. */
    fun thereS(moving: Double, bike: Boolean) = SportsTrips.buffered(moving, ski = !bike, down = false)

    /** The next whole minute, ms (the timetable's): the row's "arrive". */
    fun upMin(ms: Long) = ((ms + 59_999) / 60_000) * 60_000
}
