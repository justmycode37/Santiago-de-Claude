package app.omniroute.santiago.stations

import androidx.compose.ui.geometry.Size
import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import org.json.JSONArray
import org.json.JSONObject

/** A station or a part of it as the file reader of the rules answers it: its fields under their names. */
private fun record(v: Any?): Any? =
    when (v) {
        is XY -> record(listOf(v.x, v.y))
        is XYL -> record(listOf(v.x, v.y, v.level))
        is StationSolid.P3 -> record(listOf(v.x, v.y, v.z))
        is Station3D.Height -> record(listOf(v.level, v.z))
        is Enum<*> -> v.name.lowercase()
        is DoubleArray -> JSONArray(v)
        is IntArray -> JSONArray(v)
        is List<*> -> JSONArray(v.map(::record))
        null,
        is String,
        is Number,
        is Boolean -> v
        else ->
            v.javaClass.declaredFields
                .filterNot { '$' in it.name || it.type == StationRules::class.java || it.type == Map::class.java }
                .fold(JSONObject()) { row, field ->
                    field.isAccessible = true
                    row.put(field.name, record(field[v]))
                }
    }

/** The heights of made-up floors. A copied model would keep those of the original. */
internal fun List<Station3D.Level>.heights() = map { Station3D.Height(it.id, it.z) }

/** A station that a test has made up or changed, open at the rules as a published one is. */
internal fun Station3D.Model.open(solid: StationSolid? = null): Station3D.Model {
    val load = JSONObject().put("model", record(this)).put("solid", record(solid))
    val answer = Rules.ask(RuleName.WAYS, JSONObject().put("load", load)) as? JSONObject
    return opened(answer?.getLong("id"))
}

/** Whether a wall hides a name at [at] from somebody at [eye] on the floor [level], as the shared viewer tells. */
internal fun StationWalk.hides(eye: XY, at: XY, level: Double): Boolean {
    val height = model.z(level) + 1.6
    fun row(vararg values: Double) = JSONArray(values.toList())
    val view =
        JSONObject()
            // (from straight above, 400 m wide)
            .put("matrix", row(.005, .0, .0, .0, .0, .0, .0, .0, .0, -.005, .0, .0, .0, .0, .0, 1.0))
            .put("size", row(1000.0, 1000.0))
            .put(
                "eye",
                JSONObject()
                    .put("at", row(eye.x, height, -eye.y))
                    .put("floor", model.z(level))
                    .put("station", model.drawn())
                    .put("route", route.viewerData(model)),
            )
    val name = DisplayLabel("", "", "", at.x, height, -at.y, level, kind = "place", priority = 70)
    return StationLabels(listOf(name), model) { Size(10f, 10f) }.place(view).isEmpty()
}
