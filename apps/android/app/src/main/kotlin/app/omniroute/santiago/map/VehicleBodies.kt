package app.omniroute.santiago.map

import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import java.io.IOException
import java.io.InputStream
import kante.v1.Line
import kante.v1.Vehicle
import org.json.JSONArray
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
    /** Where the operators' own vehicles are, for the map's `art`. */
    const val ART = ASSETS + "vehicles/"
    private val cache = HashMap<Line, Body>()
    private var roster: Int? = null
    private var hasLooked = false
    private val given =
        object : LinkedHashMap<String, Body>(16, 0.75f, true) {
            override fun removeEldestEntry(eldest: Map.Entry<String, Body>) = size > 1500
        }

    /** Reads which vehicles run on which line, once. For a worker; until then, and without it, they are plain ones. */
    @Synchronized
    fun learn(open: (String) -> InputStream) {
        if (hasLooked || !Rules.isThere) return
        hasLooked = true
        val lists =
            try {
                listOf("vehicles", "fleet").map { open("vehicles/$it.json").bufferedReader().use { r -> r.readText() } }
            } catch (_: IOException) {
                return
            }
        roster = fleet("open", JSONArray(lists))?.getInt("id")
    }

    /** What runs as [vehicle]: the operator's own where that is known, and the same one for as long as it runs. */
    @Synchronized
    fun of(vehicle: Vehicle): Body {
        val roster = roster ?: return forLine(vehicle.line)
        val trip = vehicle.key.id
        given[trip]?.let {
            return it
        }
        val at = vehicle.point.takeIf { vehicle.hasPoint() && it.usable() } ?: vehicle.from
        val make = JSONObject().put("line", wire(vehicle.line)).put("roster", roster).put("trip", trip)
        if (at.usable()) make.put("at", at.mapPoint())
        return ask(make).also { if (vehicle.tripId.isNotBlank()) given[trip] = it }
    }

    private fun fleet(what: String, query: Any) =
        Rules.ask(RuleName.FORMATION, JSONObject().put("fleet", JSONObject().put(what, query))) as? JSONObject

    private fun ask(make: JSONObject) = Body(fleet("make", make)!!)

    private fun wire(line: Line) =
        JSONObject()
            .put("mode", line.modeValue)
            .put("category", line.category)
            .put("operator", line.operator)
            .put("name", line.name)

    @Synchronized
    fun forgetForTests() {
        roster = null
        hasLooked = false
        given.clear()
    }

    @Synchronized
    fun forLine(line: Line): Body {
        cache[line]?.let {
            return it
        }
        val body = ask(JSONObject().put("line", wire(line)))
        if (cache.size >= 500) cache.clear()
        cache[line] = body
        return body
    }
}
