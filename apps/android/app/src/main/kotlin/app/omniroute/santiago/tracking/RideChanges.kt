package app.omniroute.santiago.tracking

import app.omniroute.santiago.journeys.Part
import app.omniroute.santiago.journeys.parts
import app.omniroute.santiago.kante.StationIdentity

/** One notification for all outstanding platform changes, withdrawals and cancellations, in trip order. */
internal data class RideNews(val title: String, val text: String, val untilMs: Long, val revision: Int)

internal class RideChanges {
    private enum class Issue {
        CANCELLED,
        SKIPPED,
        PLATFORM,
    }

    private data class Seen(val platform: String, val issue: Issue?)

    private data class Told(val issue: Issue, val was: String)

    private val seen = HashMap<String, Seen>()
    private val told = HashMap<String, Told>()
    private var revision = 0

    /**
     * Seed on the visible journey before refreshing GetTrip. Unknown platforms retain their last known value, and a
     * delay never turns the same departure into a new one. A through service has one boarding point, even if any of its
     * constituent trips can subsequently be cancelled.
     */
    fun observe(
        model: TripModel,
        fromLeg: Int,
        now: Long,
        background: Boolean,
        tr: (String) -> String,
    ): RideNews? {
        val present = HashSet<String>()
        val lines = ArrayList<String>()
        var until = 0L
        var title = "Platform changed"
        for (part in model.journey.parts().filterIsInstance<Part.Ride>()) {
            val legs = part.legs.indices.map { model.steps[part.index + it] as RideStep }
            val ride = legs.first()
            val end = legs.last().index
            val key = ride.leg.key + "|" + ride.leg.from.seq
            present += key
            val previous = seen[key]
            val q = ride.leg.from.quay
            val label = q.label.ifBlank { previous?.platform.orEmpty() }
            val issue =
                when {
                    legs.any { it.cancelled } -> Issue.CANCELLED
                    legs.any { model.skipsEndpoint(it) } -> Issue.SKIPPED
                    else -> null
                }
            seen[key] = Seen(label, issue)
            val departure = ride.t0
            if (!background || previous == null || end < fromLeg || departure == null || now >= departure + AHEAD_MS) {
                told.remove(key)
                continue
            }

            val changed =
                when {
                    issue != null && previous.issue != issue -> issue
                    issue == null && StationIdentity.changed(previous.platform, label) -> Issue.PLATFORM
                    else -> null
                }
            if (changed != null) {
                told[key] = Told(changed, previous.platform)
                revision++
            } else if (issue == null && told[key]?.issue != Issue.PLATFORM) {
                // A withdrawn cancellation must disappear even when some other alert remains.
                told.remove(key)
            }
            val news = told[key] ?: continue
            val instruction =
                when (news.issue) {
                    Issue.CANCELLED -> {
                        title = "A ride is cancelled"
                        tr("A ride is cancelled")
                    }
                    Issue.SKIPPED -> {
                        if (title != "A ride is cancelled") title = "This stop or journey is no longer available."
                        tr("This stop or journey is no longer available.")
                    }
                    Issue.PLATFORM -> {
                        val quay = if (q.label == label) q else q.toBuilder().setLabel(label).build()
                        FollowText.quay(quay, tr) + " (" + tr("was") + " " + news.was + ")"
                    }
                }
            lines +=
                listOf(FollowText.line(ride.leg), FollowText.clock(departure), q.stationName, instruction)
                    .filter { it.isNotBlank() }
                    .joinToString(" · ")
            until = maxOf(until, departure + AHEAD_MS)
        }
        seen.keys.retainAll(present)
        told.keys.retainAll(present)
        return if (lines.isEmpty()) null else RideNews(tr(title), lines.joinToString("\n"), until, revision)
    }

    private companion object {
        // Still waiting after scheduled departure? A new cancellation can remain important for two minutes.
        const val AHEAD_MS = 2 * 60_000L
    }
}
