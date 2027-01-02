package app.omniroute.santiago.live

import app.omniroute.santiago.journeys.Heard
import app.omniroute.santiago.journeys.hear
import app.omniroute.santiago.journeys.rideKey
import app.omniroute.santiago.journeys.sameAs
import app.omniroute.santiago.journeys.told
import app.omniroute.santiago.kante.StartupPolicy
import app.omniroute.santiago.kante.TimelineWire
import java.io.IOException
import kante.v1.Journey
import kante.v1.PlanOptions
import kante.v1.PlanResponse
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** [answered]: with live data. Null: nothing was to be asked. */
internal data class LiveResult(val plan: PlanResponse?, val selected: Journey, val answered: Boolean?)

/**
 * One reader per open plan. A brief return from a trip sheet reuses a recent answer, but never masks errors with stale
 * forecast data. [refine]: gives a journey the ways of its walks, one that they look at with all there are.
 */
internal class PlanLive(
    private val ask: suspend (String) -> String,
    private val refine: suspend (Journey, PlanOptions, Boolean) -> Journey,
) {
    /** What was answered of which journeys ([rideKey]), and when that was. All of it with live times of then. */
    private var last: Pair<List<Pair<List<String>, String>>, Long>? = null

    /** What was answered a moment ago of all of [journeys], for them as they are now. */
    private fun recent(journeys: List<Journey>, nowMs: Long, options: PlanOptions): Map<String, Heard>? {
        val (answers, at) = last ?: return null
        if (nowMs - at !in 0L until StartupPolicy.journeyPollS * 1000L) return null
        val now = journeys.associateBy { it.rideKey() }
        if (answers.sumOf { (of, _) -> of.count(now::containsKey) } < now.size) return null
        return buildMap {
            for ((of, answer) in answers) {
                val some = of.map { now[it] ?: Journey.getDefaultInstance() }
                of.zip(some.hear(answer, at, options)).forEach { (key, it) ->
                    if (key in now) put(key, it ?: return null)
                }
            }
        }
            .takeIf { all -> all.values.all { it.live } }
    }

    private suspend fun fresh(
        requests: List<TimelineWire.Request>,
        journeys: List<Journey>,
        nowMs: Long,
        options: PlanOptions,
    ): Map<String, Heard> {
        last = null
        val answers = ArrayList<Pair<List<String>, String>>()
        val heard = HashMap<String, Heard>()
        for (request in requests) {
            val some = request.of.map(journeys::get)
            // (what was answered already counts: the first question has the trip that is chosen)
            val answer =
                try {
                    ask(request.question)
                } catch (_: IOException) {
                    break
                }
            answers += some.map { it.rideKey() } to answer
            some.zip(some.hear(answer, nowMs, options)).forEach { (j, it) -> if (it != null) heard[j.rideKey()] = it }
        }
        if (answers.size == requests.size && heard.values.all { it.live }) last = answers to nowMs
        return heard
    }

    suspend fun update(
        plan: PlanResponse?,
        active: Journey,
        options: PlanOptions,
        nowMs: Long,
        alternatives: Boolean,
        force: Boolean = false,
    ): LiveResult =
        withContext(Dispatchers.Default) {
            val others = if (alternatives) plan?.journeysList.orEmpty().filterNot { it.sameAs(active) } else emptyList()
            val all = listOf(active) + others
            val asks = TimelineWire.ask(TimelineWire.Ask(journeys = all.map { it.told() }, now = nowMs / 1000.0))
            val requests = asks?.requests.orEmpty()
            if (requests.isEmpty()) return@withContext LiveResult(plan, active, null)
            val due = requests.flatMap { it.of }.map(all::get)
            val heard = (if (force) null else recent(due, nowMs, options)) ?: fresh(requests, all, nowMs, options)
            if (heard.isEmpty()) return@withContext LiveResult(plan, active, false)
            suspend fun now(journey: Journey, opened: Boolean = false): Journey {
                val new = heard[journey.rideKey()]?.journey ?: return journey
                val isSame = new.legsList == journey.legsList && new.said == journey.said
                return if (isSame) new else refine(new, options, opened)
            }
            val selected = now(active, opened = true)
            var changed: PlanResponse.Builder? = null
            if (plan != null) {
                for ((i, j) in plan.journeysList.withIndex()) {
                    val result = if (active.sameAs(j)) selected else now(j)
                    if (result !== j && result != j) {
                        if (changed == null) changed = plan.toBuilder()
                        changed.setJourneys(i, result)
                    }
                }
            }
            LiveResult(changed?.build() ?: plan, selected, heard.values.all { it.live })
        }
}
