package app.omniroute.santiago.tracking

import java.util.Base64
import java.util.UUID

/**
 * AlarmManager survives process death. The private booking record holds the words and expiry of an alert, while its
 * broadcast carries only a random token. A replacement gets a different token even if a later timetable change happens
 * to put the same stop back at the original time.
 */
internal data class StopBooking(val alert: TimedAlert, val token: String = UUID.randomUUID().toString()) {
    fun encode(): String {
        fun text(value: String) = Base64.getEncoder().encodeToString(value.toByteArray())
        return listOf(token, alert.id, alert.atMs, alert.untilMs, text(alert.title), text(alert.body)).joinToString("|")
    }

    companion object {
        fun decode(value: String): StopBooking? = runCatching {
            val fields = value.split('|', limit = 6)
            fun text(i: Int) = Base64.getDecoder().decode(fields[i]).toString(Charsets.UTF_8)
            val alert = TimedAlert(fields[1].toInt(), fields[2].toLong(), text(4), text(5), fields[3].toLong())
            require(fields[0].isNotBlank() && alert.id >= TimetableAlerts.STOP_ID && alert.atMs < alert.untilMs)
            StopBooking(alert, fields[0])
        }
            .getOrNull()
    }
}

/**
 * One journey at a time. A GPS alert and a timetable alarm compete for the same leg. The winner consumes it for this
 * journey, even across service changes, a delayed live update or process death.
 */
internal data class StopAlarmBook(
    val session: String = "",
    val pending: Map<Int, StopBooking> = emptyMap(),
    val consumed: Set<Int> = emptySet(),
    val showing: Int? = null,
    /** Alerts kept, unscheduled, while a service follows the trip: re-armed by [recover] if it vanished (reboot). */
    val standby: List<TimedAlert> = emptyList(),
) {
    fun reconcile(key: String, valid: List<TimedAlert>, schedule: Boolean): StopAlarmBook {
        val old = if (key == session) this else StopAlarmBook(key)
        val planned =
            if (!schedule) emptyMap()
            else
                buildMap {
                    for (alert in valid) {
                        if (alert.id in old.consumed) continue
                        val prior = old.pending[alert.id]?.takeIf { it.alert == alert }
                        put(alert.id, prior ?: StopBooking(alert))
                    }
                }
        return old.copy(
            pending = planned,
            showing = old.showing?.takeIf { id -> valid.any { it.id == id } },
            standby = if (schedule) emptyList() else valid.filter { it.id !in old.consumed }.sortedBy { it.id },
        )
    }

    /** Recheck wall time at delivery. Inexact alarms can run many minutes late. */
    fun due(token: String, now: Long): TimedAlert? =
        pending.values
            .firstOrNull { it.token == token }
            ?.alert
            ?.takeIf { it.id !in consumed && now >= it.atMs && now < it.untilMs }

    fun consume(id: Int, show: Boolean): StopAlarmBook? {
        if (id in consumed) return null
        return copy(
            pending = pending - id,
            consumed = consumed + id,
            showing = if (show) id else null,
            standby = standby.filter { it.id != id },
        )
    }

    /** What was too early may come once more. */
    fun again(id: Int): StopAlarmBook =
        if (id in consumed) copy(consumed = consumed - id, showing = showing?.takeIf { it != id }) else this

    /**
     * After a reboot, an update or an exact-alarm grant: the bookings still worth an alarm. Expired and claimed ones
     * go; a standby alert (its service is gone) becomes a booking with a fresh token. Claims are kept.
     */
    fun recover(now: Long): StopAlarmBook {
        if (session.isEmpty()) return StopAlarmBook()
        val kept = pending.filterValues { it.alert.id !in consumed && now < it.alert.untilMs }
        val restored =
            standby
                .filter { it.id !in consumed && it.id !in kept && now < it.untilMs }
                .associate { it.id to StopBooking(it) }
        return copy(pending = kept + restored, standby = emptyList())
    }
}
