package app.omniroute.santiago

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.Context
import androidx.core.app.NotificationManagerCompat
import kante.v1.Journey
import kante.v1.SharedJourney
import org.json.JSONObject

/**
 * Classic's one departure reminder (trip-reminders.ts, LEAVE_ID) and the native bell share one owner. The owner keeps
 * its own tap destination. Crossing the boundary does not cancel, copy or reschedule an alarm. Only an explicit edit or
 * a live time change transfers it.
 */
internal object DepartureBridge {
    const val KEY = "reminders"
    private const val LEAVE = 1
    private const val STORE = "santiago.departure.bridge"

    private fun prefs(app: Context) = app.getSharedPreferences(STORE, Context.MODE_PRIVATE)

    // tripId() on the web uses the first scheduled train, even if it now runs late.
    internal fun classicId(trip: SharedJourney, departureMs: Long, station: String): String {
        val first = trip.rides.substringBefore(' ')
        if (first.isEmpty()) return "${trip.to.title}|$departureMs|"
        val train = first.substringBeforeLast('|').substringBeforeLast('|')
        return "${trip.to.title}|${train.substringBeforeLast('|')}@${train.substringAfterLast('|')}|$station"
    }

    private fun classicAlarm(app: Context): PendingIntent? =
        PendingIntent.getBroadcast(
            app,
            LEAVE,
            RemindPlugin.alarmIntent(app, LEAVE),
            PendingIntent.FLAG_NO_CREATE or PendingIntent.FLAG_IMMUTABLE,
        )

    /** Only the leave entry belongs to us. Preserve Classic's alighting alarms and any other fields. */
    fun patch(app: Context, raw: String?, now: Long = System.currentTimeMillis()): Map<String, String?> {
        val bell = app.keptDeparture(now)?.takeIf { !it.delivered && it.fireMs > now }
        if (bell == null && !prefs(app).getBoolean("nativeEdit", false)) return emptyMap()
        val root = if (raw == null) JSONObject() else runCatching { JSONObject(raw) }.getOrNull() ?: return emptyMap()
        if (bell == null && root.isNull("leave")) return emptyMap()
        val leave = bell?.let {
            JSONObject()
                .put("trip", classicId(it.trip, it.leaveMs, it.stop))
                .put("at", it.leaveMs)
                .put("fireAt", it.fireMs)
                .put("body", it.body())
        }
        root.put("leave", leave ?: JSONObject.NULL)
        if (!root.has("stops")) root.put("stops", org.json.JSONArray())
        val value =
            if (leave == null && root.length() == 2 && root.optJSONArray("stops")?.length() == 0) null
            else root.toString()
        return if (value == raw) emptyMap() else mapOf(KEY to value)
    }

    fun exported(app: Context) {
        prefs(app).edit().putString("exported", app.keptDeparture()?.token).remove("nativeEdit").apply()
    }

    /**
     * A localStorage value alone can never arm a system alarm. Keep only a minimal identity for a real, pending Classic
     * alarm. No location, serialized journey or message is copied.
     */
    fun returned(app: Context, raw: String?, now: Long = System.currentTimeMillis()) {
        val state = prefs(app)
        if (state.getBoolean("nativeEdit", false)) return
        val leave = raw?.let { runCatching { JSONObject(it).optJSONObject("leave") }.getOrNull() }
        val trip = leave?.optString("trip").orEmpty()
        val fire = leave?.optLong("fireAt") ?: 0
        val edit = state.edit().remove("exported").remove("trip").remove("fire")
        if (fire > now && trip.length in 1..2048 && trip.count { it == '|' } >= 2 && classicAlarm(app) != null) {
            edit.putString("trip", trip).putLong("fire", fire)
        }
        edit.apply()
    }

    private fun active(app: Context): String? {
        val state = prefs(app)
        if (state.getLong("fire", 0) <= System.currentTimeMillis()) return null
        return state.getString("trip", null)?.takeIf { classicAlarm(app) != null }
    }

    fun matches(app: Context, trip: SharedJourney, journey: Journey): Boolean {
        val id = active(app) ?: return false
        val call = journey.legsList.firstOrNull { it.hasRide() }?.ride?.from
        return id == classicId(trip, journey.dep * 1000L, call?.quay?.stationName.orEmpty())
    }

    fun timeChanged(app: Context, item: DepartureBell): Boolean =
        kotlin.math.abs(prefs(app).getLong("fire", 0L) - item.fireMs) >= 30_000

    fun forget(app: Context, destination: String?, otherDestinations: Boolean): Boolean {
        val id = active(app) ?: return false
        val to = id.substringBeforeLast('|').substringBeforeLast('|')
        if (destination != null && (to == destination) == otherDestinations) return false
        nativeEdited(app)
        return true
    }

    /** Called after the new alarm is successfully set, never when Android refuses a replacement. */
    fun nativeEdited(app: Context) {
        classicAlarm(app)?.let {
            app.getSystemService(AlarmManager::class.java)?.cancel(it)
            it.cancel()
            NotificationManagerCompat.from(app).cancel(LEAVE)
        }
        prefs(app).edit().clear().putBoolean("nativeEdit", true).apply()
    }

    /**
     * Classic calls this on its plugin thread. Only its departure id can replace the native bell. An old cancelled
     * WebView intent cannot dismiss a newer, unexported native reminder.
     */
    @JvmStatic
    fun classicEdited(app: Context, id: Int, replacing: Boolean) {
        if (id != LEAVE) return
        val owner = app.keptDeparture()?.takeUnless { it.delivered }
        if (!replacing && owner != null && owner.token != prefs(app).getString("exported", null)) return
        if (owner != null) app.forgetNativeDeparture()
        prefs(app).edit().clear().apply()
    }
}
