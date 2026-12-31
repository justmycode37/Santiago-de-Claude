package app.omniroute.santiago.tracking

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.SystemClock
import android.util.Log

/**
 * Explicit, non-exported receiver for get-off alerts. Booked whether or not the location service runs: with a live
 * session in this process the alarm only wakes it (the live rules decide); otherwise it delivers from the booking.
 */
class FollowAlarm : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val action = intent.action ?: return
        if (action in RECOVER) {
            recover(context.applicationContext)
            return
        }
        if (action.startsWith(STOP)) {
            Follow.stopIfCurrent(context, action.removePrefix(STOP))
            return
        }
        if (!action.startsWith(ACTION)) return
        val now = System.currentTimeMillis()
        val token = action.removePrefix(ACTION)
        val old = book(context)
        // A replaced or claimed booking wakes nothing.
        if (old.pending.values.none { it.token == token } || token.isEmpty()) return
        val isNow = old.pending.values.any { it.token == token && it.alert.id >= TimetableAlerts.NOW_ID }
        // (booked by a build that had it switched on)
        if (isNow && !OwnSwitch.isOn) return
        if (Follow.wakeForAlarm(old.session, evenUnseen = isNow)) return
        val alert = old.due(token, now) ?: return
        if (!Follow.mayDeliverAlarm(context, old.session)) return
        val next = old.consume(alert.id, show = true) ?: return
        // The receiver and Follow both run on the main thread. Claim before posting, even on a cold start.
        save(context, next)
        FollowNotifications.alert(context, alert.title, alert.body, getOffForMs = alert.untilMs - now)
    }

    internal companion object {
        private const val ACTION = "app.omniroute.santiago.tracking.ALIGHT."
        private const val STOP = "app.omniroute.santiago.tracking.STOP."
        private const val PREFS = "santiago.follow.alarms"
        private const val STANDBY = "standby"
        private var current: StopAlarmBook? = null
        private var retryAt = 0L

        /** Alarms are gone after a reboot (and may be after an update); an exact-alarm grant upgrades inexact ones. */
        val RECOVER =
            setOf(
                Intent.ACTION_BOOT_COMPLETED,
                Intent.ACTION_MY_PACKAGE_REPLACED,
                "android.app.action.SCHEDULE_EXACT_ALARM_PERMISSION_STATE_CHANGED",
            )

        /** Tests: behave like a receiver in a fresh process. */
        fun forgetProcess() {
            current = null
            retryAt = 0L
        }

        /**
         * Re-arms the saved bookings from storage alone: no service, location, network or notification. Only for the
         * saved, unfinished trip with get-off alerts on. Legacy standby alerts (kept unscheduled by older versions
         * while a service ran) become fresh bookings. Returns the alarms set.
         */
        fun recover(app: Context, now: Long = System.currentTimeMillis()): Int {
            val old = book(app)
            if (old.session.isEmpty() || !Follow.mayDeliverAlarm(app, old.session)) return 0
            val next = old.recover(now)
            if (next != old) save(app, next)
            val manager = app.getSystemService(AlarmManager::class.java) ?: return 0
            old.pending.forEach { (id, before) -> if (next.pending[id] != before) cancel(app, manager, before) }
            retryAt = 0L
            next.pending.values.forEach { schedule(app, manager, it) }
            return next.pending.size
        }

        /** No service start is needed for a Stop action, including on a cold timetable-only trip. */
        fun stopIntent(context: Context, key: String): PendingIntent =
            PendingIntent.getBroadcast(
                context,
                FollowNotifications.ONGOING_ID + 1,
                Intent(context, FollowAlarm::class.java).setAction(STOP + key),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )

        private fun book(app: Context): StopAlarmBook {
            current?.let {
                return it
            }
            val store = app.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            val pending = store.getStringSet("pending", null).orEmpty().mapNotNull(StopBooking::decode)
            return StopAlarmBook(
                    session = store.getString("session", null).orEmpty(),
                    pending = pending.associateBy { it.alert.id },
                    consumed = store.getStringSet("consumed", null).orEmpty().mapNotNull { it.toIntOrNull() }.toSet(),
                    showing = store.getInt("showing", -1).takeIf { it >= TimetableAlerts.STOP_ID },
                    standby =
                        store
                            .getStringSet("standby", null)
                            .orEmpty()
                            .mapNotNull { StopBooking.decode(it)?.alert }
                            .sortedBy { it.id },
                )
                .also { current = it }
        }

        private fun save(app: Context, next: StopAlarmBook) {
            current = next
            val editor = app.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().clear()
            if (next.session.isNotEmpty()) {
                editor
                    .putString("session", next.session)
                    .putStringSet("pending", next.pending.values.mapTo(HashSet()) { it.encode() })
                    .putStringSet("consumed", next.consumed.mapTo(HashSet()) { it.toString() })
                    .putInt("showing", next.showing ?: -1)
                    .putStringSet("standby", next.standby.mapTo(HashSet()) { StopBooking(it, STANDBY).encode() })
            }
            editor.apply()
        }

        /** Reconcile after a live change, a leg change, visibility, settings, or a service start/stop. */
        fun sync(
            app: Context,
            key: String,
            schedule: Boolean,
            force: Boolean = false,
            remaining: () -> List<TimedAlert>,
        ) {
            val old = book(app)
            // Unscheduled alerts (schedule = false) are kept as a standby that a reboot can re-arm; Follow now books
            // them even while a service runs, so a standby is normally only a legacy record.
            val next = old.reconcile(key, remaining(), schedule)
            val retry = retryAt != 0L && SystemClock.elapsedRealtime() >= retryAt
            if (next == old && !force && !retry) return
            if (old.showing != null && (old.session != key || old.showing != next.showing)) {
                FollowNotifications.cancelGetOff(app)
            }
            if (old != next) save(app, next)
            val manager = app.getSystemService(AlarmManager::class.java) ?: return
            old.pending.forEach { (id, before) ->
                if (next.pending[id] != before) cancel(app, manager, before)
            }
            if (next.pending.isEmpty() || retry || force) retryAt = 0L
            next.pending.forEach { (id, booking) ->
                if (force || retry || old.pending[id] != booking) schedule(app, manager, booking)
            }
        }

        fun clear(app: Context) = sync(app, "", schedule = false) { emptyList() }

        /** Called only for a fresh live stop instruction. Cancels its fallback even if already queued. */
        fun claimLive(
            app: Context,
            key: String,
            leg: Int,
            show: Boolean,
            base: Int = TimetableAlerts.STOP_ID,
        ): Boolean {
            val old = book(app).takeIf { it.session == key } ?: return false
            val id = base + leg
            val next = old.consume(id, show) ?: return false
            save(app, next)
            old.pending[id]?.let { booking ->
                app.getSystemService(AlarmManager::class.java)?.let { cancel(app, it, booking) }
            }
            return true
        }

        /** An alert came too early, or for another vehicle: its notification goes, and it may come once more. */
        fun again(app: Context, key: String, leg: Int, base: Int = TimetableAlerts.NOW_ID) {
            val old = book(app).takeIf { it.session == key } ?: return
            val next = old.again(base + leg)
            if (next === old) return
            if (next.showing != old.showing) FollowNotifications.cancelGetOff(app)
            save(app, next)
        }

        private fun operation(app: Context, booking: StopBooking, flags: Int): PendingIntent? =
            PendingIntent.getBroadcast(
                app,
                booking.alert.id,
                Intent(app, FollowAlarm::class.java).setAction(ACTION + booking.token),
                PendingIntent.FLAG_IMMUTABLE or flags,
            )

        private fun cancel(app: Context, manager: AlarmManager, booking: StopBooking) {
            val operation = operation(app, booking, PendingIntent.FLAG_NO_CREATE) ?: return
            manager.cancel(operation)
            operation.cancel()
        }

        private fun schedule(app: Context, manager: AlarmManager, booking: StopBooking) {
            val alarm = operation(app, booking, PendingIntent.FLAG_UPDATE_CURRENT) ?: return
            val at = booking.alert.atMs
            try {
                if (Build.VERSION.SDK_INT < 31 || manager.canScheduleExactAlarms()) {
                    try {
                        manager.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, alarm)
                        return
                    } catch (_: SecurityException) {
                        // Exact-alarm access can change after the check. Fall back without opening settings.
                    }
                }
                manager.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, alarm)
            } catch (e: RuntimeException) {
                // Some devices impose a per-app alarm cap. Avoid a failing binder call on every GPS fix.
                retryAt = SystemClock.elapsedRealtime() + 60_000
                Log.w("FollowAlarm", "Could not schedule a stop alert", e)
            }
        }
    }
}
