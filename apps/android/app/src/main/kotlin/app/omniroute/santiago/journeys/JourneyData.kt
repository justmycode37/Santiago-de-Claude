package app.omniroute.santiago.journeys

import android.content.Context
import android.content.res.AssetManager
import app.omniroute.santiago.openPublic
import java.io.IOException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONObject

/** Call at app startup. Both optional tables are local, with defaults for a missing asset. */
fun initJourneyData(context: Context) = JourneyData.load(context.applicationContext.assets)

/** The shelter table, or why it is not there yet. */
internal sealed interface ShelterLoad {
    /** Not asked yet, or being read. Minutes outside are not known. */
    data object Pending : ShelterLoad

    /** Reading failed. It is asked again after [retryAt] (elapsed ms). */
    data class Failed(val retryAt: Long) : ShelterLoad

    /** The app was built without shelter data. Asking again cannot help. */
    data object Missing : ShelterLoad

    data class Ready(val shelters: Map<String, Shelter>) : ShelterLoad
}

internal object JourneyData {
    /** Same as the web page: a failed read is asked again after one minute. */
    const val RETRY_MS = 60_000L
    /** Same as the web page: a plan waits at most this long for the shelter table. */
    const val PLAN_WAIT_MS = 4_000L

    @Volatile
    var colors: Map<String, Map<String, String>> = emptyMap()
        private set

    private val state = MutableStateFlow<ShelterLoad>(ShelterLoad.Pending)
    /** Observe this in UI so minutes outside are worked out again once the table arrives. */
    val shelterLoad: StateFlow<ShelterLoad> = state.asStateFlow()
    /** The table once it is read, otherwise null: then nothing about roofs is known. */
    val knownShelters: Map<String, Shelter>?
        get() = (state.value as? ShelterLoad.Ready)?.shelters

    /** Kept for callers and tests that want a map. Empty until the table is read. */
    val shelters: Map<String, Shelter>
        get() = knownShelters ?: emptyMap()

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    @Volatile private var colorSource: (() -> Map<String, Map<String, String>>)? = null
    @Volatile private var colorTask: Job? = null
    @Volatile private var shelterTask: Job? = null
    @Volatile private var source: (suspend () -> Map<String, Shelter>?)? = null
    /** Elapsed time, replaceable in tests. */
    @Volatile internal var clock: () -> Long = { System.nanoTime() / 1_000_000 }

    /** Registers asset readers without starting disk IO during cold start. */
    @Synchronized
    fun register(assets: AssetManager) {
        if (colorSource == null) colorSource = { readColors(assets) }
        if (source == null) source = { readShelters(assets) }
    }

    /** Starts reading line colors once, off the main thread. */
    @Synchronized
    fun ensureColors(): Job? {
        colorTask?.let {
            return it
        }
        val read = colorSource ?: return null
        return scope.launch { colors = read() }.also { colorTask = it }
    }

    @Synchronized
    fun load(assets: AssetManager) {
        register(assets)
        ensureColors()
        ensureShelters()
    }

    /** Starts reading the shelter table unless it is read, being read, missing, or failed within the cooldown. */
    @Synchronized
    fun ensureShelters(): Job? {
        shelterTask
            ?.takeIf { it.isActive }
            ?.let {
                return it
            }
        val read = source ?: return null
        when (val s = state.value) {
            is ShelterLoad.Ready,
            ShelterLoad.Missing -> return null
            is ShelterLoad.Failed -> if (clock() < s.retryAt) return null
            ShelterLoad.Pending -> Unit
        }
        state.value = ShelterLoad.Pending
        return scope
            .launch {
                state.value =
                    try {
                        read()?.let { ShelterLoad.Ready(it) } ?: ShelterLoad.Missing
                    } catch (e: kotlinx.coroutines.CancellationException) {
                        throw e
                    } catch (_: Exception) {
                        ShelterLoad.Failed(clock() + RETRY_MS)
                    }
            }
            .also { shelterTask = it }
    }

    /** Waits for colors and, when [shelters], for the shelter table (at most [PLAN_WAIT_MS]). */
    suspend fun await(shelters: Boolean = true) {
        (ensureColors() ?: colorTask)?.join()
        if (!shelters) return
        val task = ensureShelters() ?: shelterTask
        withTimeoutOrNull(PLAN_WAIT_MS) { task?.join() }
    }

    /** For tests: a shelter source without Android assets, and a fresh state. */
    @Synchronized
    internal fun resetForTest(read: (suspend () -> Map<String, Shelter>?)?, now: () -> Long) {
        shelterTask?.cancel()
        shelterTask = null
        source = read
        clock = now
        state.value = ShelterLoad.Pending
    }

    /** For tests: the table as if it had been read. */
    internal fun setShelters(shelters: Map<String, Shelter>?) {
        state.value = if (shelters == null) ShelterLoad.Pending else ShelterLoad.Ready(shelters)
    }

    private fun readColors(assets: AssetManager): Map<String, Map<String, String>> =
        try {
            // The generated operator table is shared with the web build.
            val table = JSONObject(assets.open("line-colors.json").bufferedReader().use { it.readText() })
            table.keys().asSequence().associateWith { operator ->
                val entries = table.getJSONObject(operator)
                entries.keys().asSequence().associateWith { entries.getString(it) }
            }
        } catch (_: IOException) {
            emptyMap() // Lines still have the familiar fallback colors.
        } catch (_: org.json.JSONException) {
            emptyMap() // Allow a map to start with an unrecognised data format.
        }

    /**
     * Shelter data is packed in the site's hashed script. Read only the literal JSON and never execute it. Null when
     * the build has no such file; throws when it cannot be read or parsed.
     */
    private fun readShelters(assets: AssetManager): Map<String, Shelter>? {
        val script = openPublic({ assets.open(it) }, { assets.list(it) }, ::shelterScript) ?: return null
        val js = script.bufferedReader().use { it.readText() }
        return parseShelterScript(js)
    }
}

internal fun shelterScript(names: List<String>): String? = names.firstOrNull {
    (it.startsWith("shelter-") || it == "shelter.js") && it.endsWith(".js")
}

internal fun parseShelterScript(js: String): Map<String, Shelter> {
    val json = js.substringAfter("window.SHELTER_DATA").substringAfter('=').trim().removeSuffix(";")
    return parseShelters(JSONObject(json).getString("s"))
}
