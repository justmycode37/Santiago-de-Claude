package app.omniroute.santiago.stations

import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import org.json.JSONArray
import org.json.JSONObject

internal class StationGeometryUnavailable(reason: String = "no answer") :
    IllegalStateException("The station geometry: $reason")

private fun geometry(question: JSONObject): Any =
    Rules.ask(RuleName.ARCHITECTURE, question) ?: throw StationGeometryUnavailable()

/** Counterclockwise triangles in station metres. */
internal class StationFace(json: JSONObject) {
    val triangles = json.getJSONArray("triangles").let { a -> FloatArray(a.length()) { a.getDouble(it).toFloat() } }
}

/** A building, courtyard or platform by itself. */
internal fun stationPolygon(outer: List<XY>, holes: List<List<XY>> = emptyList()): StationFace {
    val rings = (listOf(outer) + holes).array { it.coordinates() }
    return StationFace(geometry(JSONObject().put("polygon", rings)) as JSONObject)
}

/** The walls of every floor with gaps where one walks through. */
internal fun stationWalls(model: Station3D.Model): Map<Double, List<List<XY>>> {
    val floors = geometry(JSONObject().put("walls", model.drawn())) as JSONArray
    fun JSONArray.line() = List(length()) { i -> getJSONArray(i).let { XY(it.getDouble(0), it.getDouble(1)) } }
    return (0 until floors.length()).associate { i ->
        val lines = floors.getJSONArray(i).getJSONArray(1)
        Station3D.normZero(floors.getJSONArray(i).getDouble(0)) to
            List(lines.length()) { lines.getJSONArray(it).line() }
    }
}
