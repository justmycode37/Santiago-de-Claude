package app.omniroute.santiago.journeys

import android.content.Context
import android.content.res.AssetManager
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import org.json.JSONObject
import java.io.IOException

/** Call at app startup. Both optional tables are local, with defaults for a missing asset. */
fun initJourneyData(context: Context) = JourneyData.load(context.applicationContext.assets)

internal object JourneyData {
    @Volatile var colors: Map<String, Map<String, String>> = emptyMap()
        private set
    @Volatile var shelters: Map<String, Shelter> = emptyMap()
        private set
    @Volatile private var task: Job? = null

    @Synchronized fun load(assets: AssetManager) {
        if (task != null) return
        task = CoroutineScope(Dispatchers.IO).launch {
            // The generated operator table is shared with the web build. Shelter data is packed
            // in the site's hashed script. Read only the literal JSON and never execute it.
            try {
                val table = JSONObject(assets.open("line-colors.json").bufferedReader().use { it.readText() })
                colors = table.keys().asSequence().associateWith { operator ->
                    val entries = table.getJSONObject(operator)
                    entries.keys().asSequence().associateWith { entries.getString(it) }
                }
            } catch (_: IOException) {
                // Lines still have the familiar fallback colors.
            } catch (_: org.json.JSONException) {
                // Allow a map to start with an unrecognised data format.
            }
            try {
                val file = assets.list("public")?.firstOrNull {
                    (it.startsWith("shelter-") || it == "shelter.js") && it.endsWith(".js")
                } ?: return@launch
                val js = assets.open("public/$file").bufferedReader().use { it.readText() }
                val json = js.substringAfter("window.SHELTER_DATA").substringAfter('=').trim().removeSuffix(";")
                shelters = parseShelters(JSONObject(json).getString("s"))
            } catch (_: IOException) {
                // Unknown boarding points count as open.
            } catch (_: org.json.JSONException) {
                // Unknown boarding points count as open.
            }
        }
    }

    suspend fun await() { task?.join() }
}
