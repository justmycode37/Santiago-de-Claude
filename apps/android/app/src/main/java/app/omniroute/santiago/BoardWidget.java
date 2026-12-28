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
import android.os.SystemClock;
import android.view.View;
import android.widget.RemoteViews;

import app.omniroute.santiago.widget.WidgetText;

import org.json.JSONArray;
import org.json.JSONObject;

import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.text.SimpleDateFormat;
import java.util.ArrayList;
import java.util.Collections;
import java.util.Date;
import java.util.HashMap;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.TimeZone;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.ThreadFactory;
import java.util.concurrent.TimeUnit;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * The departures widget: a stop's next departures on the home screen (res/layout/widget_board.xml).
 *
 * <p>The page names the stop (src/app/board-widget.ts, through AppBridgePlugin): its UIC number,
 * the engine's id of it, its name and the engine's address. A widget placed from a stop's card gets
 * that stop (pinBoard: ACTION_PINNED with the widget's id); one added from the launcher's list gets
 * the stop whose card was opened last (boardSeen).
 *
 * <p>It asks the Kante engine itself, as the page does: a gRPC-Web call of Engine/Departures
 * (engine/proto/kante/v1/ engine.proto), read with a few lines of protobuf here rather than a
 * library. Widgets of the same stop share one ask, and the stops are asked side by side, all within
 * DEADLINE_MS. It asks again about once its first departure has left (between 3 and 20 minutes on;
 * after a failed ask in 3, 6, 12 minutes), by an alarm that does not wake the phone: while it
 * sleeps nobody looks; it is asked as the phone is next in use (Android may deliver it somewhat
 * later). Android's own update (every 30 min) and ↻ ask too. A tap elsewhere opens the stop's card
 * in the app ('#go=board&id=…'; without a stop, the app).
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
    private static final int LIMIT = 12;

    /**
     * Every ask of one refresh ends within this: a broadcast has 10 s in the background before
     * Android takes it as hung. What has not come by then counts as failed (and is asked again in a
     * few minutes).
     */
    private static final long DEADLINE_MS = 8_000;

    private static final int CONNECT_MS = 4_000, READ_MS = 5_000;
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

    /**
     * The stop whose card was opened last, or placed last (the page's JSON): what a widget without
     * one shows.
     */
    static void remember(Context ctx, String stop) {
        prefs(ctx).edit().putString("last", stop).apply();
    }

    /**
     * A stop as the page names it (src/app/board-widget.ts): its UIC number, the engine's id of it,
     * the engine's address; null for anything else.
     */
    static JSONObject checkedStop(String json) {
        if (json == null) return null;
        try {
            JSONObject o = new JSONObject(json);
            if (o.optString("engine").matches("https?://[^\\s]+")
                    && !o.optString("station").isEmpty()
                    && o.optString("id").matches("\\d{7}")) return o;
        } catch (Exception ignored) {
        }
        return null;
    }

    /** What is kept of each widget, by its id. */
    private static final String[] KEYS = {
        "stop.", "data.", "at.", "fail.", "said.", "none.", "kind."
    };

    /**
     * Each widget's latest ask, by its id: an ask shows its answer only if none has started since
     * for that widget (↻ during a slow alarm's ask, the system's update together with a placing, a
     * widget removed meanwhile), so an older answer, or its failure, never replaces a newer one. In
     * memory: every ask runs in this process.
     */
    private static final Map<Integer, Integer> GEN = new HashMap<>();

    private static int nextGen(int id) {
        synchronized (GEN) {
            Integer g = GEN.get(id);
            int n = g == null ? 1 : g + 1;
            GEN.put(id, n);
            return n;
        }
    }

    private static boolean current(int id, int gen) {
        synchronized (GEN) {
            Integer g = GEN.get(id);
            return g != null && g == gen;
        }
    }

    @Override
    public void onUpdate(Context ctx, AppWidgetManager mgr, int[] ids) {
        refresh(ctx, ids, goAsync());
    }

    /** Resized: the rows it had, as many as fit now; not asked again. */
    @Override
    public void onAppWidgetOptionsChanged(
            Context ctx, AppWidgetManager mgr, int id, android.os.Bundle options) {
        redraw(ctx, mgr, id, false);
    }

    /**
     * A widget drawn again from what it kept, in the app's language of now (no ask). Its words are
     * made here from its phase (kind.<id>: loading, ok, failed, refused), not read back from what
     * an earlier drawing said, so a change of language reaches them; a widget kept by an older app,
     * which kept only the words, gets its phase from them. Without a stop: nothing, unless
     * [withoutStop] (a change of language says its "open a stop first" again).
     */
    static void redraw(Context ctx, AppWidgetManager mgr, int id, boolean withoutStop) {
        SharedPreferences p = prefs(ctx);
        WidgetText.Texts t = WidgetText.of(ctx);
        JSONObject stop = checkedStop(p.getString("stop." + id, null));
        if (stop == null) {
            if (withoutStop) mgr.updateAppWidget(id, views(ctx, id, null, null, t.noStop(), null));
            return;
        }
        List<Dep> next = upcoming(Dep.listOf(p.getString("data." + id, null)));
        // none yet: its first answer is still on its way (as refreshNow() said), or it was placed
        // by an app from before
        // these were kept
        long at = p.getLong("at." + id, 0);
        WidgetText.Phase phase =
                WidgetText.Phase.of(
                        p.getString("kind." + id, null),
                        p.getString("said." + id, null),
                        at,
                        p.getInt("fail." + id, 0));
        mgr.updateAppWidget(
                id,
                views(
                        ctx,
                        id,
                        stop,
                        next,
                        next.isEmpty() ? t.empty(phase) : null,
                        t.status(phase, at > 0 ? hm(at) : "")));
    }

    /**
     * The app language changed (widget/WidgetLocalization.onLanguageChanged()): every widget says
     * its words again in it. From what each has: no network, nothing rewritten; an ask on its way
     * will draw in the language of its end.
     */
    public static void languageChanged(Context ctx) {
        Context app = ctx.getApplicationContext();
        AppWidgetManager mgr = AppWidgetManager.getInstance(app);
        for (int id : allIds(app)) {
            try {
                redraw(app, mgr, id, true);
            } catch (Exception e) {
                android.util.Log.w("Santiago", "departures widget: " + e);
            }
        }
    }

    /**
     * "At 05:02" in the app's language, for a caller that draws the widget itself
     * (AppBridgePlugin.pinBoard()'s preview).
     */
    public static String atText(Context ctx, long ms) {
        return WidgetText.of(ctx).at(hm(ms));
    }

    /** "Loading departures…" in the app's language (same caller). */
    public static String loadingText(Context ctx) {
        return WidgetText.of(ctx).loading();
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
        android.os.Bundle o =
                id == 0 ? null : AppWidgetManager.getInstance(ctx).getAppWidgetOptions(id);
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
            nextGen(id);
            for (String k : KEYS) e.remove(k + id);
        } // (an ask still going: dropped)
        e.apply();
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
                else if (v instanceof Integer) e.putInt(k + newIds[i], (Integer) v);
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
            // (the rows the stop's card showed: at once, while it asks)
            String rows = intent.getStringExtra("rows");
            if (rows != null && !Dep.listOf(rows).isEmpty()) e.putString("data." + id, rows);
            e.apply();
            refresh(ctx, new int[] {id}, goAsync());
            return;
        }
        if (ACTION_REFRESH.equals(action)) {
            int id =
                    intent.getIntExtra(
                            AppWidgetManager.EXTRA_APPWIDGET_ID,
                            AppWidgetManager.INVALID_APPWIDGET_ID);
            int[] ids = id != AppWidgetManager.INVALID_APPWIDGET_ID ? new int[] {id} : allIds(ctx);
            if (ids.length > 0) refresh(ctx, ids, goAsync());
            return;
        }
        super.onReceive(ctx, intent);
    }

    static int[] allIds(Context ctx) {
        return AppWidgetManager.getInstance(ctx)
                .getAppWidgetIds(new ComponentName(ctx, BoardWidget.class));
    }

    /**
     * A stop's card was opened (AppBridgePlugin.boardSeen()): the widgets that had none yet show it
     * now.
     */
    static void seen(Context ctx) {
        SharedPreferences p = prefs(ctx);
        List<Integer> without = new ArrayList<>();
        for (int id : allIds(ctx)) if (p.getString("stop." + id, null) == null) without.add(id);
        if (without.isEmpty()) return;
        int[] ids = new int[without.size()];
        for (int i = 0; i < ids.length; i++) ids[i] = without.get(i);
        refresh(ctx, ids, null);
    }

    /**
     * Asks for the departures of these widgets, off the main thread; `done` (when given) ends the
     * broadcast.
     */
    static void refresh(Context ctx, int[] ids, PendingResult done) {
        Context app = ctx.getApplicationContext();
        new Thread(
                        () -> {
                            try {
                                refreshNow(app, ids);
                            } catch (Exception e) {
                                android.util.Log.w("Santiago", "departures widget: " + e);
                            } finally {
                                if (done != null) done.finish();
                            }
                        })
                .start();
    }

    static void refreshNow(Context ctx, int[] ids) {
        AppWidgetManager mgr = AppWidgetManager.getInstance(ctx);
        SharedPreferences p = prefs(ctx);
        long until = SystemClock.elapsedRealtime() + DEADLINE_MS;
        WidgetText.Texts t = WidgetText.of(ctx);
        Map<Integer, Integer> gens = new HashMap<>();
        for (int id : ids) gens.put(id, nextGen(id));
        // the widgets by stop: one ask for each stop
        Map<String, List<Integer>> byStop = new LinkedHashMap<>();
        Map<String, JSONObject> stops = new HashMap<>();
        for (int id : ids) {
            JSONObject stop = stopOf(p, id);
            if (stop == null) {
                mgr.updateAppWidget(id, views(ctx, id, null, null, t.noStop(), null));
                continue;
            }
            // what it had, while it asks again
            List<Dep> cached = Dep.listOf(p.getString("data." + id, null));
            List<Dep> next = upcoming(cached);
            mgr.updateAppWidget(
                    id,
                    views(ctx, id, stop, next, next.isEmpty() ? t.loading() : null, t.updating()));
            String key = stop.optString("engine") + " " + stop.optString("station");
            List<Integer> same = byStop.get(key);
            if (same == null) {
                same = new ArrayList<>();
                byStop.put(key, same);
                stops.put(key, stop);
            }
            same.add(id);
        }
        if (!byStop.isEmpty()) {
            // the stops side by side, every answer within DEADLINE_MS (DNS has no timeout of its
            // own); daemon threads,
            // so one still waiting on the network after the deadline keeps nothing alive
            ExecutorService pool = Executors.newFixedThreadPool(Math.min(4, byStop.size()), DAEMON);
            try {
                Map<String, Future<Answer>> asked = new HashMap<>();
                for (String key : byStop.keySet()) {
                    JSONObject stop = stops.get(key);
                    asked.put(key, pool.submit(() -> ask(stop, until)));
                }
                for (Map.Entry<String, List<Integer>> e : byStop.entrySet()) {
                    Answer a;
                    try {
                        a =
                                asked.get(e.getKey())
                                        .get(
                                                Math.max(1, until - SystemClock.elapsedRealtime()),
                                                TimeUnit.MILLISECONDS);
                    } catch (Exception x) { // (too slow)
                        a = new Answer();
                        a.error = x;
                    }
                    // (a widget removed meanwhile, or asked again since: this answer is not its
                    // latest)
                    Set<Integer> placed = new HashSet<>();
                    for (int id : allIds(ctx)) placed.add(id);
                    for (int id : e.getValue()) {
                        if (placed.contains(id) && current(id, gens.get(id)))
                            show(ctx, mgr, p, id, stops.get(e.getKey()), a);
                    }
                }
            } finally {
                pool.shutdownNow();
            }
        }
        scheduleNext(ctx);
    }

    private static final ThreadFactory DAEMON =
            r -> {
                Thread t = new Thread(r, "departures widget");
                t.setDaemon(true);
                return t;
            };

    /**
     * This widget's stop: its own, or (one added from the launcher's list) the one whose card was
     * opened last.
     */
    static JSONObject stopOf(SharedPreferences p, int id) {
        JSONObject stop = checkedStop(p.getString("stop." + id, null));
        if (stop != null) return stop;
        String last = p.getString("last", null);
        stop = checkedStop(last);
        if (stop != null) p.edit().putString("stop." + id, last).apply();
        return stop;
    }

    /**
     * One stop's answer: its departures and the engine's id that gave them; or refused (the engine
     * has no stop of that id), or the error that kept it from answering.
     */
    static final class Answer {
        List<Dep> deps;
        String station;
        boolean refused;
        Exception error;
    }

    /**
     * The engine refused the request (a gRPC status such as INVALID_ARGUMENT: no station of that
     * id).
     */
    static final class Refused extends java.io.IOException {
        Refused(String why) {
            super(why);
        }
    }

    static Answer ask(JSONObject stop, long until) {
        Answer a = new Answer();
        String engine = stop.optString("engine"), station = stop.optString("station");
        // a stop that is not part of a larger station has its id without "Parent" (as the page's
        // load() finds it)
        String other = station.replaceFirst("Parent", "");
        for (String s :
                other.equals(station) ? new String[] {station} : new String[] {station, other}) {
            // (the refresh has given up on this ask: no second one after it)
            if (Thread.currentThread().isInterrupted() || SystemClock.elapsedRealtime() >= until) {
                if (a.error == null) a.error = new java.io.IOException("too slow");
                return a;
            }
            try {
                a.deps = fetch(engine, s);
                a.station = s;
                return a;
            } catch (Refused r) {
                a.refused = true;
            } catch (Exception e) {
                a.error = e;
                return a;
            }
        }
        return a;
    }

    static void show(
            Context ctx,
            AppWidgetManager mgr,
            SharedPreferences p,
            int id,
            JSONObject stop,
            Answer a) {
        SharedPreferences.Editor e = p.edit();
        WidgetText.Texts t = WidgetText.of(ctx);
        if (a.deps != null) {
            long now = System.currentTimeMillis();
            // (the id the engine knows the stop by, kept for the next ask: this widget's own copy
            // of the stop, which
            // other widgets of the same stop share no object with)
            JSONObject own = checkedStop(p.getString("stop." + id, null));
            if (own != null
                    && own.optString("id").equals(stop.optString("id"))
                    && !a.station.equals(own.optString("station"))) {
                try {
                    e.putString("stop." + id, own.put("station", a.station).toString());
                } catch (Exception ignored) {
                }
            }
            String status = t.at(hm(now));
            e.putString("data." + id, Dep.toJson(a.deps))
                    .putLong("at." + id, now)
                    .remove("fail." + id)
                    .putString("said." + id, status)
                    .putString("kind." + id, WidgetText.Phase.OK.getCode())
                    .remove("none." + id)
                    .apply();
            List<Dep> next = upcoming(a.deps);
            mgr.updateAppWidget(
                    id,
                    views(ctx, id, stop, next, next.isEmpty() ? t.noDepartures() : null, status));
            return;
        }
        android.util.Log.i(
                "Santiago", "departures widget: " + (a.error != null ? a.error : "refused"));
        List<Dep> next = upcoming(Dep.listOf(p.getString("data." + id, null)));
        long at = p.getLong("at." + id, 0);
        WidgetText.Phase phase =
                a.error == null && a.refused ? WidgetText.Phase.REFUSED : WidgetText.Phase.FAILED;
        String status = t.status(phase, at > 0 ? hm(at) : ""), empty = t.empty(phase);
        // (the words kept too, as an older app reads them; the phase is what a change of language
        // draws from)
        e.putInt("fail." + id, p.getInt("fail." + id, 0) + 1)
                .putString("said." + id, status)
                .putString("none." + id, empty)
                .putString("kind." + id, phase.getCode())
                .apply();
        mgr.updateAppWidget(id, views(ctx, id, stop, next, next.isEmpty() ? empty : null, status));
    }

    /** The departures not gone yet (one leaving now stays half a minute), soonest first. */
    static List<Dep> upcoming(List<Dep> all) {
        long now = System.currentTimeMillis() / 1000 - 30;
        List<Dep> out = new ArrayList<>();
        for (Dep d : all) if (d.dep >= now) out.add(d);
        Collections.sort(out, (a, b) -> Long.compare(a.dep, b.dep));
        return out;
    }

    /**
     * The widget's views: one for landscape and one for portrait when their heights hold different
     * numbers of rows (the launcher shows the one its home screen is turned to).
     */
    static RemoteViews views(
            Context ctx, int id, JSONObject stop, List<Dep> deps, String empty, String status) {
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
            List<Dep> deps,
            String empty,
            String status,
            int rows) {
        RemoteViews rv = new RemoteViews(ctx.getPackageName(), R.layout.widget_board);
        WidgetText.Texts t = WidgetText.of(ctx);
        rv.setTextViewText(
                R.id.w_name,
                stop != null ? stop.optString("name", t.departures()) : t.departures());
        rv.setContentDescription(R.id.w_refresh, t.refresh());
        rv.setTextViewText(R.id.w_status, status == null ? "" : status);
        rv.setViewVisibility(R.id.w_status, status == null ? View.GONE : View.VISIBLE);
        // a tap: the stop's card in the app; without a stop, the app as it is (a link would load
        // its page again).
        // (id 0: the launcher's preview, AppBridgePlugin.pinBoard(), which is not tapped)
        if (id != 0) clicks(ctx, rv, id, stop);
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
            Dep d = deps.get(i);
            rv.setViewVisibility(ROW[i], View.VISIBLE);
            rv.setTextViewText(TIME[i], hm(d.dep * 1000));
            rv.setTextViewText(LINE[i], d.line);
            rv.setTextViewText(DEST[i], d.to);
            int late = d.late();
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
        String uic = stop == null ? "" : stop.optString("id", "");
        Intent open =
                uic.matches("\\d{7}")
                        ? new Intent(Intent.ACTION_VIEW, Uri.parse(WEB + "#go=board&id=" + uic))
                        : new Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER);
        open.setClass(ctx, MainActivity.class).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
        rv.setOnClickPendingIntent(
                R.id.w_root,
                PendingIntent.getActivity(
                        ctx, id, open, PendingIntent.FLAG_UPDATE_CURRENT | IMMUTABLE));
        Intent again =
                new Intent(ctx, BoardWidget.class)
                        .setAction(ACTION_REFRESH)
                        .putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id);
        rv.setOnClickPendingIntent(
                R.id.w_refresh,
                PendingIntent.getBroadcast(
                        ctx, id, again, PendingIntent.FLAG_UPDATE_CURRENT | IMMUTABLE));
    }

    /** Swiss time, as the page shows it ("05:02"). */
    static String hm(long ms) {
        SimpleDateFormat f = new SimpleDateFormat("HH:mm", Locale.ROOT);
        f.setTimeZone(TimeZone.getTimeZone("Europe/Zurich"));
        return f.format(new Date(ms));
    }

    /**
     * The next ask: about once the first departure of any widget has left, 3 to 20 minutes on;
     * after a failed ask in 3, 6, 12 minutes. An alarm that does not wake the phone (it comes as it
     * is next used), and is not exact.
     */
    static void scheduleNext(Context ctx) {
        int[] ids = allIds(ctx);
        AlarmManager am = (AlarmManager) ctx.getSystemService(Context.ALARM_SERVICE);
        if (am == null) return;
        PendingIntent pi = refreshAll(ctx);
        if (ids.length == 0) {
            am.cancel(pi);
            return;
        }
        long now = System.currentTimeMillis(), at = now + 20 * 60_000L;
        SharedPreferences p = prefs(ctx);
        for (int id : ids) {
            int fails = p.getInt("fail." + id, 0);
            if (fails > 0) {
                at = Math.min(at, now + (3L << Math.min(fails - 1, 3)) * 60_000L);
                continue;
            } // (not sooner for its old rows)
            List<Dep> next = upcoming(Dep.listOf(p.getString("data." + id, null)));
            if (!next.isEmpty()) at = Math.min(at, next.get(0).dep * 1000 + 30_000);
        }
        am.set(AlarmManager.RTC, Math.max(at, now + 3 * 60_000L), pi);
    }

    static PendingIntent refreshAll(Context ctx) {
        Intent i = new Intent(ctx, BoardWidget.class).setAction(ACTION_REFRESH);
        return PendingIntent.getBroadcast(ctx, 0, i, PendingIntent.FLAG_UPDATE_CURRENT | IMMUTABLE);
    }

    // ------------------------------------------------------------------------------------------------ the engine

    /**
     * Engine/Departures for a station: a gRPC-Web call, binary protobuf (as the page's
     * apps/web/src/engine-rpc.ts makes it). Throws Refused when the engine says no to it (as the
     * page's engine.ts counts a refusal).
     */
    static List<Dep> fetch(String engine, String station) throws Exception {
        if (!engine.matches("https?://[^\\s]+") || station.isEmpty())
            throw new IllegalArgumentException("no engine or stop");
        ByteArrayOutputStream msg = new ByteArrayOutputStream();
        byte[] st = station.getBytes(StandardCharsets.UTF_8);
        msg.write(0x0A);
        varint(msg, st.length);
        msg.write(st); // at.station = 1
        msg.write(0x20);
        varint(msg, LIMIT); // limit = 4
        byte[] body = msg.toByteArray();
        HttpURLConnection c =
                (HttpURLConnection)
                        new URL(engine.replaceAll("/+$", "") + "/kante.v1.Engine/Departures")
                                .openConnection();
        try {
            c.setConnectTimeout(CONNECT_MS);
            c.setReadTimeout(READ_MS);
            c.setRequestMethod("POST");
            c.setDoOutput(true);
            c.setRequestProperty("content-type", "application/grpc-web+proto");
            c.setRequestProperty("x-grpc-web", "1");
            c.setRequestProperty("accept", "application/grpc-web+proto");
            try (OutputStream o = c.getOutputStream()) {
                o.write(0);
                o.write(
                        new byte[] {
                            (byte) (body.length >>> 24),
                            (byte) (body.length >>> 16),
                            (byte) (body.length >>> 8),
                            (byte) body.length
                        });
                o.write(body);
            }
            int code = c.getResponseCode();
            if (code != 200) throw new java.io.IOException("HTTP " + code);
            status(c.getHeaderField("grpc-status"));
            // (not the engine: a Wi-Fi's sign-in page, say)
            String type = c.getContentType();
            if (type == null || !type.toLowerCase(Locale.ROOT).startsWith("application/grpc-web"))
                throw new java.io.IOException("not the engine's answer: " + type);
            byte[] all;
            try (InputStream in = c.getInputStream()) {
                all = readAll(in);
            }
            byte[] data = null;
            for (int i = 0; i + 5 <= all.length; ) {
                int flag = all[i] & 0xFF;
                long len =
                        ((long) (all[i + 1] & 0xFF) << 24)
                                | ((all[i + 2] & 0xFF) << 16)
                                | ((all[i + 3] & 0xFF) << 8)
                                | (all[i + 4] & 0xFF);
                int from = i + 5;
                if (len > all.length - from)
                    throw new java.io.IOException("the answer ended early");
                int to = from + (int) len;
                if ((flag & 0x80) != 0) {
                    String trailers = new String(all, from, to - from, StandardCharsets.UTF_8);
                    java.util.regex.Matcher m =
                            java.util.regex.Pattern.compile("(?im)^grpc-status:\\s*(\\d+)")
                                    .matcher(trailers);
                    if (m.find()) status(m.group(1));
                } else if (data == null) {
                    data = java.util.Arrays.copyOfRange(all, from, to);
                }
                i = to;
            }
            if (data == null) throw new java.io.IOException("no answer");
            return parseResponse(data);
        } finally {
            c.disconnect();
        }
    }

    /**
     * A gRPC status that is not OK: Refused for INVALID_ARGUMENT, NOT_FOUND, FAILED_PRECONDITION,
     * OUT_OF_RANGE (the page's engine.ts NO), an IOException for any other.
     */
    static void status(String s) throws java.io.IOException {
        if (s == null || s.trim().equals("0")) return;
        String code = s.trim();
        if (code.equals("3") || code.equals("5") || code.equals("9") || code.equals("11"))
            throw new Refused("grpc-status " + code);
        throw new java.io.IOException("grpc-status " + code);
    }

    static byte[] readAll(InputStream in) throws java.io.IOException {
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        byte[] buf = new byte[8192];
        for (int n; (n = in.read(buf)) > 0; ) out.write(buf, 0, n);
        return out.toByteArray();
    }

    static void varint(ByteArrayOutputStream o, long v) {
        while ((v & ~0x7FL) != 0) {
            o.write((int) ((v & 0x7F) | 0x80));
            v >>>= 7;
        }
        o.write((int) v);
    }

    /** DeparturesResponse: quays (2: id 1, label 5) and departures (3). */
    static List<Dep> parseResponse(byte[] b) {
        Pb r = new Pb(b, 0, b.length);
        Map<String, String> labels = new HashMap<>();
        List<Pb> raw = new ArrayList<>();
        while (r.more()) {
            int tag = r.tag();
            if (tag == (2 << 3 | 2)) {
                Pb q = r.sub();
                String qid = "", label = "";
                while (q.more()) {
                    int t = q.tag();
                    if (t == (1 << 3 | 2)) qid = q.string();
                    else if (t == (5 << 3 | 2)) label = q.string();
                    else q.skip(t);
                }
                labels.put(qid, label);
            } else if (tag == (3 << 3 | 2)) raw.add(r.sub());
            else r.skip(tag);
        }
        List<Dep> out = new ArrayList<>();
        for (Pb d : raw) out.add(Dep.parse(d, labels));
        return out;
    }

    /**
     * Just enough protobuf to read the answer: varints, strings and sub-messages; anything else
     * skipped. A length past the end, or a kind of field the answer cannot have, throws (a broken
     * answer, not a loop).
     */
    static final class Pb {
        final byte[] b;
        int pos;
        final int end;

        Pb(byte[] b, int pos, int end) {
            this.b = b;
            this.pos = pos;
            this.end = end;
        }

        boolean more() {
            return pos < end;
        }

        long varint() {
            long v = 0;
            for (int shift = 0; pos < end && shift < 64; shift += 7) {
                int x = b[pos++] & 0xFF;
                v |= (long) (x & 0x7F) << shift;
                if ((x & 0x80) == 0) break;
            }
            return v;
        }

        int tag() {
            return (int) varint();
        }

        private void need(long n) {
            if (n < 0 || n > end - pos) throw new IllegalStateException("broken answer");
        }

        Pb sub() {
            long len = varint();
            need(len);
            Pb p = new Pb(b, pos, pos + (int) len);
            pos += (int) len;
            return p;
        }

        String string() {
            Pb p = sub();
            return new String(b, p.pos, p.end - p.pos, StandardCharsets.UTF_8);
        }

        void skip(int tag) {
            switch (tag & 7) {
                case 0:
                    varint();
                    break;
                case 1:
                    need(8);
                    pos += 8;
                    break;
                case 2:
                    sub();
                    break;
                case 5:
                    need(4);
                    pos += 4;
                    break;
                default:
                    throw new IllegalStateException(
                            "broken answer"); // (groups: not in this answer)
            }
        }
    }

    /** One departure as the widget shows it. */
    static final class Dep {
        long dep, aimed;
        boolean live, cancelled;
        String line = "", to = "", plat = "", planned = "";

        int late() {
            return live && aimed > 0 && dep > aimed ? (int) ((dep - aimed) / 60) : 0;
        }

        /**
         * Departure (engine.proto): line 1 (name 1, category 2, mode 3), headsign 2, number 3, dep
         * 7, aimed_dep 8, live 9, cancelled 10, quay_id 11, planned_label 12, towards 13.
         */
        static Dep parse(Pb p, Map<String, String> labels) {
            Dep d = new Dep();
            String name = "", cat = "", number = "", headsign = "", towards = "", quay = "";
            int mode = 0;
            while (p.more()) {
                int t = p.tag();
                switch (t) {
                    case 1 << 3 | 2:
                        {
                            Pb l = p.sub();
                            while (l.more()) {
                                int u = l.tag();
                                if (u == (1 << 3 | 2)) name = l.string();
                                else if (u == (2 << 3 | 2)) cat = l.string();
                                else if (u == (3 << 3)) mode = (int) l.varint();
                                else l.skip(u);
                            }
                            break;
                        }
                    case 2 << 3 | 2:
                        headsign = p.string();
                        break;
                    case 3 << 3 | 2:
                        number = p.string();
                        break;
                    case 7 << 3:
                        d.dep = p.varint();
                        break;
                    case 8 << 3:
                        d.aimed = p.varint();
                        break;
                    case 9 << 3:
                        d.live = p.varint() != 0;
                        break;
                    case 10 << 3:
                        d.cancelled = p.varint() != 0;
                        break;
                    case 11 << 3 | 2:
                        quay = p.string();
                        break;
                    case 12 << 3 | 2:
                        d.planned = p.string();
                        break;
                    case 13 << 3 | 2:
                        towards = p.string();
                        break;
                    default:
                        p.skip(t);
                }
            }
            d.line = lineLabel(name, cat, number, mode);
            d.to = !headsign.isEmpty() ? headsign : towards;
            String label = labels.get(quay);
            d.plat = label == null ? "" : label;
            // (a change of sectors only, 12 A–C → 12 D–F, comes as "12" planned "12": no change of
            // platform)
            if (!d.planned.isEmpty() && platformKey(d.planned).equals(platformKey(d.plat)))
                d.planned = "";
            return d;
        }

        /**
         * A platform's name as it compares (the page's apps/web/src/util.ts platformKey()): "7A-D"
         * → "7", "Kante H" → "H".
         */
        static String platformKey(String p) {
            String s =
                    p.toUpperCase(Locale.ROOT)
                            .replaceFirst(
                                    "^(GLEIS|GL\\.|KANTE|QUAI|VOIE|BINARIO|STEG|PERRON)\\s*", "")
                            .trim();
            Matcher m = Pattern.compile("^\\d+").matcher(s);
            return m.find() ? m.group() : s.replaceAll("[^0-9A-Z]", "");
        }

        /**
         * A line's badge as the page reads it: apps/web/src/engine-departures.ts toBoard() makes
         * the line shown (a train's "S7" → S + 7, one without a line number by its train number; a
         * bus or tram keeps its name), and apps/web/src/app/journey-steps.ts lineLabel() reads it
         * ("000063" → "63", "?" no number, the category upper-cased).
         */
        static String lineLabel(String name, String cat, String number, int mode) {
            boolean road = mode == 2 || mode == 3; // MODE_TRAM, MODE_BUS
            String rest =
                    !road
                                    && !cat.isEmpty()
                                    && name.toUpperCase(Locale.ROOT)
                                            .startsWith(cat.toUpperCase(Locale.ROOT))
                            ? name.substring(cat.length()).trim()
                            : name;
            String num = !rest.isEmpty() ? rest : road ? "" : number;
            String c = cat.toUpperCase(Locale.ROOT);
            String n = num.matches("(?s).*[A-Za-z0-9].*") ? num.replaceFirst("^0+(?=\\d)", "") : "";
            if (n.isEmpty()) return c;
            if (c.matches("S|SN|R|RE|IR|IC|EC|ICE")) return c.matches("S|SN") ? c + n : c + " " + n;
            if (c.equals("B") || c.equals("T") || c.equals("BUS") || c.equals("TRAM")) return n;
            return (c + " " + n).trim();
        }

        static String toJson(List<Dep> list) {
            JSONArray a = new JSONArray();
            try {
                for (Dep d : list) {
                    a.put(
                            new JSONObject()
                                    .put("dep", d.dep)
                                    .put("aimed", d.aimed)
                                    .put("live", d.live)
                                    .put("cancelled", d.cancelled)
                                    .put("line", d.line)
                                    .put("to", d.to)
                                    .put("plat", d.plat)
                                    .put("planned", d.planned));
                }
            } catch (Exception ignored) {
            }
            return a.toString();
        }

        static List<Dep> listOf(String json) {
            List<Dep> out = new ArrayList<>();
            if (json == null) return out;
            try {
                JSONArray a = new JSONArray(json);
                for (int i = 0; i < a.length(); i++) {
                    JSONObject o = a.getJSONObject(i);
                    Dep d = new Dep();
                    d.dep = o.optLong("dep");
                    d.aimed = o.optLong("aimed");
                    d.live = o.optBoolean("live");
                    d.cancelled = o.optBoolean("cancelled");
                    d.line = o.optString("line");
                    d.to = o.optString("to");
                    d.plat = o.optString("plat");
                    d.planned = o.optString("planned");
                    out.add(d);
                }
            } catch (Exception ignored) {
            }
            return out;
        }
    }
}
