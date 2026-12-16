package app.omniroute.santiago.journeys

import app.omniroute.santiago.transfers.stationWarning
import kante.v1.AlertKind
import kante.v1.AlertSeverity
import kante.v1.Journey
import kante.v1.JourneyAlert
import kante.v1.WalkKind

private val alreadyOnRow = setOf(AlertKind.ALERT_KIND_CANCELLED, AlertKind.ALERT_KIND_MISSED_CONNECTION,
    AlertKind.ALERT_KIND_TIGHT_CHANGE, AlertKind.ALERT_KIND_LONG_WALK)

/** Do not repeat warnings about the same door on every connection. They belong on that walk. */
internal fun Journey.rowAlert(firstRide: Int?): JourneyAlert? = alertsList.asSequence().filter { alert ->
    val walk = if (alert.hasLeg()) legsList.getOrNull(alert.leg)?.takeIf { it.hasWalk() }?.walk else null
    alert.text.isNotBlank() && alert.severityValue >= AlertSeverity.ALERT_SEVERITY_WARNING_VALUE &&
        alert.kind !in alreadyOnRow && (walk == null || walk.kind == WalkKind.WALK_KIND_TRANSFER || alert.stationWarning) &&
        !(alert.kind == AlertKind.ALERT_KIND_PLATFORM_CHANGE && alert.hasLeg() && alert.leg == firstRide)
}.maxByOrNull { it.severityValue }

internal data class DetailAlerts(val top: List<JourneyAlert>, val byWalk: Map<Int, List<JourneyAlert>>)

/** Say each fact once, at the stop or walk it belongs to. Keep any unexplained warnings visible
 * at the top, including when the engine omitted the corresponding leg or its forecast. */
internal fun Journey.detailAlerts(parts: List<Part>, changes: List<Transfer>, transferMarginS: Int = 0): DetailAlerts {
    val walks = parts.filterIsInstance<Part.Foot>().mapTo(hashSetOf()) { it.index }
    val top = mutableListOf<JourneyAlert>()
    val perWalk = mutableMapOf<Int, MutableList<JourneyAlert>>()
    for (alert in alertsList.sortedByDescending { it.severityValue }) {
        if (alert.text.isBlank()) continue
        val leg = if (alert.hasLeg()) legsList.getOrNull(alert.leg) else null
        val onWalk = alert.hasLeg() && alert.leg in walks
        val ride = leg?.takeIf { it.hasRide() }?.ride
        val said = when (alert.kind) {
            AlertKind.ALERT_KIND_CANCELLED -> ride?.cancelled == true ||
                !alert.hasLeg() && legsList.any { it.hasRide() && it.ride.cancelled }
            AlertKind.ALERT_KIND_TIGHT_CHANGE -> changes.any {
                !it.missingPath && (it.spare in 0 until maxOf(120, transferMarginS) ||
                    it.officialSeconds != null && it.gap < it.officialSeconds)
            }
            AlertKind.ALERT_KIND_MISSED_CONNECTION -> changes.any { it.missed }
            AlertKind.ALERT_KIND_LONG_WALK -> onWalk
            AlertKind.ALERT_KIND_DELAY -> ride != null &&
                ((ride.from.delay(true) ?: 0) != 0 || (ride.to.delay(false) ?: 0) != 0)
            AlertKind.ALERT_KIND_PLATFORM_CHANGE -> ride != null && listOf(ride.from, ride.to).any {
                it.plannedLabel.isNotBlank() && it.quay.label != it.plannedLabel
            }
            else -> false
        }
        if (said) continue
        if (onWalk) perWalk.getOrPut(alert.leg) { mutableListOf() }.add(alert)
        else top.add(alert)
    }
    return DetailAlerts(top.distinctBy { it.text }, perWalk.mapValues { (_, rows) -> rows.distinctBy { it.text } })
}
