package app.omniroute.santiago.tracking

import org.robolectric.Shadows.shadowOf
import org.robolectric.shadows.ShadowAlarmManager

// The two alarms of a ride: "Next: …" two minutes before the stop, and "Get off now" as it comes in.

internal val ShadowAlarmManager.soon
    get() = scheduledAlarms.filter { shadowOf(it.operation).requestCode < TimetableAlerts.NOW_ID }

internal val ShadowAlarmManager.getOffNow
    get() = scheduledAlarms.filter { shadowOf(it.operation).requestCode >= TimetableAlerts.NOW_ID }
