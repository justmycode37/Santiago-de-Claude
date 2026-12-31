package app.omniroute.santiago.tracking

import app.omniroute.santiago.journeys.Part
import app.omniroute.santiago.journeys.parts
import app.omniroute.santiago.kante.LiveWire

/** One notification for all outstanding platform changes, withdrawals and cancellations, in trip order. */
internal data class RideNews(val title: String, val text: String, val untilMs: Long, val revision: Int)

/** What is open, and for how long, is decided by the shared rule. This words it. */
internal class RideChanges {
    private var state: List<LiveWire.Memory>? = null
    private var revision = 0

    /**
     * Seed on the visible journey before refreshing GetTrip. A through service has one boarding point, even if any of
     * its constituent trips can subsequently be cancelled. [riding]: the legs they have been on, whose boarding stop no
     * longer matters.
     */
    fun observe(
        model: TripModel,
        fromLeg: Int,
        now: Long,
        background: Boolean,
        riding: Set<Int> = emptySet(),
        tr: (String) -> String,
    ): RideNews? {
        val rides =
            model.journey.parts().filterIsInstance<Part.Ride>().map { part ->
                part.legs.indices.map { model.steps[part.index + it] as RideStep }
            }
        val answer =
            LiveWire.news(
                LiveWire.News(
                    now = now.toDouble(),
                    rides = rides.map { it.facts(fromLeg, riding) },
                    state = state,
                    unseen = background,
                ),
            ) ?: return null
        state = answer.state
        if (answer.alerted) revision++
        val alerts = answer.alerts.ifEmpty { null } ?: return null
        val title =
            when {
                alerts.any { it.kind == LiveWire.Kind.CANCELLED } -> "A ride is cancelled"
                alerts.any { it.kind != LiveWire.Kind.PLATFORM } -> "This stop or journey is no longer available."
                else -> "Platform changed"
            }
        val text =
            alerts.joinToString("\n") { alert ->
                val ride = rides[alert.ride].first()
                val quay = ride.leg.from.quay
                val instruction =
                    when (alert.kind) {
                        LiveWire.Kind.CANCELLED -> tr("A ride is cancelled")
                        LiveWire.Kind.PLATFORM -> {
                            val at = quay.toBuilder().setLabel(alert.platform.orEmpty()).build()
                            "${FollowText.quay(at, tr)} (${tr("was")} ${alert.was})"
                        }
                        else -> tr("This stop or journey is no longer available.")
                    }
                listOf(
                        FollowText.line(ride.leg),
                        ride.t0?.let(FollowText::clock).orEmpty(),
                        quay.stationName,
                        instruction,
                    )
                    .filter { it.isNotBlank() }
                    .joinToString(" · ")
            }
        return RideNews(tr(title), text, alerts.maxOf { it.until }.toLong(), revision)
    }

    private fun List<RideStep>.facts(fromLeg: Int, riding: Set<Int>): LiveWire.Ride {
        val (board, alight) = first() to last()
        return LiveWire.Ride(
            key = "${board.leg.key}|${board.leg.from.seq}",
            behind = alight.index < fromLeg,
            dep = board.t0?.toDouble(),
            arr = alight.t1?.toDouble(),
            platform = board.leg.from.quay.label.ifBlank { null },
            cancelled = any { it.cancelled },
            aboard = board.leg.onboard || any { it.index in riding },
            skipFrom = board.leg.from.skipped && !board.leg.stayOnBoard,
            skipTo = alight.leg.to.skipped,
        )
    }
}
