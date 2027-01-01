package app.omniroute.santiago.map

import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import java.io.IOException
import java.io.InputStream
import kante.v1.Line
import kante.v1.Vehicle
import org.json.JSONArray
import org.json.JSONObject

/** Which carriages a vehicle has, as the shared rules made it and take it again ([appearance]). */
internal class Body(val appearance: JSONObject) {
    /** Metres. */
    val length = appearance.getDouble("length")
}

internal object VehicleBodies {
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
                listOf("vehicles", "fleet").map {
                    open("vehicles3d/$it.json").bufferedReader().use { r -> r.readText() }
                }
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
