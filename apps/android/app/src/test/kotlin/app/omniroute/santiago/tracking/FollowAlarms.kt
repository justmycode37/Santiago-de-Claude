package app.omniroute.santiago.tracking

import android.os.Looper
import kante.v1.PlanRequest
import org.robolectric.Shadows.shadowOf
import org.robolectric.shadows.ShadowAlarmManager

// The two alarms of a ride: "Next: …" two minutes before the stop, and "Get off now" as it comes in.

internal val ShadowAlarmManager.soon
    get() = scheduledAlarms.filter { shadowOf(it.operation).requestCode < TimetableAlerts.NOW_ID }

internal val ShadowAlarmManager.getOffNow
    get() = scheduledAlarms.filter { shadowOf(it.operation).requestCode >= TimetableAlerts.NOW_ID }

/** "Next: …" for the ride followed, by its times. */
internal val Follow.stopAlert: TimedAlert
    get() {
        val until = state.value!!.journey.legsList.last { it.hasRide() }.ride.to.arr * 1000L
        return TimedAlert(TimetableAlerts.STOP_ID, until - TimetableAlerts.STOP_LEAD_MS, "", "", until)
    }

internal fun TripModel.stopAlerts(now: Long, fromLeg: Int = 0, tr: (String) -> String = { it }) =
    TimetableAlerts.notices(this, Followed(this).show(now), fromLeg, tr)

/** What "Replan" asks the engine for. */
internal fun replanned(): PlanRequest? {
    var asked: PlanRequest? = null
    Follow.anotherWay { asked = it }
    shadowOf(Looper.getMainLooper()).idle()
    return asked
}
