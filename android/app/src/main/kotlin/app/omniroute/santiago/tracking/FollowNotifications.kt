package app.omniroute.santiago.tracking

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import app.omniroute.santiago.R

/** The trip's notification on the lock screen, and its one-off alerts. Ids and channels of their own. */
internal object FollowNotifications {
    const val ONGOING_ID = 4101
    const val ALERT_ID = 4102
    private const val CHANNEL_LIVE = "follow-live"
    private const val CHANNEL_ALERT = "follow-alerts"
    private const val CHANNEL_QUIET = "follow-quiet"
    const val ACTION_FOLLOW = "app.omniroute.santiago.FOLLOW"
    private const val ACTIVITY = "app.omniroute.santiago.NativeActivity"

    fun channels(context: Context) {
        val nm = context.getSystemService(NotificationManager::class.java) ?: return
        val tr = Follow.translate
        nm.createNotificationChannel(NotificationChannel(CHANNEL_LIVE, tr("Trip you follow"), NotificationManager.IMPORTANCE_LOW).apply {
            description = tr("Where you are on the trip, and what comes next")
            setShowBadge(false)
            lockscreenVisibility = Notification.VISIBILITY_PUBLIC
            enableVibration(false)
            setSound(null, null)
        })
        // "Trip on the lock screen" off: the notification Android requires of a foreground service, as quiet as it can be
        nm.createNotificationChannel(NotificationChannel(CHANNEL_QUIET, tr("Trip in the background"), NotificationManager.IMPORTANCE_MIN).apply {
            description = tr("Keeps your position for the stop alert while the screen is off")
            setShowBadge(false)
            lockscreenVisibility = Notification.VISIBILITY_SECRET
            enableVibration(false)
            setSound(null, null)
        })
        nm.createNotificationChannel(NotificationChannel(CHANNEL_ALERT, tr("Trip alerts"), NotificationManager.IMPORTANCE_HIGH).apply {
            description = tr("Get off, changes, a ride missed, off the route")
            lockscreenVisibility = Notification.VISIBILITY_PUBLIC
            enableVibration(true)
            vibrationPattern = Buzz.GET_OFF.pattern
        })
    }

    private fun openApp(context: Context): PendingIntent {
        val intent = Intent(ACTION_FOLLOW).setClassName(context.packageName, ACTIVITY)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        return PendingIntent.getActivity(context, ONGOING_ID, intent, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
    }

    private fun stopIntent(context: Context): PendingIntent {
        val intent = Intent(context, FollowService::class.java).setAction(FollowService.ACTION_STOP)
        return PendingIntent.getService(context, ONGOING_ID + 1, intent, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
    }

    /**
     * The foreground service's notification with "Trip on the lock screen" off. Android requires one while the service
     * runs and does not let an app hide it, so it says as little as it can: lowest importance, secret on the lock screen,
     * one fixed line, Stop. Nothing of the trip is in it and it is never updated.
     */
    private fun quiet(context: Context): Notification {
        val tr = Follow.translate
        return Notification.Builder(context, CHANNEL_QUIET)
            .setSmallIcon(R.drawable.ic_stat_trip)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .setCategory(Notification.CATEGORY_SERVICE)
            .setVisibility(Notification.VISIBILITY_SECRET)
            .setContentTitle(tr("Following your trip"))
            .setContentIntent(openApp(context))
            .addAction(Notification.Action.Builder(null as android.graphics.drawable.Icon?, tr("Stop"), stopIntent(context)).build())
            .build()
    }

    fun ongoing(context: Context, s: FollowState?, now: Long = System.currentTimeMillis()): Notification {
        if (!Follow.prefs.tripNotice) return quiet(context)
        val tr = Follow.translate
        val b = Notification.Builder(context, CHANNEL_LIVE)
            .setSmallIcon(R.drawable.ic_stat_trip)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setCategory(Notification.CATEGORY_NAVIGATION)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .setContentIntent(openApp(context))
            .addAction(Notification.Action.Builder(null as android.graphics.drawable.Icon?, tr("Stop"), stopIntent(context)).build())
        if (s == null) return b.setContentTitle(tr("Following your trip")).build()
        b.setContentTitle(FollowText.title(s, tr)).setContentText(FollowText.body(s, now, tr))
            .setStyle(Notification.BigTextStyle().bigText(FollowText.body(s, now, tr)))
        // a countdown the system runs itself: no update a minute
        val until = s.nextDepMs?.takeIf { !s.onBoard && it > now } ?: s.legEndMs?.takeIf { it > now && !s.arrived }
        if (until != null) b.setWhen(until).setShowWhen(true).setUsesChronometer(true).setChronometerCountDown(true)
        else b.setShowWhen(false)
        if (!s.arrived) b.setProgress(1000, (s.tripProgress * 1000).toInt(), false)
        return b.build()
    }

    fun update(context: Context, s: FollowState?) {
        if (!allowed(context)) return
        context.getSystemService(NotificationManager::class.java)?.notify(ONGOING_ID, ongoing(context, s))
    }

    fun alert(context: Context, title: String, text: String) {
        if (!allowed(context)) return
        channels(context) // (no service to have made them: the trip is followed by the app alone)
        val n = Notification.Builder(context, CHANNEL_ALERT)
            .setSmallIcon(R.drawable.ic_stat_bell)
            .setContentTitle(title)
            .setContentText(text)
            .setAutoCancel(true)
            .setCategory(Notification.CATEGORY_NAVIGATION)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .setContentIntent(openApp(context))
            .setTimeoutAfter(5 * 60_000)
            .build()
        context.getSystemService(NotificationManager::class.java)?.notify(ALERT_ID, n)
    }

    fun cancelAll(context: Context) {
        val nm = context.getSystemService(NotificationManager::class.java) ?: return
        nm.cancel(ONGOING_ID)
        nm.cancel(ALERT_ID)
    }

    private fun allowed(context: Context) = Build.VERSION.SDK_INT < 33 ||
        context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED
}
