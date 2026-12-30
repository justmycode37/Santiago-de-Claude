package app.omniroute.santiago.journeys

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import app.omniroute.santiago.TimetableWindow
import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import kante.v1.Journey
import kante.v1.PlanResponse
import kotlinx.coroutines.Job
import org.json.JSONArray
import org.json.JSONObject

/** Only Rust changes the lifecycle. Requests, cursors and cancellation handles stay here. */
internal class PlanFlow(private var state: JSONObject? = null) {
    private var epoch = Any()
    var work: Job? = null

    class Ticket internal constructor(internal val id: Long, val remote: Boolean, internal val epoch: Any)

    var publicTrip by mutableStateOf(state?.optBoolean("publicTrip") == true)
        private set

    // State objects are never mutated. Keep a retry's constraints across clearing the old Android workspace.
    fun continuing() = PlanFlow(state)

    private fun step(
        event: String,
        allowed: Boolean = false,
        id: Long? = null,
        result: PlanResponse? = null,
        retry: Boolean = false,
        resetList: Boolean = false,
        results: JSONObject? = null,
    ): JSONObject? {
        val question =
            JSONObject()
                .put("state", state)
                .put("event", event)
                .put("retry", retry)
                .put("resetList", resetList)
                .put("results", results)
                .put("id", id)
                .put("allowed", allowed)
                .put("earlier", !result?.earlier.isNullOrEmpty())
                .put("later", !result?.later.isNullOrEmpty())
        val reply = (Rules.ask(RuleName.PLAN_FLOW, question) as? JSONObject)?.takeIf { it.has("state") }
        if (reply == null || !reply.isNull("cancel")) {
            work?.cancel()
            work = null
        } else if (reply.getString("effect") in setOf("publish", "retain", "fail")) {
            work = null
        }
        state = reply?.optJSONObject("state")
        publicTrip = state?.opt("publicTrip") == true
        if (reply == null) epoch = Any()
        return reply?.takeIf { it.getBoolean("accepted") }
    }

    private fun issue(answer: JSONObject?) = answer?.let {
        Ticket(it.getJSONObject("state").getLong("id"), it.getBoolean("remote"), epoch)
    }

    fun begin(retry: Boolean, allowed: Boolean, resetList: Boolean = false) =
        issue(step("begin", allowed, retry = retry, resetList = resetList))

    fun page(earlier: Boolean, allowed: Boolean) = issue(step(if (earlier) "earlier" else "later", allowed))

    fun finish(ticket: Ticket, result: PlanResponse? = null): Boolean =
        ticket.epoch === epoch &&
            step(if (result == null) "failure" else "success", id = ticket.id, result = result) != null

    fun restore(result: PlanResponse?, allowed: Boolean) {
        step("restore", allowed, result = result)
    }

    fun cancel() {
        step("cancel")
    }

    fun revoke() {
        state?.let { step("revoke", id = it.getLong("id")) }
    }

    fun refresh(allowed: Boolean): Boolean = step("refresh", allowed)?.opt("remote") == true

    /** A boundary lookup may suspend. Read the current selection again when the metadata arrives. */
    suspend fun complete(
        ticket: Ticket,
        result: PlanResponse,
        current: PlanResponse? = null,
        arriveBy: Boolean = false,
        requireLive: Boolean = false,
        selection: () -> Journey? = { null },
        coverage: (suspend () -> TimetableWindow?)? = null,
    ): JourneyPage? {
        val facts = result.evidence(current, arriveBy, requireLive)
        var lookup = coverage
        while (ticket.epoch === epoch) {
            val selected = selection()
            facts
                .put("selected", selected?.row(walk = current?.walkOnly?.id == selected.id))
                .put("lookupCoverage", lookup != null)
            val reply = step("complete", id = ticket.id, results = facts) ?: return null
            when (reply.getString("effect")) {
                "coverage" -> {
                    val window = lookup?.invoke()
                    facts.put("validFrom", window?.first?.toString()).put("validTo", window?.last?.toString())
                    lookup = null
                }
                "publish",
                "fail" -> return result.materialize(reply.getJSONObject("rows"), current, selected)
                else -> return null
            }
        }
        return null
    }

    fun restoreSelection(result: PlanResponse, index: Int, recorded: Boolean, allowed: Boolean): Journey? {
        val input =
            JSONObject()
                .put("index", index)
                .put("list", JSONArray(result.journeysList.map { it.id }))
                .put("walk", result.walkOnly.id.takeIf { result.hasWalkOnly() })
                .put("recorded", recorded)
                .put("allowed", allowed)
        val restored = planDecision("restore", input) as? JSONObject
        restore(result, restored?.optBoolean("allowed") == true)
        val id = restored?.opt("selected") as? String ?: return null
        return (result.journeysList + result.walkOnly).first { it.id == id }
    }
}

internal fun planDecision(name: String, facts: JSONObject): Any? =
    Rules.ask(RuleName.PLAN_FLOW, JSONObject().put("event", "decide").put("action", JSONObject().put(name, facts)))

internal fun PlanResponse.needsMap(journey: Journey): Boolean =
    planDecision(
        "replan",
        JSONObject()
            .put("map", true)
            .put("realtime", realtime)
            .put("wanted", choice.hasWanted())
            .put("shared", choice.wanted.takeIf { choice.hasWanted() })
            .put("selected", journey.id)
            .put("approximate", journey.legsList.any { it.hasWalk() && it.walk.approximate }),
    ) == "replaceLive"

/** The native model stays on this device. Only the IDs returned by Rust index the protobufs. */
internal data class JourneyPage(
    val plan: PlanResponse,
    val selected: Journey?,
    val shared: Journey?,
    val checkBoundary: Boolean,
    val boundary: String?,
)

private fun Journey.row(walk: Boolean = false, dated: Boolean = false) =
    JSONObject()
        .put("id", id)
        .put("rides", rideKey())
        .put("dep", dep)
        .put("arr", arr)
        .put("transfers", transfers)
        .put("missed", missed)
        .put("cancelled", cancelled)
        .put("walk", walk)
        .put("day", if (dated) swissDate(dep).toString() else null)

internal fun PlanResponse.recordSelection(selected: Journey): Int? {
    val input =
        JSONObject()
            .put("list", JSONArray(journeysList.map { it.row() }))
            .put("walk", walkOnly.takeIf { hasWalkOnly() }?.row())
            .put("selected", selected.row())
    return (planDecision("record", input) as? Number)?.toInt()
}

private fun PlanResponse.rows(dated: Boolean = false) =
    JSONArray().also { rows ->
        journeysList.forEach { rows.put(it.row(dated = dated)) }
        if (hasWalkOnly()) rows.put(walkOnly.row(walk = true))
    }

private fun PlanResponse.cursors() = JSONObject().put("earlier", earlier).put("later", later)

internal fun PlanResponse.pageDirection(cursor: String): Boolean? =
    (planDecision("page", cursors().put("cursor", cursor)) as? JSONObject)?.getBoolean("earlier")

private fun PlanResponse.evidence(current: PlanResponse?, arriveBy: Boolean, requireLive: Boolean): JSONObject {
    val facts =
        JSONObject()
            .put("incoming", rows())
            .put("cursors", cursors())
            .put("best", choice.best.takeIf { choice.hasBest() })
            .put("wanted", choice.wanted.takeIf { choice.hasWanted() })
            .put("offers", if (hasChoice()) JSONArray(choice.offersList.map { it.id }) else null)
            .put("followWanted", current == null)
            .put("arriveBy", arriveBy)
            .put("realtime", realtime)
            .put("requireLive", requireLive)
    if (current != null) {
        facts
            .put("previous", current.rows(dated = true))
            .put("previousCursors", current.cursors())
            .put("shown", JSONArray(current.choice.offersList.map { it.id }))
            .put("previousBest", current.choice.best.takeIf { current.choice.hasBest() })
            .put("previousWanted", current.choice.wanted.takeIf { current.choice.hasWanted() })
    }
    return facts
}

/** Standalone results, e.g. a last connection search with no foreground store. */
internal fun PlanResponse.reconcile(
    current: PlanResponse? = null,
    earlier: Boolean = false,
    selected: Journey? = null,
    arriveBy: Boolean = false,
    coverage: TimetableWindow? = null,
    requireLive: Boolean = false,
): JourneyPage? {
    val facts = evidence(current, arriveBy, requireLive)
    if (current == null) facts.remove("offers") else facts.put("direction", if (earlier) "earlier" else "later")
    facts
        .put("selected", selected?.row(walk = current?.walkOnly?.id == selected.id))
        .put("validFrom", coverage?.first?.toString())
        .put("validTo", coverage?.last?.toString())
    val input = JSONObject().put("event", "reconcile").put("results", facts)
    val answer = Rules.ask(RuleName.PLAN_FLOW, input) as? JSONObject ?: return null
    return if (answer.getBoolean("usable")) materialize(answer, current, selected) else null
}

private fun PlanResponse.materialize(answer: JSONObject, current: PlanResponse?, selected: Journey?): JourneyPage {
    val known =
        buildMap<String, Journey> {
            if (selected != null) put(selected.id, selected)
            current?.journeysList?.forEach { put(it.id, it) }
            journeysList.forEach { put(it.id, it) }
            val source = current ?: this@materialize
            if (source.hasWalkOnly()) put(source.walkOnly.id, source.walkOnly)
        }
    val ids = answer.getJSONArray("list")
    val result = (current ?: this).toBuilder().clearJourneys().clearEarlier().clearLater()
    if (answer.getBoolean("useIncomingChoice")) result.setChoice(choice)
    for (i in 0 until ids.length()) result.addJourneys(known.getValue(ids.getString(i)))
    val cursors = answer.getJSONObject("cursors")
    (cursors.opt("earlier") as? String)?.let { result.setEarlier(it) }
    (cursors.opt("later") as? String)?.let { result.setLater(it) }
    return JourneyPage(
        result.build(),
        (answer.opt("selected") as? String)?.let(known::getValue),
        (answer.opt("shared") as? String)?.let(known::getValue),
        answer.getBoolean("checkBoundary"),
        answer.opt("boundary") as? String,
    )
}
