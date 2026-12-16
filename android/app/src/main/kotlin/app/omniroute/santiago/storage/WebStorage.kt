package app.omniroute.santiago.storage

import android.content.Context
import android.content.SharedPreferences
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import java.io.ByteArrayInputStream
import kotlin.coroutines.resume
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONArray
import org.json.JSONObject

/** The fields the native screens share with the previous APK. All other data,
 * including GPX imports, caches, consent and active reminders, stays untouched.
 * The bridge is used once on upgrade and at the boundary of the two activities.
 * A normal native launch and the entire planner need no web renderer. */
internal class WebStorage(context: Context) {
    private val prefs = context.getSharedPreferences("santiago.shared", Context.MODE_PRIVATE)
    private val origin = "https://localhost/"
    private val keys = setOf(
        "app-settings", "app-language", "theme", "onboarding", "app-extensions",
        "saved-places-v1", "saved-journeys-v1", "search-history-v1", "lastLocation",
    )
    val needsImport get() = !prefs.getBoolean("initialized", false) || prefs.getBoolean("visiting", false)
    operator fun get(key: String): String? = prefs.getString(key, null)

    operator fun set(key: String, value: String?) {
        require(key in keys)
        if (get(key) == value) return
        prefs.edit().putString(key, value).putBoolean("changed:$key", true).apply()
    }

    fun json(key: String) = get(key)?.let { runCatching { JSONObject(it) }.getOrNull() } ?: JSONObject()

    // Never replay a stale snapshot of a key we haven't changed. Failed migration
    // or low-storage writes are retried, preserving the authoritative original.
    suspend fun sync(context: Context, enteringWeb: Boolean): Boolean = withContext(Dispatchers.Main.immediate) {
        val changes = keys.filter { prefs.getBoolean("changed:$it", false) }.associateWith { get(it) }
        val patch = JSONObject().apply { changes.forEach { (k, v) -> put(k, v ?: JSONObject.NULL) } }
        val script = """
          (() => {
            try {
              if (location.origin !== 'https://localhost') return null;
              const patch = JSON.parse(${JSONObject.quote(patch.toString())});
              for (const [k,v] of Object.entries(patch))
                if (v === null) localStorage.removeItem(k); else localStorage.setItem(k,v);
              const result = {};
              for (const k of ${JSONArray(keys)}) result[k] = localStorage.getItem(k);
              return result;
            } catch (_) { return null; }
          })()
        """.trimIndent()
        val result = try { exchange(context, script) } catch (_: RuntimeException) { null }
        if (result == null || keys.any { !result.has(it) }) return@withContext false
        val editor = prefs.edit()
        for (key in keys) {
            if (key in changes) {
                if (changes[key] == get(key)) editor.remove("changed:$key")
            } else if (!prefs.getBoolean("changed:$key", false)) {
                editor.putString(key, if (result.isNull(key)) null else result.getString(key))
            }
        }
        editor.putBoolean("initialized", true).putBoolean("visiting", enteringWeb).apply()
        true
    }

    private suspend fun exchange(context: Context, script: String): JSONObject? {
        // A private, empty document at the original origin. No bridge objects,
        // network, permissions, frames, external scripts or navigable content.
        val web = WebView(context)
        return try {
            web.settings.apply {
                domStorageEnabled = true
                javaScriptEnabled = true
                allowContentAccess = false
                allowFileAccess = false
                blockNetworkLoads = true
            }
            withTimeoutOrNull(4500) {
                suspendCancellableCoroutine { continuation ->
                    web.webViewClient = object : WebViewClient() {
                        override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest) = true
                        override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest) =
                            WebResourceResponse("text/plain", "utf-8", ByteArrayInputStream(byteArrayOf()))
                        override fun onRenderProcessGone(view: WebView, detail: android.webkit.RenderProcessGoneDetail): Boolean {
                            if (continuation.isActive) continuation.resume(null)
                            return true
                        }
                        override fun onPageFinished(view: WebView, url: String) {
                            if (!continuation.isActive || url != origin) return
                            view.evaluateJavascript(script) { raw ->
                                if (continuation.isActive) continuation.resume(runCatching { JSONObject(raw) }.getOrNull())
                            }
                        }
                    }
                    web.loadDataWithBaseURL(origin, "<!doctype html><title></title>", "text/html", "UTF-8", null)
                }
            }
        } finally {
            web.destroy()
        }
    }
}
