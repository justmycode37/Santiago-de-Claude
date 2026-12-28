package app.omniroute.santiago.journeys

import app.omniroute.santiago.board.isPlatformChanged
import app.omniroute.santiago.transfers.directionsUnavailable
import app.omniroute.santiago.transfers.stationWarning
import kante.v1.AlertKind
import kante.v1.AlertSeverity
import kante.v1.Journey
import kante.v1.JourneyAlert
import kante.v1.QuayAccess
import kante.v1.Walk
import kante.v1.WalkKind
import kante.v1.Wheelchair

private val alreadyOnRow =
    setOf(
        AlertKind.ALERT_KIND_CANCELLED,
        AlertKind.ALERT_KIND_MISSED_CONNECTION,
        AlertKind.ALERT_KIND_TIGHT_CHANGE,
        AlertKind.ALERT_KIND_LONG_WALK,
    )

/**
 * The result row has room for the most consequential mobility issue. A missing record is uncertainty, never evidence of
 * a barrier or of access.
 */
internal enum class AccessIssue(val message: String, val severe: Boolean = false, val uncertain: Boolean = false) {
    BOARDING_UNKNOWN("Step-free boarding not confirmed", uncertain = true),
    WALK_UNKNOWN("Step-free access could not be confirmed", uncertain = true),
    ENTRANCE_UNKNOWN("No step-free entrance is mapped for this building", uncertain = true),
    DOOR_LIMITED("Wheelchair access is limited at this entrance"),
    STAFF("Boarding with staff help"),
    BOOK("Boarding help must be booked ahead"),
    CLOSED("Part of this walk is closed", severe = true),
    STEPS("This walk includes stairs or escalators", severe = true),
    DOOR_BLOCKED("Entrance is not wheelchair accessible", severe = true),
    INACCESSIBLE("Not wheelchair accessible", severe = true),
}

internal data class AccessNotice(val issue: AccessIssue, val stop: String = "")

internal val Walk.doorAccessIssue: AccessIssue?
    get() =
        when {
            !hasDoor() && !hasStartDoor() -> null
            startDoor.wheelchair == Wheelchair.WHEELCHAIR_NO || door.wheelchair == Wheelchair.WHEELCHAIR_NO ->
                AccessIssue.DOOR_BLOCKED
            startDoor.wheelchair == Wheelchair.WHEELCHAIR_LIMITED || door.wheelchair == Wheelchair.WHEELCHAIR_LIMITED ->
                AccessIssue.DOOR_LIMITED
            else -> null
        }

internal fun List<Part>.accessNotice(): AccessNotice? = mapNotNull { part ->
    when (part) {
        is Part.Ride -> {
            if (part.first.onboard || part.cancelled || part.from.skipped) return@mapNotNull null
            val quay = part.from.quay
            val issue =
                when (quay.access) {
                    QuayAccess.QUAY_ACCESS_AUTONOMOUS -> return@mapNotNull null
                    QuayAccess.QUAY_ACCESS_NOT_ACCESSIBLE -> AccessIssue.INACCESSIBLE
                    QuayAccess.QUAY_ACCESS_ASSISTED_ON_NOTICE -> AccessIssue.BOOK
                    QuayAccess.QUAY_ACCESS_ASSISTED -> AccessIssue.STAFF
                    else -> AccessIssue.BOARDING_UNKNOWN
                }
            AccessNotice(issue, quay.stationName)
        }
        is Part.Foot ->
            with(part.walk) {
                val doorIssue = doorAccessIssue
                when {
                    directionsUnavailable -> null // its platform-change notice is already on this row
                    hasStairs || hasEscalators -> AccessNotice(AccessIssue.STEPS)
                    closedM > 0 -> AccessNotice(AccessIssue.CLOSED)
                    doorIssue != null -> AccessNotice(doorIssue)
                    noStepFreeDoor -> AccessNotice(AccessIssue.ENTRANCE_UNKNOWN)
                    !confirmedStepFree -> AccessNotice(AccessIssue.WALK_UNKNOWN)
                    else -> null
                }
            }
    }
}
    .maxByOrNull { it.issue.ordinal }

/** Do not repeat warnings about the same door on every connection. They belong on that walk. */
internal fun Journey.rowAlert(firstRide: Int?): JourneyAlert? =
    alertsList
        .asSequence()
        .filter { alert ->
            val walk = if (alert.hasLeg()) legsList.getOrNull(alert.leg)?.takeIf { it.hasWalk() }?.walk else null
            alert.text.isNotBlank() &&
                alert.severityValue >= AlertSeverity.ALERT_SEVERITY_WARNING_VALUE &&
                alert.kind !in alreadyOnRow &&
                (walk == null || walk.kind == WalkKind.WALK_KIND_TRANSFER || alert.stationWarning) &&
                !(alert.kind == AlertKind.ALERT_KIND_PLATFORM_CHANGE && alert.hasLeg() && alert.leg == firstRide)
        }
        .maxByOrNull { it.severityValue }

internal data class DetailAlerts(val top: List<JourneyAlert>, val byWalk: Map<Int, List<JourneyAlert>>)

/**
 * Say each fact once, at the stop or walk it belongs to. Keep any unexplained warnings visible at the top, including
 * when the engine omitted the corresponding leg or its forecast.
 */
internal fun Journey.detailAlerts(parts: List<Part>, changes: List<Transfer>, transferMarginS: Int = 0): DetailAlerts {
    val walks = parts.filterIsInstance<Part.Foot>().mapTo(hashSetOf()) { it.index }
    val top = mutableListOf<JourneyAlert>()
    val perWalk = mutableMapOf<Int, MutableList<JourneyAlert>>()
    for (alert in alertsList.sortedByDescending { it.severityValue }) {
        if (alert.text.isBlank()) continue
        val leg = if (alert.hasLeg()) legsList.getOrNull(alert.leg) else null
        val onWalk = alert.hasLeg() && alert.leg in walks
        val ride = leg?.takeIf { it.hasRide() }?.ride
        val said =
            when (alert.kind) {
                AlertKind.ALERT_KIND_CANCELLED ->
                    ride?.cancelled == true || !alert.hasLeg() && legsList.any { it.hasRide() && it.ride.cancelled }
                AlertKind.ALERT_KIND_TIGHT_CHANGE ->
                    changes.any {
                        !it.missingPath &&
                            (!it.missed && it.spare < maxOf(120, transferMarginS) ||
                                it.officialSeconds != null && it.gap < it.officialSeconds)
                    }
                AlertKind.ALERT_KIND_MISSED_CONNECTION -> changes.any { it.missed }
                AlertKind.ALERT_KIND_LONG_WALK -> onWalk
                AlertKind.ALERT_KIND_DELAY ->
                    ride != null && ((ride.from.delay(true) ?: 0) != 0 || (ride.to.delay(false) ?: 0) != 0)
                AlertKind.ALERT_KIND_PLATFORM_CHANGE ->
                    ride != null &&
                        listOf(ride.from, ride.to).any {
                            isPlatformChanged(it.quay.label, it.plannedLabel)
                        }
                else -> false
            }
        if (said) continue
        if (onWalk) perWalk.getOrPut(alert.leg) { mutableListOf() }.add(alert) else top.add(alert)
    }
    return DetailAlerts(top.distinctBy { it.text }, perWalk.mapValues { (_, rows) -> rows.distinctBy { it.text } })
}
