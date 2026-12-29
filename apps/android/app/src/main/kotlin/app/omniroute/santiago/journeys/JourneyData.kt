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
    var colors: LineTable = emptyMap()
        private set

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    @Volatile private var colorSource: (() -> LineTable)? = null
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

    internal fun readColors(assets: AssetManager): LineTable =
        try {
            val table = JSONObject(assets.open("line-colors.json").bufferedReader().use { it.readText() })
            val palette =
                table.getJSONObject("palette").mapValues { c ->
                    LineColors(
                        c.getString("bg"),
                        c.getString("fg"),
                        c.getString("line"),
                        c.getString("dline"),
                        c.getString("edge"),
                        c.getString("dedge"),
                    )
                }
            val operators = table.getJSONObject("operators")
            operators.mapValues { entries ->
                entries.keys().asSequence().associateWith { ref ->
                    val rows = entries.getJSONArray(ref)
                    List(rows.length()) { i ->
                        val row = rows.getJSONObject(i)
                        val color =
                            palette[row.getString("color")] ?: throw org.json.JSONException("Unknown line colour")
                        val ends = row.optJSONArray("ends")?.let { a -> List(a.length()) { a.getString(it) } }
                        LineChoice(color, ends.orEmpty())
                    }
                }
            }
        } catch (_: IOException) {
            emptyMap() // Lines still have the familiar fallback colors.
        } catch (_: org.json.JSONException) {
            emptyMap() // Allow a map to start with an unrecognised data format.
        }

    private inline fun <T> JSONObject.mapValues(read: (JSONObject) -> T) =
        keys().asSequence().associateWith { read(getJSONObject(it)) }
}
