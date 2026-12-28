package app.omniroute.santiago.journeys

import android.content.res.AssetManager
import java.io.IOException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import org.json.JSONObject

/** The line colours, a table in the app. */
internal object JourneyData {
    @Volatile
    var colors: Map<String, Map<String, String>> = emptyMap()
        private set

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    @Volatile private var colorSource: (() -> Map<String, Map<String, String>>)? = null
    @Volatile private var colorTask: Job? = null

    /** Registers the asset reader without starting disk IO during cold start. */
    @Synchronized
    fun register(assets: AssetManager) {
        if (colorSource == null) colorSource = { readColors(assets) }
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

    suspend fun awaitColors() {
        ensureColors()?.join()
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
}
