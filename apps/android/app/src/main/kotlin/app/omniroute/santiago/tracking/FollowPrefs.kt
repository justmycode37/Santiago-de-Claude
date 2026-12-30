package app.omniroute.santiago.tracking

import org.json.JSONObject

/**
 * The app passes tracking settings to Follow.preferences() whenever they change. Follow keeps them across process death
 * so the system can restart the service without the activity.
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
}

/** FollowAlarm schedules this get-off alert with AlarmManager so it can fire even when the service is asleep. */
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

    /** "Get off now", as the vehicle comes into the stop. */
    const val NOW_ID = 10_000

    /** So long after its time it is still worth saying. */
    const val NOW_LATE_MS = 90_000L
    const val STOP_LEAD_MS = 120_000L

    fun stopAlerts(
        m: TripModel,
        fromLeg: Int,
        arrived: Boolean,
        now: Long,
        tr: (String) -> String = { it },
    ): List<TimedAlert> = scheduled(m, fromLeg, arrived, now, true, tr)

    fun remaining(m: TripModel, fromLeg: Int, arrived: Boolean, now: Long, tr: (String) -> String): List<TimedAlert> =
        scheduled(m, fromLeg, arrived, now, false, tr)

    private fun scheduled(
        m: TripModel,
        fromLeg: Int,
        arrived: Boolean,
        now: Long,
        future: Boolean,
        tr: (String) -> String,
    ): List<TimedAlert> {
        val tracker = Tracker()
        tracker.update(m, null, now, restored = arrived)
        return notices(m, tracker.view ?: return emptyList(), fromLeg, future, tr)
    }

    /** AlarmManager must keep an already due broadcast until it is delivered. */
    fun notices(
        m: TripModel,
        view: JSONObject,
        fromLeg: Int,
        future: Boolean,
        tr: (String) -> String,
    ): List<TimedAlert> {
        val exits = view.getJSONArray("exits")
        return (0 until exits.length()).mapNotNull { n ->
            val x = exits.getJSONObject(n)
            if (x.isNull("prepare") || x.getInt("i") < fromLeg || future && !x.getBoolean("future"))
                return@mapNotNull null
            val r = m.steps[x.getInt("i")] as RideStep
            val t1 = x.getLong("scheduled")
            val name = r.leg.to.quay.stationName
            TimedAlert(
                id = STOP_ID + r.index,
                atMs = x.getLong("prepare"),
                untilMs = t1,
                title = "${tr("Next")}: $name",
                body = "${FollowText.line(r.leg)} · ${tr("get off at")} $name (${FollowText.clock(t1)})",
            )
        }
    }
}
