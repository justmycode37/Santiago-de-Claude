package app.omniroute.santiago.storage

import android.content.Context
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewOutcomeReceiver
import androidx.webkit.WebViewStartUpConfig
import androidx.webkit.WebViewStartUpResult
import androidx.webkit.WebViewStartupException
import java.io.ByteArrayInputStream
import kotlin.coroutines.resume
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.asExecutor
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONArray
import org.json.JSONObject

/**
 * Loads an empty, private document at the previous APK's origin. This is a local storage adapter only. No network,
 * bridge objects, files or navigation. Bounded messages keep even a large imported GPX below Android's IPC limits.
 */
internal object ClassicStorage {
    private const val ORIGIN = "https://localhost/"
    private const val CHUNK = 64 * 1024
    private const val MAX_PAYLOAD = 12 * 1024 * 1024

    private val startup = ClassicStartup()
    val ready
        get() = startup.ready

    // Initialize only on first import or a Classic handoff. Creating the first
    // WebView synchronously inside the button listener can time out input dispatch.
    internal suspend fun prepare(context: Context): Boolean = startup.await { complete ->
        WebViewCompat.startUpWebView(
            context.applicationContext,
            WebViewStartUpConfig.Builder(Dispatchers.IO.asExecutor()).build(),
            object : WebViewOutcomeReceiver<WebViewStartUpResult, WebViewStartupException> {
                override fun onResult(result: WebViewStartUpResult) = complete(true)

                override fun onError(error: WebViewStartupException) = complete(false)
            },
        )
    }

    suspend fun exchange(
        context: Context,
        use: suspend (Map<String, String?>, suspend (Map<String, String?>) -> Boolean) -> Boolean,
    ): Boolean {
        if (!prepare(context)) return false
        val web = WebView(context)
        return try {
            web.settings.apply {
                domStorageEnabled = true
                javaScriptEnabled = true
                allowContentAccess = false
                allowFileAccess = false
                blockNetworkLoads = true
            }
            val loaded =
                withTimeoutOrNull(6000) {
                    suspendCancellableCoroutine { continuation ->
                        web.webViewClient =
                            object : WebViewClient() {
                                override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest) = true

                                override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest) =
                                    WebResourceResponse("text/plain", "utf-8", ByteArrayInputStream(byteArrayOf()))

                                override fun onRenderProcessGone(
                                    view: WebView,
                                    detail: RenderProcessGoneDetail,
                                ): Boolean {
                                    if (continuation.isActive) continuation.resume(false)
                                    return true
                                }

                                override fun onPageFinished(view: WebView, url: String) {
                                    if (continuation.isActive && url == ORIGIN) continuation.resume(true)
                                }
                            }
                        web.loadDataWithBaseURL(ORIGIN, "<!doctype html><title></title>", "text/html", "UTF-8", null)
                    }
                }
            if (loaded != true) return false
            val values = withTimeoutOrNull(12_000) { web.readSnapshot() } ?: return false
            use(values) { patch ->
                withTimeoutOrNull(12_000) { web.writePatch(patch) } ?: false
            }
        } finally {
            web.destroy()
        }
    }

    private suspend fun WebView.js(script: String): String? = suspendCancellableCoroutine { c ->
        evaluateJavascript(script) { if (c.isActive) c.resume(it) }
    }

    internal val readScript
        get() =
            """
        (() => {
          try {
            if (location.origin !== 'https://localhost') return null;
            window.before = Object.create(null);
            for (const key of ${JSONArray(readKeys)}) before[key] = localStorage.getItem(key);
            window.wire = JSON.stringify(before);
            window.patch = '';
            return wire.length;
          } catch (_) { return null; }
        })()
    """
                .trimIndent()

    private suspend fun WebView.readSnapshot(): Map<String, String?>? {
        val size = js(readScript)?.toIntOrNull()?.takeIf { it in 1..MAX_PAYLOAD } ?: return null
        val buffer = StringBuilder(size)
        while (buffer.length < size) {
            val i = buffer.length
            // Never end a part inside a surrogate pair: WebView's result
            // conversion would turn each half into U+FFFD and corrupt emoji
            // in place names, hike names or notes.
            val encoded = js(chunkScript(i)) ?: return null
            val part = JSONObject(encoded).getString("part")
            if (part.isEmpty()) return null
            buffer.append(part)
        }
        return withContext(Dispatchers.Default) {
            val obj = JSONObject(buffer.toString())
            readKeys
                .filter { it in sharedKeys || obj.has(it) }
                .associateWith { key ->
                    require(obj.has(key))
                    if (obj.isNull(key)) null else obj.getString(key)
                }
        }
    }

    internal fun chunkScript(start: Int) =
        """
        (() => {
          let end = Math.min($start + $CHUNK, wire.length);
          if (end < wire.length && end > $start + 1 && (wire.charCodeAt(end - 1) & 0xFC00) === 0xD800) end--;
          return {part: wire.slice($start, end)};
        })()
    """
            .trimIndent()

    // Test and commit in the same JavaScript turn. A full quota or an edit in
    // another WebView must leave the old records in place. Removing all edited
    // keys before rollback makes room for their original, already-fitting values.
    internal val commitScript =
        """
        (() => {
          let keys = [];
          try {
            if (location.origin !== 'https://localhost') return false;
            const data = JSON.parse(patch);
            const touched = Object.keys(data);
            if (touched.some(k => !(k in before) || localStorage.getItem(k) !== before[k])) return false;
            keys = touched;
            for (const k of keys) if (data[k] === null) localStorage.removeItem(k);
            for (const k of keys) if (data[k] !== null) localStorage.setItem(k, data[k]);
            return true;
          } catch (_) {
            for (const k of keys) localStorage.removeItem(k);
            for (const k of keys) if (before[k] !== null) localStorage.setItem(k, before[k]);
            return false;
          }
        })()
        """
            .trimIndent()

    private suspend fun WebView.writePatch(patch: Map<String, String?>): Boolean {
        require(readKeys.containsAll(patch.keys))
        val text =
            withContext(Dispatchers.Default) {
                JSONObject().apply { patch.forEach { (k, v) -> put(k, v ?: JSONObject.NULL) } }.toString()
            }
        if (text.length > MAX_PAYLOAD) return false
        var start = 0
        while (start < text.length) {
            var end = minOf(start + CHUNK, text.length)
            if (end < text.length && text[end - 1].isHighSurrogate()) end--
            val part = JSONObject.quote(text.substring(start, end))
            if (js("(window.patch += $part, patch.length)")?.toIntOrNull() != end) return false
            start = end
        }
        return js(commitScript) == "true"
    }
}
