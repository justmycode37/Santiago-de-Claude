package app.omniroute.santiago;

import android.Manifest;
import android.app.AlarmManager;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.Context;
import android.content.Intent;
import android.os.Build;

import androidx.core.app.NotificationCompat;
import androidx.core.app.NotificationManagerCompat;

import com.getcapacitor.JSObject;
import com.getcapacitor.PermissionState;
import com.getcapacitor.Plugin;
import com.getcapacitor.PluginCall;
import com.getcapacitor.PluginMethod;
import com.getcapacitor.annotation.CapacitorPlugin;
import com.getcapacitor.annotation.Permission;
import com.getcapacitor.annotation.PermissionCallback;

/**
 * Reminders that come with the screen off or the app out of sight
 * (apps/web/src/app/trip-reminders.ts): an alarm at a time, then a notification (RemindReceiver). A
 * page cannot wake itself at a set time. - schedule({ id, at, title, body, ask? }): at `at` (ms
 * since 1970), the notification `id` (one of an id at a time: a new one moves it). Asks for the
 * notifications permission first (Android 13 and later), unless `ask` is false (booked as the app
 * goes out of sight, when a dialog cannot be answered): then it is refused without asking. Refused
 * ("NotAllowedError") too when the app's notifications are turned off in Android's settings. -
 * cancel({ id }): the alarm, and the notification if it is showing. - ongoing({ title, body, until
 * }): while you follow a trip, a quiet notification that stays (the lock screen shows the next
 * step), changed in place; clearOngoing() takes it away. Without the permission to notify it does
 * nothing, and does not ask (the bell asks). It goes by itself at `until` (ms since 1970), should
 * the app be closed first. Its "Stop following" (RemindReceiver) gives the page the event
 * `stopFollowing`, without opening the app; with the app ended by Android meanwhile, the page
 * started again opens the journey without following it. Exact: USE_EXACT_ALARM (Android 13 and
 * later) and SCHEDULE_EXACT_ALARM (12) are granted to this app as it is installed. Without them the
 * alarm may come some minutes late (Android's Doze).
 */
@CapacitorPlugin(
        name = "Remind",
        permissions = {
            @Permission(
                    alias = "notifications",
                    strings = {Manifest.permission.POST_NOTIFICATIONS})
        })
public class RemindPlugin extends Plugin {
    static final String CHANNEL = "trips";
    static final String CHANNEL_LIVE = "trip-live";

    /**
     * The ongoing notification's id (the reminders' are 1 and 100 on:
     * apps/web/src/app/trip-reminders.ts).
     */
    static final int ONGOING_ID = 900;

    /** The ongoing notification's "Stop following" (RemindReceiver). */
    static final String ACTION_STOP = "app.omniroute.santiago.STOP_FOLLOWING";

    /**
     * Kept when "Stop following" is pressed while the app is not running (WebActivity reads it as
     * it starts again), and active stop alarm ids (100..899) so RemindReceiver can cancel them
     * natively even after a background kill.
     */
    static final String PREFS = "remind", STOPPED = "stopped", STOP_IDS = "stopIds";

    static synchronized void rememberStop(Context ctx, int id) {
        if (id < 100 || id >= ONGOING_ID) return;
        android.content.SharedPreferences p = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE);
        java.util.Set<String> set =
                new java.util.HashSet<>(p.getStringSet(STOP_IDS, java.util.Collections.emptySet()));
        set.add(String.valueOf(id));
        p.edit().putStringSet(STOP_IDS, set).apply();
    }

    static synchronized void forgetStop(Context ctx, int id) {
        if (id < 100 || id >= ONGOING_ID) return;
        android.content.SharedPreferences p = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE);
        java.util.Set<String> cur = p.getStringSet(STOP_IDS, null);
        if (cur == null || !cur.contains(String.valueOf(id))) return;
        java.util.Set<String> set = new java.util.HashSet<>(cur);
        set.remove(String.valueOf(id));
        p.edit().putStringSet(STOP_IDS, set).apply();
    }

    static synchronized void cancelAllStops(Context ctx) {
        android.content.SharedPreferences p = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE);
        java.util.Set<String> cur = p.getStringSet(STOP_IDS, null);
        if (cur == null || cur.isEmpty()) return;
        AlarmManager am = (AlarmManager) ctx.getSystemService(Context.ALARM_SERVICE);
        NotificationManagerCompat nm = NotificationManagerCompat.from(ctx);
        for (String s : cur) {
            try {
                int id = Integer.parseInt(s);
                PendingIntent pi =
                        PendingIntent.getBroadcast(
                                ctx,
                                id,
                                alarmIntent(ctx, id),
                                PendingIntent.FLAG_NO_CREATE | IMMUTABLE);
                if (pi != null) {
                    am.cancel(pi);
                    pi.cancel();
                }
                nm.cancel(id);
            } catch (Exception ignored) {
            }
        }
        p.edit().remove(STOP_IDS).apply();
    }

    /** The plugin of the running app, if any: "Stop following" goes to its page. */
    private static volatile RemindPlugin live;

    /**
     * The page's renderer has ended and the screen is not made again yet (WebActivity): what is
     * sent to the page is lost, so "Stop following" is kept as when the app does not run.
     */
    private static volatile boolean pageDead;

    @Override
    public void load() {
        live = this;
        pageDead = false;
    }

    /**
     * A screen's page has ended (WebActivity): only that of the running plugin counts (an old
     * screen still going, whose page ends after the new one has started, does not).
     */
    static void pageGone(com.getcapacitor.Bridge bridge) {
        RemindPlugin p = live;
        if (p != null && p.getBridge() == bridge) pageDead = true;
    }

    @Override
    protected void handleOnDestroy() {
        if (live == this) live = null;
    }

    /** "Stop following" pressed: to the page, if the app is running (false: it is not). */
    static boolean stopFollowing() {
        RemindPlugin p = live;
        if (p == null || pageDead || p.getBridge() == null) return false;
        // (kept until the page listens, when it is still starting:
        // apps/web/src/app/trip-reminders.ts start(). On the plugins'
        // thread, where the page's listeners are added: Capacitor's lists of them are not shared
        // safely between threads.)
        p.execute(() -> {
            if (live == p && !pageDead) p.notifyListeners("stopFollowing", new JSObject(), true);
        });
        return true;
    }

    static void ensureChannel(Context ctx) {
        if (Build.VERSION.SDK_INT < 26) return;
        NotificationManager nm = ctx.getSystemService(NotificationManager.class);
        if (nm.getNotificationChannel(CHANNEL) != null) return;
        NotificationChannel ch =
                new NotificationChannel(
                        CHANNEL, "Trip reminders", NotificationManager.IMPORTANCE_HIGH);
        ch.setDescription("When to leave, and your stop coming up");
        ch.enableVibration(true);
        ch.setVibrationPattern(new long[] {0, 180, 120, 180});
        nm.createNotificationChannel(ch);
    }

    static void ensureLiveChannel(Context ctx) {
        if (Build.VERSION.SDK_INT < 26) return;
        NotificationManager nm = ctx.getSystemService(NotificationManager.class);
        if (nm.getNotificationChannel(CHANNEL_LIVE) != null) return;
        NotificationChannel ch =
                new NotificationChannel(
                        CHANNEL_LIVE, "Trip under way", NotificationManager.IMPORTANCE_LOW);
        ch.setDescription("The next step of the trip you follow, on the lock screen");
        ch.setShowBadge(false);
        nm.createNotificationChannel(ch);
    }

    /**
     * Tapping a notification: back to the app as it was. If it no longer runs (swiped away from
     * Recents, or ended by Android), it opens what was open, the journey the notification is about
     * (RESUME, WebActivity.startLink).
     */
    static PendingIntent openApp(Context ctx) {
        Intent open = new Intent(ctx, WebActivity.class).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP);
        open.setAction(Intent.ACTION_MAIN)
                .addCategory(Intent.CATEGORY_LAUNCHER)
                .putExtra(RESUME, true);
        return PendingIntent.getActivity(
                ctx, 0, open, PendingIntent.FLAG_UPDATE_CURRENT | IMMUTABLE);
    }

    /** FLAG_IMMUTABLE where Android has it (6 and later). */
    /** An extra of the notifications' tap: open what was open ('?resume=1'). */
    static final String RESUME = "resume";

    static final int IMMUTABLE = Build.VERSION.SDK_INT >= 23 ? PendingIntent.FLAG_IMMUTABLE : 0;

    /**
     * Android 12 and before have no permission to notify (POST_NOTIFICATIONS is 13's): what
     * Capacitor would ask for is answered at once, by whether the app's notifications are on.
     */
    @Override
    @PluginMethod
    public void requestPermissions(PluginCall call) {
        if (Build.VERSION.SDK_INT >= 33) {
            super.requestPermissions(call);
            return;
        }
        checkPermissions(call);
    }

    @Override
    @PluginMethod
    public void checkPermissions(PluginCall call) {
        if (Build.VERSION.SDK_INT >= 33) {
            super.checkPermissions(call);
            return;
        }
        JSObject r = new JSObject();
        r.put(
                "notifications",
                NotificationManagerCompat.from(getContext()).areNotificationsEnabled()
                        ? "granted"
                        : "denied");
        call.resolve(r);
    }

    @PluginMethod
    public void ongoing(PluginCall call) {
        Context ctx = getContext();
        ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().remove(STOPPED).apply();
        if (Build.VERSION.SDK_INT >= 33
                && getPermissionState("notifications") != PermissionState.GRANTED) {
            call.resolve();
            return;
        }
        ensureLiveChannel(ctx);
        String body = call.getString("body", "");
        NotificationCompat.Builder n =
                new NotificationCompat.Builder(ctx, CHANNEL_LIVE)
                        .setSmallIcon(R.drawable.ic_stat_trip)
                        .setContentTitle(call.getString("title", ""))
                        .setContentText(body)
                        .setStyle(new NotificationCompat.BigTextStyle().bigText(body))
                        .setOngoing(true)
                        .setOnlyAlertOnce(true)
                        .setSilent(true)
                        .setShowWhen(false)
                        .setPriority(NotificationCompat.PRIORITY_LOW)
                        .setCategory(NotificationCompat.CATEGORY_NAVIGATION)
                        .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
                        .setColor(0xFF344D77)
                        .setContentIntent(openApp(ctx));
        Intent stop = new Intent(ctx, RemindReceiver.class).setAction(ACTION_STOP);
        n.addAction(
                0,
                "Stop following",
                PendingIntent.getBroadcast(
                        ctx, ONGOING_ID, stop, PendingIntent.FLAG_UPDATE_CURRENT | IMMUTABLE));
        // gone by itself some time after the trip ends: the app may be closed before it takes it
        // away
        Long until = time(call, "until");
        if (until != null && until > 0)
            n.setTimeoutAfter(Math.max(60_000L, until - System.currentTimeMillis()));
        Notification built = n.build();
        if (Build.VERSION.SDK_INT >= 36) built = promoted(ctx, built, call.getString("chip", null));
        try {
            NotificationManagerCompat.from(ctx).notify(ONGOING_ID, built);
        } catch (SecurityException revoked) {
            // Permission may be revoked while building the live update. The
            // trip still runs in the foreground with notifications turned off.
        }
        call.resolve();
    }

    /**
     * Android 16's Live Updates: the trip as a chip in the status bar ("4 min", the page's `chip`),
     * and at the top of the shade and the lock screen. The API is newer than the one this app is
     * built against (34): it is reached by its names. Android shows the plain notification where
     * Live Updates are off for the app, or if this fails.
     */
    static Notification promoted(Context ctx, Notification n, String chip) {
        boolean hasChip = chip != null && !chip.isEmpty();
        try {
            Notification.Builder b = Notification.Builder.recoverBuilder(ctx, n);
            b.getClass().getMethod("setRequestPromotedOngoing", boolean.class).invoke(b, true);
            if (hasChip)
                b.getClass().getMethod("setShortCriticalText", String.class).invoke(b, chip);
            return b.build();
        } catch (NoSuchMethodException e) {
            // (Android 16 before its later releases has no such methods: the extras they set)
            n.extras.putBoolean("android.requestPromotedOngoing", true);
            if (hasChip) n.extras.putString("android.shortCriticalText", chip);
            return n;
        } catch (Exception e) {
            android.util.Log.w("Santiago", "no Live Update: " + e);
            return n;
        }
    }

    @PluginMethod
    public void clearOngoing(PluginCall call) {
        Context ctx = getContext();
        ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().remove(STOPPED).apply();
        NotificationManagerCompat.from(ctx).cancel(ONGOING_ID);
        call.resolve();
    }

    /**
     * A time in ms since 1970 as the page sends it (a whole number, or one with a fraction:
     * Capacitor's getLong takes only the first), or null.
     */
    static Long time(PluginCall call, String name) {
        Object v = call.getData().opt(name);
        return v instanceof Number ? Long.valueOf(Math.round(((Number) v).doubleValue())) : null;
    }

    static Intent alarmIntent(Context ctx, int id) {
        return new Intent(ctx, RemindReceiver.class).putExtra("id", id);
    }

    @PluginMethod
    public void schedule(PluginCall call) {
        if (Build.VERSION.SDK_INT >= 33
                && getPermissionState("notifications") != PermissionState.GRANTED) {
            if (call.getBoolean("ask", true))
                requestPermissionForAlias("notifications", call, "afterPermission");
            else call.reject("Notifications are not allowed", "NotAllowedError");
            return;
        }
        doSchedule(call);
    }

    @PermissionCallback
    private void afterPermission(PluginCall call) {
        if (getPermissionState("notifications") == PermissionState.GRANTED) doSchedule(call);
        else call.reject("Notifications are not allowed", "NotAllowedError");
    }

    private void doSchedule(PluginCall call) {
        Integer id = call.getInt("id");
        Long at = time(call, "at");
        if (id == null || at == null) {
            call.reject("id and at are needed");
            return;
        }
        Context ctx = getContext();
        // turned off in Android's settings (any version; the permission above is Android 13's)
        if (!NotificationManagerCompat.from(ctx).areNotificationsEnabled()) {
            call.reject("Notifications are turned off", "NotAllowedError");
            return;
        }
        ensureChannel(ctx);
        String title = call.getString("title", ""), body = call.getString("body", "");
        // Immediate alerts (e.g. "Ride cancelled" / "Platform changed"): cancel any pending alarm
        // for this id first,
        // then post directly instead of risking Doze/inexact AlarmManager delay.
        if (at <= System.currentTimeMillis() + 1000L) {
            forgetStop(ctx, id);
            AlarmManager am = (AlarmManager) ctx.getSystemService(Context.ALARM_SERVICE);
            PendingIntent old =
                    PendingIntent.getBroadcast(
                            ctx,
                            id,
                            alarmIntent(ctx, id),
                            PendingIntent.FLAG_NO_CREATE | IMMUTABLE);
            if (old != null) {
                am.cancel(old);
                old.cancel();
            }
            DepartureBridge.classicEdited(ctx, id, true);
            RemindReceiver.showNotification(ctx, id, title, body);
            JSObject r = new JSObject();
            r.put("exact", true);
            call.resolve(r);
            return;
        }
        rememberStop(ctx, id);
        AlarmManager am = (AlarmManager) ctx.getSystemService(Context.ALARM_SERVICE);
        Intent i = alarmIntent(ctx, id).putExtra("title", title).putExtra("body", body);
        PendingIntent pi =
                PendingIntent.getBroadcast(
                        ctx, id, i, PendingIntent.FLAG_UPDATE_CURRENT | IMMUTABLE);
        boolean exact = Build.VERSION.SDK_INT < 31 || am.canScheduleExactAlarms();
        if (Build.VERSION.SDK_INT < 23)
            am.setExact(AlarmManager.RTC_WAKEUP, at, pi); // (Android 5: no Doze yet)
        else if (exact) am.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, pi);
        else am.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, pi);
        DepartureBridge.classicEdited(ctx, id, true);
        JSObject r = new JSObject();
        r.put("exact", exact);
        call.resolve(r);
    }

    @PluginMethod
    public void cancel(PluginCall call) {
        Integer id = call.getInt("id");
        if (id == null) {
            call.reject("id is needed");
            return;
        }
        Context ctx = getContext();
        forgetStop(ctx, id);
        AlarmManager am = (AlarmManager) ctx.getSystemService(Context.ALARM_SERVICE);
        // (only one that is set: none is made to be cancelled)
        PendingIntent pi =
                PendingIntent.getBroadcast(
                        ctx, id, alarmIntent(ctx, id), PendingIntent.FLAG_NO_CREATE | IMMUTABLE);
        if (pi != null) {
            am.cancel(pi);
            pi.cancel();
        }
        NotificationManagerCompat.from(ctx).cancel(id);
        DepartureBridge.classicEdited(ctx, id, false);
        call.resolve();
    }
}
