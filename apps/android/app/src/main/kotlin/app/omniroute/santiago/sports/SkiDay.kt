package app.omniroute.santiago.sports

import android.content.Context
import app.omniroute.santiago.journeys.JourneyQuery
import app.omniroute.santiago.journeys.cancelled
import app.omniroute.santiago.journeys.departure
import app.omniroute.santiago.journeys.leftOut
import app.omniroute.santiago.journeys.missed
import app.omniroute.santiago.journeys.publicOriginRef
import app.omniroute.santiago.journeys.reconcile
import app.omniroute.santiago.journeys.shownArr
import app.omniroute.santiago.journeys.stationIdOnly
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.kante.PlanSource
import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.asOriginRef
import app.omniroute.santiago.kante.asRef
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.map.findStops
import app.omniroute.santiago.map.nearestStops
import app.omniroute.santiago.search.coordinatePlace
import java.io.IOException
import java.time.Instant
import java.time.LocalDate
import java.time.LocalTime
import java.time.ZonedDateTime
import kante.v1.Journey
import kante.v1.Mode
import kante.v1.Place
import kante.v1.PlanOptions
import kante.v1.PlanRequest
import kante.v1.PlanResponse
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

/** Open this exact plan on the planner's temporary sports stack, including the selected journey. */
class SkiDayJourney(
    val from: Place,
    val to: Place,
    val request: PlanRequest,
    val result: PlanResponse,
    val journey: Journey,
    val publicTrip: Boolean,
)

class SkiDayHost(
    val client: KanteClient,
    val options: PlanOptions,
    val lessOutside: Boolean,
    val origin: Place?,
    val open: (SkiDayJourney) -> Unit,
)

internal data class SkiDayDraft(
    val day: LocalDate,
    val time: LocalTime,
    val from: Place?,
    val soonest: Boolean = false,
    val selected: Int? = null,
    val checkLifts: Boolean = false,
    // An inherited origin may be a saved place, even when it has a station id.
    val publicTrip: Boolean = false,
) {
    fun startAtStation(stop: Place, privateArea: Boolean) =
        copy(from = stop, publicTrip = !privateArea && stop.id.startsWith("st:"), selected = null)
}

internal fun skiNow(): ZonedDateTime = Instant.ofEpochMilli(EngineClock.nowMs()).atZone(ZURICH)

private fun ask(key: String, body: JSONObject) = Rules.ask(RuleName.SKI_DAY, JSONObject().put(key, body))

internal fun usualDay(origin: Place?, now: ZonedDateTime = skiNow()): SkiDayDraft? {
    val usual = ask("usual", JSONObject().put("hour", now.hour)) as? JSONObject ?: return null
    return SkiDayDraft(
        now.toLocalDate().plusDays(usual.getLong("days")),
        LocalTime.of(usual.getInt("hour"), 0),
        origin?.takeIf { it.hasPos() },
    )
}

private fun JSONArray.indicesList() = List(length()) { getInt(it) }

/** Also find a resort by a village in its box, e.g. Davos for Parsenn. No GPS or server search. */
internal suspend fun skiAreaMatches(context: Context, areas: List<AreaInfo>, text: String): List<AreaInfo> =
    withContext(Dispatchers.Default) {
        if (!Rules.isThere) return@withContext emptyList()
        val stops = if (text.length >= 3) findStops(context, text, limit = 150) else emptyList()
        val body =
            JSONObject()
                .put("text", SportsText.fold(text))
                .put(
                    "areas",
                    JSONArray(
                        areas.map { a ->
                            JSONArray()
                                .put(a.id)
                                .put(SportsText.fold(a.name))
                                .put(JSONArray().put(a.west).put(a.south).put(a.east).put(a.north))
                        },
                    ),
                )
                .put(
                    "stops",
                    JSONArray(
                        stops
                            .filter { it.hasPos() }
                            .map {
                                JSONArray()
                                    .put(SportsText.fold(it.name))
                                    .put(JSONArray().put(it.pos.lon).put(it.pos.lat))
                            },
                    ),
                )
        val ids = ask("areas", body) as? JSONArray ?: return@withContext emptyList()
        val byId = areas.associateBy { it.id }
        List(ids.length()) { byId.getValue(ids.getString(it)) }
    }

internal class SkiValleys(val metadata: JSONArray, val reach: JSONArray)

internal suspend fun measureValleys(context: Context, area: Area): SkiValleys? =
    withContext(Dispatchers.Default) {
        val lifts = JSONArray()
        for (lift in area.lifts) {
            ensureActive()
            val line = lift.line
            val at = coord(line.firstLat, line.firstLon)
            val stop =
                nearestStops(context, at, 12).firstOrNull { s ->
                    s.hasPos() &&
                        s.modesList.any {
                            it == Mode.MODE_RAIL || it == Mode.MODE_BUS || it == Mode.MODE_TRAM || it == Mode.MODE_BOAT
                        }
                }
            lifts.put(
                JSONObject()
                    .put("name", lift.name)
                    .put("kind", lift.kind)
                    .put("joined", lift.joined)
                    .put("at", JSONArray().put(at.lon).put(at.lat))
                    .put("length", line.lengthM())
                    .put("stop", stop?.let { distM(at.lon, at.lat, it.pos.lon, it.pos.lat) })
                    .put("train", stop?.modesList?.contains(Mode.MODE_RAIL) == true),
            )
        }
        val feet = ask("feet", JSONObject().put("lifts", lifts)) as? JSONObject ?: return@withContext null
        val reach =
            SkiRouter.reach(
                area,
                feet.getJSONArray("feet").indicesList(),
                feet.getJSONArray("retired").indicesList().toSet(),
            )
        SkiValleys(
            lifts,
            JSONArray(reach.map { JSONObject().put("lift", it.lift).put("km", it.km).put("down", it.down) }),
        )
    }

internal class DayPlan(
    val from: Place,
    val to: Place,
    val request: PlanRequest,
    val result: PlanResponse,
    val publicTrip: Boolean,
) {
    val trips =
        result.journeysList.filter { j ->
            j.legsList.any { it.hasRide() } && !j.cancelled && !j.missed && j.leftOut == null
        }
    val walk = result.walkOnly.takeIf { result.hasWalkOnly() && it.durationS > 0 }

    fun times() =
        JSONArray(
            trips.map { j ->
                JSONObject()
                    .put("dep", j.dep)
                    .put("arr", j.arr)
                    .put("changes", j.transfers)
                    .put("ride", j.legsList.first { it.hasRide() }.ride.from.departure ?: j.dep)
            },
        )

    fun open(j: Journey) = SkiDayJourney(from, to, request, result, j, publicTrip)
}

private fun SkiDayHost.request(from: Place, to: Place, time: Int, arrive: Boolean, publicTrip: Boolean) =
    PlanRequest.newBuilder()
        .setFrom(if (publicTrip) from.publicOriginRef() else from.asOriginRef())
        .setTo(if (publicTrip) to.asRef().stationIdOnly() else to.asRef())
        .setOptions(options)
        .setTime(time)
        .setArriveBy(arrive)
        .build()

internal class DayComparison(
    val plans: Map<Int, DayPlan>,
    val query: JSONObject,
    val partial: Boolean,
    val noValley: Boolean,
)

internal fun LocalDate.atHour(hour: Int) = atTime(hour, 0).atZone(ZURICH).toEpochSecond().toInt()

/** Each valley gets one normal journey query. The home query is separate, only for the selected valley. */
internal suspend fun compareValleys(
    context: Context?,
    host: SkiDayHost,
    area: Area,
    valleys: SkiValleys,
    draft: SkiDayDraft,
): DayComparison = coroutineScope {
    val from = requireNotNull(draft.from)
    val p = from.pos
    val choices =
        ask(
            "valleys",
            JSONObject()
                .put("lifts", valleys.metadata)
                .put("reach", valleys.reach)
                .put("start", JSONArray().put(p.lon).put(p.lat)),
        )
            as JSONArray
    val now = EngineClock.nowS()
    val deadline =
        if (draft.soonest) draft.day.plusDays(1).atHour(0)
        else draft.day.atTime(draft.time).atZone(ZURICH).toEpochSecond().toInt()
    val gate = Semaphore(2)
    val answers =
        List(choices.length()) { i ->
                val candidate = choices.getJSONObject(i)
                async {
                    gate.withPermit {
                        if (deadline <= now) return@withPermit null
                        val id = candidate.getInt("lift")
                        val lift = area.lifts[id]
                        val to =
                            coordinatePlace(
                                coord(lift.line.firstLat, lift.line.firstLon),
                                lift.name.ifBlank { SportsText.liftKind(lift.kind) },
                            )
                        val request =
                            host.request(
                                from,
                                to,
                                if (draft.soonest) now else deadline,
                                !draft.soonest,
                                draft.publicTrip,
                            )
                        try {
                            val query =
                                JourneyQuery(
                                    request,
                                    host.lessOutside,
                                    cacheOnly = !draft.publicTrip,
                                    source = PlanSource.DIRECTORY,
                                )
                            val result = query.ask(host.client, context)
                            id to DayPlan(from, to, request, result, query.publicTrip)
                        } catch (_: IOException) {
                            ensureActive()
                            null
                        }
                    }
                }
            }
            .awaitAll()
    val plans = answers.filterNotNull().toMap()
    val offers = JSONArray()
    for (i in 0 until choices.length()) {
        val v = choices.getJSONObject(i)
        val plan = plans[v.getInt("lift")] ?: continue
        offers.put(v.put("trips", plan.times()).put("walk", plan.walk?.durationS))
    }
    val body =
        JSONObject()
            .put("lifts", valleys.metadata)
            .put("offers", offers)
            .put("from", maxOf(now, draft.day.atHour(3)))
            .put("by", deadline)
            .put("longest", (host.options.maxWalkMin * 60).toInt())
            .put("soonest", draft.soonest)
    DayComparison(plans, body, deadline > now && plans.size < choices.length(), choices.length() == 0)
}

internal class DayChoice(
    val lift: Int,
    val km: Double,
    val trip: SkiDayJourney,
    val leave: Int,
    val arrive: Int,
    val walk: Boolean,
    val shut: Boolean,
)

/** Ignore reports from another day or before opening hours, even in areas covered by several resorts. */
internal fun LiftStatus.today(day: LocalDate, now: ZonedDateTime): List<Boolean?> {
    val minutes = reports.map { report ->
        val at = report?.let(::parseInstant)?.let { Instant.ofEpochMilli(it).atZone(ZURICH) }
        at?.takeIf { day == now.toLocalDate() && it.toLocalDate() == day && !it.isAfter(now) }
            ?.let { it.hour * 60 + it.minute }
    }
    val states =
        ask("reports", JSONObject().put("open", JSONArray(open)).put("minutes", JSONArray(minutes))) as JSONArray
    return List(states.length()) { if (states.isNull(it)) null else states.getBoolean(it) }
}

internal fun DayComparison.rank(open: List<Boolean?>): List<DayChoice> {
    val body = query.put("open", JSONArray(open))
    val choices = ask("compare", body) as JSONArray
    return List(choices.length()) { i ->
        val v = choices.getJSONObject(i)
        val lift = v.getInt("lift")
        val plan = plans.getValue(lift)
        val walk = v.isNull("index")
        val j = if (walk) requireNotNull(plan.walk) else plan.trips[v.getInt("index")]
        DayChoice(
            lift,
            v.getDouble("km"),
            plan.open(j),
            v.getInt("dep"),
            if (walk) v.getInt("arr") else j.shownArr,
            walk,
            v.getBoolean("shut"),
        )
    }
}

internal class SkiHome(val last: SkiDayJourney?, val walk: Boolean)

internal suspend fun skiHome(context: Context?, host: SkiDayHost, day: LocalDate, choice: DayChoice): SkiHome {
    val from = choice.trip.to
    val to = choice.trip.from
    val next = day.plusDays(1)
    val request = host.request(from, to, next.atHour(5), true, choice.trip.publicTrip)
    var publicTrip = choice.trip.publicTrip
    suspend fun load(prior: PlanResponse?): PlanResponse {
        val query =
            JourneyQuery(
                if (prior == null) request else request.toBuilder().setPage(prior.earlier).build(),
                host.lessOutside,
                shown = prior?.choice,
                cacheOnly = !publicTrip,
                source = PlanSource.DIRECTORY,
            )
        publicTrip = query.publicTrip
        return query.ask(host.client, context)
    }
    var result = load(null)
    val query = JSONObject().put("from", day.atHour(4)).put("until", next.atHour(4)).put("after", choice.arrive)
    var page = 0
    while (true) {
        val plan = DayPlan(from, to, request, result, publicTrip)
        val answer = ask("home", query.put("trips", plan.times())) as JSONObject
        if (!answer.isNull("index")) return SkiHome(plan.open(plan.trips[answer.getInt("index")]), false)
        if (!answer.getBoolean("earlier") || page == 3 || result.earlier.isEmpty() || result.journeysCount == 0)
            return SkiHome(null, plan.walk != null)
        result = load(result).reconcile(result, earlier = true)?.plan ?: throw IOException()
        page++
    }
}
