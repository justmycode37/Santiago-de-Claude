package app.omniroute.santiago.journeys

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import app.omniroute.santiago.TimetableWindow
import app.omniroute.santiago.kante.PlanWire
import app.omniroute.santiago.kante.PlanWire.Direction
import app.omniroute.santiago.kante.PlanWire.Effect
import app.omniroute.santiago.kante.PlanWire.Event
import kante.v1.Journey
import kante.v1.PlanResponse
import kotlinx.coroutines.Job

/** Rust owns transitions. Only the work handle and an epoch across bridge outages live here. */
internal class PlanFlow(initial: PlanWire.State? = null) {
    private var state by mutableStateOf(initial)
    private var epoch = Any()
    var work: Job? = null

    class Ticket internal constructor(internal val id: Long, val remote: Boolean, internal val epoch: Any)

    val publicTrip: Boolean
        get() = state?.publicTrip == true

    fun continuing() = PlanFlow(state)

    private fun step(input: PlanWire.Question): PlanWire.Reply? {
        val reply = PlanWire.step(input.copy(state = state))
        if (reply == null || reply.cancel != null) work?.cancel()
        if (reply == null || reply.release) work = null
        state = reply?.state
        if (reply == null) epoch = Any()
        return reply?.takeIf { it.accepted }
    }

    private fun issue(input: PlanWire.Question) = step(input)?.let { Ticket(it.state.id, it.remote, epoch) }

    fun begin(retry: Boolean, allowed: Boolean, resetList: Boolean = false) =
        issue(PlanWire.Question(event = Event.BEGIN, allowed = allowed, retry = retry, resetList = resetList))

    fun page(earlier: Boolean, allowed: Boolean) =
        issue(PlanWire.Question(event = if (earlier) Event.EARLIER else Event.LATER, allowed = allowed))

    fun finish(ticket: Ticket, result: PlanResponse? = null): Boolean =
        ticket.epoch === epoch &&
            step(
                PlanWire.Question(
                    event = if (result == null) Event.FAILURE else Event.SUCCESS,
                    id = ticket.id,
                    earlier = !result?.earlier.isNullOrEmpty(),
                    later = !result?.later.isNullOrEmpty(),
                ),
            ) != null

    fun restore(result: PlanResponse?, allowed: Boolean) {
        step(
            PlanWire.Question(
                event = Event.RESTORE,
                allowed = allowed,
                earlier = !result?.earlier.isNullOrEmpty(),
                later = !result?.later.isNullOrEmpty(),
            ),
        )
    }

    fun cancel() {
        step(PlanWire.Question(event = Event.CANCEL))
    }

    fun revoke() {
        state?.let { step(PlanWire.Question(event = Event.REVOKE, id = it.id)) }
    }

    fun refresh(allowed: Boolean): Boolean =
        step(PlanWire.Question(event = Event.REFRESH, allowed = allowed))?.remote == true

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
        var window: TimetableWindow? = null
        while (ticket.epoch === epoch) {
            val selected = selection()
            val rows = facts.withSelection(selected, current, window).copy(lookupCoverage = lookup != null)
            val reply = step(PlanWire.Question(event = Event.COMPLETE, id = ticket.id, results = rows)) ?: return null
            when (reply.effect) {
                Effect.COVERAGE -> {
                    window = lookup?.invoke()
                    lookup = null
                }
                Effect.PUBLISH,
                Effect.FAIL -> return result.materialize(requireNotNull(reply.rows), current, selected)
                else -> return null
            }
        }
        return null
    }

    fun restoreSelection(result: PlanResponse, index: Int, recorded: Boolean, allowed: Boolean): Journey? {
        val restored =
            PlanWire.restore(
                PlanWire.Snapshot(
                    index = index,
                    list = result.journeysList.map { it.id },
                    walk = result.walkOnly.id.takeIf { result.hasWalkOnly() },
                    recorded = recorded,
                    allowed = allowed,
                ),
            )
        restore(result, restored?.allowed == true)
        val id = restored?.selected ?: return null
        return (result.journeysList + result.walkOnly).first { it.id == id }
    }
}

internal fun PlanResponse.needsMap(journey: Journey): Boolean =
    PlanWire.replan(
        PlanWire.Replan(
            map = true,
            realtime = realtime,
            wanted = choice.hasWanted(),
            shared = choice.wanted.takeIf { choice.hasWanted() },
            selected = journey.id,
            approximate = journey.legsList.any { it.hasWalk() && it.walk.approximate },
        ),
    ) == PlanWire.ReplanDecision.REPLACE_LIVE

/** The native model stays on this device. Only the IDs returned by Rust index the protobufs. */
internal data class JourneyPage(
    val plan: PlanResponse,
    val selected: Journey?,
    val shared: Journey?,
    val checkBoundary: Boolean,
    val boundary: String?,
)

private fun Journey.row(walk: Boolean = false, dated: Boolean = false) =
    PlanWire.Row(
        id = id,
        rides = rideKey(),
        dep = dep.toLong(),
        arr = arr.toLong(),
        transfers = transfers.toLong(),
        missed = missed,
        cancelled = cancelled,
        walk = walk,
        day = if (dated) swissDate(dep).toString() else null,
    )

internal fun PlanResponse.recordSelection(selected: Journey): Int? =
    PlanWire.record(
        PlanWire.Record(
            list = journeysList.map { it.row() },
            walk = walkOnly.takeIf { hasWalkOnly() }?.row(),
            selected = selected.row(),
        ),
    )

private fun PlanResponse.rows(dated: Boolean = false) = buildList {
    journeysList.forEach { add(it.row(dated = dated)) }
    if (hasWalkOnly()) add(walkOnly.row(walk = true))
}

private fun PlanResponse.cursors() = PlanWire.Cursors(earlier = earlier, later = later)

internal fun PlanResponse.pageDirection(cursor: String): Boolean? =
    PlanWire.page(PlanWire.Page(earlier = earlier, later = later, cursor = cursor))?.earlier

private fun PlanResponse.evidence(current: PlanResponse?, arriveBy: Boolean, requireLive: Boolean) =
    PlanWire.Results(
        incoming = rows(),
        cursors = cursors(),
        best = choice.best.takeIf { choice.hasBest() },
        wanted = choice.wanted.takeIf { choice.hasWanted() },
        offers = if (hasChoice()) choice.offersList.map { it.id } else null,
        followWanted = current == null,
        arriveBy = arriveBy,
        realtime = realtime,
        requireLive = requireLive,
        previous = current?.rows(dated = true).orEmpty(),
        previousCursors = current?.cursors() ?: PlanWire.Cursors(),
        shown = current?.choice?.offersList.orEmpty().map { it.id },
        previousBest = current?.choice?.takeIf { it.hasBest() }?.best,
        previousWanted = current?.choice?.takeIf { it.hasWanted() }?.wanted,
    )

private fun PlanWire.Results.withSelection(selected: Journey?, current: PlanResponse?, window: TimetableWindow?) =
    copy(
        selected = selected?.row(walk = current?.walkOnly?.id == selected.id),
        validFrom = window?.first?.toString(),
        validTo = window?.last?.toString(),
    )

/** Standalone results, e.g. a last connection search with no foreground store. */
internal fun PlanResponse.reconcile(
    current: PlanResponse? = null,
    earlier: Boolean = false,
    selected: Journey? = null,
    arriveBy: Boolean = false,
    coverage: TimetableWindow? = null,
    requireLive: Boolean = false,
): JourneyPage? {
    val facts = evidence(current, arriveBy, requireLive).withSelection(selected, current, coverage)
    val input =
        if (current == null) facts.copy(offers = null)
        else facts.copy(direction = if (earlier) Direction.EARLIER else Direction.LATER)
    val answer = PlanWire.reconcile(input) ?: return null
    return if (answer.usable) materialize(answer, current, selected) else null
}

private fun PlanResponse.materialize(
    answer: PlanWire.Reconciled,
    current: PlanResponse?,
    selected: Journey?,
): JourneyPage {
    val known =
        buildMap<String, Journey> {
            if (selected != null) put(selected.id, selected)
            current?.journeysList?.forEach { put(it.id, it) }
            journeysList.forEach { put(it.id, it) }
            val source = current ?: this@materialize
            if (source.hasWalkOnly()) put(source.walkOnly.id, source.walkOnly)
        }
    val result = (current ?: this).toBuilder().clearJourneys().clearEarlier().clearLater()
    if (answer.useIncomingChoice) result.setChoice(choice)
    answer.list.forEach { result.addJourneys(known.getValue(it)) }
    answer.cursors.earlier?.let { result.setEarlier(it) }
    answer.cursors.later?.let { result.setLater(it) }
    return JourneyPage(
        result.build(),
        answer.selected?.let(known::getValue),
        answer.shared?.let(known::getValue),
        answer.checkBoundary,
        answer.boundary,
    )
}
