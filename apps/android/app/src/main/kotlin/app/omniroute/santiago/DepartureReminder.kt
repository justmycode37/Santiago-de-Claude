package app.omniroute.santiago

import android.app.AlarmManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.util.Base64
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import app.omniroute.santiago.i18n.AppLocalization
import app.omniroute.santiago.journeys.cancelled
import app.omniroute.santiago.journeys.departure
import app.omniroute.santiago.journeys.held
import app.omniroute.santiago.journeys.leftOut
import app.omniroute.santiago.journeys.lineLabel
import app.omniroute.santiago.journeys.missed
import app.omniroute.santiago.journeys.rideKey
import app.omniroute.santiago.journeys.saying
import app.omniroute.santiago.journeys.swissTime
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.kante.OwnEngine
import app.omniroute.santiago.live.askRefresh
import app.omniroute.santiago.live.retimeWalks
import app.omniroute.santiago.sharing.SharedTrip
import app.omniroute.santiago.sharing.json
import app.omniroute.santiago.sharing.readTrip
import app.omniroute.santiago.storage.sameVias
import app.omniroute.santiago.tracking.applyTrips
import java.io.IOException
import java.util.UUID
import kante.v1.AlertKind
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.PlanOptions
import kante.v1.RideLeg
import kante.v1.Walk
import kotlin.math.abs
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONObject

// The bell belongs to one departure. It is independent of the alighting alarms in tracking/.
private const val CHANNEL = "departures"
private const val BELL = 46100
private const val CHECK_JOB_ID = 46101
private const val TRIP = "native.reminder"
private const val OPEN_TRIP = "app.omniroute.santiago.REMINDER"
private const val ALARM = "app.omniroute.santiago.DEPARTURE"
private const val LEAD_MS = 60_000L
private const val MOVE_MS = 30_000L
private const val TAP_WINDOW = 2 * 60 * 60_000L
internal const val REMINDER_REFRESH_WINDOW_MS = 90 * 60_000L
private const val EARLY_CHECK_BEFORE_MS = 15 * 60_000L
private const val LATE_CHECK_BEFORE_MS = 5 * 60_000L

/** The first ride of a trip without where one gets off: "st:…@1798459620@IC1". Null on foot. */
private fun SharedTrip.boarding(): String? {
    val (station, dep, _, line) = rides?.substringBefore(' ')?.split('|')?.takeIf { it.size == 4 } ?: return null
    return "$station@$dep@$line"
}

/** Keep the same bell through updates to the first ride's timing or later transfers. */
internal fun sameDeparture(a: SharedTrip, b: SharedTrip): Boolean {
    if (a.from.id != b.from.id || a.from.name != b.from.name || a.from.pos != b.from.pos) return false
    if (a.to.name != b.to.name || a.to.pos != b.to.pos || !a.sameVias(b)) return false
    val boarding = a.boarding()
    return boarding == b.boarding() && (boarding != null || a.at == b.at)
}

private val Journey.startsOnFoot
    get() = legsList.firstOrNull()?.hasWalk() == true

internal fun Effect.Reminder.matches(current: SharedTrip, active: Journey) =
    sameDeparture(trip, current) && journey.startsOnFoot == active.startsOnFoot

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
    val heldBytes: String = "",
    val publicTrip: Boolean = false,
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
        abs(fireMs - next.fireMs) >= MOVE_MS || board / 60 != next.board / 60 || line != next.line || stop != next.stop

    fun due(now: Long) = !delivered && now - fireMs in -2_000L..LEAD_MS
}

/** Compact journey snapshot kept for background/cross-page live refresh of the reminder's rides. */
private fun Journey.forBellBytes(): String {
    if (legsList.none { it.hasRide() }) return ""
    val copy = Journey.newBuilder().setDep(dep).setArr(arr).setHeld(held().held)
    if (hasSaid()) copy.setSaid(said)
    for (leg in legsList) {
        val part = Leg.newBuilder()
        if (leg.hasRide()) {
            val r = leg.ride
            part.setRide(
                RideLeg.newBuilder()
                    .setTripId(r.tripId)
                    .setServiceDate(r.serviceDate)
                    .setLine(r.line)
                    .setFrom(r.from)
                    .setTo(r.to)
                    .setCancelled(r.cancelled)
                    .setStayOnBoard(r.stayOnBoard)
                    .setOnboard(r.onboard),
            )
        } else if (leg.hasWalk()) {
            val w = leg.walk
            part.setWalk(
                Walk.newBuilder()
                    .setKind(w.kind)
                    .setDep(w.dep)
                    .setArr(w.arr)
                    .setDurationS(w.durationS)
                    .setDistanceM(w.distanceM),
            )
        }
        copy.addLegs(part)
    }
    return Base64.encodeToString(copy.build().toByteArray(), Base64.NO_WRAP)
}

internal fun departureFor(trip: SharedTrip, journey: Journey, publicTrip: Boolean = false): DepartureBell {
    val legs = journey.legsList
    val ride = legs.firstOrNull { it.hasRide() }?.ride
    val walk = journey.startsOnFoot
    val board = ride?.from?.departure ?: 0
    val leave = if (walk) legs.first().walk.dep else board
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
        heldBytes = journey.forBellBytes(),
        publicTrip = publicTrip,
    )
}

/** There is one bell: who changes it does so alone, from reading it to writing it. */
private val bellLock = Any()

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
        prefs.getString("held", "").orEmpty(),
        prefs.getBoolean("public", false),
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
        .putString("held", item.heldBytes)
        .putBoolean("public", item.publicTrip)
        .putString("journey", item.trip.json().toString())
        .apply()
}

internal fun Context.isReminderSet(trip: SharedTrip, journey: Journey): Boolean {
    val kept = keptDeparture() ?: return false
    return !kept.delivered &&
        kept.fireMs > System.currentTimeMillis() &&
        kept.walk == journey.startsOnFoot &&
        sameDeparture(kept.trip, trip)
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
    cancelDepartureCheck()
    NotificationManagerCompat.from(this).cancel(BELL)
}

/** Schedules a background network-gated refresh 15 min and 5 min before [fireMs], or null if too close. */
internal fun nextDepartureCheckDelayMs(fireMs: Long, nowMs: Long): Long? {
    val until = fireMs - nowMs
    return when {
        until > EARLY_CHECK_BEFORE_MS + 60_000L -> until - EARLY_CHECK_BEFORE_MS
        until > LATE_CHECK_BEFORE_MS + 60_000L -> until - LATE_CHECK_BEFORE_MS
        else -> null
    }
}

private fun Context.scheduleDepartureCheck(item: DepartureBell, nowMs: Long = System.currentTimeMillis()) {
    if (item.delivered || item.heldBytes.isEmpty()) {
        cancelDepartureCheck()
        return
    }
    val delayMs = nextDepartureCheckDelayMs(item.fireMs, nowMs)
    if (delayMs == null) {
        cancelDepartureCheck()
        return
    }
    runCatching {
        val scheduler = getSystemService(JobScheduler::class.java) ?: return@runCatching
        val job =
            JobInfo.Builder(CHECK_JOB_ID, ComponentName(this, DepartureRefreshJob::class.java))
                .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
                .setMinimumLatency(delayMs)
                .setOverrideDeadline(delayMs + 2 * 60_000L)
                .setPersisted(false)
                .build()
        scheduler.schedule(job)
    }
}

private fun Context.cancelDepartureCheck() {
    runCatching { getSystemService(JobScheduler::class.java)?.cancel(CHECK_JOB_ID) }
}

/** Backing out of a plan removes its alert. A new plan to the same destination can keep it. */
internal fun Context.forgetDeparture(destination: String? = null, otherDestinations: Boolean = false): Boolean =
    synchronized(bellLock) {
        val saved = keptDeparture() ?: return@synchronized false
        if (destination != null && (saved.trip.to.name == destination) == otherDestinations) return@synchronized false
        cancelBell(saved)
        bellPrefs.edit().clear().apply()
        true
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
    if (previous != null && previous.token != next.token) cancelBell(previous)
    scheduleDepartureCheck(next)
    return if (exact) Delivery.EXACT else Delivery.APPROXIMATE
}

internal fun Context.toggleReminder(action: Effect.Reminder): String =
    synchronized(bellLock) {
        if (isReminderSet(action.trip, action.journey)) {
            forgetDeparture()
            return@synchronized "Reminder cancelled"
        }
        val item = departureFor(action.trip, action.journey, action.publicTrip)
        if (item.fireMs <= System.currentTimeMillis()) return@synchronized "This trip leaves in less than a minute"
        if (
            action.journey.cancelled ||
                action.journey.missed ||
                action.journey.leftOut != null ||
                action.journey.boardingCancelled()
        )
            return@synchronized "This connection is no longer available"
        val time = swissTime(((item.leaveMs - LEAD_MS) / 1000).toInt())
        when (setBell(item, keptDeparture())) {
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
): Boolean =
    synchronized(bellLock) {
        val previous = keptDeparture() ?: return@synchronized false
        if (previous.delivered || !sameDeparture(previous.trip, trip)) return@synchronized false
        val now = System.currentTimeMillis()
        // A cancelled boarding invalidates the bell even if the answer omits the walk to it.
        if (journey.boardingCancelled()) {
            val removed = forgetDeparture()
            if (removed) onCancelled()
            return@synchronized removed
        }
        if (previous.walk != journey.startsOnFoot || previous.fireMs <= now) return@synchronized false
        val item = departureFor(trip, journey, previous.publicTrip)
        if (!previous.changed(item)) return@synchronized false
        if (EngineClock.onPhone(item.leaveMs) <= now) return@synchronized forgetDeparture()
        when (setBell(item.copy(fireMs = maxOf(now, item.fireMs)), previous)) {
            Delivery.EXACT,
            Delivery.APPROXIMATE -> true
            else -> false
        }
    }

internal enum class DepartureRefreshOutcome {
    UNCHANGED,
    RESCHEDULED,
    CANCELLED,
}

/**
 * Refreshes the stored departure reminder against live data (cross-page while open, or via [DepartureRefreshJob] in the
 * background). Moves the alarm when departure shifts by >= 30 s, and cancels + optionally notifies if boarding no
 * longer runs.
 */
internal suspend fun Context.refreshKeptDeparture(
    client: KanteClient,
    notifyIfCancelled: Boolean,
    nowMs: Long = System.currentTimeMillis(),
): DepartureRefreshOutcome {
    val kept = keptDeparture(nowMs) ?: return DepartureRefreshOutcome.UNCHANGED
    if (kept.delivered || kept.heldBytes.isEmpty() || kept.fireMs <= nowMs) return DepartureRefreshOutcome.UNCHANGED
    if (kept.fireMs - nowMs > REMINDER_REFRESH_WINDOW_MS) return DepartureRefreshOutcome.UNCHANGED
    val journey =
        try {
            Journey.parseFrom(Base64.decode(kept.heldBytes, Base64.NO_WRAP))
        } catch (_: Exception) {
            return DepartureRefreshOutcome.UNCHANGED
        }
    val refreshed =
        try {
            askRefresh(
                listOf(journey),
                mutableMapOf(),
                nowMs,
                if (kept.publicTrip) client::refresh else client::cachedRefresh,
            )
        } catch (e: CancellationException) {
            throw e
        } catch (_: IOException) {
            return DepartureRefreshOutcome.UNCHANGED
        }
    if (!refreshed.realtime) return DepartureRefreshOutcome.UNCHANGED
    val applied = applyTrips(journey, refreshed.trips)
    val words = refreshed.said[journey.rideKey()]
    val updated =
        when {
            words != null -> {
                val said = applied.saying(words)
                if (said === journey) journey
                else said.retimeWalks(PlanOptions.getDefaultInstance(), refreshed.trips.keys)
            }
            applied !== journey -> applied.retimeWalks(PlanOptions.getDefaultInstance(), refreshed.trips.keys)
            else -> return DepartureRefreshOutcome.UNCHANGED
        }
    return synchronized(bellLock) {
        // (somebody may have set another one, or none, while this was asked)
        val still = keptDeparture()
        if (still == null || still.token != kept.token || still.delivered)
            return@synchronized DepartureRefreshOutcome.UNCHANGED
        if (updated.boardingCancelled()) {
            val removed = forgetDeparture()
            if (removed && notifyIfCancelled) notifyDepartureCancelled(kept)
            return@synchronized if (removed) DepartureRefreshOutcome.CANCELLED else DepartureRefreshOutcome.UNCHANGED
        }
        if (syncDeparture(kept.trip, updated)) DepartureRefreshOutcome.RESCHEDULED
        else DepartureRefreshOutcome.UNCHANGED
    }
}

@android.annotation.SuppressLint("MissingPermission")
private fun Context.notifyDepartureCancelled(item: DepartureBell) {
    if (!canNotify()) return
    AppLocalization.initialize(this)
    val notices = NotificationManagerCompat.from(this)
    notices.createNotificationChannel(
        NotificationChannel(
            CHANNEL,
            AppLocalization.translate("Departure reminders"),
            NotificationManager.IMPORTANCE_HIGH,
        ),
    )
    val detail =
        listOf(item.line, item.stop)
            .filter { it.isNotBlank() }
            .joinToString(" · ")
            .let { prefix ->
                val msg = AppLocalization.translate("This connection is no longer available")
                if (prefix.isBlank()) msg else "$prefix · $msg"
            }
    val notification =
        NotificationCompat.Builder(this, CHANNEL)
            .setSmallIcon(R.drawable.ic_stat_bell)
            .setContentTitle(AppLocalization.translate("A ride is cancelled"))
            .setContentText(detail)
            .setStyle(NotificationCompat.BigTextStyle().bigText(detail))
            .setAutoCancel(true)
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            .setCategory(NotificationCompat.CATEGORY_REMINDER)
            .setTimeoutAfter(TAP_WINDOW)
            .build()
    try {
        notices.notify(BELL, notification)
    } catch (_: SecurityException) {
        // Permission revoked before posting.
    }
}

/** Network-gated background check for an upcoming departure reminder (scheduled by [setBell]). */
class DepartureRefreshJob : JobService() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private var job: Job? = null

    override fun onStartJob(params: JobParameters): Boolean {
        job?.cancel()
        job = scope.launch {
            try {
                val app = applicationContext
                val client = KanteClient(sides = OwnEngine.of(app))
                withTimeoutOrNull(8_000L) { app.refreshKeptDeparture(client, notifyIfCancelled = true) }
                synchronized(bellLock) { app.keptDeparture()?.let { app.scheduleDepartureCheck(it) } }
            } finally {
                jobFinished(params, false)
            }
        }
        return true
    }

    override fun onStopJob(params: JobParameters): Boolean {
        job?.cancel()
        job = null
        return false
    }
}

class JourneyAlarm : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) = synchronized(bellLock) { ring(context, intent) }

    @android.annotation.SuppressLint("MissingPermission")
    private fun ring(context: Context, intent: Intent) {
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
            context.cancelDepartureCheck()
            context.keep(item.copy(delivered = true))
        } catch (_: SecurityException) {
            // Android revoked permission while delivering this one-shot reminder.
        }
    }

    companion object {
        fun handles(intent: Intent) = intent.action == OPEN_TRIP
    }
}
