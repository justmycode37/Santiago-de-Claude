package app.omniroute.santiago.map

import android.content.Context
import android.os.PowerManager
import app.omniroute.santiago.journeys.arrival
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.tracking.LL
import app.omniroute.santiago.tracking.OwnVehicle
import app.omniroute.santiago.ui.readSystemHighContrast
import java.util.Base64
import kante.v1.BBox
import kante.v1.Journey
import kante.v1.RideLeg
import kante.v1.Trip
import kante.v1.Vehicle
import org.json.JSONArray
import org.json.JSONObject

/**
 * What the map's engine goes by for the vehicles (docs/map-engine.md, "The vehicles"): whether somebody sees the map, what
 * is open and which trips are followed. When they are asked for, which are shown and where each is, it decides. Back from
 * it come those that a card is open of, and those round the traveller for the rules of the one they sit in.
 */
internal class VehiclesOnMap(
    private val context: Context,
    /** For the `live` channel. */
    private val tell: (String) -> Unit,
    /** What the map says of a part, as `vehicles.line`; or of the vehicles round a place ([MapEngineView.near]). */
    private val read: (String, (String?) -> Unit) -> Unit,
    private val near: (LL, (String?) -> Unit) -> Unit,
    private val own: OwnVehicle,
    /** The map has the vehicle of the ride that they are on, or no longer. */
    private val onRide: (Boolean) -> Unit,
) {
    private val told = HashMap<String, Any?>()
    private var news = JSONObject()
    private var frame: MapFrame? = null
    private var offset = EngineClock.offsetMs.value
    private var spares = false
    /** Somebody may look at the map. */
    var isRunning = false
        set(value) {
            field = value
            bind(frame ?: return)
        }

    /** The ride they are on, and whether its vehicle is on the map. */
    private var ride: String? = null
    private var hasRide = false
    var savesData = false

    /** [from]: what it is made of. As long as that is the same, it is not told again. */
    private fun fact(name: String, from: Any?, make: () -> Any? = { from }) {
        if (name in told && told[name] == from) return
        told[name] = from
        news.put(name, make() ?: JSONObject.NULL)
    }

    fun bind(next: MapFrame) {
        frame = next
        if (offset != EngineClock.offsetMs.value) {
            offset = EngineClock.offsetMs.value
            tell(JSONObject().put("anew", true).toString())
        }
        val explorer = next.explorer
        val overlay = next.overlay
        val journey = next.route.journey
        val rides = journey.rides()
        val now = EngineClock.nowS()
        val under = rides.indexOfFirst { ride -> ride.to.arrival?.let { it > now } == true }.coerceAtLeast(0)
        fact("on", next.liveVehicles)
        fact("seen", if (isRunning && !next.covered && !next.unseen) "yes" else "no")
        fact("open", overlay?.key?.id?.takeIf { !overlay.following })
        fact("line", explorer?.line?.takeIf { next.overlay != null }) {
            explorer?.line?.let { JSONObject().put("key", it.line.explorerKey).put("box", it.area?.wire()) }
        }
        fact("trips", journey to under) { trips(rides.drop(under) + rides.take(under)) }
        fact("told", journey.trips() + listOfNotNull(next.route.trip, overlay?.trip)) { files(journey, next) }
        fact("mine", next.follow?.takeIf { it.onBoard && it.missedLeg == null }?.let { ridden(next) })
        fact("goes", own.status.isGoing)
        fact("aside", next.searchPins && (next.places.isNotEmpty() || next.selectedPlace != null))
        fact("strong", readSystemHighContrast(context))
        fact("dear", savesData)
        fact("spares", spares)
        if (news.length() > 0) {
            tell(news.toString())
            news = JSONObject()
        }
        val rideNow = ridden(next)
        if (rideNow != ride) {
            ride = rideNow
            changed()
        } else if (explorer?.wants != asked) changed()
    }

    private fun BBox.wire() = JSONArray(listOf(southWest.lat, southWest.lon, northEast.lat, northEast.lon))

    private fun Journey?.rides() = this?.legsList.orEmpty().filter { it.hasRide() }.map { it.ride }

    private fun Journey?.trips(): List<Trip> = this?.known?.heardList.orEmpty().map { it.trip }

    private fun ridden(frame: MapFrame): String? =
        frame.follow?.run { journey.legsList.getOrNull(legIndex) }?.takeIf { it.hasRide() }?.ride?.key?.id

    /** Their ways: the boxes that their stops lie in. */
    private fun trips(rides: List<RideLeg>): JSONObject? {
        if (rides.isEmpty()) return null
        val ways = JSONArray()
        for (ride in rides) {
            val at = (listOf(ride.from) + ride.intermediateList + ride.to).map { it.quay.pos }.filter { it.usable() }
            if (at.isEmpty()) continue
            ways.put(JSONArray(listOf(at.minOf { it.lat }, at.minOf { it.lon }, at.maxOf { it.lat }, at.maxOf { it.lon })))
        }
        return JSONObject().put("ids", JSONArray(rides.filter { it.tripId.isNotBlank() }.map { it.key.id })).put("ways", ways)
    }

    private fun files(journey: Journey?, frame: MapFrame): JSONArray {
        val trips = journey.trips() + listOfNotNull(frame.route.trip, frame.overlay?.trip)
        return JSONArray(trips.distinctBy { it.key }.map { Base64.getEncoder().encodeToString(it.toByteArray()) })
    }

    private var asked: Any? = null

    /** The map has others, or knows more of them. */
    fun changed() {
        val frame = frame ?: return
        val isSparing = context.getSystemService(PowerManager::class.java)?.isPowerSaveMode == true
        if (isSparing != spares) {
            spares = isSparing
            bind(frame)
        }
        own.looksRound?.let { at -> near(at) { all -> all?.let(own::know) } }
        val ride = ride
        if (ride == null) had(false) else read("vehicles.$ride") { said -> if (ride == this.ride) had(said != null) }
        val explorer = frame.explorer ?: return
        val wants = explorer.wants
        asked = wants
        val (key, line) = wants ?: return
        if (key != null) read("vehicles.${key.id}") { explorer.knows(key, it?.let(::known)) }
        if (line != null) read("vehicles.line") { said -> peers(said)?.let { explorer.knows(line, it) } }
    }

    private fun had(ride: Boolean) {
        if (ride == hasRide) return
        hasRide = ride
        onRide(ride)
    }

    companion object {
        private fun vehicle(sent: String): Vehicle = Vehicle.parseFrom(Base64.getDecoder().decode(sent))

        /** One as the map tells of it. */
        fun known(said: String): KnownVehicle {
            val of = JSONObject(said)
            val at = of.getJSONArray("at")
            return KnownVehicle(
                vehicle(of.getString("vehicle")),
                of.getBoolean("stale"),
                coord(at.getDouble(0), at.getDouble(1)),
            )
        }

        /** Those of the line; null: no answer has come yet. */
        private fun peers(said: String?): List<Vehicle>? {
            val of = said?.let(::JSONObject)?.takeIf { it.getBoolean("answered") } ?: return null
            val all = of.getJSONArray("vehicles")
            return List(all.length()) { vehicle(all.getString(it)) }
        }
    }
}
