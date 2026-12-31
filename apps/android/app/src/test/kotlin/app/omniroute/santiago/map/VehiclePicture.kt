package app.omniroute.santiago.map

import kotlin.math.abs
import kotlin.math.cos
import org.json.JSONArray
import org.json.JSONObject

/** What was handed to the Rust map's `vehicles` channel, read back. */
internal class VehiclePicture(val json: JSONObject) {
    constructor(drawing: VehicleDrawing) : this(JSONObject(drawing.picture))

    val rows = json.optJSONArray("rows")?.let { rows -> List(rows.length(), rows::getJSONObject) }.orEmpty()

    fun of(tripId: String): JSONObject = rows.single { it.getString("id").startsWith("$tripId|") }

    /** Metres east of [lon] at which a vehicle stands. */
    fun east(tripId: String, lat: Double, lon: Double): Double =
        (of(tripId).getJSONArray("at").getDouble(1) - lon) * METRES_PER_DEG * cos(Math.toRadians(lat))

    fun cars(tripId: String): Int = of(tripId).optJSONArray("cars")?.length() ?: 0

    fun tunnels(tripId: String): List<Boolean> =
        of(tripId).getJSONArray("tunnel").let { List(it.length(), it::getBoolean) }

    /** The answer the map gives for a tap that far east of [lon]: the nearest vehicle, as far off as it stands. */
    fun hit(eastM: Double, lat: Double, lon: Double, withinM: Double = 10.0): String {
        val near = rows.map {
            it.getString("id") to abs(east(it.getString("id").substringBefore('|'), lat, lon) - eastM)
        }
        val hits = near.filter { it.second <= withinM }.sortedBy { it.second }
        return JSONArray(hits.map { JSONObject().put("id", it.first).put("distance", 0) }).toString()
    }
}
