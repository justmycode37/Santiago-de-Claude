package app.omniroute.santiago.map

import kante.v1.Trip
import kante.v1.Vehicle
import kotlin.math.abs
import kotlin.math.cos
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject

/** What was handed to the Rust map's `vehicles` channel, read back. */
internal class VehiclePicture(val json: JSONObject) {
    constructor(fleet: Fleet) : this(JSONObject(fleet.picture))

    val rows = json.optJSONArray("rows")?.let { rows -> List(rows.length(), rows::getJSONObject) }.orEmpty()

    fun of(tripId: String): JSONObject = rows.single { it.getString("id").startsWith("$tripId|") }

    /** Metres east of [lon] at which a vehicle stands. */
    fun east(tripId: String, lat: Double, lon: Double): Double =
        (of(tripId).getJSONArray("at").getDouble(1) - lon) * METRES_PER_DEG * cos(Math.toRadians(lat))

    fun cars(tripId: String): Int = of(tripId).optJSONArray("cars")?.length() ?: 0

    /** Which of its cars are in a tunnel; empty if none is. */
    fun tunnels(tripId: String): List<Boolean> =
        of(tripId).optJSONArray("tunnel")?.let { List(it.length(), it::getBoolean) }.orEmpty()

    /** The answer the map gives for a tap that far east of [lon]: the nearest vehicle, as far off as it stands. */
    fun hit(eastM: Double, lat: Double, lon: Double, withinM: Double = 10.0): String {
        val near = rows.map {
            it.getString("id") to abs(east(it.getString("id").substringBefore('|'), lat, lon) - eastM)
        }
        val hits = near.filter { it.second <= withinM }.sortedBy { it.second }
        return JSONArray(hits.map { JSONObject().put("id", it.first).put("distance", 0) }).toString()
    }
}

/** What the map does with an answer of the feed, without a map. */
internal fun Fleet.told(
    vehicles: List<Vehicle>,
    time: Int? = null,
    received: Long = 1_000L,
    selected: String? = null,
    scope: String = "map",
    again: Boolean = false,
    trip: Trip? = null,
    details: PlatformDetails? = null,
    journey: Set<String> = emptySet(),
): Fleet = apply {
    val guest = trip?.mapVehicle()?.let { TimedVehicle(it, trip.position.t, received, trip) }
    val chosen = selected?.let { "$it|2026-12-17" } ?: trip?.key?.id
    val want = FleetWant(46.9488, 7.4391, chosen, journey, guest = guest)
    runBlocking { take(FleetAnswer(scope, vehicles, time, received), again, want) { details } }
        ?.let {
            show(it, want.selected)
        }
}
