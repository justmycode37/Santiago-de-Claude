package app.omniroute.santiago.map.levels

import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.stations.StationGeometryUnavailable
import app.omniroute.santiago.stations.StationViewer
import org.json.JSONObject

/**
 * The levels of a station on the map in Rust (engine/rust/crates/rules/src/architecture/levels): what is drawn of them,
 * and which of them is shown. Asked as the station viewer is.
 */
internal object LevelRules {
    fun request(command: String, payload: JSONObject) = StationViewer(command, payload, operation = 131)

    /** What goes on without an answer: why there is none is in the log. */
    fun ask(command: String, payload: JSONObject): Any? =
        try {
            request(command, payload).result.takeUnless { it === JSONObject.NULL }
        } catch (e: StationGeometryUnavailable) {
            Rules.report("Levels", e.message.orEmpty())
            null
        }
}

internal fun JSONObject.number(key: String): Double? = if (isNull(key)) null else getDouble(key)
