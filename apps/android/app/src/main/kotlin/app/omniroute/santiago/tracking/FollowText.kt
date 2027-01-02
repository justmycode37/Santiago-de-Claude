package app.omniroute.santiago.tracking

import app.omniroute.santiago.journeys.lineLabel
import app.omniroute.santiago.kante.FollowWire
import app.omniroute.santiago.transfers.PLATFORM_CHANGED
import app.omniroute.santiago.transfers.directionsUnavailable
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale
import kante.v1.Quay
import kante.v1.QuayNoun
import kante.v1.RideLeg
import kotlin.math.roundToInt

/** The words of the notification (and the sheet's lines that are not literals): pure, with the translator passed in. */
internal object FollowText {
    /** Every literal passed to `tr` here and in the sheet: the app can translate them all at once. */
    val WORDS =
        listOf(
            "now",
            "min",
            "Platform",
            "Stand",
            "Pier",
            "Arrived",
            "Off the route",
            "Missed",
            "Get off at the next stop",
            "Get off now",
            "to",
            "get off at",
            "Change at",
            "Walk to",
            "Arrival",
            "Replan from here?",
            "Next",
            "stops",
            "Leaves",
            "A ride is cancelled",
            "Not enough time to change",
            "On another vehicle?",
            "No connection",
            "Last live update",
            "Trip you follow",
            "Where you are on the trip, and what comes next",
            "Trip alerts",
            "Get off, changes, a ride missed, off the route",
            "Stop guidance",
            "Following your trip",
            "Trip in the background",
            "Keeps your position for the stop alert while the screen is off",
            "Update route",
            "No",
            "Looks like you are on",
            "This stop or journey is no longer available.",
            "Platform changed",
            "was",
            "Walking directions unavailable",
            PLATFORM_CHANGED,
        )

    private val zone: ZoneId = ZoneId.of("Europe/Zurich")
    private val hm = DateTimeFormatter.ofPattern("HH:mm")

    fun clock(ms: Long): String = hm.format(Instant.ofEpochMilli(ms).atZone(zone))

    /** "now", "1 min", "12 min", "1 h 5 min". */
    fun inMinutes(ms: Long, now: Long, tr: (String) -> String): String {
        val min = ((ms - now) / 60_000.0).roundToInt()
        return when {
            min <= 0 -> tr("now")
            min < 60 -> "$min ${tr("min")}"
            else -> "${min / 60} h ${min % 60} ${tr("min")}"
        }
    }

    fun distance(m: Int): String =
        if (m < 1000) "${(m / 10.0).roundToInt() * 10} m" else String.format(Locale.ROOT, "%.1f km", m / 1000.0)

    /** "Platform 7", "Stand B", "Pier 2"; empty when the boarding point has no name. */
    fun quay(q: Quay, tr: (String) -> String): String {
        if (q.label.isEmpty()) return ""
        val noun =
            when (q.noun) {
                QuayNoun.QUAY_NOUN_TRACK -> tr("Platform")
                QuayNoun.QUAY_NOUN_EDGE,
                QuayNoun.QUAY_NOUN_STOP,
                QuayNoun.QUAY_NOUN_BAY -> tr("Stand")
                QuayNoun.QUAY_NOUN_PIER -> tr("Pier")
                else -> tr("Platform")
            }
        return "$noun ${q.label}"
    }

    fun line(r: RideLeg): String = lineLabel(r.line).ifEmpty { r.line.category }

    /** Target of Android's countdown and live chip. Through services count down to the actual exit. */
    fun target(s: FollowState, now: Long): Long? {
        if (s.arrived || s.offRoute || s.missedLeg != null || s.arrivalMs?.let { now > it + 60_000 } == true)
            return null
        val j = s.journey
        val i = (s.legIndex.coerceAtLeast(0) until j.legsCount).firstOrNull { j.getLegs(it).hasRide() }
        if (i != null) {
            val end = j.exitIndex(i)
            val exit = j.getLegs(end).ride
            if (!j.availableRide(i)) return null
            return if (s.onBoard) {
                if (i == end) s.legEndMs ?: exit.to.arrMs() else exit.to.arrMs()
            } else s.nextDepMs ?: j.getLegs(i).ride.from.depMs()
        }
        return s.arrivalMs ?: s.legEndMs
    }

    fun chip(s: FollowState, now: Long, tr: (String) -> String): String? {
        val at = target(s, now) ?: return null
        val minutes = ((at - now) / 60_000.0).roundToInt()
        return when {
            minutes <= 0 -> tr("now")
            minutes < 60 -> "$minutes ${tr("min")}"
            else -> clock(at)
        }
    }

    /** Without a service the OS can run the countdown, but cannot advance to a new instruction. */
    fun standaloneLifetime(s: FollowState, now: Long): Long? {
        if (s.arrived) return null
        val ends = s.arrivalMs?.plus(10 * 60_000L) ?: Long.MAX_VALUE
        val next = target(s, now)?.plus(60_000L) ?: (now + 5 * 60_000L)
        return (minOf(ends, next) - now).takeIf { it > 0 }
    }

    /** The notification's title: what to do now. */
    /** They are on another vehicle than planned, and it goes that way: "a later 10". */
    fun onAnother(which: FollowWire.Which, line: String, tr: (String) -> String): String =
        tr(
                when (which) {
                    FollowWire.Which.LATER -> "Looks like you are on a later {1}"
                    FollowWire.Which.EARLIER -> "Looks like you are on an earlier {1}"
                    FollowWire.Which.ANOTHER -> "Looks like you are on another {1}"
                },
            )
            .replace("{1}", line)

    fun offer(o: RideOffer, tr: (String) -> String): String =
        when (o.says.kind) {
            FollowWire.OfferKind.STILL -> tr("Still on {1}?").replace("{1}", o.line)
            FollowWire.OfferKind.VEHICLE ->
                "${tr("Looks like you are on")} ${o.line}" +
                    if (o.headsign.isBlank()) "" else " ${tr("to")} ${o.headsign}"
            else -> onAnother(o.says.which, o.line, tr)
        }

    fun title(s: FollowState, tr: (String) -> String): String {
        val leg = s.journey.legsList.getOrNull(s.legIndex)
        return when {
            s.arrived -> "${tr("Arrived")} · ${shownName(s.to, tr)}".trimEnd(' ', '·')
            s.offRoute -> tr("Off the route")
            s.missedLeg != null ->
                s.journey.legsList.getOrNull(s.missedLeg)?.ride?.let { "${tr("Missed")} ${line(it)}" } ?: tr("Missed")
            leg == null -> shownName(s.to, tr)
            leg.hasRide() -> {
                val r = leg.ride
                if (!s.journey.availableRide(s.legIndex)) return tr("This stop or journey is no longer available.")
                if (s.onBoard) {
                    val exit = s.journey.getLegs(s.journey.exitIndex(s.legIndex)).ride
                    if (s.getOffNow) "${tr("Get off now")} · ${exit.to.quay.stationName}"
                    else if (s.getOffNext) "${tr("Get off at the next stop")} · ${exit.to.quay.stationName}"
                    else "${line(r)} ${tr("to")} ${r.headsign} · ${tr("get off at")} ${exit.to.quay.stationName}"
                } else "${line(r)} ${tr("to")} ${r.headsign}"
            }
            else -> {
                val w = leg.walk
                if (w.directionsUnavailable) return tr("Walking directions unavailable")
                val next = s.journey.legsList.drop(s.legIndex + 1).firstOrNull { it.hasRide() }?.ride
                when {
                    next != null && s.legIndex > 0 && s.journey.legsList[s.legIndex - 1].hasRide() ->
                        "${tr("Change at")} ${next.from.quay.stationName}"
                    next != null -> "${tr("Walk to")} ${next.from.quay.stationName}"
                    else -> "${tr("Walk to")} ${shownName(s.to, tr).ifBlank { w.to.name }}"
                }
            }
        }
    }

    /** The notification's text: the next thing, its time, and how live that is. */
    fun body(
        s: FollowState,
        now: Long,
        tr: (String) -> String,
        standalone: Boolean = false,
        language: String = "en",
        includeStep: Boolean = true,
    ): String {
        val parts = ArrayList<String>()
        val leg = s.journey.legsList.getOrNull(s.legIndex)
        when {
            s.arrived -> s.arrivalMs?.let { parts += "${tr("Arrival")} ${clock(it)}" }
            s.offRoute -> parts += tr("Replan from here?")
            s.missedLeg != null -> parts += tr("Replan from here?")
            leg == null -> {}
            leg.hasRide() && !s.journey.availableRide(s.legIndex) -> parts += tr("Replan from here?")
            leg.hasRide() && s.onBoard -> {
                s.nextStop?.let { n -> parts += "${tr("Next")}: $n" + (s.nextStopAtMs?.let { " ${clock(it)}" } ?: "") }
                s.stopsToGo?.let { if (it > 1) parts += "$it ${tr("stops")}" }
            }
            leg.hasRide() -> {
                val r = leg.ride
                val q = quay(r.from.quay, tr)
                parts +=
                    listOfNotNull(s.nextDepMs?.let { "${tr("Leaves")} ${clock(it)}" }, q.ifEmpty { null })
                        .joinToString(" · ")
                if (!standalone) s.nextDepMs?.let { parts += inMinutes(it, now, tr) }
            }
            else -> {
                if (
                    leg.walk.directionsUnavailable &&
                        s.journey.alertsList.any {
                            it.hasLeg() && it.leg == s.legIndex && it.text == PLATFORM_CHANGED
                        }
                )
                    parts += tr(PLATFORM_CHANGED)
                s.walk
                    ?.takeIf { includeStep }
                    ?.let { g ->
                        val direction =
                            app.omniroute.santiago.i18n.instructionTranslation(g.text, language) ?: tr(g.text)
                        parts +=
                            if (g.distanceM in 1 until g.leftM) "${distance(g.distanceM)}: $direction" else direction
                    }
                val next = s.journey.legsList.drop(s.legIndex + 1).firstOrNull { it.hasRide() }?.ride
                if (next != null && s.nextDepMs != null) {
                    val q = quay(next.from.quay, tr)
                    parts += "${line(next)} ${clock(s.nextDepMs)}" + if (q.isEmpty()) "" else " · $q"
                }
            }
        }
        if (FollowNotice.CANCELLED in s.notices) parts += tr("A ride is cancelled")
        if (FollowNotice.STOP_SKIPPED in s.notices) parts += tr("This stop or journey is no longer available.")
        if (FollowNotice.CHANGE_TOO_TIGHT in s.notices) parts += tr("Not enough time to change")
        if (FollowNotice.OTHER_VEHICLE in s.notices) parts += tr("On another vehicle?")
        if (s.offline) parts += tr("No connection")
        if (s.liveStale && s.liveAtMs != null) parts += "${tr("Last live update")} ${clock(s.liveAtMs)}"
        return parts.filter { it.isNotBlank() }.joinToString(" · ")
    }
}
