package app.omniroute.santiago.now

import app.omniroute.santiago.journeys.cancelled
import app.omniroute.santiago.journeys.choosing
import app.omniroute.santiago.journeys.departure
import app.omniroute.santiago.journeys.held
import app.omniroute.santiago.journeys.leftOut
import app.omniroute.santiago.journeys.missed
import app.omniroute.santiago.journeys.reconcile
import app.omniroute.santiago.journeys.runsForward
import app.omniroute.santiago.journeys.swissZone
import app.omniroute.santiago.kante.LocalEngine
import app.omniroute.santiago.kante.asOriginRef
import app.omniroute.santiago.kante.asRef
import app.omniroute.santiago.kante.askWithin
import app.omniroute.santiago.kante.parseBuffer
import app.omniroute.santiago.sharing.SharedTrip
import app.omniroute.santiago.sharing.buildShare
import java.io.IOException
import java.time.LocalDate
import java.time.LocalTime
import kante.v1.Journey
import kante.v1.Place
import kante.v1.PlanOptions
import kante.v1.PlanRequest
import kante.v1.PlanResponse
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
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
    val saved: SharedTrip? = null,
) {
    fun request(): PlanRequest {
        val request = PlanRequest.newBuilder().setFrom(from.asOriginRef()).setTo(to.asRef()).setOptions(options)
        if (evening != null) request.setTime(evening.arriveBy).setArriveBy(true)
        if (saved != null) {
            request.setTime(saved.at).setArriveBy(saved.arriveBy)
            for (via in saved.vias) {
                request.addVia(via.toBuilder().setPlace(via.place.toBuilder().clearName()))
            }
        }
        return request.build()
    }
}

internal data class NowSelection(val query: NowQuery, val journey: Journey) {
    val trip: SharedTrip
        get() = query.saved ?: buildShare(query.from, query.to, journey, vias = journey.viaList)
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
        query.saved?.let { trip ->
            // The engine can restore a retimed or renamed ride. Its best alternative is not the saved trip.
            if (trip.rides == null || !plan.choice.hasWanted()) return null
            val wanted = plan.choice.wanted
            val match =
                plan.journeysList.firstOrNull { it.id == wanted } ?: walk?.takeIf { it.id == wanted } ?: return null
            val exact = if (trip.vias.isEmpty()) match else match.toBuilder().clearVia().addAllVia(trip.vias).build()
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

internal sealed interface NowLoad {
    data class Ready(val answer: NowAnswer) : NowLoad

    data object NotReady : NowLoad

    data class Unavailable(val reason: LocalEngine.ClosedReason = LocalEngine.ClosedReason.None) : NowLoad
}

/** Both the automatic home card and explicit time picker may contain private places on every page. */
internal suspend fun NowQuery.loadCached(local: LocalEngine?, now: Int): NowAnswer? =
    (loadCachedOutcome(local, now) as? NowLoad.Ready)?.answer

internal suspend fun NowQuery.loadCachedOutcome(local: LocalEngine?, now: Int): NowLoad {
    if (local == null) return NowLoad.Unavailable()
    if (!local.isReady) {
        val reason = local.closedReason.value
        return if (reason == LocalEngine.ClosedReason.None) NowLoad.NotReady else NowLoad.Unavailable(reason)
    }
    return withContext(Dispatchers.Default) {
        when (val outcome = loadOutcome(now, local::ask)) {
            is NowLoad.Unavailable -> NowLoad.Unavailable(local.closedReason.value)
            else -> outcome
        }
    }
}

/** Request one page at a time. Each further choice includes the earlier pages, like the planner. */
internal suspend fun NowQuery.load(
    now: Int,
    ask: suspend (method: String, request: ByteArray, alone: Boolean) -> LocalEngine.Answer,
): NowAnswer? = (loadOutcome(now, ask) as? NowLoad.Ready)?.answer

internal suspend fun NowQuery.loadOutcome(
    now: Int,
    ask: suspend (method: String, request: ByteArray, alone: Boolean) -> LocalEngine.Answer,
): NowLoad {
    val base = request()
    var prior: PlanResponse? = null
    var live = true
    var page = 0
    while (true) {
        val request = prior?.let { base.toBuilder().setPage(it.earlier).build() } ?: base
        val chosen = choosing(request, lessOutside, saved?.rides, prior?.choice) ?: return NowLoad.Unavailable()
        // Even a normal local Plan can download map pieces specific to a private address.
        val result = askWithin(9_000) { ask("CachedPlan", chosen.toByteArray(), true) }
        if (result is LocalEngine.Answer.Refused && result.code == 5) {
            return NowLoad.Ready(NowAnswer(this, prior ?: PlanResponse.getDefaultInstance(), live, page))
        }
        if (result == LocalEngine.Answer.Later || result == LocalEngine.Answer.PathsLater) return NowLoad.NotReady
        if (result !is LocalEngine.Answer.Done) return NowLoad.Unavailable()
        val response =
            try {
                result.use { PlanResponse.parser().parseBuffer(it.buffer).held() }
            } catch (_: IOException) {
                return NowLoad.Unavailable()
            }
        live = live && result.isLive
        val merged =
            if (prior == null) response
            else response.reconcile(prior, earlier = true)?.plan ?: return NowLoad.Unavailable()
        val answer = NowAnswer(this, merged, live, page)
        if (
            evening == null ||
                merged.earlier.isEmpty() ||
                prior?.earlier == merged.earlier ||
                answer.read(now)?.earlier != true
        )
            return NowLoad.Ready(answer)
        prior = merged
        page++
    }
}
