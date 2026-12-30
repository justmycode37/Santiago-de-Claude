package app.omniroute.santiago.map

import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import kante.v1.Line
import org.json.JSONObject

/** The map's symbolic cab profiles, from apps/web/src/app/live-vehicles.ts. */
internal enum class VehicleDesign(val height: Double, val nose: Double, val tipWidth: Double, val tipTop: Double) {
    TRAIN(4.1, 2.6, 0.7, 0.45),
    TRAM(3.4, 1.1, 0.8, 0.72),
    BUS(3.1, 0.45, 0.9, 0.9),
}

/** Joint coordinates run from the front. The shared rigid parts run from the rear. */
internal class Body(data: JSONObject) {
    val appearance = data
    val design = data.optString("design").takeUnless { data.isNull("design") }?.let(VehicleDesign::valueOf)
    val width = data.getDouble("width")
    val twoCabs = data.getInt("cabs") == 2
    val gap = data.getDouble("gap")
    val parts = data.getJSONArray("parts")
    val cars = parts.length()
    val length = data.getDouble("length")
    private val joints = data.getJSONArray("joints")
    val doors = data.optJSONArray("doors")?.let { DoubleArray(it.length(), it::getDouble) }

    fun joint(index: Int) = joints.getDouble(index)

    fun partLength(car: Int) = parts.getDouble(cars - car - 1)
}

internal object VehicleBodies {
    private val cache = HashMap<Line, Body>()

    @Synchronized
    fun forLine(line: Line): Body {
        cache[line]?.let {
            return it
        }
        val l =
            JSONObject()
                .put("mode", line.modeValue)
                .put("category", line.category)
                .put("operator", line.operator)
                .put("name", line.name)
        val make = JSONObject().put("line", l)
        val query = JSONObject().put("fleet", JSONObject().put("make", make))
        val body = Body(Rules.ask(RuleName.FORMATION, query) as JSONObject)
        if (cache.size >= 500) cache.clear()
        cache[line] = body
        return body
    }
}
