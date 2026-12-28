package app.omniroute.santiago;

import static org.junit.Assert.*;

import android.content.Context;
import android.content.Intent;
import android.net.Uri;
import android.webkit.ServiceWorkerClient;
import android.webkit.ServiceWorkerController;
import android.webkit.ServiceWorkerWebSettings;

import com.getcapacitor.Bridge;

import org.junit.Test;
import org.junit.runner.RunWith;
import org.robolectric.Robolectric;
import org.robolectric.RobolectricTestRunner;
import org.robolectric.annotation.Config;
import org.robolectric.annotation.Implementation;
import org.robolectric.annotation.Implements;

@RunWith(RobolectricTestRunner.class)
@Config(sdk = 35, shadows = WebActivityTest.Workers.class)
public class WebActivityTest {
    // Robolectric lacks a system WebView provider for Capacitor's service worker hook.
    @Implements(ServiceWorkerController.class)
    public static class Workers {
        @Implementation
        protected static ServiceWorkerController getInstance() {
            return new ServiceWorkerController() {
                @Override
                public void setServiceWorkerClient(ServiceWorkerClient client) {}

                @Override
                public ServiceWorkerWebSettings getServiceWorkerWebSettings() {
                    return null;
                }
            };
        }
    }

    @org.junit.Before
    public void installWebView() {
        var webView = new android.content.pm.PackageInfo();
        webView.packageName = "com.google.android.webview";
        webView.versionName = "140.0";
        org.robolectric.shadows.ShadowWebView.setCurrentWebViewPackage(webView);
    }

    @Test
    public void launchLoadsLocalPageWithNativePlugins() throws Exception {
        try (var activity = Robolectric.buildActivity(WebActivity.class).setup()) {
            Bridge bridge = activity.get().getBridge();
            assertEquals("https://localhost", bridge.getAppUrl());
            for (String plugin : new String[] {"Remind", "Barometer", "AppBridge"}) {
                assertNotNull(plugin, bridge.getPlugin(plugin));
            }
            checkPage(bridge);
        }
    }

    @Test
    public void failedUpdateStartupReturnsToEmbeddedPage() throws Exception {
        Context app = org.robolectric.RuntimeEnvironment.getApplication();
        java.io.File dir = new java.io.File(app.getNoBackupFilesDir(), "web-updates/123/public");
        assertTrue(dir.mkdirs());
        java.nio.file.Files.writeString(
                new java.io.File(dir, "index.html").toPath(), "<head></head>broken");
        app.getSharedPreferences("web-updates-" + BuildConfig.VERSION_CODE, Context.MODE_PRIVATE)
                .edit()
                .putLong("next", 123)
                .commit();
        try (var activity = Robolectric.buildActivity(WebActivity.class).setup()) {
            assertEquals(dir.getAbsolutePath(), activity.get().getBridge().getServerBasePath());
            org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper())
                    .idleFor(java.time.Duration.ofSeconds(31));
            assertEquals("public", activity.get().getBridge().getServerBasePath());
            checkPage(activity.get().getBridge());
        }
    }

    static void checkPage(Bridge bridge) throws Exception {
        var response =
                bridge.getLocalServer()
                        .shouldInterceptRequest(
                                new android.webkit.WebResourceRequest() {
                                    public Uri getUrl() {
                                        return Uri.parse("https://localhost/");
                                    }

                                    public String getMethod() {
                                        return "GET";
                                    }

                                    public boolean isForMainFrame() {
                                        return true;
                                    }

                                    public boolean isRedirect() {
                                        return false;
                                    }

                                    public boolean hasGesture() {
                                        return false;
                                    }

                                    public java.util.Map<String, String> getRequestHeaders() {
                                        return java.util.Map.of();
                                    }
                                });
        assertEquals(200, response.getStatusCode());
        try (var index = response.getData()) {
            String html = new String(index.readAllBytes(), java.nio.charset.StandardCharsets.UTF_8);
            assertTrue(html.contains("window.Capacitor"));
            assertTrue(html.contains("android-bridge.js"));
            assertTrue(html.contains("maplibre-gl.mjs"));
        }
    }

    @Test
    public void sharedTripOpensInPackagedApp() {
        Intent intent =
                new Intent(Intent.ACTION_VIEW, Uri.parse(BuildConfig.ENGINE + "/s/a123456789"));
        try (var activity = Robolectric.buildActivity(WebActivity.class, intent).setup()) {
            assertEquals("https://localhost/#s=a123456789", activity.get().getBridge().getAppUrl());
        }
        assertNull(
                WebActivity.localLink(
                        new Intent(
                                Intent.ACTION_VIEW,
                                Uri.parse("https://example.com/s/a123456789"))));
        // another server on the same computer
        String host = Uri.parse(BuildConfig.ENGINE).getHost();
        assertNull(
                WebActivity.localLink(
                        new Intent(
                                Intent.ACTION_VIEW,
                                Uri.parse("https://" + host + ":1/s/a123456789"))));
    }
}
