package app.omniroute.santiago

import android.Manifest
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import androidx.core.content.pm.ShortcutInfoCompat
import androidx.core.content.pm.ShortcutManagerCompat
import androidx.core.graphics.drawable.IconCompat
import app.omniroute.santiago.board.BoardUiState
import app.omniroute.santiago.kante.uicOf
import app.omniroute.santiago.storage.Recent
import app.omniroute.santiago.storage.SavedPlace
import app.omniroute.santiago.storage.samePlace
import app.omniroute.santiago.widget.WidgetSnapshots
import kante.v1.Place
import org.json.JSONObject

internal const val SITE = "https://justmycode37.github.io/Santiago-de-Claude/"

internal fun recentTargets(recents: List<Recent>, saved: List<SavedPlace>): List<Pair<String, String>> =
    recents
        .asSequence()
        .filter { r ->
            r.id.matches(Regex("[0-9a-z]{1,16}")) &&
                r.destination != null &&
                (r.origin != null || saved.none { samePlace(it.place, r.destination) })
        }
        .map { it.id to listOfNotNull(it.origin?.name, it.destination?.name).joinToString(" → ") }
        .filter { it.second.isNotBlank() }
        .take(2)
        .toList()

internal fun Context.recentShortcuts(targets: List<Pair<String, String>>) {
    val context = applicationContext
    fun clip(text: String, n: Int) = if (text.length <= n) text else text.take(n - 1).trimEnd() + "…"
    runCatching {
        val room = (ShortcutManagerCompat.getMaxShortcutCountPerActivity(context) - 3).coerceAtLeast(0)
        val list =
            targets.take(room).mapIndexed { rank, (id, label) ->
                val intent =
                    Intent(Intent.ACTION_VIEW, Uri.parse(SITE + "#go=recent&id=$id"))
                        .setClassName(context, MainActivity::class.java.name)
                ShortcutInfoCompat.Builder(context, "recent-$id")
                    .setShortLabel(clip(label, 25))
                    .setLongLabel(clip(label, 60))
                    .setIcon(IconCompat.createWithResource(context, R.drawable.ic_shortcut_recent))
                    .setIntent(intent)
                    .setRank(rank)
                    .build()
            }
        if (list.isEmpty()) ShortcutManagerCompat.removeAllDynamicShortcuts(context)
        else ShortcutManagerCompat.setDynamicShortcuts(context, list)
    }
}

internal fun Context.canNotify(): Boolean =
    (Build.VERSION.SDK_INT < 33 ||
        ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED) && NotificationManagerCompat.from(this).areNotificationsEnabled()

internal fun Context.widgetStop(place: Place, board: BoardUiState? = null): String? {
    val uic = uicOf(place.id) ?: return null
    val json = JSONObject().put("id", uic).put("name", place.name).toString()
    BoardWidget.remember(this, json, board?.let { WidgetSnapshots.encode(it.allRows) }, board?.lastLoadedMs ?: 0)
    return json
}

internal fun Context.pinBoard(place: Place): Boolean {
    val stop = widgetStop(place) ?: return false
    val manager = AppWidgetManager.getInstance(this)
    if (!manager.isRequestPinAppWidgetSupported) return false
    val intent = Intent(this, BoardWidget::class.java).setAction(BoardWidget.ACTION_PINNED).putExtra("stop", stop)
    val snapshot = BoardWidget.prefs(this)
    intent.putExtra("rows", snapshot.getString("last.data", null))
    intent.putExtra("at", snapshot.getLong("last.at", 0))
    // The launcher adds the new appWidgetId to this explicit receiver intent.
    val callback =
        PendingIntent.getBroadcast(
            this,
            stop.hashCode(),
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0,
        )
    return runCatching { manager.requestPinAppWidget(ComponentName(this, BoardWidget::class.java), null, callback) }
        .getOrDefault(false)
}
