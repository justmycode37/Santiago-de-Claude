package app.omniroute.santiago;

import android.app.Activity;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.graphics.Color;
import android.net.Uri;
import android.os.Build;
import android.view.Window;
import android.view.WindowManager;

import androidx.core.content.pm.ShortcutInfoCompat;
import androidx.core.content.pm.ShortcutManagerCompat;
import androidx.core.graphics.drawable.IconCompat;
import androidx.core.view.WindowCompat;
import androidx.core.view.WindowInsetsControllerCompat;

import com.getcapacitor.JSArray;
import com.getcapacitor.JSObject;
import com.getcapacitor.Plugin;
import com.getcapacitor.PluginCall;
import com.getcapacitor.PluginMethod;
import com.getcapacitor.annotation.CapacitorPlugin;

/**
 * What Chrome gives the web app and Android's WebView does not (web-extra/android-bridge.js fills
 * the gaps with it): - share(): navigator.share, as Android's share sheet - keepAwake():
 * navigator.wakeLock ('screen'), as FLAG_KEEP_SCREEN_ON while a journey is followed - bars(): the
 * status and navigation bars (and the window behind the page, the cutout's band in landscape) in
 * the page's theme-color, with dark or light icons to match and what only the app has: -
 * shortcuts(): the last places or trips you went to, on the app's icon (a long press) beside Home,
 * Work and Departures (res/xml/shortcuts.xml), from the page's search history
 * (src/app/recent-shortcuts.ts) - openSettings(): Android's page for this app, where its
 * permissions are (a toast's "Settings" when location or notifications are off for it:
 * apps/web/src/toast.ts) - pinBoard(), boardSeen(): the departures widget (BoardWidget.java) of a
 * stop's card (src/app/board-widget.ts)
 */
@CapacitorPlugin(name = "AppBridge")
public class AppBridgePlugin extends Plugin {

    @PluginMethod
    public void share(PluginCall call) {
        String title = call.getString("title", "");
        String text = call.getString("text", "");
        String url = call.getString("url", "");
        StringBuilder body = new StringBuilder();
        if (text != null && !text.isEmpty()) body.append(text);
        if (url != null && !url.isEmpty()) {
            if (body.length() > 0) body.append('\n');
            body.append(url);
        }
        Intent send = new Intent(Intent.ACTION_SEND);
        send.setType("text/plain");
        send.putExtra(Intent.EXTRA_TEXT, body.toString());
        if (title != null && !title.isEmpty()) send.putExtra(Intent.EXTRA_SUBJECT, title);
        Activity activity = getActivity();
        if (activity == null) {
            call.reject("The app is not on screen");
            return;
        }
        activity.runOnUiThread(() -> {
            try {
                Intent chooser =
                        Intent.createChooser(send, title == null || title.isEmpty() ? null : title);
                // not this app itself (it takes shared text: a place, a journey's link)
                if (Build.VERSION.SDK_INT >= 24) {
                    chooser.putExtra(
                            Intent.EXTRA_EXCLUDE_COMPONENTS,
                            new ComponentName[] {new ComponentName(activity, WebActivity.class)});
                }
                activity.startActivity(chooser);
                call.resolve();
            } catch (Exception e) {
                call.reject("Sharing is not available", "NotAllowedError");
            }
        });
    }

    /**
     * The stop the page names for the departures widget, as its JSON, or null (and the call
     * rejected).
     */
    private static String widgetStop(PluginCall call) {
        // (the stop alone: not the rows that come with it, pinBoard())
        JSObject d = call.getData(), o = new JSObject();
        for (String k : new String[] {"id", "station", "name", "mode", "engine"})
            o.put(k, d.optString(k, ""));
        String stop = o.toString();
        if (BoardWidget.checkedStop(stop) == null) {
            call.reject("Not a stop for the widget");
            return null;
        }
        return stop;
    }

    /**
     * A widget of this stop on the home screen: Android asks where (the launcher's own dialog);
     * pinned: false where the launcher cannot be asked (the page then says how to add it from the
     * launcher's list).
     */
    @PluginMethod
    public void pinBoard(PluginCall call) {
        String stop = widgetStop(call);
        if (stop == null) return;
        Context ctx = getContext();
        BoardWidget.remember(ctx, stop); // (and what a widget added meanwhile from the list shows)
        android.appwidget.AppWidgetManager mgr =
                android.appwidget.AppWidgetManager.getInstance(ctx);
        JSObject r = new JSObject();
        if (Build.VERSION.SDK_INT < 26 || !mgr.isRequestPinAppWidgetSupported()) {
            r.put("pinned", false);
            call.resolve(r);
            return;
        }
        // The rows the stop's card shows (the widget's own JSON of them): the launcher's dialog
        // shows the widget with
        // them (not the made-up Bern of the widgets' list), and the new widget has them at once
        // while it asks.
        org.json.JSONArray rowsJson = call.getData().optJSONArray("rows");
        String rows = rowsJson == null ? null : rowsJson.toString();
        android.os.Bundle extras = null;
        try {
            java.util.List<BoardWidget.Dep> deps =
                    BoardWidget.upcoming(BoardWidget.Dep.listOf(rows));
            android.widget.RemoteViews preview =
                    BoardWidget.views(
                            ctx,
                            0,
                            new org.json.JSONObject(stop),
                            deps,
                            deps.isEmpty() ? ctx.getString(R.string.widget_loading) : null,
                            deps.isEmpty()
                                    ? null
                                    : "At " + BoardWidget.hm(System.currentTimeMillis()));
            extras = new android.os.Bundle();
            extras.putParcelable(
                    android.appwidget.AppWidgetManager.EXTRA_APPWIDGET_PREVIEW, preview);
        } catch (Exception ignored) {
        } // (the layout's own preview then)
        // (mutable: Android adds the new widget's id to it)
        Intent placed =
                new Intent(ctx, BoardWidget.class)
                        .setAction(BoardWidget.ACTION_PINNED)
                        .putExtra("stop", stop);
        if (rows != null) placed.putExtra("rows", rows);
        android.app.PendingIntent pi =
                android.app.PendingIntent.getBroadcast(
                        ctx,
                        7301,
                        placed,
                        android.app.PendingIntent.FLAG_UPDATE_CURRENT
                                | (Build.VERSION.SDK_INT >= 31
                                        ? android.app.PendingIntent.FLAG_MUTABLE
                                        : 0));
        r.put(
                "pinned",
                mgr.requestPinAppWidget(new ComponentName(ctx, BoardWidget.class), extras, pi));
        call.resolve(r);
    }

    /** A whole stop's card was opened: the stop a widget added from the launcher's list shows. */
    @PluginMethod
    public void boardSeen(PluginCall call) {
        String stop = widgetStop(call);
        if (stop == null) return;
        BoardWidget.remember(getContext(), stop);
        BoardWidget.seen(
                getContext()); // (a widget added from the list before any card was opened: this
        // stop now)
        call.resolve();
    }

    @PluginMethod
    public void openSettings(PluginCall call) {
        Activity activity = getActivity();
        if (activity == null) {
            call.reject("The app is not on screen");
            return;
        }
        Intent i =
                new Intent(
                        android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                        Uri.fromParts("package", activity.getPackageName(), null));
        activity.runOnUiThread(() -> {
            try {
                activity.startActivity(i);
                call.resolve();
            } catch (Exception e) {
                call.reject("Android's settings could not be opened");
            }
        });
    }

    @PluginMethod
    public void vibrate(PluginCall call) {
        JSArray arr = call.getArray("pattern");
        if (arr == null || arr.length() == 0) {
            call.resolve();
            return;
        }
        int n = Math.min(arr.length(), 8);
        // VibrationEffect.createWaveform expects leading delay 0 then [on, off, on, ...]
        long[] timings = new long[n + 1];
        timings[0] = 0L;
        for (int i = 0; i < n; i++) {
            long ms = arr.optLong(i, 0L);
            timings[i + 1] = Math.max(0L, Math.min(ms, 2000L));
        }
        try {
            Context ctx = getContext();
            android.os.Vibrator vib = null;
            if (Build.VERSION.SDK_INT >= 31) {
                android.os.VibratorManager vm =
                        (android.os.VibratorManager)
                                ctx.getSystemService(Context.VIBRATOR_MANAGER_SERVICE);
                if (vm != null) vib = vm.getDefaultVibrator();
            } else {
                vib = (android.os.Vibrator) ctx.getSystemService(Context.VIBRATOR_SERVICE);
            }
            if (vib != null && vib.hasVibrator()) {
                if (Build.VERSION.SDK_INT >= 26) {
                    vib.vibrate(android.os.VibrationEffect.createWaveform(timings, -1));
                } else {
                    vib.vibrate(timings, -1);
                }
            }
        } catch (Exception ignored) {
        }
        call.resolve();
    }

    @PluginMethod
    public void keepAwake(PluginCall call) {
        boolean on = Boolean.TRUE.equals(call.getBoolean("on", false));
        Activity activity = getActivity();
        if (activity == null) {
            call.reject("The app is not on screen");
            return;
        }
        activity.runOnUiThread(() -> {
            Window w = activity.getWindow();
            if (on) w.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
            else w.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
            call.resolve();
        });
    }

    @PluginMethod
    public void bars(PluginCall call) {
        String color = call.getString("color", "");
        int c;
        try {
            c = Color.parseColor(color);
        } catch (Exception e) {
            call.reject("Not a colour: " + color);
            return;
        }
        // light icons on a dark bar, dark icons on a light one
        double lum =
                (0.2126 * Color.red(c) + 0.7152 * Color.green(c) + 0.0722 * Color.blue(c)) / 255.0;
        boolean lightBar = lum > 0.6;
        Activity activity = getActivity();
        if (activity == null) {
            call.reject("The app is not on screen");
            return;
        }
        activity.runOnUiThread(() -> {
            Window w = activity.getWindow();
            // Older releases use bar colors. On edge-to-edge displays the page provides the
            // background.
            w.clearFlags(
                    WindowManager.LayoutParams.FLAG_TRANSLUCENT_STATUS
                            | WindowManager.LayoutParams.FLAG_TRANSLUCENT_NAVIGATION);
            w.addFlags(WindowManager.LayoutParams.FLAG_DRAWS_SYSTEM_BAR_BACKGROUNDS);
            w.setStatusBarColor(c);
            w.setNavigationBarColor(c);
            // the window's own background too: in landscape the camera's cutout is a band beside
            // the page, which kept
            // the colour of the theme the app started in (white beside a dark map, after a switch
            // to dark mode)
            w.setBackgroundDrawable(new android.graphics.drawable.ColorDrawable(c));
            WindowInsetsControllerCompat ic = WindowCompat.getInsetsController(w, w.getDecorView());
            ic.setAppearanceLightStatusBars(lightBar);
            ic.setAppearanceLightNavigationBars(lightBar);
            JSObject ret = new JSObject();
            ret.put("light", lightBar);
            call.resolve(ret);
        });
    }

    /**
     * The shortcuts of res/xml/shortcuts.xml (Home, Work, Departures): the recent trips get the
     * launcher's other room.
     */
    private static final int STATIC = 3;

    /**
     * The app's address on the web: a shortcut's link goes there, and WebActivity.appLink() opens
     * it in the app.
     */
    private static final String WEB = "https://justmycode37.github.io/Santiago-de-Claude/";

    /**
     * The dynamic shortcuts: { items: [{ id, label, link }] }, the most recent first, each link
     * '#go=recent&id=…' (the page plans that trip again). They replace the ones there were; an
     * empty list takes them all away. As many as the launcher shows beside Home, Work and
     * Departures.
     */
    @PluginMethod
    public void shortcuts(PluginCall call) {
        Context ctx = getContext();
        JSArray items = call.getArray("items", new JSArray());
        java.util.List<ShortcutInfoCompat> list = new java.util.ArrayList<>();
        int room = Math.max(0, ShortcutManagerCompat.getMaxShortcutCountPerActivity(ctx) - STATIC);
        try {
            for (int i = 0; i < items.length() && list.size() < room; i++) {
                org.json.JSONObject o = items.getJSONObject(i);
                String id = o.optString("id"),
                        label = o.optString("label").trim(),
                        link = o.optString("link");
                if (id.isEmpty() || label.isEmpty() || !link.startsWith("#go=recent&"))
                    continue; // (only what the page opens this way)
                Intent open =
                        new Intent(
                                Intent.ACTION_VIEW, Uri.parse(WEB + link), ctx, WebActivity.class);
                list.add(
                        new ShortcutInfoCompat.Builder(ctx, "recent-" + id)
                                .setShortLabel(clip(label, 25))
                                .setLongLabel(clip(label, 60))
                                .setIcon(
                                        IconCompat.createWithResource(
                                                ctx, R.drawable.ic_shortcut_recent))
                                .setIntent(open)
                                .setRank(i)
                                .build());
            }
            // (false: Android refused, as it does to an app that sets them too often in the
            // background. The page gives
            // them again later: src/app/recent-shortcuts.ts)
            if (!ShortcutManagerCompat.setDynamicShortcuts(ctx, list)) {
                call.reject("Shortcuts refused by Android (too many changes)");
                return;
            }
            call.resolve();
        } catch (Exception e) {
            call.reject("Shortcuts not set", e);
        }
    }

    private static String clip(String s, int max) {
        return s.length() <= max ? s : s.substring(0, max - 1).trim() + "…";
    }
}
