package app.omniroute.santiago

import android.Manifest
import android.app.AlarmManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.util.Base64
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import androidx.core.content.pm.ShortcutInfoCompat
import androidx.core.content.pm.ShortcutManagerCompat
import androidx.core.graphics.drawable.IconCompat
import app.omniroute.santiago.kante.uicOf
import app.omniroute.santiago.storage.Recent
import app.omniroute.santiago.storage.SavedPlace
import app.omniroute.santiago.storage.samePlace
import kante.v1.Place
import kante.v1.SharedJourney
import org.json.JSONObject
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

internal const val SITE = "https://justmycode37.github.io/Santiago-de-Claude/"

internal fun recentTargets(recents: List<Recent>, saved: List<SavedPlace>): List<Pair<String, String>> =
    recents.asSequence().filter { r ->
        r.id.matches(Regex("[0-9a-z]{1,16}")) && r.destination != null &&
            (r.origin != null || saved.none { samePlace(it.place, r.destination) })
    }.map { it.id to listOfNotNull(it.origin?.name, it.destination?.name).joinToString(" → ") }
    .filter { it.second.isNotBlank() }.take(2).toList()

internal fun Context.recentShortcuts(targets: List<Pair<String, String>>) {
    val context = applicationContext
    fun clip(text: String, n: Int) = if (text.length <= n) text else text.take(n - 1).trimEnd() + "…"
    runCatching {
        val room = (ShortcutManagerCompat.getMaxShortcutCountPerActivity(context) - 3).coerceAtLeast(0)
        val list = targets.take(room).mapIndexed { rank, (id, label) ->
            val intent = Intent(Intent.ACTION_VIEW, Uri.parse(SITE + "#go=recent&id=$id"))
                .setClassName(context, "${context.packageName}.MainActivity")
            ShortcutInfoCompat.Builder(context, "recent-$id")
                .setShortLabel(clip(label, 25)).setLongLabel(clip(label, 60))
                .setIcon(IconCompat.createWithResource(context, R.drawable.ic_shortcut_recent))
                .setIntent(intent).setRank(rank).build()
        }
        if (list.isEmpty()) ShortcutManagerCompat.removeAllDynamicShortcuts(context)
        else ShortcutManagerCompat.setDynamicShortcuts(context, list)
    }
}
private const val CHANNEL = "departures"
private const val BELL = 46100
private const val TRIP = "native.reminder"
private const val OPEN_TRIP = "app.omniroute.santiago.REMINDER"

internal fun Context.canNotify(): Boolean = (Build.VERSION.SDK_INT < 33 ||
    ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) ==
        PackageManager.PERMISSION_GRANTED) && NotificationManagerCompat.from(this).areNotificationsEnabled()

internal fun Context.reminder(): SharedJourney? {
    val prefs = getSharedPreferences(TRIP, Context.MODE_PRIVATE)
    if (prefs.getLong("time", 0) < System.currentTimeMillis() - 7200000) return null
    return prefs.getString("journey", null)?.let { encoded ->
        runCatching { SharedJourney.parseFrom(Base64.decode(encoded, Base64.NO_WRAP)) }.getOrNull()
    }
}

internal fun Context.isReminderSet(j: SharedJourney): Boolean {
    val saved = reminder() ?: return false
    val same = if (j.rides.isEmpty()) saved.at == j.at && saved.to.pos == j.to.pos else saved.rides == j.rides
    return same && getSharedPreferences(TRIP, Context.MODE_PRIVATE).getLong("time", 0) > System.currentTimeMillis()
}

internal fun Context.toggleReminder(action: Effect.Reminder): String {
    val manager = getSystemService(AlarmManager::class.java) ?: return "Reminders are unavailable"
    val alarm = PendingIntent.getBroadcast(this, BELL, Intent(this, JourneyAlarm::class.java),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    val prefs = getSharedPreferences(TRIP, Context.MODE_PRIVATE)
    if (isReminderSet(action.trip)) {
        manager.cancel(alarm)
        prefs.edit().clear().apply()
        NotificationManagerCompat.from(this).cancel(BELL)
        return "Reminder cancelled"
    }
    val at = action.depart * 1000L - 60_000L
    if (at <= System.currentTimeMillis()) return "This trip leaves in less than a minute"
    if (!canNotify()) return "Allow notifications to receive a reminder"
    val exact = Build.VERSION.SDK_INT < 31 || manager.canScheduleExactAlarms()
    try {
        if (exact) manager.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, alarm)
        else manager.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, alarm)
    } catch (_: SecurityException) { return "Allow alarms in Android settings" }
    prefs.edit().putLong("time", at).putString("journey", Base64.encodeToString(action.trip.toByteArray(), Base64.NO_WRAP)).apply()
    val time = DateTimeFormatter.ofPattern("HH:mm", Locale.ROOT).withZone(ZoneId.of("Europe/Zurich")).format(Instant.ofEpochMilli(at))
    return if (exact) "Reminder set for $time" else "Reminder set for around $time"
}

class JourneyAlarm : BroadcastReceiver() {
    @android.annotation.SuppressLint("MissingPermission")
    override fun onReceive(context: Context, intent: Intent) {
        val trip = context.reminder() ?: return
        if (!context.canNotify()) return
        val manager = NotificationManagerCompat.from(context)
        manager.createNotificationChannel(NotificationChannel(CHANNEL, "Departure reminders", NotificationManager.IMPORTANCE_HIGH))
        val open = Intent(context, NativeActivity::class.java).setAction(OPEN_TRIP).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP)
        val target = PendingIntent.getActivity(context, BELL, open, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val body = trip.description.ifBlank { trip.from.title + " → " + trip.to.title }
        val notification = NotificationCompat.Builder(context, CHANNEL)
            .setSmallIcon(R.drawable.ic_stat_bell).setContentTitle("Time to leave for " + trip.to.title)
            .setContentText(body.lineSequence().firstOrNull()).setContentIntent(target)
            .setStyle(NotificationCompat.BigTextStyle().bigText(body)).setAutoCancel(true)
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE).setCategory(NotificationCompat.CATEGORY_REMINDER)
            .build()
        manager.notify(BELL, notification)
    }

    companion object {
        fun handles(intent: Intent) = intent.action == OPEN_TRIP
    }
}

internal fun Context.widgetStop(place: Place): String? {
    val uic = uicOf(place.id) ?: place.id.takeIf { it.matches(Regex("\\d{7}")) } ?: return null
    val json = JSONObject().put("id", uic).put("station", place.id).put("name", place.name)
        .put("mode", place.modesList.firstOrNull()?.name.orEmpty()).put("engine", "https://kante.omniroute.app")
        .toString()
    if (BoardWidget.checkedStop(json) == null) return null
    BoardWidget.remember(this, json)
    BoardWidget.seen(this)
    return json
}

internal fun Context.pinBoard(place: Place): Boolean {
    val stop = widgetStop(place) ?: return false
    val manager = AppWidgetManager.getInstance(this)
    if (!manager.isRequestPinAppWidgetSupported) return false
    val intent = Intent(this, BoardWidget::class.java).setAction(BoardWidget.ACTION_PINNED).putExtra("stop", stop)
    // The launcher adds the new appWidgetId to this explicit receiver intent.
    val callback = PendingIntent.getBroadcast(this, stop.hashCode(), intent, PendingIntent.FLAG_UPDATE_CURRENT or
        if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0)
    return runCatching { manager.requestPinAppWidget(ComponentName(this, BoardWidget::class.java), null, callback) }
        .getOrDefault(false)
}
