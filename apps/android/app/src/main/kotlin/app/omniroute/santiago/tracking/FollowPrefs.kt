package app.omniroute.santiago.tracking

/**
 * The app's settings that tracking reads (the web's "Trip on the lock screen", "Vibrate before your stop" and "Adjust
 * to how I walk"). The app hands them over with Follow.preferences() whenever they change; Follow keeps them across
 * process death (the service may be restarted by the system with no activity to tell it).
 */
data class FollowPrefs(
    /**
     * Show the trip in a notification that stays (lock screen, Android 16 status-bar chip), and alert about changes.
     */
    val tripNotice: Boolean = true,
    /** Buzz, and notify when the screen is off, as your stop comes next. */
    val alightBuzz: Boolean = true,
    /**
     * Measure how fast you walk (from the fixes, kept as day, seconds and metres only) and report it with
     * Follow.onSpeed.
     */
    val autoSpeed: Boolean = false,
)

/**
 * How tracking goes on while the app is out of sight.
 *
 * Android allows location in the background only for a foreground service, and a foreground service always has a
 * notification the user can see in the shade: it cannot be hidden. "Trip on the lock screen" off therefore does not
 * mean "no notification" but "no trip on the lock screen". So:
 * - NOTICE: the service runs and its notification is the live trip (as before).
 * - QUIET: tripNotice is off but alightBuzz is on, which needs the position with the screen off: the service runs with
 *   the minimum notification Android requires: lowest importance, secret on the lock screen, one fixed line ("Following
 *   your trip") with Stop. No trip content, no change alerts.
 * - NONE: both are off. No foreground service is started at all (nothing to hide, nothing to violate): the position is
 *   followed while the app is on screen (the activity feeds Follow.onLocation) and otherwise placed by the live
 *   timetable. [FollowAlarm] handles fallback stop alerts if the service cannot run.
 */
internal enum class BackgroundMode {
    NOTICE,
    QUIET,
    NONE,
}

internal object FollowPolicy {
    fun background(p: FollowPrefs, hasLocation: Boolean): BackgroundMode =
        when {
            !hasLocation -> BackgroundMode.NONE
            p.tripNotice -> BackgroundMode.NOTICE
            p.alightBuzz -> BackgroundMode.QUIET
            else -> BackgroundMode.NONE
        }

    /** "Off the route", "Missed", "Cancelled", "Arrived" alerts and the trip's chip: only with the trip notice on. */
    fun mayAlert(p: FollowPrefs) = p.tripNotice

    /** The get-off buzz and its alert. */
    fun mayBuzzGetOff(p: FollowPrefs) = p.alightBuzz

    fun getOffDue(p: FollowPrefs, state: FollowState, now: Long): Boolean {
        if (!mayBuzzGetOff(p) || !state.getOffNext || state.arrived || state.offRoute || state.missedLeg != null)
            return false
        val remaining = state.legEndMs?.minus(now) ?: return state.gps
        // With only a timetable, the next stop can still be an hour away on an express train.
        return remaining > 0 && (state.gps || remaining <= TimetableAlerts.STOP_LEAD_MS)
    }
}

/**
 * A notification the app can schedule itself for the time (AlarmManager, as the web's Remind plugin does) when no
 * service follows the trip: "Next: Gamma", two minutes before a ride reaches its last stop.
 */
data class TimedAlert(
    val id: Int,
    val atMs: Long,
    val title: String,
    val body: String,
    val untilMs: Long = atMs + TimetableAlerts.STOP_LEAD_MS,
) {
    /** Persist actual device alarm times so a receiver after process death needs no clock sample. */
    internal fun onPhone(offsetMs: Long) =
        if (offsetMs == 0L) this else copy(atMs = atMs - offsetMs, untilMs = untilMs - offsetMs)
}

internal object TimetableAlerts {
    const val STOP_ID = 100
    const val STOP_LEAD_MS = 120_000L

    /**
     * Before each ride still ahead reaches your stop (not the rides behind you, nor once you have arrived, nor one that
     * is cancelled): its alert at 2 min before, by the live times as last heard. Port of scheduleStops() in
     * apps/web/src/app/trip-reminders.ts. `fromLeg`: the leg you are on.
     */
    fun stopAlerts(
        m: TripModel,
        fromLeg: Int,
        arrived: Boolean,
        now: Long,
        tr: (String) -> String = { it },
    ): List<TimedAlert> = remaining(m, fromLeg, arrived, now, tr).filter { it.atMs > now }

    /** Includes alarms already due but still valid, so a timer tick cannot cancel a queued broadcast. */
    fun remaining(m: TripModel, fromLeg: Int, arrived: Boolean, now: Long, tr: (String) -> String): List<TimedAlert> {
        if (arrived) return emptyList()
        return m.rides
            .filter { it.index >= fromLeg }
            .mapNotNull { r ->
                val t1 = r.t1 ?: return@mapNotNull null
                if (t1 <= now || !m.canAlight(r)) return@mapNotNull null
                // On a short ride, never tell someone to alight before even boarding.
                var first = r
                while (first.leg.stayOnBoard) first = m.steps.getOrNull(first.index - 1) as? RideStep ?: break
                val at = maxOf(t1 - STOP_LEAD_MS, first.t0 ?: Long.MIN_VALUE)
                if (at >= t1) return@mapNotNull null
                val name = r.leg.to.quay.stationName
                TimedAlert(
                    id = STOP_ID + r.index,
                    atMs = at,
                    untilMs = t1,
                    title = "${tr("Next")}: $name",
                    body = "${FollowText.line(r.leg)} · ${tr("get off at")} $name (${FollowText.clock(t1)})",
                )
            }
    }
}
