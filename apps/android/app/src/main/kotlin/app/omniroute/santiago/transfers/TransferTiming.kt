package app.omniroute.santiago.transfers

import app.omniroute.santiago.journeys.SpareLevel
import app.omniroute.santiago.journeys.arrival
import app.omniroute.santiago.journeys.departure
import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import kante.v1.AlertKind
import kante.v1.AlertSeverity
import kante.v1.ChangeLevel
import kante.v1.Journey
import kante.v1.JourneyAlert
import kante.v1.Leg
import kante.v1.PlanOptions
import kante.v1.SaidChange
import kante.v1.StopCall
import kante.v1.Walk
import kante.v1.WalkKind
import kante.v1.WalkPoint
import org.json.JSONObject

internal data class Measurement(val spare: Int, val level: SpareLevel)

internal fun measuredChange(
    change: SaidChange?,
    roomS: Int,
    walkS: Int,
    stayS: Int = 0,
    laterS: Int = 0,
    marginS: Int = 0,
): Measurement {
    val limits = change?.let { c ->
        JSONObject().apply {
            if (c.hasSpareS()) put("spareS", c.spareS)
            if (c.hasTightOverS()) put("tightOverS", c.tightOverS)
            if (c.hasMissedOverS()) put("missedOverS", c.missedOverS)
        }
    }
    val input =
        JSONObject()
            .put("roomS", roomS)
            .put("walkS", walkS)
            .put("stayS", stayS)
            .put("laterS", laterS)
            .put("marginS", marginS)
            .put("said", limits)
    val answer = Rules.ask(RuleName.WAYS, JSONObject().put("change", input)) as? JSONObject
    if (answer != null)
        return Measurement(answer.getInt("spare"), SpareLevel.valueOf(answer.getString("level").uppercase()))
    // A build without a local engine keeps the server's assessment.
    val level =
        when (change?.level) {
            ChangeLevel.CHANGE_LEVEL_MISSED -> SpareLevel.MISSED
            ChangeLevel.CHANGE_LEVEL_OK -> SpareLevel.OK
            else -> SpareLevel.TIGHT
        }
    return Measurement(roomS - walkS, level)
}

private fun StopCall.point(old: WalkPoint): WalkPoint =
    old.toBuilder()
        .setQuay(quay)
        .setName(quay.stationName.ifBlank { old.name })
        .apply {
            if (this@point.quay.hasPos()) setPos(this@point.quay.pos) else if (old.changed(this@point)) clearPos()
        }
        .build()

internal data class TimedWalk(
    val walk: Walk,
    val spare: Int?,
    val notice: String?,
    val keepEnginePath: Boolean = false,
    val level: SpareLevel? = null,
)

/**
 * A first walk still ends at the planned time at the platform. A change and a final walk start at live arrival. The UI
 * shows actual seconds to spare, while Kante's slack_s additionally reserves the requested transfer margin. [change]:
 * the engine says that the change is as planned.
 */
internal fun StationPath.timed(
    original: Walk,
    before: StopCall?,
    after: StopCall?,
    options: PlanOptions,
    change: SaidChange? = null,
): TimedWalk? {
    val unknown = walk.directionsUnavailable
    val start =
        when {
            before == null -> if (unknown) original.dep else original.arr - walk.durationS
            before.arrival != null -> requireNotNull(before.arrival)
            unknown -> original.dep
            else -> return null
        }
    val departure = after?.departure
    if (!unknown && (start <= 0 || after != null && departure == null)) return null
    if (walk.durationS < 0 || start > Int.MAX_VALUE - walk.durationS) return null
    val end = start + walk.durationS
    val transfer = original.kind == WalkKind.WALK_KIND_TRANSFER
    val stay = change?.stayS ?: 0
    val timing =
        if (transfer && departure != null && before != null)
            measuredChange(
                change,
                departure - start - stay,
                walk.durationS,
                stayS = stay,
                marginS = options.transferMarginS,
            )
        else null
    val spare = timing?.spare ?: departure?.minus(end)
    val result =
        walk
            .toBuilder()
            .setKind(original.kind)
            .setDep(start)
            .setArr(end)
            .setFrom(before?.point(original.from) ?: original.from)
            .setTo(after?.point(original.to) ?: original.to)
    if (!unknown && spare != null) result.setSlackS(spare - if (transfer) options.transferMarginS else 0)
    // The published minimum belongs to the old pair of boarding points.
    if (!unknown && original.hasOfficialMinS() && !original.from.changed(before) && !original.to.changed(after))
        result.setOfficialMinS(original.officialMinS)
    if (!unknown && before == null && original.hasStartDoor() && !walk.hasStartDoor())
        result.setStartDoor(original.startDoor)
    if (!unknown && after == null && !walk.hasDoor()) {
        if (original.hasDoor()) result.setDoor(original.door)
        result.setNoStepFreeDoor(original.noStepFreeDoor)
    }
    return TimedWalk(result.build(), spare, notice, level = timing?.level)
}

private const val MODEL_NOTE = "Station route: "

internal val JourneyAlert.stationWarning: Boolean
    get() =
        kind == AlertKind.ALERT_KIND_OTHER &&
            severityValue >= AlertSeverity.ALERT_SEVERITY_WARNING_VALUE &&
            (text.startsWith(MODEL_NOTE) || text == PLATFORM_CHANGED)

private fun JourneyAlert.superseded(change: TimedWalk): Boolean =
    when (kind) {
        AlertKind.ALERT_KIND_TIGHT_CHANGE,
        AlertKind.ALERT_KIND_MISSED_CONNECTION -> !change.keepEnginePath || change.spare != null
        AlertKind.ALERT_KIND_LONG_WALK -> !change.keepEnginePath
        AlertKind.ALERT_KIND_OTHER ->
            text.startsWith(MODEL_NOTE) ||
                text == PLATFORM_CHANGED ||
                !change.keepEnginePath &&
                    (text.startsWith("Walking time for the change at ") &&
                        text.endsWith("is estimated (path not mapped)") ||
                        text.startsWith("No step-free way is known ") && "this walk is guessed there" in text)
        else -> false
    }

private fun TimedWalk.alerts(index: Int, options: PlanOptions): List<JourneyAlert> = buildList {
    fun alert(kind: AlertKind, severity: AlertSeverity, text: String) {
        add(JourneyAlert.newBuilder().setKind(kind).setSeverity(severity).setLeg(index).setText(text).build())
    }
    if (notice == PLATFORM_CHANGED) {
        alert(AlertKind.ALERT_KIND_OTHER, AlertSeverity.ALERT_SEVERITY_WARNING, notice)
        return@buildList
    }
    if (notice != null)
        alert(
            AlertKind.ALERT_KIND_OTHER,
            if (keepEnginePath) AlertSeverity.ALERT_SEVERITY_WARNING else AlertSeverity.ALERT_SEVERITY_INFO,
            MODEL_NOTE + notice,
        )
    if (keepEnginePath && spare == null) return@buildList
    if (walk.kind == WalkKind.WALK_KIND_TRANSFER && spare != null) {
        when {
            level == SpareLevel.MISSED ->
                alert(
                    AlertKind.ALERT_KIND_MISSED_CONNECTION,
                    AlertSeverity.ALERT_SEVERITY_SEVERE,
                    "Not enough time for this change",
                )
            level == SpareLevel.TIGHT ->
                alert(
                    AlertKind.ALERT_KIND_TIGHT_CHANGE,
                    AlertSeverity.ALERT_SEVERITY_WARNING,
                    "Tight change",
                )
            walk.hasOfficialMinS() && spare + walk.durationS < walk.officialMinS ->
                alert(
                    AlertKind.ALERT_KIND_TIGHT_CHANGE,
                    AlertSeverity.ALERT_SEVERITY_INFO,
                    "Shorter than the official change time here",
                )
        }
    } else {
        val limit = options.maxWalkMin.takeIf { options.hasMaxWalkMin() && it > 0 } ?: 20f
        if (walk.durationS > limit * 60)
            alert(
                AlertKind.ALERT_KIND_LONG_WALK,
                AlertSeverity.ALERT_SEVERITY_INFO,
                "Longer than your maximum walk",
            )
    }
}

/**
 * Rebuild only when a walk was routed. Preserve unrelated service alerts, even when inserting a missing platform
 * transfer shifted their leg numbers.
 */
internal fun Journey.retimed(
    legs: List<Leg>,
    newIndices: IntArray,
    changes: Map<Int, TimedWalk>,
    options: PlanOptions,
): Journey {
    if (changes.isEmpty()) return this
    val out = toBuilder().clearLegs().addAllLegs(legs).clearAlerts()
    for (alert in alertsList) {
        val index = if (alert.hasLeg()) newIndices.getOrNull(alert.leg) else null
        val change = index?.let(changes::get)
        if (change != null && alert.superseded(change)) continue
        if (index != null && index != alert.leg) out.addAlerts(alert.toBuilder().setLeg(index))
        else out.addAlerts(alert)
    }
    for ((index, timed) in changes) out.addAllAlerts(timed.alerts(index, options))
    val begin = changes[0]?.walk?.dep ?: dep
    val end = changes[legs.lastIndex]?.walk?.arr ?: arr
    // A bad observation may put arrival before departure. Retain the old
    // overall times in that case, but still remove any obsolete directions.
    if (end >= begin) out.setDep(begin).setArr(end).setDurationS(end - begin)
    out.setWalkM(legs.sumOf { if (it.hasWalk()) it.walk.distanceM else 0 })
        .setWalkS(legs.sumOf { if (it.hasWalk()) it.walk.durationS else 0 })
    val result = out.build()
    return if (result == this) this else result
}
