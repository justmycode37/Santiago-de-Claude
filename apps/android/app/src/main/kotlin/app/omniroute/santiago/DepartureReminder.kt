package app.omniroute.santiago

import android.app.AlarmManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import app.omniroute.santiago.i18n.AppLocalization
import app.omniroute.santiago.journeys.cancelled
import app.omniroute.santiago.journeys.departure
import app.omniroute.santiago.journeys.leftOut
import app.omniroute.santiago.journeys.lineLabel
import app.omniroute.santiago.journeys.missed
import app.omniroute.santiago.journeys.swissTime
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.sharing.SharedTrip
import app.omniroute.santiago.sharing.json
import app.omniroute.santiago.sharing.readTrip
import java.util.UUID
import kante.v1.AlertKind
import kante.v1.Journey
import kotlin.math.abs
import org.json.JSONObject

// The bell belongs to one departure. It is independent of the alighting alarms in tracking/.
private const val CHANNEL = "departures"
private const val BELL = 46100
private const val TRIP = "native.reminder"
private const val OPEN_TRIP = "app.omniroute.santiago.REMINDER"
private const val ALARM = "app.omniroute.santiago.DEPARTURE"
private const val LEAD_MS = 60_000L
private const val MOVE_MS = 30_000L
private const val TAP_WINDOW = 2 * 60 * 60_000L

/** The first ride of a trip without where one gets off: "st:…@1798459620@IC1". Null on foot. */
internal fun SharedTrip.boarding(): String? {
    val (station, dep, _, line) = rides?.substringBefore(' ')?.split('|')?.takeIf { it.size == 4 } ?: return null
    return "$station@$dep@$line"
}

/** Keep the same bell through updates to the first ride's timing or later transfers. */
internal fun sameDeparture(a: SharedTrip, b: SharedTrip): Boolean {
    if (a.to.name != b.to.name || a.to.pos != b.to.pos) return false
    return a.boarding() == b.boarding() && (a.boarding() != null || a.at == b.at && a.from.pos == b.from.pos)
}

internal data class DepartureBell(
    val trip: SharedTrip,
    val leaveMs: Long, // Timetable clock, independent of the phone's time zone and clock skew.
    val fireMs: Long, // The actual wall-clock instant Android should ring.
    val line: String,
    val stop: String,
    val board: Int,
    val walk: Boolean,
    val token: String,
    val delivered: Boolean = false,
) {
    val heading
        get() = if (walk || board == 0) "Time to leave" else "Your ride leaves soon"

    fun body(): String =
        when {
            board == 0 -> AppLocalization.format("Walk to {1}", trip.to.name)
            else ->
                AppLocalization.format(
                    if (walk) "Leave now for {1} at {2} from {3}" else "{1} at {2} from {3}",
                    line,
                    swissTime(board),
                    stop,
                )
        }

    fun changed(next: DepartureBell) =
        abs(fireMs - next.fireMs) >= MOVE_MS ||
            board / 60 != next.board / 60 ||
            line != next.line ||
            stop != next.stop ||
            walk != next.walk

    fun due(now: Long) = !delivered && now - fireMs in -2_000L..LEAD_MS
}

internal fun departureFor(trip: SharedTrip, journey: Journey): DepartureBell {
    val legs = journey.legsList
    val first = legs.firstOrNull()
    val ride = legs.firstOrNull { it.hasRide() }?.ride
    val walk = first?.hasWalk() == true
    val board = ride?.from?.departure ?: 0
    val leave = if (walk) first.walk.dep else board
    val leaveMs = (leave.takeIf { it > 0 } ?: journey.dep) * 1000L
    return DepartureBell(
        trip,
        leaveMs,
        EngineClock.onPhone(leaveMs - LEAD_MS),
        ride?.let { lineLabel(it.line).ifBlank { it.headsign } }.orEmpty(),
        ride?.from?.quay?.stationName?.ifBlank { trip.from.name }.orEmpty(),
        board,
        walk,
        UUID.randomUUID().toString(),
    )
}

private val Context.bellPrefs
    get() = getSharedPreferences(TRIP, Context.MODE_PRIVATE)

internal fun Context.keptDeparture(now: Long = System.currentTimeMillis()): DepartureBell? {
    val prefs = bellPrefs
    val token = prefs.getString("token", null) ?: return null
    val fire = prefs.getLong("fire", 0)
    if (fire < now - TAP_WINDOW) {
        prefs.edit().clear().apply()
        return null
    }
    val kept = prefs.getString("journey", null) ?: return null
    val trip = runCatching { JSONObject(kept) }.getOrNull()?.let(::readTrip) ?: return null
    return DepartureBell(
        trip,
        prefs.getLong("leave", 0),
        fire,
        prefs.getString("line", "").orEmpty(),
        prefs.getString("stop", "").orEmpty(),
        prefs.getInt("board", 0),
        prefs.getBoolean("walk", false),
        token,
        prefs.getBoolean("delivered", false),
    )
}

private fun Context.keep(item: DepartureBell) {
    bellPrefs
        .edit()
        .clear()
        .putLong("fire", item.fireMs)
        .putLong("leave", item.leaveMs)
        .putString("token", item.token)
        .putInt("board", item.board)
        .putString("line", item.line)
        .putString("stop", item.stop)
        .putBoolean("walk", item.walk)
        .putBoolean("delivered", item.delivered)
        .putString("journey", item.trip.json().toString())
        .apply()
}

internal fun Context.isReminderSet(trip: SharedTrip, journey: Journey? = null): Boolean {
    if (journey != null && DepartureBridge.matches(this, trip, journey)) return true
    val kept = keptDeparture() ?: return false
    return !kept.delivered && kept.fireMs > System.currentTimeMillis() && sameDeparture(kept.trip, trip)
}

// Make each Intent's identity unique. An already-dispatched old Intent must never read the
// replacement trip. No place names or directions need to travel in either PendingIntent.
internal fun DepartureBell.intent(context: Context, open: Boolean = false) =
    Intent(context, if (open) MainActivity::class.java else JourneyAlarm::class.java)
        .setAction(if (open) OPEN_TRIP else ALARM)
        .setData(Uri.fromParts("santiago-reminder", token, null))

internal fun Context.departureForTap(source: Intent): SharedTrip? {
    if (source.action != OPEN_TRIP) return null
    val saved = keptDeparture() ?: return null
    return saved.trip.takeIf { saved.delivered && source.data == saved.intent(this, true).data }
}

private fun Context.cancelBell(saved: DepartureBell) {
    PendingIntent.getBroadcast(
            this,
            BELL,
            saved.intent(this),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_NO_CREATE,
        )
        ?.let {
            getSystemService(AlarmManager::class.java)?.cancel(it)
            it.cancel()
        }
    NotificationManagerCompat.from(this).cancel(BELL)
}

/** Backing out of a plan removes its alert. A new plan to the same destination can keep it. */
internal fun Context.forgetDeparture(destination: String? = null, otherDestinations: Boolean = false): Boolean {
    if (DepartureBridge.forget(this, destination, otherDestinations)) return true
    val saved = keptDeparture() ?: return false
    if (destination != null && (saved.trip.to.name == destination) == otherDestinations) return false
    if (!saved.delivered) DepartureBridge.nativeEdited(this)
    return forgetNativeDeparture()
}

internal fun Context.forgetNativeDeparture(): Boolean {
    val saved = keptDeparture() ?: return false
    cancelBell(saved)
    bellPrefs.edit().clear().apply()
    return true
}

private enum class Delivery {
    EXACT,
    APPROXIMATE,
    DISABLED,
    FAILED,
}

private fun Context.setBell(next: DepartureBell, previous: DepartureBell?): Delivery {
    val manager = getSystemService(AlarmManager::class.java) ?: return Delivery.FAILED
    val notices = NotificationManagerCompat.from(this)
    if (!canNotify() || notices.getNotificationChannel(CHANNEL)?.importance == NotificationManager.IMPORTANCE_NONE)
        return Delivery.DISABLED
    val alarm =
        PendingIntent.getBroadcast(
            this,
            BELL,
            next.intent(this),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    var exact = Build.VERSION.SDK_INT < 31 || manager.canScheduleExactAlarms()
    if (exact) {
        try {
            manager.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, next.fireMs, alarm)
        } catch (_: SecurityException) {
            // Permission can disappear between the check and the call.
            exact = false
        }
    }
    if (!exact) {
        try {
            manager.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, next.fireMs, alarm)
        } catch (_: SecurityException) {
            return Delivery.FAILED
        }
    }
    keep(next)
    DepartureBridge.nativeEdited(this)
    if (previous != null && previous.token != next.token) cancelBell(previous)
    return if (exact) Delivery.EXACT else Delivery.APPROXIMATE
}

internal fun Context.toggleReminder(action: Effect.Reminder): String {
    if (isReminderSet(action.trip, action.journey)) {
        forgetDeparture()
        return "Reminder cancelled"
    }
    val item = departureFor(action.trip, action.journey)
    if (item.fireMs <= System.currentTimeMillis()) return "This trip leaves in less than a minute"
    if (
        action.journey.cancelled ||
            action.journey.missed ||
            action.journey.leftOut != null ||
            action.journey.boardingCancelled()
    )
        return "This connection is no longer available"
    val time = swissTime(((item.leaveMs - LEAD_MS) / 1000).toInt())
    return when (setBell(item, keptDeparture())) {
        Delivery.EXACT -> "Reminder set for $time"
        Delivery.APPROXIMATE -> "Reminder set for around $time"
        Delivery.DISABLED -> "Allow notifications to receive a reminder"
        Delivery.FAILED -> "Allow alarms in Android settings"
    }
}

/** A bell is for leaving in time to board. A later transfer may change without losing it. */
internal fun Journey.boardingCancelled(): Boolean {
    val first = legsList.indexOfFirst { it.hasRide() }
    if (first >= 0) {
        val boarding = getLegs(first).ride
        if (boarding.cancelled || boarding.from.skipped) return true
    }
    return alertsList.any { alert ->
        alert.kind == AlertKind.ALERT_KIND_CANCELLED &&
            if (alert.hasLeg()) alert.leg == first else legsList.none { it.hasRide() && it.ride.cancelled }
    }
}

internal fun Context.syncDeparture(
    trip: SharedTrip,
    journey: Journey,
    onCancelled: () -> Unit = {},
): Boolean {
    val previous = keptDeparture()
    val fromClassic = DepartureBridge.matches(this, trip, journey)
    if (!fromClassic && (previous == null || previous.delivered || !sameDeparture(previous.trip, trip))) return false
    val now = System.currentTimeMillis()
    if (journey.boardingCancelled()) {
        val removed = forgetDeparture()
        if (removed) onCancelled()
        return removed
    }
    val item = departureFor(trip, journey)
    if (fromClassic) {
        if (!DepartureBridge.timeChanged(this, item)) return false
    } else if (previous == null || previous.fireMs <= now || !previous.changed(item)) return false
    if (EngineClock.onPhone(item.leaveMs) <= now) return forgetDeparture()
    return when (setBell(item.copy(fireMs = maxOf(now, item.fireMs)), previous)) {
        Delivery.EXACT,
        Delivery.APPROXIMATE -> true
        else -> false
    }
}

class JourneyAlarm : BroadcastReceiver() {
    @android.annotation.SuppressLint("MissingPermission")
    override fun onReceive(context: Context, intent: Intent) {
        val item = context.keptDeparture() ?: return
        val now = System.currentTimeMillis()
        when (intent.action) {
            Intent.ACTION_BOOT_COMPLETED,
            Intent.ACTION_MY_PACKAGE_REPLACED,
            AlarmManager.ACTION_SCHEDULE_EXACT_ALARM_PERMISSION_STATE_CHANGED -> {
                if (!item.delivered && now <= item.fireMs + LEAD_MS) context.setBell(item, null)
                return
            }
            ALARM -> if (intent.data != item.intent(context).data || !item.due(now)) return
            else -> return
        }
        if (!context.canNotify()) return
        AppLocalization.initialize(context)
        val notices = NotificationManagerCompat.from(context)
        notices.createNotificationChannel(
            NotificationChannel(
                CHANNEL,
                AppLocalization.translate("Departure reminders"),
                NotificationManager.IMPORTANCE_HIGH,
            ),
        )
        val open = item.intent(context, open = true).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP)
        val target =
            PendingIntent.getActivity(
                context,
                BELL,
                open,
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
        val body = item.body()
        val notification =
            NotificationCompat.Builder(context, CHANNEL)
                .setSmallIcon(R.drawable.ic_stat_bell)
                .setContentTitle(AppLocalization.translate(item.heading))
                .setContentText(body)
                .setContentIntent(target)
                .setStyle(NotificationCompat.BigTextStyle().bigText(body))
                .setAutoCancel(true)
                .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
                .setCategory(NotificationCompat.CATEGORY_REMINDER)
                .setTimeoutAfter(TAP_WINDOW)
                .build()
        try {
            notices.notify(BELL, notification)
            context.keep(item.copy(delivered = true))
        } catch (_: SecurityException) {
            // Android revoked permission while delivering this one-shot reminder.
        }
    }

    companion object {
        fun handles(intent: Intent) = intent.action == OPEN_TRIP
    }
}
