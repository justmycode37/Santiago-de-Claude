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
import app.omniroute.santiago.i18n.AppLocalization
import app.omniroute.santiago.kante.EngineClock

/** The trip's notification on the lock screen, and its one-off alerts. Ids and channels of their own. */
internal object FollowNotifications {
    const val ONGOING_ID = 4101
    const val ALERT_ID = 4102
    internal const val GET_OFF_ID = 4103
    private const val CHANGE_ID = 4104
    private const val TIMETABLE_ID = 4105
    internal const val CHANNEL_LIVE = "follow-live"
    internal const val CHANNEL_ALERT = "follow-alerts"
    private const val CHANNEL_QUIET = "follow-quiet"
    const val ACTION_FOLLOW = "app.omniroute.santiago.FOLLOW"
    private const val ACTIVITY = "app.omniroute.santiago.MainActivity"

    fun channels(context: Context) {
        val nm = context.getSystemService(NotificationManager::class.java) ?: return
        val tr = Follow.translate
        nm.createNotificationChannel(
            NotificationChannel(CHANNEL_LIVE, tr("Trip you follow"), NotificationManager.IMPORTANCE_LOW).apply {
                description = tr("Where you are on the trip, and what comes next")
                setShowBadge(false)
                lockscreenVisibility = Notification.VISIBILITY_PUBLIC
                enableVibration(false)
                setSound(null, null)
            },
        )
        // "Trip on the lock screen" off: the notification Android requires of a foreground service, as quiet as it can
        // be
        nm.createNotificationChannel(
            NotificationChannel(CHANNEL_QUIET, tr("Trip in the background"), NotificationManager.IMPORTANCE_MIN).apply {
                description = tr("Keeps your position for the stop alert while the screen is off")
                setShowBadge(false)
                lockscreenVisibility = Notification.VISIBILITY_SECRET
                enableVibration(false)
                setSound(null, null)
            },
        )
        nm.createNotificationChannel(
            NotificationChannel(CHANNEL_ALERT, tr("Trip alerts"), NotificationManager.IMPORTANCE_HIGH).apply {
                description = tr("Get off, changes, a ride missed, off the route")
                lockscreenVisibility = Notification.VISIBILITY_PUBLIC
                enableVibration(true)
                vibrationPattern = Buzz.GET_OFF.pattern
            },
        )
    }

    private fun openApp(context: Context): PendingIntent {
        val intent =
            Intent(ACTION_FOLLOW)
                .setClassName(context.packageName, ACTIVITY)
                .addFlags(
                    Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP,
                )
        return PendingIntent.getActivity(
            context,
            ONGOING_ID,
            intent,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
    }

    private fun stopIntent(context: Context) = FollowAlarm.stopIntent(context, Follow.currentKey.orEmpty())

    /**
     * The foreground service's notification with "Trip on the lock screen" off. Android requires one while the service
     * runs and does not let an app hide it, so it says as little as it can: lowest importance, secret on the lock
     * screen, one fixed line, Stop. Nothing of the trip is in it and it is never updated.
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
            .addAction(
                Notification.Action.Builder(
                        null as android.graphics.drawable.Icon?,
                        tr("Stop guidance"),
                        stopIntent(context),
                    )
                    .build(),
            )
            .build()
    }

    fun ongoing(
        context: Context,
        s: FollowState?,
        now: Long = EngineClock.nowMs(),
        standalone: Boolean = false,
    ): Notification {
        if (!Follow.prefs.tripNotice) return quiet(context)
        val tr = Follow.translate
        val b =
            Notification.Builder(context, CHANNEL_LIVE)
                .setSmallIcon(R.drawable.ic_stat_trip)
                .setColor(0xFF344D77.toInt())
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setCategory(Notification.CATEGORY_NAVIGATION)
                .setVisibility(Notification.VISIBILITY_PUBLIC)
                .setContentIntent(openApp(context))
                .addAction(
                    Notification.Action.Builder(
                            null as android.graphics.drawable.Icon?,
                            tr("Stop guidance"),
                            stopIntent(context),
                        )
                        .build(),
                )
        if (s == null) return b.setContentTitle(tr("Following your trip")).build()
        val body = FollowText.body(s, now, tr, standalone, AppLocalization.language)
        if (standalone) b.setTimeoutAfter(FollowText.standaloneLifetime(s, now) ?: 1L)
        b.setContentTitle(FollowText.title(s, tr))
            .setContentText(body)
            .setStyle(Notification.BigTextStyle().bigText(body))
        // a countdown the system runs itself: no update a minute
        val until = FollowText.target(s, now)?.takeIf { it > now }
        if (until != null)
            b.setWhen(EngineClock.onPhone(until))
                .setShowWhen(true)
                .setUsesChronometer(true)
                .setChronometerCountDown(true)
        else b.setShowWhen(false)
        if (!s.arrived) b.setProgress(1000, (s.tripProgress * 1000).toInt(), false)
        if (!s.upcoming && !s.arrived) {
            if (!standalone && Build.VERSION.SDK_INT >= 31)
                b.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
            if (Build.VERSION.SDK_INT >= 36)
                FollowText.chip(s, now, tr)?.let {
                    // With no process driving updates, a fixed minute label would go stale. Android can
                    // still advance the chronometer it displays for this notification.
                    return promoted(context, b, if (standalone) null else it)
                }
        }
        return b.build()
    }

    /** A disabled Live Update or a device without support still gets the standard navigation notification. */
    @android.annotation.TargetApi(36)
    private fun promoted(context: Context, b: Notification.Builder, chip: String?): Notification {
        val manager = context.getSystemService(NotificationManager::class.java)
        if (manager?.canPostPromotedNotifications() != true) return b.build()
        if (chip != null) b.setShortCriticalText(chip)
        if (Build.VERSION.SDK_INT_FULL >= Build.VERSION_CODES_FULL.BAKLAVA_1) {
            return b.setRequestPromotedOngoing(true).build()
        }
        // API 36.0 predated the builder method. Its original framework also required colorization,
        // while later releases disallow it. Ask this device which version of the rule it implements.
        b.extras.putBoolean("android.requestPromotedOngoing", true)
        val plain = b.build()
        if (plain.hasPromotableCharacteristics()) return plain
        return b.setColorized(true).build().takeIf { it.hasPromotableCharacteristics() } ?: plain
    }

    fun update(context: Context, s: FollowState?) {
        if (!allowed(context)) return
        post(context, ONGOING_ID, ongoing(context, s))
    }

    fun timetable(context: Context, s: FollowState, now: Long): Boolean {
        if (!allowed(context)) return false
        channels(context)
        return post(context, TIMETABLE_ID, ongoing(context, s, now, standalone = true))
    }

    fun cancelTimetable(context: Context) {
        context.getSystemService(NotificationManager::class.java)?.cancel(TIMETABLE_ID)
    }

    fun alert(context: Context, title: String, text: String, getOffForMs: Long? = null): Boolean {
        if (!allowed(context) || (getOffForMs != null && getOffForMs <= 0)) return false
        channels(context) // (no service to have made them: the trip is followed by the app alone)
        val n =
            Notification.Builder(context, CHANNEL_ALERT)
                .setSmallIcon(R.drawable.ic_stat_bell)
                .setContentTitle(title)
                .setContentText(text)
                .setAutoCancel(true)
                .setCategory(Notification.CATEGORY_NAVIGATION)
                .setVisibility(Notification.VISIBILITY_PUBLIC)
                .setContentIntent(openApp(context))
                .setTimeoutAfter(getOffForMs ?: 5 * 60_000L)
                .build()
        return post(context, if (getOffForMs == null) ALERT_ID else GET_OFF_ID, n)
    }

    private fun post(context: Context, id: Int, notification: Notification): Boolean {
        val manager = context.getSystemService(NotificationManager::class.java) ?: return false
        return try {
            if (!manager.areNotificationsEnabled()) return false
            manager.notify(id, notification)
            true
        } catch (_: SecurityException) {
            // Permission may have changed between checking it and posting.
            false
        }
    }

    fun cancelGetOff(context: Context) {
        context.getSystemService(NotificationManager::class.java)?.cancel(GET_OFF_ID)
    }

    fun changes(context: Context, news: RideNews?, now: Long, silent: Boolean) {
        if (news == null || news.untilMs <= now) {
            context.getSystemService(NotificationManager::class.java)?.cancel(CHANGE_ID)
            return
        }
        if (!allowed(context)) return
        channels(context)
        val n =
            Notification.Builder(context, CHANNEL_ALERT)
                .setSmallIcon(R.drawable.ic_stat_bell)
                .setContentTitle(news.title)
                .setContentText(news.text)
                .setStyle(Notification.BigTextStyle().bigText(news.text))
                .setCategory(Notification.CATEGORY_NAVIGATION)
                .setVisibility(Notification.VISIBILITY_PUBLIC)
                .setOnlyAlertOnce(silent)
                .setAutoCancel(true)
                .setContentIntent(openApp(context))
                .setTimeoutAfter(news.untilMs - now)
                .build()
        post(context, CHANGE_ID, n)
    }

    fun cancelTripAlerts(context: Context) {
        val nm = context.getSystemService(NotificationManager::class.java) ?: return
        nm.cancel(ALERT_ID)
        nm.cancel(CHANGE_ID)
        nm.cancel(TIMETABLE_ID)
    }

    fun cancelAlerts(context: Context) {
        cancelTripAlerts(context)
        cancelGetOff(context)
    }

    fun cancelAll(context: Context) {
        context.getSystemService(NotificationManager::class.java)?.cancel(ONGOING_ID)
        cancelAlerts(context)
    }

    private fun allowed(context: Context) =
        Build.VERSION.SDK_INT < 33 ||
            context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED
}
