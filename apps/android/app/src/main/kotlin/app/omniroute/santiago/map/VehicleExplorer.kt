package app.omniroute.santiago.map

import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import app.omniroute.santiago.asPlace
import app.omniroute.santiago.journeys.Part
import app.omniroute.santiago.journeys.departure
import app.omniroute.santiago.journeys.parts
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.storage.metres
import java.text.Normalizer
import kante.v1.BBox
import kante.v1.Coord
import kante.v1.Departure
import kante.v1.Journey
import kante.v1.Line
import kante.v1.Place
import kante.v1.RideLeg
import kante.v1.Trip
import kante.v1.Vehicle
import kante.v1.VehiclesResponse
import kotlin.math.cos
import org.json.JSONArray
import org.json.JSONObject

internal const val VEHICLE_DIM_MS = 45_000L
internal const val VEHICLE_EXPIRE_MS = 120_000L

/**
 * Reopening a card or switching to Follow must not make an old position fresh. Convert the server timestamp into the
 * same monotonic time base as all other feed receipts. Missing timestamps and subsecond clock skew can never extend a
 * receipt.
 */
internal fun vehicleReceipt(
    timestamp: Int?,
    elapsedMs: Long = EngineClock.elapsedMs(),
    engineMs: Long = EngineClock.nowMs(),
): Long {
    if (timestamp == null || timestamp == 0) return elapsedMs
    val age = engineMs - timestamp.toUInt().toLong() * 1000L
    return elapsedMs - age.coerceIn(0L, VEHICLE_EXPIRE_MS)
}

internal data class VehicleKey(val tripId: String, val serviceDate: String)

internal val Vehicle.key
    get() = VehicleKey(tripId, serviceDate)
internal val Trip.key
    get() = VehicleKey(tripId, serviceDate)
internal val RideLeg.key
    get() = VehicleKey(tripId, serviceDate)

private val nonLetters = Regex("[^a-z0-9]")

internal fun String.plainLine() = Normalizer.normalize(lowercase(), Normalizer.Form.NFD).replace(nonLetters, "")

/** Same identity as vehicle-pick.ts. Operators sharing a number still run different lines. */
internal val Line.explorerKey: String
    get() = "$modeValue|${category.plainLine()}|${name.plainLine()}|$operator"

internal val Vehicle.location: Coord?
    get() = point.takeIf { it.usable() } ?: from.takeIf { it.usable() }

internal fun BBox.contains(point: Coord): Boolean =
    point.lat in southWest.lat..northEast.lat && point.lon in southWest.lon..northEast.lon

internal data class TimedFleet(val vehicles: List<Vehicle>, val time: Int?, val received: Long)

internal data class TimedTrip(val trip: Trip, val received: Long)

internal data class TimedVehicle(
    val vehicle: Vehicle,
    val time: Int?,
    val received: Long,
    /** Populated only when this is a trip-derived substitute for a missing live marker. */
    val trip: Trip? = null,
)

internal data class LineSelection(
    val line: Line,
    val seed: TimedFleet,
    val area: BBox?,
    val awaitPeers: Boolean = false,
)

internal data class VehicleSelection(
    val key: VehicleKey,
    val line: Line,
    val headsign: String,
    val seq: Int? = null,
    val station: Place? = null,
    val seed: TimedVehicle? = null,
    val trip: TimedTrip? = null,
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

/** Immutable handoff from the card to the map. The renderer owns the high-frequency animation. */
internal data class VehicleOverlay(
    val line: TimedFleet?,
    val focus: TimedVehicle?,
    val key: VehicleKey?,
    val following: Boolean,
    val still: List<Coord>,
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

internal fun vehicleWindow(center: Coord, radiusM: Double = 3_000.0): BBox {
    val dy = radiusM / 111_195.0
    val dx = dy / cos(Math.toRadians(center.lat)).coerceAtLeast(0.1)
    return BBox.newBuilder()
        .setSouthWest(coord(center.lat - dy, center.lon - dx))
        .setNorthEast(coord(center.lat + dy, center.lon + dx))
        .build()
}

/**
 * A map session, independent of GPS journey guidance. Keep this in the host's view model. The live stream can keep its
 * subscription across small camera movements. A line keeps its search area when zoomed in, and Back from a vehicle
 * returns to that line.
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

    private var area by mutableStateOf<BBox?>(null)
    private var anchor: Coord? = null
    private var lastFeed: VehiclesResponse? = null
    private var receipt = 0L

    fun queryBounds(bounds: BBox?): BBox? = if (active) area ?: bounds else bounds

    fun explore(line: Line, vehicles: List<Vehicle>, bounds: BBox?, engineTime: Int? = null) {
        val key = line.explorerKey
        val same = vehicles.filter { it.line.explorerKey == key && it.location != null }.distinctBy { it.key }
        val box =
            bounds?.takeIf {
                it.southWest.usable() && it.northEast.usable() && metres(it.southWest, it.northEast) <= 118_000
            } ?: same.firstOrNull()?.location?.let { vehicleWindow(it, 8_000.0) }
        this.line =
            LineSelection(
                line,
                TimedFleet(same, engineTime, vehicleReceipt(engineTime)),
                box,
                awaitPeers = selection != null,
            )
        select(null, false)
    }

    fun inspect(vehicle: Vehicle, engineTime: Int? = null) = open(vehicle, engineTime, false)

    fun follow(vehicle: Vehicle, engineTime: Int? = null) = open(vehicle, engineTime, true)

    private fun open(vehicle: Vehicle, engineTime: Int?, follow: Boolean) {
        if (vehicle.tripId.isBlank()) return
        if (line?.line?.explorerKey != vehicle.line.explorerKey) line = null
        val known = overlay?.focus?.takeIf { it.vehicle == vehicle }
        val source = overlay?.line ?: line?.seed
        val time = engineTime ?: source?.time
        val seed =
            known
                ?: TimedVehicle(
                    vehicle,
                    time,
                    source?.takeIf { it.time == time }?.received ?: vehicleReceipt(time),
                )
        select(VehicleSelection(vehicle.key, vehicle.line, vehicle.headsign, seed = seed), follow)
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
                trip = TimedTrip(trip, vehicleReceipt(trip.position.t)),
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
        anchor = null
        area = line?.area
        if (following) {
            val point =
                target?.seed?.vehicle?.location
                    ?: target?.trip?.trip?.position?.point?.takeIf { it.usable() }
                    ?: target?.station?.pos?.takeIf { it.usable() }
            if (point != null) recenter(point)
        }
    }

    /** Called by the native camera, including between subscription updates on a fast train. */
    internal fun recenter(point: Coord) {
        if (!following || !point.usable()) return
        if (line?.area?.contains(point) == true && area == line?.area) return
        if (anchor?.let { metres(it, point) < 1_800 } == true) return
        anchor = point
        area = vehicleWindow(point)
    }

    internal fun publish(next: VehicleOverlay) {
        if (active && next.session == session) overlay = next
    }

    /** Preserve receipt age across transient removal of the card or a change of selection. */
    internal fun timeOf(feed: VehiclesResponse): Long {
        if (feed !== lastFeed) {
            lastFeed = feed
            receipt = vehicleReceipt(feed.t)
        }
        return receipt
    }

    fun back(): Boolean {
        if (!active) return false
        if (selection != null && line != null) select(null, false) else close()
        return true
    }

    fun close() {
        if (!active) return
        line = null
        lastFeed = null
        select(null, false)
    }
}
