package app.omniroute.santiago.storage

import android.content.Context
import android.content.SharedPreferences
import java.io.IOException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import org.json.JSONObject

/** The only calls to the old WebView origin are the first upgrade import and
 * crossing the Classic boundary. Native launches after that do not need it. */
internal class WebStorage(context: Context) {
    private val prefs = context.getSharedPreferences("santiago.shared", Context.MODE_PRIVATE)
    private val extras = ExtensionStorage(context.applicationContext)
    private val syncLock = Mutex()

    val needsImport get() = prefs.getInt("bridgeVersion", 0) != VERSION || prefs.getBoolean("visiting", false)
    operator fun get(key: String): String? = prefs.getString(key, null)

    operator fun set(key: String, value: String?) {
        require(key in standardKeys)
        if (get(key) == value) return
        prefs.edit().putString(key, value).putBoolean("changed:$key", true).apply()
    }

    fun json(key: String) = get(key)?.let { runCatching { JSONObject(it) }.getOrNull() } ?: JSONObject()

    suspend fun sync(context: Context, enteringWeb: Boolean): Boolean = withContext(Dispatchers.Main.immediate) {
        syncLock.withLock {
            // If launching Classic succeeds but the import/export fails, returning
            // must still retry the read, including after process death.
            if (enteringWeb) prefs.edit().putBoolean("visiting", true).apply()
            try {
                ClassicStorage.exchange(context) { web, commit -> reconcile(web, enteringWeb, commit) }
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                false
            }
        }
    }

    private fun read(key: String) = if (key in extensionKeys) extras.read(key) else get(key)

    private data class Change(val key: String, val before: String?, val after: String?, val export: Boolean)

    /**
     * Reading an upgrade or returning from Classic is strictly read-only on
     * the web side. Export only explicitly changed fields when going there.
     * Re-read native values after the asynchronous round trip so a late GPS
     * fix, saved place or settings change cannot be replaced by a stale read.
     */
    internal suspend fun reconcile(
        web: Map<String, String?>,
        enteringWeb: Boolean,
        commit: suspend (Map<String, String?>) -> Boolean,
    ): Boolean {
        if (!web.keys.containsAll(sharedKeys)) return false
        var complete = true
        val resolved = withContext(Dispatchers.IO) {
            sharedKeys.mapNotNull { key ->
                try {
                    val local = read(key)
                    val input = MergeInput(
                        local, web[key], get("local:$key"), get("classic:$key"),
                        prefs.getBoolean("changed:$key", false),
                    )
                    val next = input.resolve(key)
                    val nativeChanged = input.pending ||
                        if (input.lastLocal == null) local != null else input.lastLocal != local.fingerprint()
                    Change(key, local, next, nativeChanged && next != web[key])
                } catch (_: Exception) {
                    // A corrupt add-on must not prevent importing saved journeys.
                    complete = false
                    null
                }
            }
        }
        val patch = if (enteringWeb) resolved.filter { it.export }.associate { it.key to it.after } else emptyMap()
        if (patch.isNotEmpty() && !commit(patch)) return false
        return withContext(Dispatchers.IO) {
            val edit = prefs.edit()
            // Some settings share one backing value (MTB speed and climb).
            // Check for intervening writes before applying any changes.
            val safe = resolved.filter { item ->
                val same = runCatching { read(item.key) == item.before }.getOrDefault(false)
                if (!same) complete = false
                same
            }
            for ((key, before, next, export) in safe) {
                try {
                    if (before != next && key in extensionKeys) extras.write(key, next)
                } catch (_: Exception) {
                    complete = false
                    continue
                }
                if (key in standardKeys) {
                    if (before != get(key)) continue
                    if (before != next) edit.putString(key, next)
                }
                val webValue = if (key in patch) next else web[key]
                edit.putString("classic:$key", webValue.fingerprint())
                val stored = if (key in extensionKeys) extras.read(key) else next
                edit.putString("local:$key", stored.fingerprint())
                if (export && key !in patch) edit.putBoolean("changed:$key", true)
                else edit.remove("changed:$key")
            }
            edit.putBoolean("visiting", enteringWeb || !complete)
            if (complete) edit.putInt("bridgeVersion", VERSION)
            edit.commit() && complete
        }
    }

    private companion object { const val VERSION = 3 }
}
