package app.omniroute.santiago;

import android.Manifest;
import android.app.PendingIntent;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.os.Build;

import androidx.core.app.NotificationCompat;
import androidx.core.app.NotificationManagerCompat;
import androidx.core.content.ContextCompat;

/**
 * A reminder's alarm has come (RemindPlugin): its notification, which opens the app as it was. Or
 * the trip's notification's "Stop following": it goes, and so does following the trip in the app
 * (or, the app not running, when it is started again: WebActivity).
 */
public class RemindReceiver extends BroadcastReceiver {
    @Override
    public void onReceive(Context ctx, Intent intent) {
        if (RemindPlugin.ACTION_STOP.equals(intent.getAction())) {
            NotificationManagerCompat.from(ctx).cancel(RemindPlugin.ONGOING_ID);
            RemindPlugin.cancelAllStops(ctx);
            // Always persist STOPPED before notifying the live WebView: if Android freezes/kills
            // the background
            // process before popstate/resume saves, WebActivity.startLink() still resumes without
            // following.
            // RemindPlugin.clearOngoing() removes STOPPED once JS finishes stopping cleanly.
            ctx.getSharedPreferences(RemindPlugin.PREFS, Context.MODE_PRIVATE)
                    .edit()
                    .putBoolean(RemindPlugin.STOPPED, true)
                    .apply();
            RemindPlugin.stopFollowing();
            return;
        }
        int id = intent.getIntExtra("id", 0);
        RemindPlugin.forgetStop(ctx, id);
        showNotification(ctx, id, intent.getStringExtra("title"), intent.getStringExtra("body"));
    }

    static void showNotification(Context ctx, int id, String title, String body) {
        if (Build.VERSION.SDK_INT >= 33
                && ContextCompat.checkSelfPermission(ctx, Manifest.permission.POST_NOTIFICATIONS)
                        != PackageManager.PERMISSION_GRANTED) return;
        RemindPlugin.ensureChannel(ctx);
        PendingIntent tap = RemindPlugin.openApp(ctx); // (back to the app as it was)
        NotificationCompat.Builder n =
                new NotificationCompat.Builder(ctx, RemindPlugin.CHANNEL)
                        .setSmallIcon(R.drawable.ic_stat_bell)
                        .setContentTitle(title)
                        .setContentText(body)
                        .setStyle(new NotificationCompat.BigTextStyle().bigText(body))
                        .setPriority(NotificationCompat.PRIORITY_HIGH)
                        .setCategory(NotificationCompat.CATEGORY_REMINDER)
                        .setVibrate(new long[] {0, 180, 120, 180})
                        .setDefaults(
                                NotificationCompat
                                        .DEFAULT_SOUND) // (Android 7 and before: no channel gives
                        // it a sound)
                        .setColor(0xFF344D77)
                        .setAutoCancel(true)
                        .setContentIntent(tap);
        NotificationManagerCompat.from(ctx).notify(id, n.build());
    }
}
