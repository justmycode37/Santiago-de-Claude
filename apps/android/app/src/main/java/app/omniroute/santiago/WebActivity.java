package app.omniroute.santiago;

import android.content.Intent;
import android.content.res.Configuration;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.webkit.ServiceWorkerClient;
import android.webkit.ServiceWorkerController;
import android.webkit.WebResourceRequest;
import android.webkit.WebResourceResponse;
import android.webkit.WebView;

import androidx.activity.OnBackPressedCallback;

import app.omniroute.santiago.incoming.ShareLinksKt;

import com.getcapacitor.BridgeActivity;
import com.getcapacitor.CapConfig;
import com.getcapacitor.WebViewListener;

import org.json.JSONObject;

public class WebActivity extends BridgeActivity {

    /** Where the app is served from inside the APK (capacitor.config.json: https, localhost). */
    private static final String LOCAL = "https://localhost/";

    /**
     * In super.onCreate(): Capacitor calls onNewIntent() with the intent the app started with, read
     * here already.
     */
    private boolean creating;

    /**
     * The page has loaded once: a link that comes now is opened in it (before, it is loaded in
     * place of the first).
     */
    private boolean pageLoaded;

    /**
     * When the page's renderer last ended in sight (SystemClock.elapsedRealtime()), and whether it
     * ended twice in a minute: the screen then starts on the bare map instead of what was open
     * (which may be what it ended on). Ends out of sight do not count: Android takes the memory of
     * apps in the background, and that is no loop.
     */
    private static long goneAt;

    private static boolean goneTwice;

    /**
     * The renderer ended while the app was out of sight: the screen is made again as it shows
     * (onStart), not in the background, where Android was short of memory and would end the new one
     * too.
     */
    private boolean remakeOnStart;

    /** This screen's page has ended (its renderer): nothing reaches it any more. */
    private boolean pageDead;

    /**
     * A link that came while the page was dead (a shortcut, a shared journey or place): opened by
     * the screen made again, in place of what was open.
     */
    private static String pendingLink;

    /**
     * Active Capacitor local server for the process-wide ServiceWorkerClient without capturing a
     * destroyed Activity.
     */
    private static volatile com.getcapacitor.WebViewLocalServer swServer;

    private static volatile boolean swClientSet;

    /**
     * Top-level static ServiceWorkerClient so javac emits no synthetic WebActivity this$0
     * reference.
     */
    private static final ServiceWorkerClient SW_CLIENT =
            new ServiceWorkerClient() {
                @Override
                public WebResourceResponse shouldInterceptRequest(WebResourceRequest request) {
                    com.getcapacitor.WebViewLocalServer s = swServer;
                    return s != null ? s.shouldInterceptRequest(request) : null;
                }
            };

    /**
     * Last seen fontScale and night uiMode so onConfigurationChanged only updates what actually
     * changed.
     */
    private float lastFontScale = -1f;

    private int lastUiMode = -1;

    /**
     * A Google Maps short-link share resolved asynchronously during cold start, opened once
     * pageLoaded.
     */
    private String pendingResolvedLink;

    /**
     * Generation counter so an older slow Maps redirect resolution never overwrites a newer intent.
     */
    private int resolveGen;

    @Override
    public void onCreate(Bundle savedInstanceState) {
        registerPlugin(BarometerPlugin.class);
        registerPlugin(AppBridgePlugin.class);
        registerPlugin(RemindPlugin.class);
        // What the page opens with: the start page, or the link the app was opened with (below).
        // Given to Capacitor
        // as its start path, so it is the first and only page loaded (no start page loaded and then
        // replaced, which
        // would leave an entry for Back and could run the start page for a moment).
        String link = startLink(savedInstanceState);
        String posted = null;
        if (link != null) {
            CapConfig withStart = CapConfig.loadDefault(this);
            if (setStartPath(withStart, link.substring(LOCAL.length() - 1))) config = withStart;
            else posted = link; // (as before: loaded after the start page)
        }
        creating = true;
        super.onCreate(savedInstanceState);
        creating = false;
        // until the page has drawn: its background (light or dark as the phone is), not the
        // WebView's black or white
        Configuration cfg = getResources().getConfiguration();
        lastFontScale = cfg.fontScale;
        lastUiMode = cfg.uiMode & Configuration.UI_MODE_NIGHT_MASK;
        if (getBridge() != null) {
            WebView wv = getBridge().getWebView();
            wv.setBackgroundColor(
                    androidx.core.content.ContextCompat.getColor(this, R.color.app_background));
            // On Android 12+, if the user granted Approximate (COARSE) location without FINE,
            // Capacitor's default
            // BridgeWebChromeClient re-prompts Android's system dialog on every
            // launch/Locate/Start. Grant the WebView
            // origin immediately once COARSE is held.
            wv.setWebChromeClient(
                    new com.getcapacitor.BridgeWebChromeClient(getBridge()) {
                        @Override
                        public void onGeolocationPermissionsShowPrompt(
                                String origin,
                                android.webkit.GeolocationPermissions.Callback callback) {
                            if (androidx.core.content.ContextCompat.checkSelfPermission(
                                            WebActivity.this,
                                            android.Manifest.permission.ACCESS_COARSE_LOCATION)
                                    == android.content.pm.PackageManager.PERMISSION_GRANTED) {
                                callback.invoke(origin, true, false);
                                return;
                            }
                            super.onGeolocationPermissionsShowPrompt(origin, callback);
                        }
                    });
            getBridge()
                    .addWebViewListener(
                            new WebViewListener() {
                                @Override
                                public void onPageLoaded(WebView webView) {
                                    pageLoaded = true;
                                    String resolved = pendingResolvedLink;
                                    if (resolved != null) {
                                        pendingResolvedLink = null;
                                        openInWebView(resolved);
                                    }
                                }

                                // The page's renderer ended: Android took its memory while the app
                                // was out of sight, or it crashed
                                // (the tilted map's 3D is the heaviest part). Capacitor leaves it
                                // to the app, and Android then ends
                                // the whole app. Instead: the dead WebView out, and the screen made
                                // again, which opens what was
                                // open ('?resume=1', as after Android ended the app in the
                                // background).
                                @Override
                                public boolean onRenderProcessGone(
                                        WebView view,
                                        android.webkit.RenderProcessGoneDetail detail) {
                                    if (view.getParent() instanceof android.view.ViewGroup)
                                        ((android.view.ViewGroup) view.getParent())
                                                .removeView(view);
                                    view.destroy();
                                    pageDead = true;
                                    RemindPlugin.pageGone(getBridge());
                                    if (isFinishing() || isDestroyed()) return true;
                                    boolean inSight =
                                            getLifecycle()
                                                    .getCurrentState()
                                                    .isAtLeast(
                                                            androidx.lifecycle.Lifecycle.State
                                                                    .STARTED);
                                    android.util.Log.i(
                                            "Santiago",
                                            "renderer gone ("
                                                    + (detail.didCrash()
                                                            ? "crashed"
                                                            : "ended by Android")
                                                    + ", "
                                                    + (inSight ? "in sight" : "out of sight")
                                                    + ")");
                                    if (!inSight) {
                                        remakeOnStart = true;
                                        return true;
                                    }
                                    long now = android.os.SystemClock.elapsedRealtime();
                                    goneTwice = goneAt != 0 && now - goneAt < 60_000;
                                    goneAt = now;
                                    recreate();
                                    return true;
                                }
                            });
        }

        // Static non-capturing ServiceWorkerClient so sw.js registration/updates reach Capacitor's
        // local server without
        // retaining a destroyed WebActivity across recreations (sw.ts itself bypasses
        // https://localhost interception).
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N && getBridge() != null) {
            swServer = getBridge().getLocalServer();
            if (!swClientSet) {
                swClientSet = true;
                ServiceWorkerController.getInstance().setServiceWorkerClient(SW_CLIENT);
            }
        }

        // Route Android Back button/gesture through the web app's LAYERS history stack
        // (apps/web/src/layers.ts) so overlays, sheets, Settings, 3D stations and AR close cleanly.
        getOnBackPressedDispatcher()
                .addCallback(
                        this,
                        new OnBackPressedCallback(true) {
                            @Override
                            public void handleOnBackPressed() {
                                WebView webView =
                                        getBridge() != null ? getBridge().getWebView() : null;
                                if (!pageDead && webView != null && webView.canGoBack()) {
                                    webView.goBack();
                                } else {
                                    // The compatibility map sits above the native planner. Return
                                    // to
                                    // the same journey and viewport after the last web sheet
                                    // closes.
                                    finish();
                                }
                            }
                        });

        if (posted != null && getBridge() != null) {
            WebView webView = getBridge().getWebView();
            String later = posted;
            webView.post(() -> webView.loadUrl(later));
        }
    }

    /**
     * The address the app opens with, or null (the start page): - started again by Android after it
     * ended the app in the background (or for a change of the phone's settings the app does not
     * take as it runs): '?resume=1', and the page opens what was open (src/app/resume.ts), as a
     * browser's tab would, instead of the bare map; with '&nofollow=1' after "Stop following" was
     * pressed on the trip's notification meanwhile (RemindReceiver); the same for a reminder or the
     * trip's notification tapped while the app no longer ran (RemindPlugin.openApp); - opened from
     * a shared journey's link, a shortcut or a shared place: that (localLink). Not when Android
     * starts the app with the intent it first came with (from Recents): that was seen, and the page
     * opens as it was left.
     */
    private String startLink(Bundle savedInstanceState) {
        android.content.SharedPreferences remind =
                getSharedPreferences(RemindPlugin.PREFS, MODE_PRIVATE);
        boolean stopped = remind.getBoolean(RemindPlugin.STOPPED, false);
        if (stopped) remind.edit().remove(RemindPlugin.STOPPED).apply();
        // a link that came while the page was dead: that, as if the app had been started with it
        if (pendingLink != null) {
            String l = pendingLink;
            pendingLink = null;
            goneTwice = false;
            return l;
        }
        boolean loop = goneTwice && android.os.SystemClock.elapsedRealtime() - goneAt < 60_000;
        goneTwice = false; // (read once: a later start, minutes on, opens what was open again)
        if (savedInstanceState != null && loop)
            return null; // (the renderer ended twice in a minute: not again what it ended on)
        if (savedInstanceState != null) return LOCAL + "?resume=1" + (stopped ? "&nofollow=1" : "");
        // (from Recents, Android gives the intent the task first came with again, a notification's
        // too: seen already)
        if ((getIntent().getFlags() & Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) != 0) return null;
        // a reminder or the trip's notification tapped while the app no longer ran: what was open,
        // the trip it is about
        if (getIntent().getBooleanExtra(RemindPlugin.RESUME, false))
            return LOCAL + "?resume=1" + (stopped ? "&nofollow=1" : "");
        if (resolveMapsShareAsync(getIntent())) return null;
        return localLink(getIntent());
    }

    @Override
    public void onStart() {
        super.onStart();
        if (remakeOnStart) {
            remakeOnStart = false;
            recreate(); // (opens what was open: '?resume=1')
        }
    }

    @Override
    public void onDestroy() {
        if (getBridge() != null && swServer == getBridge().getLocalServer()) swServer = null;
        super.onDestroy();
    }

    /**
     * Capacitor's start path on its config read from capacitor.config.json (which has no other way
     * to give it).
     */
    private static boolean setStartPath(CapConfig config, String path) {
        try {
            java.lang.reflect.Field f = CapConfig.class.getDeclaredField("startPath");
            f.setAccessible(true);
            f.set(config, path);
            return true;
        } catch (Exception e) {
            return false;
        }
    }

    /**
     * The phone's font size or night mode changed (AndroidManifest: fontScale/uiMode taken here
     * without restart).
     */
    @Override
    public void onConfigurationChanged(Configuration config) {
        super.onConfigurationChanged(config);
        if (pageDead) return;
        WebView webView = getBridge() != null ? getBridge().getWebView() : null;
        if (webView == null) return;
        int uiMode = config.uiMode & Configuration.UI_MODE_NIGHT_MASK;
        if (uiMode != lastUiMode) {
            lastUiMode = uiMode;
            webView.setBackgroundColor(
                    androidx.core.content.ContextCompat.getColor(this, R.color.app_background));
        }
        if (config.fontScale != lastFontScale) {
            lastFontScale = config.fontScale;
            webView.getSettings().setTextZoom(Math.round(config.fontScale * 100));
            webView.postDelayed(
                    () -> {
                        if (!pageDead)
                            webView.evaluateJavascript("dispatchEvent(new Event('resize'))", null);
                    },
                    300);
        }
    }

    @Override
    protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        if (creating || (intent.getFlags() & Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) != 0)
            return; // (read in onCreate)
        if (resolveMapsShareAsync(intent)) return;
        openInWebView(localLink(intent));
    }

    private void openInWebView(String link) {
        if (link == null || getBridge() == null) return;
        resolveGen++;
        pendingResolvedLink = null;
        // (the page is dead: the screen made again as the app shows opens it, onStart)
        if (pageDead) {
            pendingLink = link;
            return;
        }
        WebView webView = getBridge().getWebView();
        // (the first page not loaded yet, the app just started again by Android: this one in its
        // place)
        if (!pageLoaded) {
            webView.loadUrl(
                    link); // (on the main thread already: the first load is replaced at once)
            return;
        }
        // Bare site URL with no fragment while already loaded: no-op instead of reloading the whole
        // app
        if (LOCAL.equals(link)) return;
        // Dispatch fragment intents directly through LAYERS.replaceAddress (window.__openAppLink)
        // so warm shortcuts,
        // widget taps, and shares replace open layers cleanly without pushing zombie WebView Back
        // entries.
        String js;
        if (link.startsWith(LOCAL + "#")) {
            String hash = JSONObject.quote(link.substring(LOCAL.length()));
            js =
                    "if(typeof window.__openAppLink==='function'){window.__openAppLink("
                            + hash
                            + ");}"
                            + "else{if(location.hash==="
                            + hash
                            + ")history.replaceState(null,'',location.pathname+location.search);location.hash="
                            + hash
                            + ";}";
        } else {
            String quoted = JSONObject.quote(link);
            js =
                    "if(location.href==="
                            + quoted
                            + ")history.replaceState(null,'',location.pathname);location.replace("
                            + quoted
                            + ");";
        }
        webView.post(() -> {
            if (!pageDead) webView.evaluateJavascript(js, null);
        });
    }

    /**
     * Shortened Google Maps share links (e.g. "Dropped pin\nhttps://maps.app.goo.gl/...") carry no
     * coordinates until the 3xx Location redirect is followed. Resolve off the UI thread (<= 2.5 s)
     * and deliver the expanded URL.
     */
    private boolean resolveMapsShareAsync(Intent intent) {
        if (intent == null || !Intent.ACTION_SEND.equals(intent.getAction())) return false;
        CharSequence rawText = intent.getCharSequenceExtra(Intent.EXTRA_TEXT);
        if (rawText == null) return false;
        String text = rawText.toString();
        // Keep embedded Santiago journey links taking precedence over place shares
        if (embeddedJourneyLink(text) != null) return false;
        String shortUrl = shortMapsUrl(text);
        if (shortUrl == null) return false;
        CharSequence rawSub = intent.getCharSequenceExtra(Intent.EXTRA_SUBJECT);
        String title = rawSub == null ? null : rawSub.toString();
        final int gen = ++resolveGen;
        pendingResolvedLink = null;
        Thread t =
                new Thread(
                        () -> {
                            String resolved = followShortRedirect(shortUrl);
                            // Prepend expanded URL so trimLen(4000) never truncates coordinates on
                            // long shared messages
                            String fullText =
                                    resolved != null && !resolved.equals(shortUrl)
                                            ? resolved + "\n" + text
                                            : text;
                            String link = shareLink(title, fullText);
                            runOnUiThread(() -> {
                                if (gen != resolveGen) return;
                                if (pageDead || isChangingConfigurations()) {
                                    pendingLink = link;
                                    return;
                                }
                                if (isFinishing() || isDestroyed()) return;
                                if (pageLoaded) openInWebView(link);
                                else pendingResolvedLink = link;
                            });
                        },
                        "maps-short-resolve");
        t.setDaemon(true);
        t.start();
        return true;
    }

    private static final java.util.regex.Pattern SHORT_MAPS =
            java.util.regex.Pattern.compile(
                    "https://(?:maps\\.app\\.goo\\.gl|goo\\.gl/maps)/[^\\s<>\"]+");
    private static final java.util.regex.Pattern ALLOWED_MAPS_HOST =
            java.util.regex.Pattern.compile(
                    "^(?:maps\\.app\\.goo\\.gl|goo\\.gl|(?:www\\.|maps\\.|consent\\.)?google\\.[a-z]{2,3}(?:\\.[a-z]{2})?)$",
                    java.util.regex.Pattern.CASE_INSENSITIVE);
    private static final java.util.regex.Pattern CONSENT_HOST =
            java.util.regex.Pattern.compile(
                    "^consent\\.google\\.[a-z]{2,3}(?:\\.[a-z]{2})?$",
                    java.util.regex.Pattern.CASE_INSENSITIVE);

    private static boolean isAllowedMapsHost(String host) {
        return host != null && ALLOWED_MAPS_HOST.matcher(host).matches();
    }

    static String shortMapsUrl(String text) {
        if (text == null) return null;
        java.util.regex.Matcher m = SHORT_MAPS.matcher(text);
        return m.find() ? stripTrailingPunct(m.group()) : null;
    }

    private static String followShortRedirect(String startUrl) {
        String current = startUrl;
        long deadline = android.os.SystemClock.elapsedRealtime() + 2500L;
        for (int hop = 0; hop < 4; hop++) {
            long rem = deadline - android.os.SystemClock.elapsedRealtime();
            if (rem <= 50L) break;
            java.net.HttpURLConnection conn = null;
            try {
                java.net.URL u = new java.net.URL(current);
                if (!"https".equalsIgnoreCase(u.getProtocol()) || !isAllowedMapsHost(u.getHost()))
                    break;
                int timeout = (int) Math.min(2000L, rem);
                conn = (java.net.HttpURLConnection) u.openConnection();
                conn.setInstanceFollowRedirects(false);
                conn.setConnectTimeout(timeout);
                conn.setReadTimeout(timeout);
                conn.setRequestMethod("GET");
                conn.setRequestProperty("User-Agent", "Mozilla/5.0");
                int code = conn.getResponseCode();
                if (code >= 300 && code < 400) {
                    String loc = conn.getHeaderField("Location");
                    if (loc == null || loc.isEmpty()) break;
                    java.net.URL next = new java.net.URL(u, loc);
                    if (!"https".equalsIgnoreCase(next.getProtocol())
                            || !isAllowedMapsHost(next.getHost())) break;
                    current = next.toString();
                    Uri parsed = Uri.parse(current);
                    if (parsed.getHost() != null
                            && CONSENT_HOST.matcher(parsed.getHost()).matches()) {
                        String cont = parsed.getQueryParameter("continue");
                        if (cont != null && cont.startsWith("https://")) {
                            Uri contUri = Uri.parse(cont);
                            if (isAllowedMapsHost(contUri.getHost())) return cont;
                        }
                        break;
                    }
                    if (current.contains("/maps/place/")
                            || current.contains("@")
                            || current.contains("?q=")) return current;
                    continue;
                }
                break;
            } catch (Exception ignored) {
                break;
            } finally {
                if (conn != null) conn.disconnect();
            }
        }
        return current;
    }

    private static String stripTrailingPunct(String url) {
        return url == null ? "" : url.replaceAll("[.,;:!?)'\"\\]]+$", "");
    }

    private static String trimLen(String s, int max) {
        return s == null || s.length() <= max ? s : s.substring(0, max);
    }

    private static String shareLink(String title, String text) {
        String t = trimLen(title, 500);
        String body = trimLen(text, 4000);
        return LOCAL
                + "#go=share"
                + (t != null ? "&title=" + Uri.encode(t) : "")
                + (body != null ? "&text=" + Uri.encode(body) : "");
    }

    /**
     * A link to a shared journey as the address of the app inside the APK, or null: https://<the
     * server>/s/Ab3dE6fG9h → https://localhost/#s=Ab3dE6fG9h
     * https://justmycode37.github.io/Santiago-de-Claude/#r=… → https://localhost/#r=…
     * https://justmycode37.github.io/Santiago-de-Claude/#go=home → https://localhost/#go=home
     * (res/xml/shortcuts.xml) A place shared from another app (the share sheet's text), or an
     * address tapped there (a geo: link), as '#go=share&title=…&text=…': the page finds the place
     * in it (src/shared-place.ts) and plans the trip there. geo:0,0?q=Kramgasse+49,+Bern →
     * https://localhost/#go=share&text=geo%3A0%2C0%3Fq%3D… Shared text with a journey's link in it
     * (one shared from this app, passed on): that journey. "Bern to Thun: … https://<the
     * server>/s/Ab3dE6fG9h" → https://localhost/#s=Ab3dE6fG9h
     */
    static String localLink(Intent intent) {
        if (intent == null) return null;
        if (Intent.ACTION_SEND.equals(intent.getAction())) {
            CharSequence text = intent.getCharSequenceExtra(Intent.EXTRA_TEXT);
            CharSequence subject = intent.getCharSequenceExtra(Intent.EXTRA_SUBJECT);
            String title = subject == null ? null : subject.toString();
            if (text == null && title == null) return null;
            // a journey shared from this app ("Bern to Thun: … https://<the server>/s/…",
            // passed on in a chat):
            // that journey, as its link opens (strip trailing sentence punctuation before matching)
            String journey = embeddedJourneyLink(text);
            if (journey != null) return journey;
            return shareLink(title, text == null ? null : text.toString());
        }
        if (!Intent.ACTION_VIEW.equals(intent.getAction())) return null;
        Uri u = intent.getData();
        if (u != null && "geo".equalsIgnoreCase(u.getScheme()))
            return shareLink(null, u.toString());
        return appLink(u);
    }

    /** A link in shared text. */
    private static final java.util.regex.Pattern LINK =
            java.util.regex.Pattern.compile("https://[^\\s<>\"]+");

    private static String embeddedJourneyLink(CharSequence text) {
        if (text == null) return null;
        java.util.regex.Matcher m = LINK.matcher(text);
        while (m.find()) {
            String journey = appLink(Uri.parse(stripTrailingPunct(m.group())));
            if (journey != null && journey.matches("[^#]*#(s|r|journey)=.*")) return journey;
        }
        return null;
    }

    /**
     * A link of this app's (a shared journey, the web app's address) as the app's address inside
     * the APK, or null.
     */
    static String appLink(Uri u) {
        if (u == null || u.getHost() == null) return null;
        String host = u.getHost(), path = u.getPath() == null ? "" : u.getPath();
        if (ShareLinksKt.isServers(host, u.getPort()) && path.matches("/s/[0-9A-Za-z]{10}/?")) {
            return LOCAL + "#s=" + path.replaceAll("^/s/|/$", "");
        }
        if (host.equals("justmycode37.github.io") && path.startsWith("/Santiago-de-Claude")) {
            String frag = u.getEncodedFragment();
            return frag == null || frag.isEmpty() ? LOCAL : LOCAL + "#" + frag;
        }
        return null;
    }
}
