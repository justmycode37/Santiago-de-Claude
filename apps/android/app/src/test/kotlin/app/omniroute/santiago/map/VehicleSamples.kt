package app.omniroute.santiago.map

import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import org.json.JSONArray
import org.json.JSONObject

/** A vehicle [seconds] after its answer by the rules alone, on no map: its middle and then its joints, front first. */
internal class VehicleSample(motion: VehicleMotion, seconds: Double) {
    private val found: JSONObject = run {
        val row = motion.record("")
        val now = row.getJSONArray("anchor").getDouble(0) + seconds
        val once = JSONObject().put("row", row).put("now", now)
        Rules.ask(RuleName.VEHICLE_MAP, JSONObject().put("once", once)) as JSONObject
    }
    val moving = found.getBoolean("moving")
    val hasDirection = !found.isNull("body")
    val places: DoubleArray = run {
        val body = found.optJSONObject("body")
        val joints = body?.getJSONArray("joints") ?: JSONArray()
        val middle = body?.getJSONArray("middle") ?: found.getJSONObject("mark").getJSONArray("at")
        val all = listOf(middle) + List(joints.length(), joints::getJSONArray)
        DoubleArray(all.size * 2) { all[it / 2].getDouble(it % 2) }
    }
}
