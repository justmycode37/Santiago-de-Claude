package app.omniroute.santiago.now

import app.omniroute.santiago.journeys.cancelled
import app.omniroute.santiago.journeys.choosing
import app.omniroute.santiago.journeys.departure
import app.omniroute.santiago.journeys.held
import app.omniroute.santiago.journeys.leftOut
import app.omniroute.santiago.journeys.mergeJourneyPage
import app.omniroute.santiago.journeys.missed
import app.omniroute.santiago.journeys.runsForward
import app.omniroute.santiago.journeys.swissZone
import app.omniroute.santiago.kante.LocalEngine
import app.omniroute.santiago.kante.asOriginRef
import app.omniroute.santiago.kante.asRef
import app.omniroute.santiago.sharing.buildShare
import app.omniroute.santiago.sharing.ridesKey
import app.omniroute.santiago.sharing.ridesOf
import app.omniroute.santiago.sharing.shareVia
import java.io.IOException
import java.time.LocalDate
import java.time.LocalTime
import kante.v1.Journey
import kante.v1.Place
import kante.v1.PlanOptions
import kante.v1.PlanRequest
import kante.v1.PlanResponse
import kante.v1.SharedJourney
import kante.v1.TimeMode
import kante.v1.Via
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONArray
import org.json.JSONObject

internal data class Evening(
    val day: LocalDate,
    val start: Int,
    val end: Int,
    val arriveBy: Int,
    val home: Boolean,
) {
    companion object {
        fun of(day: LocalDate, home: Boolean): Evening? {
            val hours = askNow("hours", JSONObject()) ?: return null
            fun LocalDate.at(key: String) =
                atTime(LocalTime.parse(hours.getString(key))).atZone(swissZone).toEpochSecond()
            val tomorrow = day.plusDays(1)
            val start = day.at("end")
            val end = tomorrow.at("end")
            val arriveBy = tomorrow.at("arriveBy")
            if (start <= 0 || arriveBy > Int.MAX_VALUE) return null
            return Evening(day, start.toInt(), end.toInt(), arriveBy.toInt(), home)
        }
    }
}

internal data class NowQuery(
    val from: Place,
    val to: Place,
    val options: PlanOptions,
    val lessOutside: Boolean,
    val evening: Evening? = null,
    val saved: SharedJourney? = null,
) {
    fun request(): PlanRequest {
        val request = PlanRequest.newBuilder().setFrom(from.asOriginRef()).setTo(to.asRef()).setOptions(options)
        if (evening != null) request.setTime(evening.arriveBy).setArriveBy(true)
        if (saved != null) {
            request.setTime(saved.at).setArriveBy(saved.mode == TimeMode.TIME_MODE_ARRIVE)
            if (saved.hasVia()) {
                request.addVia(Via.newBuilder().setPlace(shareVia(saved).asRef()).setStayS(saved.viaStayS))
            }
        }
        return request.build()
    }
}

internal data class NowSelection(val query: NowQuery, val journey: Journey) {
    val share: SharedJourney
        get() = query.saved ?: buildShare(query.from, query.to, journey, false, query.options)
}

internal data class Reading(
    val selected: NowSelection?,
    val minutes: Int?,
    val arrival: Int?,
    val gone: Boolean,
    val earlier: Boolean,
    val refresh: Int,
)

internal class NowAnswer(
    val query: NowQuery,
    val plan: PlanResponse,
    val live: Boolean,
    private val page: Int,
) {
    private val walk = plan.walkOnly.takeIf { plan.hasWalkOnly() }
    private val ways =
        (plan.journeysList + listOfNotNull(walk)).filter {
            it.runsForward() && !it.cancelled && !it.missed && it.leftOut == null
        }
    private val options =
        JSONArray().apply {
            for (way in ways) {
                val first = way.legsList.firstOrNull { it.hasRide() }?.ride
                put(
                    JSONObject()
                        .put("leave", way.dep)
                        .put("arrive", way.arr)
                        .put("changes", way.transfers)
                        .put("ride", first?.let { it.from.departure ?: way.dep }),
                )
            }
        }

    fun read(now: Int): Reading? {
        query.saved?.let { share ->
            // A bookmark names specific rides. Never replace a missing connection with the best alternative.
            val match =
                if (share.rides.isEmpty()) walk
                else
                    plan.journeysList.firstOrNull {
                        val rides = ridesOf(it)
                        rides == share.rides || ridesKey(rides) == share.rides
                    }
            if (match == null) return null
            // The engine omits the requested stopover. Keep the stored name on the device for the detail view.
            val exact =
                if (!share.hasVia() || match.viaCount > 0) match
                else {
                    val stop =
                        Via.newBuilder()
                            .setPlace(shareVia(share).asRef().toBuilder().setName(share.via.title))
                            .setStayS(share.viaStayS)
                    match.toBuilder().addVia(stop).build()
                }
            return Reading(NowSelection(query, exact), null, match.arr, false, false, 90)
        }
        val data = JSONObject().put("now", now).put("ways", options)
        query.evening?.let {
            data.put(
                "night",
                JSONObject()
                    .put("start", it.start)
                    .put("end", it.end)
                    .put("page", page)
                    .put("walk", if (it.home) (query.options.maxWalkMin * 60).toInt() else null),
            )
        }
        val choice = askNow("pick", data) ?: return null
        val pick = choice.number("index")?.let { NowSelection(query, ways[it]) }
        return Reading(
            pick,
            choice.number("minutes"),
            choice.number("arrive") ?: pick?.journey?.arr,
            choice.optBoolean("gone"),
            choice.optBoolean("earlier"),
            choice.optInt("refresh", 600),
        )
    }
}

/** Both the automatic home card and explicit time picker may contain private places on every page. */
internal suspend fun NowQuery.loadCached(local: LocalEngine?, now: Int): NowAnswer? {
    if (local == null || !local.isReady) return null
    return withContext(Dispatchers.Default) { load(now, local::ask) }
}

/** Request one page at a time. Each further choice includes the earlier pages, like the planner. */
internal suspend fun NowQuery.load(
    now: Int,
    ask: suspend (method: String, request: ByteArray, alone: Boolean) -> LocalEngine.Answer,
): NowAnswer? {
    val base = request()
    var prior: PlanResponse? = null
    var live = true
    var page = 0
    while (true) {
        val request = prior?.let { base.toBuilder().setPage(it.earlier).build() } ?: base
        val chosen = choosing(request, lessOutside, saved, prior?.choice)
        // Even a normal local Plan can download map pieces specific to a private address.
        val result = withTimeoutOrNull(8_000) { ask("CachedPlan", chosen.toByteArray(), true) }
        if (result is LocalEngine.Answer.Refused && result.code == 5) {
            return NowAnswer(this, prior ?: PlanResponse.getDefaultInstance(), live, page)
        }
        if (result !is LocalEngine.Answer.Done) return null
        val response =
            try {
                PlanResponse.parseFrom(result.data).held()
            } catch (_: IOException) {
                return null
            }
        live = live && result.isLive
        val merged = prior?.let { mergeJourneyPage(it, response, earlier = true) } ?: response
        val answer = NowAnswer(this, merged, live, page)
        if (
            evening == null ||
                merged.earlier.isEmpty() ||
                prior?.earlier == merged.earlier ||
                answer.read(now)?.earlier != true
        )
            return answer
        prior = merged
        page++
    }
}
