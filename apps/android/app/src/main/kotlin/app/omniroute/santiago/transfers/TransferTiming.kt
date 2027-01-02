package app.omniroute.santiago.transfers

import app.omniroute.santiago.kante.FollowWire.Kind
import app.omniroute.santiago.kante.FollowWire.Stage
import app.omniroute.santiago.tracking.LiveTrip
import app.omniroute.santiago.tracking.key
import kante.v1.AlertKind
import kante.v1.AlertSeverity
import kante.v1.Journey
import kante.v1.JourneyAlert
import kante.v1.PlanOptions
import kante.v1.Walk
import kante.v1.WalkKind

internal const val PLATFORM_CHANGED = "Platform changed. Check the station signs for the new walking route."

private const val MODEL_NOTE = "Station route: "

internal val JourneyAlert.stationWarning: Boolean
    get() =
        kind == AlertKind.ALERT_KIND_OTHER &&
            severityValue >= AlertSeverity.ALERT_SEVERITY_WARNING_VALUE &&
            (text.startsWith(MODEL_NOTE) || text == PLATFORM_CHANGED)

internal val Walk.directionsUnavailable: Boolean
    get() = approximate && geometry.isEmpty() && distanceM == 0 && stepsCount == 0

/**
 * It was said of the journey as planned ([plan]), and what was [heard] since or another way of its walk says otherwise.
 */
internal fun JourneyAlert.isObsolete(plan: Journey, heard: Map<String, LiveTrip>, step: Stage?): Boolean {
    fun tripAt(i: Int) = plan.legsList.getOrNull(i)?.takeIf { it.hasRide() }?.let { heard[it.ride.key]?.trip }
    val trip = if (hasLeg()) tripAt(leg)?.takeIf { it.callsCount > 0 } else null
    val isReplaced = step != null && (step.lost || step.way != null)
    return when (kind) {
        // The change itself states these.
        AlertKind.ALERT_KIND_MISSED_CONNECTION,
        AlertKind.ALERT_KIND_TIGHT_CHANGE -> true
        AlertKind.ALERT_KIND_CANCELLED ->
            if (hasLeg()) trip?.cancelled == false
            else plan.legsList.indices.filter { plan.getLegs(it).hasRide() }.all { tripAt(it)?.cancelled == false }
        // The row and ride now state these directly. Don't retain text that
        // mentions a previous delay or the platform before the change.
        AlertKind.ALERT_KIND_DELAY,
        AlertKind.ALERT_KIND_PLATFORM_CHANGE -> trip != null
        AlertKind.ALERT_KIND_LONG_WALK -> isReplaced
        AlertKind.ALERT_KIND_OTHER ->
            isReplaced &&
                (text.startsWith("Walking time for the change at ") &&
                    text.endsWith("is estimated (path not mapped)") ||
                    text.startsWith("No step-free way is known ") && "this walk is guessed there" in text)
        else -> false
    }
}

/** What is to be said of this walk of [step], the leg [index], by the [way] that was found for it since. */
internal fun Walk.notices(step: Stage, way: Journey.Way?, index: Int, options: PlanOptions): List<JourneyAlert> =
    buildList {
        fun alert(kind: AlertKind, severity: AlertSeverity, text: String) {
            add(JourneyAlert.newBuilder().setKind(kind).setSeverity(severity).setLeg(index).setText(text).build())
        }
        // (at a change it is another platform; elsewhere every new end is one)
        if (step.newWay || step.lost && step.kind != Kind.CHANGE) {
            alert(AlertKind.ALERT_KIND_OTHER, AlertSeverity.ALERT_SEVERITY_WARNING, PLATFORM_CHANGED)
            return@buildList
        }
        if (way == null) return@buildList
        if (way.notice.isNotEmpty())
            alert(
                AlertKind.ALERT_KIND_OTHER,
                if (way.hasWalk()) AlertSeverity.ALERT_SEVERITY_INFO else AlertSeverity.ALERT_SEVERITY_WARNING,
                MODEL_NOTE + way.notice,
            )
        val limit = options.maxWalkMin.takeIf { options.hasMaxWalkMin() && it > 0 } ?: 20f
        if (way.hasWalk() && kind != WalkKind.WALK_KIND_TRANSFER && durationS > limit * 60)
            alert(
                AlertKind.ALERT_KIND_LONG_WALK,
                AlertSeverity.ALERT_SEVERITY_INFO,
                "Longer than your maximum walk",
            )
    }
