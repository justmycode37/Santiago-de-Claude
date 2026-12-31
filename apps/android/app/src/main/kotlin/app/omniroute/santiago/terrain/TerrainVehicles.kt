package app.omniroute.santiago.terrain

import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.map.Fleet
import app.omniroute.santiago.map.FleetAnswer
import app.omniroute.santiago.map.FleetView
import app.omniroute.santiago.map.FleetWant
import app.omniroute.santiago.map.MapRoads
import app.omniroute.santiago.map.OwnOnMap
import app.omniroute.santiago.map.PlatformDetails
import app.omniroute.santiago.map.RailWays
import app.omniroute.santiago.map.id
import app.omniroute.santiago.map.key
import app.omniroute.santiago.tracking.OwnVehicle
import kante.v1.Coord
import kante.v1.VehiclesResponse
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/**
 * The vehicles of the 3D terrain: a map's own [Fleet] with the one somebody sits in, and of each picture of it what the
 * thread that draws needs. For the main thread.
 */
internal class TerrainVehicles(
    private val own: OwnVehicle,
    private val maxVehicles: Int,
    roads: MapRoads? = null,
    rails: RailWays = RailWays.app,
    dotNow: () -> Coord?,
) {
    private val fleet = Fleet(roads, rails)
    private val place = OwnOnMap(own, fleet, dotNow)
    private var before: OwnVehicle.OnMap? = null
    private var told: VehiclesResponse? = null
    private var entries = emptyMap<String, FleetEntry>()

    /** Another picture is due whatever the last one said. */
    var changed = false
        private set

    var bodies: List<FleetBody> = emptyList()
        private set

    /** Where they sit in it. */
    val dot: Coord?
        get() = place.dot

    fun start() {
        before = own.onMap
        place.start()
    }

    fun stop() {
        val isMine = own.onMap === place
        place.stop()
        // (the map under the terrain goes on where it was)
        if (isMine) own.onMap = before
        before = null
        fleet.clear()
        told = null
        entries = emptyMap()
        bodies = emptyList()
    }

    /** An answer of the feed, or the last one for another place to look at. */
    suspend fun take(
        answer: VehiclesResponse,
        received: Long,
        at: Coord,
        focusTripId: String? = null,
        journey: Set<String> = emptySet(),
        details: suspend () -> PlatformDetails? = { null },
    ) {
        val again = answer === told
        if (!again) own.know(answer.vehiclesList)
        val focus = focusTripId?.let { trip -> answer.vehiclesList.firstOrNull { it.tripId == trip }?.key?.id }
        val want = FleetWant(at.lat, at.lon, focus, journey, hold = own.key, limit = maxVehicles)
        val next =
            withContext(Dispatchers.Default) {
                fleet.take(FleetAnswer("terrain", answer.vehiclesList, answer.t, received), again, want, details)
            } ?: return
        told = answer
        fleet.show(next, focus)
        entries = next.mapValues { (id, motion) ->
            val had = entries[id]
            if (had?.motion === motion) had else FleetEntry(fleet, id, motion).also { new -> had?.let(new::badgedAs) }
        }
        changed = true
    }

    /** The next [bodies]. How long they are good for (ms); -1: until something else changes. */
    fun step(view: FleetView): Long {
        changed = false
        val wait = fleet.step(view)
        bodies = fleet.rows.mapNotNull { row -> entries[row.getString("id")]?.let { FleetBody.of(row, it) } }
        return wait
    }
}
