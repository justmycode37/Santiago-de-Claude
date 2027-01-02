package app.omniroute.santiago;

import android.app.AlarmManager;
import android.app.PendingIntent;
import android.appwidget.AppWidgetManager;
import android.appwidget.AppWidgetProvider;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.net.Uri;
import android.view.View;
import android.widget.RemoteViews;

import app.omniroute.santiago.widget.WidgetSnapshots;
import app.omniroute.santiago.widget.WidgetSnapshots.Row;
import app.omniroute.santiago.widget.WidgetText;

import org.json.JSONObject;

import java.text.SimpleDateFormat;
import java.util.Date;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.TimeZone;

/**
 * The departures widget: a stop's next departures on the home screen (res/layout/widget_board.xml).
 *
 * <p>Only a public departures board can publish a snapshot. Broadcasts redraw the saved rows,
 * dropping departures that have passed and preserving the original timestamp. A tap opens the stop
 * in the app for an update. The receiver never opens an engine or starts a download.
 *
 * <p>Its own words (status line, notes, what a screen reader says) are in the app's language, de,
 * fr, it or en, read from the app's settings at every drawing (widget/WidgetText.kt: no engine, no
 * network, nothing is translated off the phone); stop names, lines, times and platforms stay as the
 * engine gave them. A change of the app language: languageChanged().
 */
public class BoardWidget extends AppWidgetProvider {
    static final String PREFS = "board-widget";
    static final String ACTION_REFRESH = "app.omniroute.santiago.BOARD_REFRESH";
    static final String ACTION_PINNED = "app.omniroute.santiago.BOARD_PINNED";
    private static final String WEB = "https://justmycode37.github.io/Santiago-de-Claude/";
    private static final int[] ROW = {
        R.id.w_row0,
        R.id.w_row1,
        R.id.w_row2,
        R.id.w_row3,
        R.id.w_row4,
        R.id.w_row5,
        R.id.w_row6,
        R.id.w_row7
    };
    private static final int[] TIME = {
        R.id.w_time0,
        R.id.w_time1,
        R.id.w_time2,
        R.id.w_time3,
        R.id.w_time4,
        R.id.w_time5,
        R.id.w_time6,
        R.id.w_time7
    };
    private static final int[] LINE = {
        R.id.w_line0,
        R.id.w_line1,
        R.id.w_line2,
        R.id.w_line3,
        R.id.w_line4,
        R.id.w_line5,
        R.id.w_line6,
        R.id.w_line7
    };
    private static final int[] DEST = {
        R.id.w_dest0,
        R.id.w_dest1,
        R.id.w_dest2,
        R.id.w_dest3,
        R.id.w_dest4,
        R.id.w_dest5,
        R.id.w_dest6,
        R.id.w_dest7
    };
    private static final int[] NOTE = {
        R.id.w_note0,
        R.id.w_note1,
        R.id.w_note2,
        R.id.w_note3,
        R.id.w_note4,
        R.id.w_note5,
        R.id.w_note6,
        R.id.w_note7
    };
    private static final int[] PLAT = {
        R.id.w_plat0,
        R.id.w_plat1,
        R.id.w_plat2,
        R.id.w_plat3,
        R.id.w_plat4,
        R.id.w_plat5,
        R.id.w_plat6,
        R.id.w_plat7
    };

    /**
     * The platform of a departure whose platform changed today, in the page's warning colour (its
     * own view, with its colour in the layout: a colour set from here would stay that of the mode
     * it was set in, light or dark).
     */
    private static final int[] PLATX = {
        R.id.w_platx0,
        R.id.w_platx1,
        R.id.w_platx2,
        R.id.w_platx3,
        R.id.w_platx4,
        R.id.w_platx5,
        R.id.w_platx6,
        R.id.w_platx7
    };

    private static final int IMMUTABLE = PendingIntent.FLAG_IMMUTABLE;

    static SharedPreferences prefs(Context ctx) {
        return ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE);
    }

    /** Keep one public board for a new widget placed from the launcher. */
    static void remember(Context ctx, String stop, String rows, long at) {
        SharedPreferences p = prefs(ctx);
        JSONObject before = checkedStop(p.getString("last", null));
        JSONObject next = checkedStop(stop);
        if (next == null) return;
        boolean same = before != null && before.optString("id").equals(next.optString("id"));
        SharedPreferences.Editor edit = p.edit().putString("last", stop);
        if (!same) edit.remove("last.data").remove("last.at");
        if (rows != null && (!same || at >= p.getLong("last.at", 0))) {
            edit.putString("last.data", rows).putLong("last.at", at);
        }
        edit.apply();
        refreshNow(ctx, allIds(ctx));
    }

    static JSONObject checkedStop(String json) {
        if (json == null) return null;
        try {
            JSONObject o = new JSONObject(json);
            if (o.optString("id").matches("\\d{7}")) return o;
        } catch (Exception ignored) {
        }
        return null;
    }

    private static final String[] KEYS = {"stop.", "data.", "at."};

    @Override
    public void onUpdate(Context ctx, AppWidgetManager mgr, int[] ids) {
        refreshNow(ctx, ids);
    }

    @Override
    public void onAppWidgetOptionsChanged(
            Context ctx, AppWidgetManager mgr, int id, android.os.Bundle options) {
        redraw(ctx, mgr, id, new WidgetSnapshots(prefs(ctx), System.currentTimeMillis()));
    }

    /** Redraw stored departures in the current app language without changing their timestamp. */
    private static void redraw(
            Context ctx, AppWidgetManager mgr, int id, WidgetSnapshots snapshots) {
        SharedPreferences p = prefs(ctx);
        WidgetText.Texts t = WidgetText.of(ctx);
        JSONObject stop = checkedStop(p.getString("stop." + id, null));
        if (stop == null) {
            mgr.updateAppWidget(id, views(ctx, id, null, null, t.noStop(), null));
            return;
        }
        List<Row> next = snapshots.rows(id);
        long at = p.getLong("at." + id, 0);
        mgr.updateAppWidget(
                id,
                views(
                        ctx,
                        id,
                        stop,
                        next,
                        next.isEmpty() ? t.openBoard() : null,
                        at > 0 ? t.at(hm(at)) : null));
    }

    public static void languageChanged(Context ctx) {
        Context app = ctx.getApplicationContext();
        AppWidgetManager mgr = AppWidgetManager.getInstance(app);
        WidgetSnapshots snapshots = new WidgetSnapshots(prefs(app), System.currentTimeMillis());
        for (int id : allIds(app)) {
            try {
                redraw(app, mgr, id, snapshots);
            } catch (Exception e) {
                android.util.Log.w("Santiago", "departures widget: " + e);
            }
        }
    }

    /**
     * How many rows the widget's height holds whole (its head at least 48 dp and padding 14 dp, a
     * row at least 26 dp; both taller with a larger font size: widget_board.xml), in landscape and
     * in portrait: a row cut in half is left out. Its height is the options' smallest in landscape,
     * largest in portrait (as launchers give them; one of them missing: the other); without them,
     * all 8. Both, not the one of the moment: an update made while another app is turned would
     * leave the home screen with the other's rows.
     */
    static int[] rowsFit(Context ctx, int id) {
        android.os.Bundle o = AppWidgetManager.getInstance(ctx).getAppWidgetOptions(id);
        int land = o == null ? 0 : o.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT);
        int port = o == null ? 0 : o.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT);
        if (land <= 0) land = port;
        if (port <= 0) port = land;
        return new int[] {rowsIn(ctx, land), rowsIn(ctx, port)};
    }

    /** The rows a widget h dp high holds whole (h 0: all 8). */
    static int rowsIn(Context ctx, int h) {
        if (h <= 0) return ROW.length;
        // (a line as tall as a TextView of that size makes it, with the font's padding, at the font
        // size set: Android
        // 14's larger sizes grow less than in proportion. At 130 % a row is still 26 dp; at 200 %,
        // 36 dp and the head 66.)
        android.util.DisplayMetrics dm = ctx.getResources().getDisplayMetrics();
        android.text.TextPaint tp = new android.text.TextPaint();
        tp.setTypeface(android.graphics.Typeface.DEFAULT_BOLD);
        java.util.function.IntFunction<Float> line =
                sp -> {
                    tp.setTextSize(
                            android.util.TypedValue.applyDimension(
                                    android.util.TypedValue.COMPLEX_UNIT_SP, sp, dm));
                    android.graphics.Paint.FontMetricsInt fm = tp.getFontMetricsInt();
                    return (fm.bottom - fm.top) / dm.density;
                };
        int row = Math.max(26, (int) Math.ceil(line.apply(14)));
        int head = Math.max(48, (int) Math.ceil(line.apply(15) + line.apply(11)));
        return Math.max(1, Math.min(ROW.length, (h - head - 14) / row));
    }

    @Override
    public void onDeleted(Context ctx, int[] ids) {
        SharedPreferences.Editor e = prefs(ctx).edit();
        for (int id : ids) {
            for (String k : KEYS) e.remove(k + id);
        }
        e.apply();
        // One alarm serves all boards. The removed board may have been the earliest.
        scheduleNext(ctx, new WidgetSnapshots(prefs(ctx), System.currentTimeMillis()));
    }

    /** Widgets restored from a backup (a new phone): new ids, the stops of the old ones. */
    @Override
    public void onRestored(Context ctx, int[] oldIds, int[] newIds) {
        SharedPreferences p = prefs(ctx);
        SharedPreferences.Editor e = p.edit();
        Map<String, ?> all = p.getAll();
        int n = Math.min(oldIds.length, newIds.length);
        // (in two passes: an old id may be another's new one, [1, 2] → [2, 3], and an editor keeps
        // only the last
        // change of a key)
        for (int i = 0; i < n; i++)
            for (String k : KEYS) {
                e.remove(k + oldIds[i]);
                e.remove(k + newIds[i]);
            }
        for (int i = 0; i < n; i++) {
            for (String k : KEYS) {
                Object v = all.get(k + oldIds[i]);
                if (v instanceof String) e.putString(k + newIds[i], (String) v);
                else if (v instanceof Long) e.putLong(k + newIds[i], (Long) v);
            }
        }
        e.apply();
    }

    @Override
    public void onDisabled(Context ctx) {
        AlarmManager am = (AlarmManager) ctx.getSystemService(Context.ALARM_SERVICE);
        if (am != null) am.cancel(refreshAll(ctx));
    }

    @Override
    public void onReceive(Context ctx, Intent intent) {
        String action = intent.getAction();
        if (ACTION_PINNED.equals(action)) {
            // placed from a stop's card: this widget is that stop
            int id =
                    intent.getIntExtra(
                            AppWidgetManager.EXTRA_APPWIDGET_ID,
                            AppWidgetManager.INVALID_APPWIDGET_ID);
            String stop = intent.getStringExtra("stop");
            if (id == AppWidgetManager.INVALID_APPWIDGET_ID || checkedStop(stop) == null) return;
            SharedPreferences.Editor e = prefs(ctx).edit();
            for (String k : KEYS) e.remove(k + id);
            e.putString("stop." + id, stop);
            String rows = intent.getStringExtra("rows");
            long at = intent.getLongExtra("at", 0);
            if (rows != null && at > 0) e.putString("data." + id, rows).putLong("at." + id, at);
            e.apply();
            refreshNow(ctx, new int[] {id});
            return;
        }
        if (ACTION_REFRESH.equals(action)) {
            refreshNow(ctx, allIds(ctx));
            return;
        }
        super.onReceive(ctx, intent);
    }

    static int[] allIds(Context ctx) {
        return AppWidgetManager.getInstance(ctx)
                .getAppWidgetIds(new ComponentName(ctx, BoardWidget.class));
    }

    static void refreshNow(Context ctx, int[] ids) {
        if (ids.length == 0) return;
        AppWidgetManager mgr = AppWidgetManager.getInstance(ctx);
        SharedPreferences p = prefs(ctx);
        JSONObject last = checkedStop(p.getString("last", null));
        long at = p.getLong("last.at", 0);
        WidgetSnapshots snapshots = new WidgetSnapshots(p, System.currentTimeMillis());
        for (int id : ids) {
            JSONObject stop = stopOf(p, id);
            if (stop != null
                    && last != null
                    && last.optString("id").equals(stop.optString("id"))
                    && at > p.getLong("at." + id, 0)) {
                p.edit()
                        .putString("data." + id, p.getString("last.data", null))
                        .putLong("at." + id, at)
                        .apply();
            }
            redraw(ctx, mgr, id, snapshots);
        }
        scheduleNext(ctx, snapshots);
    }

    static JSONObject stopOf(SharedPreferences p, int id) {
        JSONObject stop = checkedStop(p.getString("stop." + id, null));
        if (stop != null) return stop;
        String last = p.getString("last", null);
        stop = checkedStop(last);
        if (stop != null) p.edit().putString("stop." + id, last).apply();
        return stop;
    }

    /**
     * The widget's views: one for landscape and one for portrait when their heights hold different
     * numbers of rows (the launcher shows the one its home screen is turned to).
     */
    static RemoteViews views(
            Context ctx, int id, JSONObject stop, List<Row> deps, String empty, String status) {
        int[] fit = rowsFit(ctx, id);
        if (fit[0] == fit[1]) return viewsOf(ctx, id, stop, deps, empty, status, fit[1]);
        return new RemoteViews(
                viewsOf(ctx, id, stop, deps, empty, status, fit[0]),
                viewsOf(ctx, id, stop, deps, empty, status, fit[1]));
    }

    static RemoteViews viewsOf(
            Context ctx,
            int id,
            JSONObject stop,
            List<Row> deps,
            String empty,
            String status,
            int rows) {
        RemoteViews rv = new RemoteViews(ctx.getPackageName(), R.layout.widget_board);
        WidgetText.Texts t = WidgetText.of(ctx);
        rv.setTextViewText(
                R.id.w_name,
                stop != null ? stop.optString("name", t.departures()) : t.departures());
        rv.setContentDescription(
                R.id.w_refresh, stop == null ? ctx.getString(R.string.app_name) : t.openBoard());
        rv.setTextViewText(R.id.w_status, status == null ? "" : status);
        rv.setViewVisibility(R.id.w_status, status == null ? View.GONE : View.VISIBLE);
        // a tap: the stop's card in the app; without a stop, the app as it is (a link would load
        // its page again).
        clicks(ctx, rv, id, stop);
        int n = deps == null ? 0 : Math.min(deps.size(), rows);
        boolean anyPlat = false;
        for (int i = 0; i < n; i++)
            if (!deps.get(i).plat.isEmpty()) {
                anyPlat = true;
                break;
            }
        for (int i = 0; i < ROW.length; i++) {
            if (i >= n) {
                rv.setViewVisibility(ROW[i], View.GONE);
                continue;
            }
            Row d = deps.get(i);
            rv.setViewVisibility(ROW[i], View.VISIBLE);
            rv.setTextViewText(TIME[i], hm(d.dep * 1000));
            rv.setTextViewText(LINE[i], d.line);
            rv.setTextViewText(DEST[i], d.to);
            int late = d.delay;
            rv.setTextViewText(
                    NOTE[i], d.cancelled ? t.cancelledNote() : late > 0 ? t.lateNote(late) : "");
            rv.setViewVisibility(NOTE[i], d.cancelled || late > 0 ? View.VISIBLE : View.GONE);
            boolean moved = !d.planned.isEmpty() && !d.plat.isEmpty();
            rv.setTextViewText(PLAT[i], moved ? "" : d.plat);
            rv.setTextViewText(PLATX[i], moved ? d.plat : "");
            rv.setViewVisibility(PLAT[i], !anyPlat || moved ? View.GONE : View.VISIBLE);
            rv.setViewVisibility(PLATX[i], moved ? View.VISIBLE : View.GONE);
            rv.setContentDescription(
                    ROW[i],
                    t.spoken(
                            hm(d.dep * 1000),
                            d.line,
                            d.to,
                            d.cancelled,
                            late,
                            d.plat,
                            d.planned,
                            moved));
        }
        rv.setTextViewText(R.id.w_empty, empty == null ? "" : empty);
        rv.setViewVisibility(R.id.w_empty, empty == null ? View.GONE : View.VISIBLE);
        return rv;
    }

    /** A tap on the widget, and on its ↻. */
    private static void clicks(Context ctx, RemoteViews rv, int id, JSONObject stop) {
        Intent open =
                stop == null
                        ? new Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
                        : new Intent(
                                Intent.ACTION_VIEW,
                                Uri.parse(WEB + "#go=board&id=" + stop.optString("id")));
        open.setClass(ctx, MainActivity.class).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
        PendingIntent tap =
                PendingIntent.getActivity(
                        ctx, id, open, PendingIntent.FLAG_UPDATE_CURRENT | IMMUTABLE);
        rv.setOnClickPendingIntent(R.id.w_root, tap);
        rv.setOnClickPendingIntent(R.id.w_refresh, tap);
    }

    /** Swiss time, as the page shows it ("05:02"). */
    static String hm(long ms) {
        SimpleDateFormat f = new SimpleDateFormat("HH:mm", Locale.ROOT);
        f.setTimeZone(TimeZone.getTimeZone("Europe/Zurich"));
        return f.format(new Date(ms));
    }

    /** Redraw once a departure has left. This alarm never wakes a sleeping phone. */
    private static void scheduleNext(Context ctx, WidgetSnapshots snapshots) {
        AlarmManager am = (AlarmManager) ctx.getSystemService(Context.ALARM_SERVICE);
        if (am == null) return;
        PendingIntent pi = refreshAll(ctx);
        Long wake = snapshots.nextWake(allIds(ctx));
        if (wake == null) am.cancel(pi);
        else am.set(AlarmManager.RTC, wake, pi);
    }

    static PendingIntent refreshAll(Context ctx) {
        Intent i = new Intent(ctx, BoardWidget.class).setAction(ACTION_REFRESH);
        return PendingIntent.getBroadcast(ctx, 0, i, PendingIntent.FLAG_UPDATE_CURRENT | IMMUTABLE);
    }
}
