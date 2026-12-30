package app.omniroute.santiago.sports

import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import java.time.Instant
import java.time.ZoneId
import kotlin.math.ceil
import kotlin.math.floor
import org.json.JSONArray
import org.json.JSONObject

/**
 * "Ski down" / "Ride down" and "Ski there" / "Ride there" (apps/web/src/extensions/ski/index.ts, mtb/index.ts,
 * ski/route.ts): on a mountain, the journeys to a place outside the area begin with the lifts down; skiing (riding)
 * down to where they leave the lifts, and on by public transport from there, is often quicker. To a place on the
 * slopes, the journeys may end with a long walk from a lift: the journeys to a lift's top and skiing (riding) on from
 * there may arrive first.
 *
 * This file is the part that does not need the journey planner: which stop the journeys reach the valley at, the way
 * down to it, which top stations to plan journeys to, and the times. The journey list asks it, plans the journeys it
 * names, and compares their arrivals (see [SportsTrips.bestThere]). Nothing here leaves the device.
 */
object SportsTrips {
    private val ZURICH: ZoneId = ZoneId.of("Europe/Zurich")

    /** Skis off and on to the valley stop (bike: loading it on the train), s. */
    const val SKI_DOWN_BUFFER_S = 5 * 60.0

    /** A walk at the end of the journeys there this short: they get there already (no Ski there worked out), s. */
    const val THERE_WALK_S = 5 * 60.0

    /**
     * A part of a journey as these read it: a walk, or a ride (`cable`: the timetable's cable car, gondola or
     * funicular) to a stop.
     */
    data class Part(
        val walk: Boolean,
        val cable: Boolean = false,
        val toName: String = "",
        val toAt: LngLat? = null,
        val seconds: Double = 0.0,
    )

    /** The stop where the journeys reach the valley, its name and where it is. */
    data class Stop(val name: String, val at: LngLat)

    /**
     * Where the journeys ride down to the valley: the stop at which the first of them that starts with a lift gets off
     * it, after any more lifts straight after it (a cable car, then a gondola: one way down). Null: none starts with a
     * lift.
     */
    fun valleyStop(journeys: List<List<Part>>): Stop? {
        val parts =
            JSONArray(
                journeys.map { journey ->
                    JSONArray(journey.map { part -> JSONObject().put("cable", part.cable.takeUnless { part.walk }) })
                },
            )
        val choice = Rules.ask(RuleName.TRAILS, JSONObject().put("cable", parts)) as? JSONObject ?: return null
        val part = journeys[choice.getInt("index")][choice.getInt("end")]
        return part.toAt?.let { Stop(part.toName, it) }
    }

    /**
     * The way down to the valley stop, the time with its buffer to the whole minute (`s`), and the time on the way as
     * shown (`moving`).
     */
    class Down(val area: AreaInfo, val valley: Stop, val route: Route, val s: Double, val moving: Double)

    /** The time on skis or the bike with a buffer, to the whole minute, s. */
    internal fun buffered(seconds: Double, ski: Boolean, down: Boolean): Double {
        val request = JSONObject().put("seconds", seconds).put("ski", ski).put("down", down)
        return (Rules.ask(RuleName.TRAILS, JSONObject().put("buffer", request)) as Number).toDouble()
    }

    /**
     * Ski down / Ride down for a trip from `origin` to `dest`: from the area (boxes overlap: any there, nearest first)
     * to a place outside them, the way down to the valley stop of the journeys, on skis (or by bike) only, ending on a
     * run or trail (not a walk down from a lift). Null: no such way, or the trip does not start in an area or ends in
     * one.
     *
     * @param areas the sport's areas (areas.json); `load` reads one (the app's own files, nothing fetched).
     * @param kmh the speed in use (the ski speed, or the bike preset's / the measured one with `climb`).
     */
    suspend fun down(
        sport: Sport,
        areas: List<AreaInfo>,
        load: suspend (AreaInfo) -> Area?,
        origin: LngLat,
        dest: LngLat,
        journeys: List<List<Part>>,
        kmh: Double,
        climb: Double = 600.0,
        waits: ((AreaInfo, Area) -> DoubleArray?)? = null,
    ): Down? {
        val holding = areasHolding(areas, origin)
        if (holding.isEmpty() || areasHolding(areas, dest).any { a -> holding.any { it.id == a.id } }) return null
        if (sport == Sport.BIKE && areasHolding(areas, dest).isNotEmpty()) return null
        val stop = valleyStop(journeys) ?: return null
        if (distM(stop.at, dest) < 25) return null
        val loaded = HashMap<String, Area>()
        for (a in holding) load(a)?.let { loaded[a.id] = it }
        for (info in areasAt(holding, loaded, origin.lon, origin.lat, REACH_M)) {
            val area = loaded[info.id] ?: continue
            val r =
                if (sport == Sport.SKI)
                    SkiRouter.options(area, origin, stop.at, kmh, waits?.invoke(info, area), skisDown = true)
                        .lastOrNull()
                else MtbRouter.options(area, origin, stop.at, kmh, climb, noLiftDown = true).lastOrNull()
            if (r == null || r.legs.lastOrNull { it.kind != LegKind.WALK }?.kind != LegKind.TRACK) continue
            return Down(
                info,
                stop,
                r,
                buffered(r.s, ski = sport == Sport.SKI, down = true),
                r.s,
            )
        }
        return null
    }

    /**
     * A top station to plan journeys to, and the time on skis (bike) from it to the place, as shown and with its
     * buffer.
     */
    class Top(val area: AreaInfo, val at: LngLat, val moving: Double, val s: Double)

    /**
     * Ski there / Ride there for a trip to `dest` on the slopes (or near a bike area's trails) from outside the area:
     * the top stations to plan journeys to, quickest first (at most 3), each with the time on from it. Empty when the
     * trip starts in the area, the place is not on the slopes, or the journeys there end with a walk of THERE_WALK_S or
     * less (`lastWalkS`). Plan the journeys to each [Top.at], then pass them to [bestThere].
     */
    suspend fun there(
        sport: Sport,
        areas: List<AreaInfo>,
        load: suspend (AreaInfo) -> Area?,
        origin: LngLat,
        dest: LngLat,
        lastWalkS: Double?,
        kmh: Double,
        climb: Double = 600.0,
        waits: ((AreaInfo, Area) -> DoubleArray?)? = null,
    ): List<Top> {
        if (lastWalkS != null && lastWalkS <= THERE_WALK_S) return emptyList()
        val holding = areasHolding(areas, dest)
        if (holding.isEmpty()) return emptyList()
        val loaded = HashMap<String, Area>()
        for (a in holding) load(a)?.let { loaded[a.id] = it }
        val ranked = areasAt(holding, loaded, dest.lon, dest.lat, REACH_M)
        val out = ArrayList<Top>()
        if (sport == Sport.SKI) {
            val info = ranked.firstOrNull() ?: return out
            val area = loaded[info.id] ?: return out
            if (info.contains(origin.lon, origin.lat, REACH_M) || !SkiRouter.onSlopes(area, dest)) return out
            val w = waits?.invoke(info, area)
            for (x in SkiRouter.stations(area, dest, SkiRouter.Prefs(kmh, 5, w), 6)) {
                if (out.size == 3) break
                val r = SkiRouter.options(area, x.at, dest, kmh, w).lastOrNull() ?: continue
                if (r.legs.none { it.kind == LegKind.TRACK }) continue
                out.add(Top(info, x.at, r.s, buffered(r.s, ski = true, down = false)))
            }
        } else {
            if (ranked.any { it.contains(origin.lon, origin.lat, REACH_M) }) return out
            for (info in ranked) {
                val area = loaded[info.id] ?: continue
                if (MtbRouter.nearestOn(area, dest.lon, dest.lat) == null) continue
                for (x in MtbRouter.stations(area)) {
                    val r = MtbRouter.options(area, x, dest, kmh, climb).lastOrNull() ?: continue
                    if (r.legs.none { it.kind == LegKind.TRACK }) continue
                    out.add(Top(info, x, r.s, buffered(r.s, ski = false, down = false)))
                }
            }
        }
        return out.trailOrder("tops", JSONArray(out.map { it.moving }))
    }

    /** A journey to a top station as bestThere() reads it: when its ride ends (ms) and where its last stop is. */
    data class Arrival(val rideEndMs: Long, val lastStop: LngLat?)

    /**
     * The quickest: to a top station by `journey` (an index into the top's list), then on skis (bike), arriving at
     * `arriveMs`.
     */
    data class Best(val top: Top, val journey: Int, val arriveMs: Long)

    /**
     * Of the journeys planned to each top (`byTop[i]` for `tops[i]`), the one that, with the way on from its last stop,
     * arrives first; null unless it arrives a minute or more before the direct journeys do (`directArriveMs`, null:
     * none). `onFrom` gives the way on from a journey's last stop (null: none); by default the top's own time when the
     * stop is within REACH_M of it.
     */
    fun bestThere(
        tops: List<Top>,
        byTop: List<List<Arrival>>,
        directArriveMs: Long?,
        onFrom: (Top, LngLat) -> Double? = { t, at -> if (distM(t.at, at) <= REACH_M) t.s else null },
    ): Best? {
        var best: Best? = null
        for ((i, top) in tops.withIndex()) {
            for ((k, a) in byTop.getOrNull(i).orEmpty().withIndex()) {
                val stop = a.lastStop ?: continue
                val s = onFrom(top, stop) ?: continue
                val arr = a.rideEndMs + (s * 1000).toLong()
                if (best == null || arr < best.arriveMs) best = Best(top, k, arr)
            }
        }
        if (best == null || (directArriveMs != null && directArriveMs - best.arriveMs < 60_000)) return null
        return best
    }

    /** The time asked, ms: now, or a later one. */
    fun askedAt(askedMs: Long?, nowMs: Long): Long = maxOf(nowMs, askedMs ?: nowMs)

    /** When the skier is down, ms: `s` seconds after the time asked, to the next whole minute (the timetable's). */
    fun downAt(askedMs: Long?, nowMs: Long, s: Double): Long =
        (ceil((askedAt(askedMs, nowMs) + s * 1000) / 60_000.0) * 60_000).toLong()

    /**
     * When a Ski down trip really starts: the journey's departure less the way down with its buffer, to the minute
     * before, ms.
     */
    fun startMs(departMs: Long, d: Down): Long = (floor((departMs - d.s * 1000) / 60_000.0) * 60_000).toLong()

    /**
     * Ski rows only in ski season (December to April, Swiss time), bike rows only outside it when both add-ons are on.
     */
    fun skiSeason(ms: Long): Boolean {
        val m = Instant.ofEpochMilli(ms).atZone(ZURICH).monthValue
        return Rules.ask(RuleName.TRAILS, JSONObject().put("season", m)) as Boolean
    }

    /** A Swiss date, "2026-12-16": the day a measured stretch counts for. */
    fun swissDay(ms: Long): String = Instant.ofEpochMilli(ms).atZone(ZURICH).toLocalDate().toString()
}

/**
 * What a [SportsTripRequest] asks the sheet for: a journey's way ([JOURNEY]: both ends given), or a place of an
 * ordinary place card or a long press (apps/web/src/extensions/ski/index.ts, mtb/index.ts: "Ski route", "Ski here" /
 * "Ride here" and the start-here buttons): the route [TO_PLACE] it (from you, when you are in the area, else the start
 * is picked next), or [FROM_PLACE] it (the end is picked next).
 */
enum class TripRole {
    JOURNEY,
    TO_PLACE,
    FROM_PLACE,
}

/** A journey's way on skis or by bike for the sports sheet to open (its `trip` parameter): a new `id` each time. */
data class SportsTripRequest(
    val id: Long,
    val bike: Boolean,
    val areaId: String,
    val from: LngLat,
    val fromTitle: String,
    val to: LngLat,
    val toTitle: String,
    /** Ski down / Ride down: no lift ridden down. */
    val downOnly: Boolean,
    /**
     * A place's route instead of a journey's way: then `from` and `to` are both the place and `areaId` may be empty
     * (the sheet picks the area).
     */
    val role: TripRole = TripRole.JOURNEY,
    /** An alternative can name a resort inferred from a private trip. */
    val publicTrip: Boolean = false,
) {
    companion object {
        private val ids = java.util.concurrent.atomic.AtomicLong(System.currentTimeMillis())

        /** A new id for a request made here (never the same twice). */
        fun nextId(): Long = ids.incrementAndGet()

        /**
         * The way to a place of an ordinary place card or a long press: from you if you are in the area, else a start
         * to pick.
         */
        fun toPlace(bike: Boolean, at: LngLat, title: String, areaId: String = "", id: Long = nextId()) =
            SportsTripRequest(id, bike, areaId, at, title, at, title, downOnly = false, role = TripRole.TO_PLACE)

        /** The way from a place of an ordinary place card or a long press: the end is picked next. */
        fun fromPlace(bike: Boolean, at: LngLat, title: String, areaId: String = "", id: Long = nextId()) =
            SportsTripRequest(id, bike, areaId, at, title, at, title, downOnly = false, role = TripRole.FROM_PLACE)
    }
}
