package app.omniroute.santiago.storage

import android.content.Context
import android.content.SharedPreferences
import app.omniroute.santiago.DepartureBridge
import java.io.IOException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import org.json.JSONObject

/** Native-only preference keys kept in `santiago.shared` outside Classic WebView sync. */
internal const val NATIVE_LIQUID_GLASS_KEY = "native:liquid-glass"
internal const val NATIVE_GLASS_APPEARANCE_KEY = "native:glass-appearance"
internal val nativeKeys = setOf(NATIVE_LIQUID_GLASS_KEY, NATIVE_GLASS_APPEARANCE_KEY)

/**
 * The only calls to the old WebView origin are the first upgrade import and crossing the Classic boundary. Native
 * launches after that do not need it.
 */
internal class WebStorage(context: Context) {
    private val app = context.applicationContext
    private val prefs = context.getSharedPreferences("santiago.shared", Context.MODE_PRIVATE)
    // ExtensionStorage opens fares and sports SharedPreferences; only Classic reconciliation reads it.
    private val extras by lazy { ExtensionStorage(app) }
    private val syncLock = Mutex()
    // Held only around in-memory preference edits, so a native write on the
    // main thread can never fall between the re-check and the commit of an
    // import running on the IO pool.
    private val writeLock = Any()

    /**
     * A record that keeps failing (for example an oversized add-on file) must not cost a WebView and an error on every
     * launch. Leaving Classic again, or the next app version, retries it. Nothing is removed on either side.
     */
    val needsImport
        get() =
            (prefs.getInt("bridgeVersion", 0) != VERSION || prefs.getBoolean("visiting", false)) &&
                prefs.getInt(FAILURES, 0) < MAX_AUTOMATIC_RETRIES

    operator fun get(key: String): String? = prefs.getString(key, null)

    operator fun set(key: String, value: String?) {
        require(key in standardKeys)
        synchronized(writeLock) {
            if (get(key) == value) return
            prefs.edit().putString(key, value).putBoolean("changed:$key", true).apply()
        }
    }

    /** Reads a native-only boolean flag that is never overwritten or exported by Classic sync. */
    fun nativeFlag(key: String, default: Boolean = false): Boolean {
        return when (nativeValue(key)) {
            "1",
            "true" -> true
            "0",
            "false" -> false
            else -> default
        }
    }

    /** Persists a native-only boolean flag without touching Classic sync state or `app-settings`. */
    fun setNativeFlag(key: String, value: Boolean?) {
        setNativeValue(key, value?.let { if (it) "1" else "0" })
    }

    /** A native-only string, or null when it is missing or was stored as another type. */
    fun nativeValue(key: String): String? {
        require(key in nativeKeys)
        return runCatching { prefs.getString(key, null) }.getOrNull()
    }

    /** Persists a native-only string outside Classic sync state; null removes the key. */
    fun setNativeValue(key: String, encoded: String?) {
        require(key in nativeKeys)
        synchronized(writeLock) {
            val current = runCatching { prefs.getString(key, null) }.getOrNull()
            if (current == encoded && (encoded != null || !prefs.contains(key))) return
            prefs
                .edit()
                .apply {
                    if (encoded == null) remove(key) else putString(key, encoded)
                }
                .apply()
        }
    }

    fun json(key: String) = get(key)?.let { runCatching { JSONObject(it) }.getOrNull() } ?: JSONObject()

    suspend fun sync(context: Context, enteringWeb: Boolean): Boolean =
        withContext(Dispatchers.Main.immediate) {
            syncLock.withLock {
                // If launching Classic succeeds but the import/export fails, returning
                // must still retry the read, including after process death.
                if (enteringWeb) prefs.edit().putBoolean("visiting", true).remove(FAILURES).apply()
                val attempts = prefs.getInt(FAILURES, 0)
                val synced =
                    try {
                        ClassicStorage.exchange(context) { web, commit -> reconcile(web, enteringWeb, commit) }
                    } catch (e: CancellationException) {
                        throw e
                    } catch (_: Exception) {
                        false
                    }
                // A provider failure or a timeout may happen before reconcile gets
                // a snapshot. Count that attempt too, without double counting partial imports.
                if (!synced && !enteringWeb && prefs.getInt(FAILURES, 0) == attempts) {
                    prefs.edit().putInt(FAILURES, attempts + 1).apply()
                }
                synced
            }
        }

    private fun read(key: String) = if (key in extensionKeys) extras.read(key) else get(key)

    private data class Change(val key: String, val before: String?, val after: String?, val export: Boolean)

    /**
     * Reading an upgrade or returning from Classic is strictly read-only on the web side. Export only explicitly
     * changed fields when going there. Re-read native values after the asynchronous round trip so a late GPS fix, saved
     * place or settings change cannot be replaced by a stale read.
     */
    internal suspend fun reconcile(
        snapshot: Map<String, String?>,
        enteringWeb: Boolean,
        commit: suspend (Map<String, String?>) -> Boolean,
    ): Boolean {
        if (!snapshot.keys.containsAll(sharedKeys)) return false
        val web = classicView(snapshot)
        var complete = true
        val resolved =
            withContext(Dispatchers.IO) {
                sharedKeys.mapNotNull { key ->
                    try {
                        val local = read(key)
                        val input =
                            MergeInput(
                                local,
                                web[key],
                                get("local:$key"),
                                get("classic:$key"),
                                prefs.getBoolean("changed:$key", false),
                            )
                        val next = input.resolve(key)
                        val nativeChanged =
                            input.pending ||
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
        // Classic clears both MTB history keys. Otherwise it would show the
        // first version's rides again after a native delete.
        val legacyCleanup =
            if (
                patch.containsKey("ext:mtb:history2") &&
                    patch["ext:mtb:history2"] == null &&
                    snapshot[LEGACY_MTB_HISTORY] != null
            )
                mapOf(LEGACY_MTB_HISTORY to null)
            else emptyMap()
        val reminders = snapshot[DepartureBridge.KEY]
        val departure = if (enteringWeb) DepartureBridge.patch(app, reminders) else emptyMap()
        val changes = patch + legacyCleanup + departure
        if (changes.isNotEmpty() && !commit(changes)) return false
        if (enteringWeb) DepartureBridge.exported(app) else DepartureBridge.returned(app, reminders)
        return withContext(Dispatchers.IO) {
            // Some settings share one backing value (MTB speed and climb).
            // Check for intervening writes before applying any changes.
            val safe = resolved.filter { item ->
                item.key in standardKeys ||
                    runCatching { read(item.key) == item.before }.getOrDefault(false).also { if (!it) complete = false }
            }
            // Add-on stores are separate files: write them first. If the
            // process dies here, their changed fingerprint makes the next
            // run keep (and, if needed, export) the value just written.
            val stored = HashMap<String, String?>()
            for ((key, before, next) in safe) {
                if (key !in extensionKeys) continue
                try {
                    if (before != next) extras.write(key, next)
                    stored[key] = extras.read(key)
                } catch (_: Exception) {
                    complete = false
                }
            }
            synchronized(writeLock) {
                val edit = prefs.edit()
                for ((key, before, next, export) in safe) {
                    if (key in extensionKeys && key !in stored) continue
                    if (key in standardKeys) {
                        if (before != get(key)) {
                            complete = false
                            continue
                        }
                        if (before != next) edit.putString(key, next)
                    }
                    val webValue = if (key in patch) next else web[key]
                    edit.putString("classic:$key", webValue.fingerprint())
                    edit.putString("local:$key", (if (key in extensionKeys) stored[key] else next).fingerprint())
                    if (export && key !in patch) edit.putBoolean("changed:$key", true) else edit.remove("changed:$key")
                }
                edit.putBoolean("visiting", enteringWeb || !complete)
                if (complete) edit.putInt("bridgeVersion", VERSION).remove(FAILURES)
                else if (!enteringWeb) edit.putInt(FAILURES, prefs.getInt(FAILURES, 0) + 1)
                edit.commit() && complete
            }
        }
    }

    private companion object {
        const val VERSION = 4
        const val MAX_AUTOMATIC_RETRIES = 3
        // Per version: an update that can read more must try again.
        const val FAILURES = "importFailures:$VERSION"
    }
}
