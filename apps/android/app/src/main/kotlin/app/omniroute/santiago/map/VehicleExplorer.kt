package app.omniroute.santiago.map

import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import app.omniroute.santiago.asPlace
import app.omniroute.santiago.journeys.Part
import app.omniroute.santiago.journeys.departure
import app.omniroute.santiago.journeys.parts
import app.omniroute.santiago.journeys.shownLine
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.storage.metres
import kante.v1.BBox
import kante.v1.Coord
import kante.v1.Departure
import kante.v1.Journey
import kante.v1.Line
import kante.v1.Place
import kante.v1.RideLeg
import kante.v1.Trip
import kante.v1.Vehicle
import kotlin.math.cos
import org.json.JSONArray
import org.json.JSONObject

internal data class VehicleKey(val tripId: String, val serviceDate: String)

/** As the engine's answers and the map name a vehicle. */
internal val VehicleKey.id: String
    get() = "$tripId|$serviceDate"

internal val Vehicle.key
    get() = VehicleKey(tripId, serviceDate)
internal val Trip.key
    get() = VehicleKey(tripId, serviceDate)
internal val RideLeg.key
    get() = VehicleKey(tripId, serviceDate)

internal val Line.explorerKey: String
    get() = shownLine(this).key

internal val Vehicle.location: Coord?
    get() = point.takeIf { it.usable() } ?: from.takeIf { it.usable() }

internal fun BBox.contains(point: Coord): Boolean =
    point.lat in southWest.lat..northEast.lat && point.lon in southWest.lon..northEast.lon

/** A vehicle as the map has it. [isStale]: nothing was heard of it for a while. */
internal data class KnownVehicle(val vehicle: Vehicle, val isStale: Boolean, val at: Coord)

internal data class LineSelection(
    val line: Line,
    /** Those that were found with it; the map asks for the others. */
    val seed: List<Vehicle>,
    val area: BBox?,
    val sinceMs: Long = EngineClock.elapsedMs(),
)

internal data class VehicleSelection(
    val key: VehicleKey,
    val line: Line,
    val headsign: String,
    val seq: Int? = null,
    val station: Place? = null,
    val seed: Vehicle? = null,
    val trip: Trip? = null,
    val legs: List<RideLeg> = emptyList(),
    val departure: Int? = null,
    val cancelled: Boolean = false,
    val boundToJourney: Boolean = false,
) {
    /** At a through-service join the vehicle continues under the next trip's identity. */
    fun activeAt(now: Long): VehicleSelection {
        if (legs.isEmpty()) return this
        val leg =
            legs.lastOrNull { it.from.departure?.toUInt()?.toLong()?.let { time -> time <= now } == true }
                ?: legs.first()
        if (leg.key == key) return this
        return copy(
            key = leg.key,
            line = leg.line,
            headsign = leg.headsign,
            seq = leg.from.seq,
            station = leg.from.quay.asPlace(),
            departure = leg.from.departure,
            cancelled = leg.cancelled,
        )
    }
}

private fun Journey.throughLegs(ride: RideLeg) =
    parts()
        .filterIsInstance<Part.Ride>()
        .firstOrNull { part ->
            part.legs.any { it.key == ride.key && it.from.seq == ride.from.seq }
        }
        ?.legs

private fun rideSelection(legs: List<RideLeg>, bound: Boolean): VehicleSelection {
    val first = legs.first()
    return VehicleSelection(
        first.key,
        first.line,
        first.headsign,
        first.from.seq,
        first.from.quay.asPlace(),
        legs = legs,
        departure = first.from.departure,
        cancelled = first.cancelled,
        boundToJourney = bound,
    )
}

/** What the card tells the map: which vehicle it is about, and what is known of it without the map. */
internal data class VehicleOverlay(
    val key: VehicleKey?,
    val following: Boolean,
    /** Where the vehicle was found, or where it stands while nobody knows more of it. */
    val at: Coord?,
    /** The engine's last answer about its trip. */
    val trip: Trip?,
    val session: Long,
)

internal data class VehicleDistance(val vehicle: Vehicle, val distance: Double)

internal data class VehicleChoices(
    val nearest: List<VehicleDistance>,
    val recommended: Vehicle?,
    val byLocation: Boolean,
    val approaching: Boolean,
)

/** GPS is meaningful for a nearby suggestion only while it lies within the viewport. */
internal fun vehicleChoices(
    vehicles: List<Vehicle>,
    center: Coord,
    bounds: BBox?,
    user: Coord?,
): VehicleChoices {
    val gps = user?.takeIf { it.usable() && bounds?.contains(it) == true }
    val at = gps ?: center
    fun Coord.place() = if (usable()) JSONArray().put(lat).put(lon) else JSONObject.NULL
    val rows = JSONArray()
    for (v in vehicles) {
        rows.put(JSONArray().put(v.point.place()).put(v.from.place()).put(v.to.place()).put(v.onward.to.place()))
    }
    val question =
        JSONObject().put("at", JSONArray().put(at.lat).put(at.lon)).put("known", gps != null).put("vehicles", rows)
    val ranked = Rules.ask(RuleName.VEHICLE_MAP, JSONObject().put("nearby", question)) as? JSONObject
    val near = ranked?.getJSONArray("near")
    val first =
        List(minOf(3, near?.length() ?: 0)) { i ->
            val row = checkNotNull(near).getJSONObject(i)
            VehicleDistance(vehicles[row.getInt("index")], row.getDouble("metres"))
        }
    return VehicleChoices(
        first,
        vehicles.getOrNull(ranked?.optInt("pick", -1) ?: -1),
        gps != null,
        ranked?.getBoolean("coming") == true,
    )
}

private fun vehicleWindow(center: Coord, radiusM: Double): BBox {
    val dy = radiusM / 111_195.0
    val dx = dy / cos(Math.toRadians(center.lat)).coerceAtLeast(0.1)
    return BBox.newBuilder()
        .setSouthWest(coord(center.lat - dy, center.lon - dx))
        .setNorthEast(coord(center.lat + dy, center.lon + dx))
        .build()
}

/**
 * A map session, independent of GPS journey guidance. Keep this in the host's view model. Back from a vehicle of a line
 * returns to that line. The map has the vehicles, and says here what it has of those that the card is about.
 */
@Stable
class VehicleExplorer {
    internal var line by mutableStateOf<LineSelection?>(null)
        private set

    internal var selection by mutableStateOf<VehicleSelection?>(null)
        private set

    internal var session by mutableStateOf(0L)
        private set

    internal var overlay by mutableStateOf<VehicleOverlay?>(null)
        private set

    var following by mutableStateOf(false)
        private set

    val active: Boolean
        get() = selection != null || line != null

    /** What the map has of the selected vehicle; null: it has none such. */
    internal var known by mutableStateOf<Pair<VehicleKey, KnownVehicle?>?>(null)
        private set

    /** Those of the line; null until an answer has come. */
    internal var peers by mutableStateOf<List<Vehicle>?>(null)
        private set

    /** Of whom the map is to tell. */
    internal val wants: Pair<VehicleKey?, LineSelection?>?
        get() = if (active) selection?.let { overlay?.key ?: it.key } to line else null

    internal fun knows(key: VehicleKey, vehicle: KnownVehicle?) {
        if (selection != null) known = key to vehicle
    }

    internal fun knows(line: LineSelection, vehicles: List<Vehicle>) {
        if (line === this.line) peers = vehicles
    }

    fun explore(line: Line, vehicles: List<Vehicle>, bounds: BBox?) {
        val key = line.explorerKey
        val same = vehicles.filter { it.line.explorerKey == key && it.location != null }.distinctBy { it.key }
        val box =
            bounds?.takeIf {
                it.southWest.usable() && it.northEast.usable() && metres(it.southWest, it.northEast) <= 118_000
            } ?: same.firstOrNull()?.location?.let { vehicleWindow(it, 8_000.0) }
        this.line = LineSelection(line, same, box)
        peers = null
        select(null, false)
    }

    fun inspect(vehicle: Vehicle) = open(vehicle, false)

    fun follow(vehicle: Vehicle) = open(vehicle, true)

    private fun open(vehicle: Vehicle, follow: Boolean) {
        if (vehicle.tripId.isBlank()) return
        if (line?.line?.explorerKey != vehicle.line.explorerKey) line = null
        select(VehicleSelection(vehicle.key, vehicle.line, vehicle.headsign, seed = vehicle), follow)
    }

    fun followTrip(trip: Trip, seq: Int? = null) {
        if (trip.tripId.isBlank()) return
        val call = trip.callsList.firstOrNull { it.seq == seq }
        line = null
        select(
            VehicleSelection(
                trip.key,
                trip.line,
                trip.headsign,
                seq,
                call?.quay?.asPlace(),
                trip = trip,
                departure = call?.departure,
                cancelled = trip.cancelled,
            ),
            true,
        )
    }

    fun followRide(ride: RideLeg, journey: Journey? = null) {
        if (ride.tripId.isBlank()) return
        if (selection?.legs?.any { it.key == ride.key && it.from.seq == ride.from.seq } == true) {
            close()
            return
        }
        val legs = journey?.throughLegs(ride)
        line = null
        select(rideSelection(legs ?: listOf(ride), legs != null), true)
    }

    /** A delayed through train can join the next service later than the first answer said. */
    internal fun refreshRide(journey: Journey?) {
        val current = selection?.takeIf { it.boundToJourney } ?: return
        val replacement = journey?.throughLegs(current.legs.first())
        if (replacement == null) close()
        else if (replacement != current.legs) selection = rideSelection(replacement, true)
    }

    fun followDeparture(departure: Departure, station: Place? = null) {
        if (departure.tripId.isBlank()) return
        line = null
        select(
            VehicleSelection(
                VehicleKey(departure.tripId, departure.serviceDate),
                departure.line,
                departure.headsign,
                departure.seq,
                station,
                departure = departure.dep,
                cancelled = departure.cancelled,
            ),
            true,
        )
    }

    fun followDeparture(
        tripId: String,
        serviceDate: String,
        seq: Int,
        line: Line,
        headsign: String,
        station: Place? = null,
    ) {
        if (tripId.isBlank()) return
        this.line = null
        select(VehicleSelection(VehicleKey(tripId, serviceDate), line, headsign, seq, station), true)
    }

    internal fun beginFollowing() {
        val selected = selection ?: return
        select(selected, true)
    }

    private fun select(target: VehicleSelection?, follow: Boolean) {
        session++
        selection = target
        following = target != null && follow
        overlay = null
        known = null
    }

    internal fun publish(next: VehicleOverlay) {
        if (active && next.session == session) overlay = next
    }

    fun back(): Boolean {
        if (!active) return false
        if (selection != null && line != null) select(null, false) else close()
        return true
    }

    fun close() {
        if (!active) return
        line = null
        peers = null
        select(null, false)
    }
}
