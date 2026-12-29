package app.omniroute.santiago.map

import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import kante.v1.Coord
import kante.v1.Mode
import kante.v1.Trip
import kante.v1.Vehicle
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sqrt

internal const val FLEET_MAX_VEHICLES = 300
internal const val FLEET_MISS_GRACE = 2
internal const val REDUCED_MOTION_STEP_MS = 1_000L
internal const val PAN_RESELECT_METRES = 800.0

private const val GLIDE_S = 3.0
private const val JUMP_S = 60.0
private const val SHOWN_ACCEL = 2.0
private const val SHOWN_BRAKE = 1.2
private const val WAY_KEEP_REMAINING_M = 400.0

private const val LANE_SIDE_M = 1.5
private const val SAME_WAY_COS = 0.9
private const val ROOM_M = 2.0
private const val MOVE_UP_MPS = 6.0
private const val GLIDE_UP_S = 3.0
private const val LOOK_M = 60.0
private const val HOLD_BRAKE = 1.2
private const val HOLD_ACCEL = 1.2

/**
 * Active feed scope. Switching scope (for example from the general map fleet to a single line, between two lines, or
 * turning the live layer off) invalidates missed-answer grace from the old scope immediately while preserving motion
 * state for vehicles actually present in the new scope.
 */
internal sealed interface FleetScope {
    data object Off : FleetScope

    data object Map : FleetScope

    data class Line(val explorerKey: String) : FleetScope
}

internal data class FleetMember(
    val vehicle: Vehicle,
    val engineTime: Int?,
    val receivedAt: Long,
    val missed: Int = 0,
    val selected: Boolean = false,
    val sourceTrip: Trip? = null,
)

/**
 * Identity for layout continuity and queue ordering:
 * - [Stable] uses [VehicleKey] (`tripId` + `serviceDate`) whenever `tripId` is non-blank, carrying glided position,
 *   velocity, and queue order across answer swaps.
 * - [Transient] scopes an anonymous (`tripId.isBlank()`) vehicle to its single snapshot index so unidentified vehicles
 *   never collide with one another or falsely link across answers.
 */
internal sealed interface FleetSlotKey : Comparable<FleetSlotKey> {
    data class Stable(val key: VehicleKey) : FleetSlotKey {
        override fun compareTo(other: FleetSlotKey): Int =
            when (other) {
                is Stable -> {
                    val byTrip = key.tripId.compareTo(other.key.tripId)
                    if (byTrip != 0) byTrip else key.serviceDate.compareTo(other.key.serviceDate)
                }
                is Transient -> -1
            }
    }

    data class Transient(val snapshotId: Long, val index: Int) : FleetSlotKey {
        override fun compareTo(other: FleetSlotKey): Int =
            when (other) {
                is Stable -> 1
                is Transient -> {
                    val bySnap = snapshotId.compareTo(other.snapshotId)
                    if (bySnap != 0) bySnap else index.compareTo(other.index)
                }
            }
    }
}

internal fun slotKeyFor(vehicle: Vehicle, snapshotId: Long, index: Int): FleetSlotKey =
    if (vehicle.tripId.isNotBlank()) FleetSlotKey.Stable(vehicle.key) else FleetSlotKey.Transient(snapshotId, index)

/**
 * Age a substituted position by its server timestamp even if the trip was just re-opened. Monotonic receipt time also
 * bounds its lifetime if the engine clock changes or is absent.
 */
internal fun isTripSubstituteExpired(
    trip: Trip,
    receivedAt: Long,
    nowMs: Long,
    engineNowS: Double = Double.NaN,
): Boolean {
    if (nowMs - receivedAt >= VEHICLE_EXPIRE_MS) return true
    val timestamp = trip.position.t
    return timestamp != 0 &&
        engineNowS.isFinite() &&
        engineNowS - timestamp.toUInt().toDouble() >= VEHICLE_EXPIRE_MS / 1000.0
}

/**
 * Immutable UI-thread snapshot of currently tracked stable keys and their shown coordinates, packed into a single
 * `Map<VehicleKey, Long>` (`latE7`/`lonE7`) with zero `Coord` allocations for off-main fleet resolution.
 */
internal class KnownFleetPositions
private constructor(
    private val packedByKey: Map<VehicleKey, Long>,
) {
    val isEmpty: Boolean
        get() = packedByKey.isEmpty()

    operator fun contains(key: VehicleKey): Boolean = packedByKey.containsKey(key)

    fun writeLatLon(key: VehicleKey, out: DoubleArray): Boolean {
        val packed = packedByKey[key] ?: return false
        if (packed == NO_COORD) return false
        val latE7 = (packed shr 32).toInt()
        val lonE7 = packed.toInt()
        if (latE7 == 0 && lonE7 == 0) return false
        out[0] = latE7 / 1e7
        out[1] = lonE7 / 1e7
        return true
    }

    companion object {
        private const val NO_COORD = Long.MIN_VALUE
        val EMPTY = KnownFleetPositions(emptyMap())

        fun pack(lat: Double, lon: Double): Long {
            if (!lat.isFinite() || !lon.isFinite() || lat !in -85.0..85.0 || lon !in -180.0..180.0) {
                return NO_COORD
            }
            val latE7 = (lat * 1e7).roundToInt()
            val lonE7 = (lon * 1e7).roundToInt()
            if (latE7 == 0 && lonE7 == 0) return NO_COORD
            return (latE7.toLong() shl 32) or (lonE7.toLong() and 0xffffffffL)
        }

        internal fun fromMap(map: Map<VehicleKey, Long>): KnownFleetPositions =
            if (map.isEmpty()) EMPTY else KnownFleetPositions(map)
    }
}

internal fun Vehicle.usableOnMap(): Boolean = (hasPoint() && point.usable()) || (from.usable() && to.usable())

/** Approximate current coordinates for nearest-first selection without decoding polylines. */
internal fun Vehicle.approxLatLon(
    known: Map<VehicleKey, Coord>? = null,
    out: DoubleArray,
    knownSnapshot: KnownFleetPositions = KnownFleetPositions.EMPTY,
) {
    if (tripId.isNotBlank()) {
        val k = key
        if (!knownSnapshot.isEmpty && knownSnapshot.writeLatLon(k, out)) return
        if (known != null) {
            val shown = known[k]
            if (shown != null && shown.usable()) {
                out[0] = shown.lat
                out[1] = shown.lon
                return
            }
        }
    }
    if (hasPoint() && point.usable()) {
        out[0] = point.lat
        out[1] = point.lon
        return
    }
    if (from.usable() && to.usable()) {
        val f = frac.toDouble().takeIf { it.isFinite() }?.coerceIn(0.0, 1.0) ?: 0.0
        out[0] = from.lat + (to.lat - from.lat) * f
        out[1] = from.lon + (to.lon - from.lon) * f
        return
    }
    val fallback = from.takeIf { it.usable() } ?: to
    out[0] = fallback.lat
    out[1] = fallback.lon
}

/**
 * Deduplicate usable incoming vehicles and cap to [maxVehicles] nearest `(centerLat, centerLon)`, guaranteeing
 * [selectedKey] (and prioritizing [journeyKeys]) with deterministic tie-breaking.
 */
internal fun selectFleetVehicles(
    vehicles: List<Vehicle>,
    centerLat: Double,
    centerLon: Double,
    maxVehicles: Int = FLEET_MAX_VEHICLES,
    selectedKey: VehicleKey? = null,
    excludeKey: VehicleKey? = null,
    journeyKeys: Set<VehicleKey> = emptySet(),
    alreadyShown: Set<VehicleKey> = emptySet(),
    knownPositions: Map<VehicleKey, Coord>? = null,
    knownSnapshot: KnownFleetPositions = KnownFleetPositions.EMPTY,
): List<Vehicle> {
    if (maxVehicles <= 0 || vehicles.isEmpty()) return emptyList()
    val seen = HashSet<VehicleKey>(min(vehicles.size, maxVehicles * 2))
    val usable = ArrayList<Vehicle>(min(vehicles.size, maxVehicles * 2))
    for (v in vehicles) {
        if (!v.usableOnMap()) continue
        if (v.tripId.isNotBlank()) {
            val k = v.key
            if (excludeKey != null && k == excludeKey) continue
            if (!seen.add(k)) continue
        }
        usable.add(v)
    }
    if (usable.size <= maxVehicles) return usable

    val safeLat = if (centerLat.isFinite()) centerLat else 46.9480
    val safeLon = if (centerLon.isFinite()) centerLon else 7.4474
    val kx = METRES_PER_DEG * cos(Math.toRadians(safeLat))
    val scratch = DoubleArray(2)

    class Ranked(
        val vehicle: Vehicle,
        val tier: Int,
        val dist2: Double,
        val retainedRank: Int,
        val index: Int,
    )

    val ranked = ArrayList<Ranked>(usable.size)
    for (i in usable.indices) {
        val v = usable[i]
        val hasId = v.tripId.isNotBlank()
        val k = if (hasId) v.key else null
        val tier =
            when {
                k != null && selectedKey != null && k == selectedKey -> 0
                k != null && k in journeyKeys -> 1
                else -> 2
            }
        v.approxLatLon(knownPositions, scratch, knownSnapshot)
        val dx = (scratch[1] - safeLon) * kx
        val dy = (scratch[0] - safeLat) * METRES_PER_DEG
        val dist2 = dx * dx + dy * dy
        val isRetained =
            k != null &&
                ((!knownSnapshot.isEmpty && k in knownSnapshot) || (alreadyShown.isNotEmpty() && k in alreadyShown))
        val retainedRank = if (isRetained) 0 else 1
        ranked.add(Ranked(v, tier, if (dist2.isFinite()) dist2 else Double.MAX_VALUE, retainedRank, i))
    }
    ranked.sortWith { a, b ->
        var cmp = a.tier.compareTo(b.tier)
        if (cmp != 0) return@sortWith cmp
        cmp = a.dist2.compareTo(b.dist2)
        if (cmp != 0) return@sortWith cmp
        cmp = a.retainedRank.compareTo(b.retainedRank)
        if (cmp != 0) return@sortWith cmp
        val ak = a.vehicle.tripId
        val bk = b.vehicle.tripId
        // Tie-break anonymous vehicles as one group. Mixing server index and
        // trip-id comparisons pairwise would not define a transitive ordering.
        if (ak.isBlank() != bk.isBlank()) return@sortWith if (ak.isBlank()) 1 else -1
        if (ak.isNotBlank()) {
            cmp = ak.compareTo(bk)
            if (cmp != 0) return@sortWith cmp
            cmp = a.vehicle.serviceDate.compareTo(b.vehicle.serviceDate)
            if (cmp != 0) return@sortWith cmp
        }
        a.index.compareTo(b.index)
    }
    val out = ArrayList<Vehicle>(maxVehicles)
    for (i in 0 until maxVehicles) out.add(ranked[i].vehicle)
    return out
}

/**
 * Merge a newer fleet answer with the previous fleet (`src/live-layout.ts` `mergeAnswer`), keeping vehicles missing for
 * up to [maxMisses] answers only when they have a stable [VehicleKey], are real fleet vehicles (not trip-only
 * substitutes), and have not exceeded [expireMs] from their original receipt timestamp.
 */
internal fun mergeFleetAnswer(
    previous: List<FleetMember>,
    incoming: List<Vehicle>,
    engineTime: Int?,
    receivedAt: Long,
    nowMs: Long,
    selectedKey: VehicleKey? = null,
    excludeKey: VehicleKey? = null,
    maxMisses: Int = FLEET_MISS_GRACE,
    expireMs: Long = VEHICLE_EXPIRE_MS,
): List<FleetMember> {
    val present = HashSet<VehicleKey>(incoming.size)
    val merged = ArrayList<FleetMember>(incoming.size + min(previous.size, 32))
    for (v in incoming) {
        val isSelected = selectedKey != null && v.tripId.isNotBlank() && v.key == selectedKey
        if (v.tripId.isNotBlank()) present.add(v.key)
        merged.add(
            FleetMember(
                vehicle = v,
                engineTime = engineTime,
                receivedAt = receivedAt,
                missed = 0,
                selected = isSelected,
                sourceTrip = null,
            ),
        )
    }
    if (maxMisses <= 0 || previous.isEmpty()) return merged
    for (old in previous) {
        if (old.sourceTrip != null) continue
        if (old.vehicle.tripId.isBlank()) continue
        val k = old.vehicle.key
        if (k in present) continue
        if (excludeKey != null && k == excludeKey) continue
        if (old.missed >= maxMisses) continue
        if (nowMs - old.receivedAt >= expireMs) continue
        merged.add(
            old.copy(
                missed = old.missed + 1,
                selected = selectedKey != null && k == selectedKey,
            ),
        )
    }
    return merged
}

/**
 * Immutable fleet continuity snapshot used off the main thread so cancelled background builds never lose `newAnswer`
 * transitions or corrupt active missed-answer grace state.
 */
internal data class FleetContinuitySnapshot(
    val scope: FleetScope = FleetScope.Off,
    val lastEngineTime: Int? = null,
    val lastAnswerVehicles: List<Vehicle> = emptyList(),
    val lastAnswerTime: Int? = null,
    val lastAnswerReceivedAt: Long = Long.MIN_VALUE,
    val retainedMissed: List<FleetMember> = emptyList(),
    val fleetMembers: List<FleetMember> = emptyList(),
) {
    fun resolve(
        nextScope: FleetScope,
        vehicles: List<Vehicle>,
        vehicleTime: Int?,
        receivedAt: Long,
        newAnswer: Boolean,
        nowMs: Long,
        centerLat: Double,
        centerLon: Double,
        overlayKey: VehicleKey? = null,
        overlayFocus: TimedVehicle? = null,
        routeTrip: Trip? = null,
        tripReceivedAt: Long = nowMs,
        journeyKeys: Set<VehicleKey> = emptySet(),
        alreadyShown: Set<VehicleKey> = emptySet(),
        knownPositions: Map<VehicleKey, Coord>? = null,
        knownSnapshot: KnownFleetPositions = KnownFleetPositions.EMPTY,
        maxVehicles: Int = FLEET_MAX_VEHICLES,
    ): Pair<FleetContinuitySnapshot, List<FleetMember>> {
        var curScope = scope
        var curLastEngineTime = lastEngineTime
        var curLastAnswerVehicles = lastAnswerVehicles
        var curLastAnswerTime = lastAnswerTime
        var curLastAnswerReceivedAt = lastAnswerReceivedAt
        var curRetainedMissed = retainedMissed
        var curFleetMembers = fleetMembers

        if (nextScope != curScope) {
            curScope = nextScope
            curLastEngineTime = null
            curLastAnswerVehicles = emptyList()
            curLastAnswerTime = null
            curLastAnswerReceivedAt = Long.MIN_VALUE
            curRetainedMissed = emptyList()
            curFleetMembers = emptyList()
        }

        val externalFocus =
            overlayFocus
                ?.takeIf { focus ->
                    focus.vehicle.usableOnMap() &&
                        (if (focus.trip != null) !isTripSubstituteExpired(focus.trip, focus.received, nowMs)
                        else nowMs - focus.received < VEHICLE_EXPIRE_MS)
                }
                ?.let {
                    FleetMember(
                        vehicle = it.vehicle,
                        engineTime = it.time,
                        receivedAt = it.received,
                        missed = 0,
                        selected = true,
                        sourceTrip = it.trip,
                    )
                }

        val activeTrip = if (overlayKey == null && externalFocus == null) routeTrip else null
        val selectedTripKey = activeTrip?.key?.takeIf { it.tripId.isNotBlank() }

        if (nextScope == FleetScope.Off) {
            if (externalFocus != null) return OFF to listOf(externalFocus)
            val fallback =
                activeTrip
                    ?.takeIf { !isTripSubstituteExpired(it, tripReceivedAt, nowMs) }
                    ?.mapVehicle()
                    ?.takeIf { it.usableOnMap() }
                    ?.let {
                        FleetMember(
                            it,
                            activeTrip.position.t,
                            tripReceivedAt,
                            0,
                            selected = true,
                            sourceTrip = activeTrip,
                        )
                    }
            return OFF to listOfNotNull(fallback)
        }

        val outOfOrder =
            newAnswer &&
                curLastEngineTime != null &&
                curLastEngineTime != 0 &&
                vehicleTime != null &&
                vehicleTime != 0 &&
                vehicleTime.toUInt() < curLastEngineTime.toUInt()

        val acceptAnswer = !outOfOrder && (newAnswer || (curLastAnswerVehicles.isEmpty() && vehicles.isNotEmpty()))
        if (acceptAnswer) {
            if (vehicleTime != null && vehicleTime != 0) curLastEngineTime = vehicleTime
            val incomingKeys = HashSet<VehicleKey>(vehicles.size)
            for (v in vehicles) {
                if (v.tripId.isNotBlank() && v.usableOnMap()) incomingKeys.add(v.key)
            }
            val nextMissed = ArrayList<FleetMember>(min(curFleetMembers.size, 32))
            for (old in curFleetMembers) {
                if (old.sourceTrip != null || old.vehicle.tripId.isBlank()) continue
                val k = old.vehicle.key
                if (k in incomingKeys) continue
                if (old.missed >= FLEET_MISS_GRACE) continue
                if (nowMs - old.receivedAt >= VEHICLE_EXPIRE_MS) continue
                nextMissed.add(old.copy(missed = old.missed + 1))
            }
            curRetainedMissed = nextMissed
            curLastAnswerVehicles = vehicles
            curLastAnswerTime = vehicleTime
            curLastAnswerReceivedAt = receivedAt
        }

        val answerExpired = curLastAnswerVehicles.isNotEmpty() && (nowMs - curLastAnswerReceivedAt >= VEHICLE_EXPIRE_MS)
        val sourceVehicles = if (answerExpired) emptyList() else curLastAnswerVehicles

        // A jump between two dense areas can replace the entire answer. Rank
        // grace-period vehicles together with current ones so the renderer
        // never draws two or three full feeds. Keep their original timestamps.
        val missed =
            if (curRetainedMissed.isEmpty()) emptyMap()
            else curRetainedMissed.filter { nowMs - it.receivedAt < VEHICLE_EXPIRE_MS }.associateBy { it.vehicle.key }
        val candidates = if (missed.isEmpty()) sourceVehicles else sourceVehicles + missed.values.map { it.vehicle }
        val priorityKey = selectedTripKey ?: overlayKey
        val priorityInSource =
            priorityKey != null &&
                candidates.any { it.tripId.isNotBlank() && it.key == priorityKey && it.usableOnMap() }
        val reserveExternal = !priorityInSource && (externalFocus != null || activeTrip != null)
        val fleetCap = if (reserveExternal) (maxVehicles - 1).coerceAtLeast(0) else maxVehicles

        val capped =
            selectFleetVehicles(
                vehicles = candidates,
                centerLat = centerLat,
                centerLon = centerLon,
                maxVehicles = fleetCap,
                selectedKey = priorityKey,
                excludeKey = null,
                journeyKeys = journeyKeys,
                alreadyShown = alreadyShown,
                knownPositions = knownPositions,
                knownSnapshot = knownSnapshot,
            )

        val rebuilt = ArrayList<FleetMember>(capped.size)
        for (v in capped) {
            val wasMissing = if (missed.isEmpty()) null else missed[v.key]
            val selected = selectedTripKey != null && v.tripId.isNotBlank() && v.key == selectedTripKey
            rebuilt +=
                when {
                    wasMissing == null -> FleetMember(v, curLastAnswerTime, curLastAnswerReceivedAt, 0, selected)
                    selected == wasMissing.selected -> wasMissing
                    else -> wasMissing.copy(selected = selected)
                }
        }
        curFleetMembers = rebuilt

        val result = ArrayList<FleetMember>(rebuilt.size + 1)
        for (member in rebuilt) {
            if (overlayKey != null && member.vehicle.tripId.isNotBlank() && member.vehicle.key == overlayKey) continue
            result.add(member)
        }
        if (externalFocus != null) {
            result.add(externalFocus)
        } else if (activeTrip != null && result.none { it.selected }) {
            if (!isTripSubstituteExpired(activeTrip, tripReceivedAt, nowMs)) {
                activeTrip
                    .mapVehicle()
                    ?.takeIf { it.usableOnMap() }
                    ?.let { mapped ->
                        result.add(
                            FleetMember(
                                vehicle = mapped,
                                engineTime = activeTrip.position.t,
                                receivedAt = tripReceivedAt,
                                missed = 0,
                                selected = true,
                                sourceTrip = activeTrip,
                            ),
                        )
                    }
            }
        }
        val nextState =
            FleetContinuitySnapshot(
                scope = curScope,
                lastEngineTime = curLastEngineTime,
                lastAnswerVehicles = curLastAnswerVehicles,
                lastAnswerTime = curLastAnswerTime,
                lastAnswerReceivedAt = curLastAnswerReceivedAt,
                retainedMissed = curRetainedMissed,
                fleetMembers = curFleetMembers,
            )
        return nextState to result
    }

    companion object {
        val OFF = FleetContinuitySnapshot()
    }
}

/**
 * Stateful fleet answer coordinator. Tracks scope invalidation, out-of-order timestamps, nearest-first capping, and
 * 2-missed-answer continuity with original age preservation.
 */
internal class FleetContinuity {
    var snapshot: FleetContinuitySnapshot = FleetContinuitySnapshot.OFF
        private set

    fun clear() {
        snapshot = FleetContinuitySnapshot.OFF
    }

    fun resolve(
        nextScope: FleetScope,
        vehicles: List<Vehicle>,
        vehicleTime: Int?,
        receivedAt: Long,
        newAnswer: Boolean,
        nowMs: Long,
        centerLat: Double,
        centerLon: Double,
        overlayKey: VehicleKey? = null,
        overlayFocus: TimedVehicle? = null,
        routeTrip: Trip? = null,
        tripReceivedAt: Long = nowMs,
        journeyKeys: Set<VehicleKey> = emptySet(),
        alreadyShown: Set<VehicleKey> = emptySet(),
        knownPositions: Map<VehicleKey, Coord>? = null,
        maxVehicles: Int = FLEET_MAX_VEHICLES,
    ): List<FleetMember> {
        val (next, members) =
            snapshot.resolve(
                nextScope = nextScope,
                vehicles = vehicles,
                vehicleTime = vehicleTime,
                receivedAt = receivedAt,
                newAnswer = newAnswer,
                nowMs = nowMs,
                centerLat = centerLat,
                centerLon = centerLon,
                overlayKey = overlayKey,
                overlayFocus = overlayFocus,
                routeTrip = routeTrip,
                tripReceivedAt = tripReceivedAt,
                journeyKeys = journeyKeys,
                alreadyShown = alreadyShown,
                knownPositions = knownPositions,
                maxVehicles = maxVehicles,
            )
        snapshot = next
        return members
    }
}

/** Mutable per-vehicle glided motion state (`apps/web/src/live.ts` `KanteShownVehicle`), updated in place. */
internal class ShownState(
    var rec: FleetHop,
    var f: Double = 0.0,
    var atMs: Long = Long.MIN_VALUE,
    var lat: Double = 0.0,
    var lon: Double = 0.0,
    var v: Double = 0.0,
    var prevTrack: Track? = null,
    var moving: Boolean = false,
    var glided: Boolean = false,
)

private class HeldState(
    var back: Double,
    var u: Double,
    var inset: Double,
    var seenStamp: Int,
)

private class OrderPairKey(var first: FleetSlotKey, var second: FleetSlotKey) {
    override fun equals(other: Any?): Boolean = other is OrderPairKey && first == other.first && second == other.second

    override fun hashCode(): Int = 31 * first.hashCode() + second.hashCode()
}

private const val NO_STOP_KEY = Long.MIN_VALUE
private const val WAY_MASK_STREET = 1
private const val WAY_MASK_RAIL = 2

private fun packStopKey(c: Coord): Long {
    if (!c.usable()) return NO_STOP_KEY
    return (c.latE7.toLong() shl 32) or (c.lonE7.toLong() and 0xffffffffL)
}

private fun wayKindMask(mode: Mode): Int =
    when (mode) {
        Mode.MODE_TRAM -> WAY_MASK_STREET or WAY_MASK_RAIL
        Mode.MODE_BUS,
        Mode.MODE_ON_DEMAND -> WAY_MASK_STREET
        else -> if (mode.onRails()) WAY_MASK_RAIL else 0
    }

/**
 * Frame-to-frame vehicle continuity and queue spacing (`apps/web/src/live.ts` `showVehicle` and `src/live-layout.ts`
 * `VehicleLayout`). Retained across [VehicleDrawing] swaps so vehicles never snap on stream updates and never stack on
 * top of one another at the same platform.
 *
 * Frame loop uses pre-allocated primitive arrays and a flat open-addressed spatial grid to avoid per-frame heap
 * allocations and O(n²) pairwise checks.
 */
internal class FleetLayout {
    /** The vehicle somebody sits in, where their phone has it; null: it goes by its times, as the others do. */
    var own: ((VehicleKey, VehicleMotion) -> OwnPlaced?)? = null
    private var ownKey: FleetSlotKey? = null

    private val shown = HashMap<FleetSlotKey, ShownState>()
    private val held = HashMap<FleetSlotKey, HeldState>()
    private val order = HashMap<OrderPairKey, FleetSlotKey>()
    private val orderProbe = OrderPairKey(FleetSlotKey.Transient(-1L, -1), FleetSlotKey.Transient(-1L, -1))

    private var frameCounter = 0
    private var seenStamp = 0
    private var lastPlaceMs = Long.MIN_VALUE

    private val pointScratch = DoubleArray(2)
    private val poseScratch = DoubleArray(6)

    // Pre-allocated flat arrays for `place`, sized to active near vehicles (typically <= 40, capped <= 302).
    private var capacity = 64
    private var itemPieceIdx = IntArray(capacity)
    private var itemKeys = arrayOfNulls<FleetSlotKey>(capacity)
    private var itemMotions = arrayOfNulls<VehicleMotion>(capacity)
    private var itemShown = arrayOfNulls<ShownState>(capacity)
    private var itemLen = DoubleArray(capacity)
    private var itemInset = DoubleArray(capacity)
    private var itemCLat = DoubleArray(capacity)
    private var itemCLon = DoubleArray(capacity)
    private var itemDirX = DoubleArray(capacity)
    private var itemDirY = DoubleArray(capacity)
    private var itemHasTrack = BooleanArray(capacity)
    private var itemWayMask = IntArray(capacity)
    private var itemFromKey = LongArray(capacity)
    private var itemToKey = LongArray(capacity)
    private var itemHeldBack = DoubleArray(capacity)
    private var itemHeldState = arrayOfNulls<HeldState>(capacity)
    private var itemRoom = DoubleArray(capacity)
    private var itemAheadGoes = DoubleArray(capacity)
    private var itemCellX = IntArray(capacity)
    private var itemCellY = IntArray(capacity)
    private var nextInCell = IntArray(capacity)
    private var itemIsFresh = BooleanArray(capacity)
    private var itemFreshBack = DoubleArray(capacity)
    private var itemSolvedBack = DoubleArray(capacity)
    private var itemSolvedMoving = BooleanArray(capacity)

    private var pairCapacity = 128
    private var pairRear = IntArray(pairCapacity)
    private var pairFront = IntArray(pairCapacity)
    private var pairRaw = DoubleArray(pairCapacity)
    private var pairNeed = DoubleArray(pairCapacity)

    private var gridSize = 1024 // Power of 2
    private var gridMask = gridSize - 1
    private var gridKeys = LongArray(gridSize)
    private var gridHeads = IntArray(gridSize) { -1 }
    private var touchedSlots = IntArray(capacity)
    private var touchedCount = 0

    fun clear() {
        shown.clear()
        held.clear()
        order.clear()
        lastPlaceMs = Long.MIN_VALUE
    }

    /** Snapshot currently tracked stable keys for nearest-first retention preference. */
    fun trackedKeys(): Set<VehicleKey> {
        if (shown.isEmpty()) return emptySet()
        val out = HashSet<VehicleKey>(shown.size)
        for (k in shown.keys) {
            if (k is FleetSlotKey.Stable) out.add(k.key)
        }
        return out
    }

    /** Snapshot currently shown coordinates by [VehicleKey] for accurate mid-hop distance ranking. */
    fun snapshotPositions(): Map<VehicleKey, Coord> {
        if (shown.isEmpty()) return emptyMap()
        val out = HashMap<VehicleKey, Coord>(shown.size)
        for ((k, s) in shown) {
            if (k is FleetSlotKey.Stable && s.lat.isFinite() && s.lon.isFinite()) {
                val c = coord(s.lat, s.lon)
                if (c.usable()) out[k.key] = c
            }
        }
        return out
    }

    /** Single-pass packed snapshot of tracked keys and shown coordinates without `Coord` allocations. */
    internal fun snapshotKnown(): KnownFleetPositions {
        if (shown.isEmpty()) return KnownFleetPositions.EMPTY
        val out = HashMap<VehicleKey, Long>(shown.size)
        for ((k, s) in shown) {
            if (k is FleetSlotKey.Stable) {
                out[k.key] = KnownFleetPositions.pack(s.lat, s.lon)
            }
        }
        return KnownFleetPositions.fromMap(out)
    }

    /** Forget any vehicle state whose key is no longer in the active fleet (`VehicleLayout.forget`). */
    fun retain(keep: Set<FleetSlotKey>) {
        if (keep.isEmpty()) {
            clear()
            return
        }
        shown.keys.retainAll(keep)
        held.keys.retainAll(keep)
        if (order.isNotEmpty()) {
            val it = order.keys.iterator()
            while (it.hasNext()) {
                val pair = it.next()
                if (pair.first !in keep || pair.second !in keep) it.remove()
            }
        }
    }

    fun shownState(key: FleetSlotKey): ShownState? = shown[key]

    /** Whether the last frame drew somebody's own vehicle where their phone has it. */
    val hasOwn: Boolean
        get() = ownKey != null

    /** How far along the way to which stop each vehicle is drawn, by `tripId|serviceDate`. */
    fun shownHops(): Map<String, Pair<Int, Double>> {
        val out = HashMap<String, Pair<Int, Double>>(shown.size)
        for ((k, s) in shown) {
            if (k !is FleetSlotKey.Stable || !s.rec.hasHop) continue
            out["${k.key.tripId}|${k.key.serviceDate}"] = s.rec.nextSeq to (if (s.rec.standing) 1.0 else s.f)
        }
        return out
    }

    fun heldBackMetres(key: FleetSlotKey): Double = if (held.isEmpty()) 0.0 else (held[key]?.back ?: 0.0)

    val hasHeldStates: Boolean
        get() = held.isNotEmpty()

    /**
     * Single-lookup combined check + step for [VehicleDrawing.step]: avoids querying `shown[key]` twice per vehicle per
     * frame.
     */
    fun stepOrReuse(
        index: Int,
        key: FleetSlotKey,
        wasNear: Boolean,
        selected: Boolean,
        motion: VehicleMotion,
        tNow: Double,
        nowMs: Long,
        reducedMotion: Boolean,
    ): ShownState {
        val existing = shown[key]
        val shouldStep =
            if (existing == null) {
                true
            } else if (!reducedMotion) {
                selected || wasNear || ((index + frameCounter) and 7) == 0
            } else {
                existing.glided ||
                    (existing.rec.owner !== motion &&
                        (existing.rec.owner.receivedAt != motion.receivedAt ||
                            existing.rec.owner.answerTime != motion.answerTime ||
                            existing.rec.owner.vehicle != motion.vehicle)) ||
                    existing.atMs == Long.MIN_VALUE ||
                    nowMs < existing.atMs ||
                    nowMs - existing.atMs >= REDUCED_MOTION_STEP_MS
            }
        return if (shouldStep) stepVehicleWithState(key, existing, motion, tNow, nowMs, reducedMotion) else existing!!
    }

    fun shouldStepThisFrame(index: Int, key: FleetSlotKey, wasNear: Boolean, selected: Boolean): Boolean {
        if (selected || wasNear) return true
        if (shown[key] == null) return true
        return ((index + frameCounter) and 7) == 0
    }

    fun shouldStepThisFrame(
        index: Int,
        key: FleetSlotKey,
        wasNear: Boolean,
        selected: Boolean,
        motion: VehicleMotion,
        nowMs: Long,
        reducedMotion: Boolean,
    ): Boolean {
        if (!reducedMotion) return shouldStepThisFrame(index, key, wasNear, selected)
        val s = shown[key] ?: return true
        if (s.glided) return true
        if (
            s.rec.owner !== motion &&
                (s.rec.owner.receivedAt != motion.receivedAt ||
                    s.rec.owner.answerTime != motion.answerTime ||
                    s.rec.owner.vehicle != motion.vehicle)
        ) {
            return true
        }
        if (s.atMs == Long.MIN_VALUE || nowMs < s.atMs) return true
        return nowMs - s.atMs >= REDUCED_MOTION_STEP_MS
    }

    fun beginFrame() {
        frameCounter++
        ownKey = null
    }

    /**
     * Advance one vehicle's glided position to `(tNow, nowMs)` (`apps/web/src/live.ts` `showVehicle`). Never moves
     * backwards along a trip's path and closes moderate answer gaps over ~3 seconds, unless [reducedMotion] is
     * enabled—in which case it snaps directly to the honest route-following position without easing.
     */
    fun stepVehicle(
        key: FleetSlotKey,
        motion: VehicleMotion,
        tNow: Double,
        nowMs: Long,
        reducedMotion: Boolean = false,
    ): ShownState = stepVehicleWithState(key, shown[key], motion, tNow, nowMs, reducedMotion)

    private fun stepVehicleWithState(
        key: FleetSlotKey,
        s: ShownState?,
        motion: VehicleMotion,
        tNow: Double,
        nowMs: Long,
        reducedMotion: Boolean,
    ): ShownState {
        val placed = (key as? FleetSlotKey.Stable)?.let { own?.invoke(it.key, motion) }
        if (placed != null) {
            ownKey = key
            val state = s ?: ShownState(placed.hop).also { shown[key] = it }
            placed.hop.owner.samplePoint(placed.hop, placed.share, null, pointScratch, 0)
            state.rec = placed.hop
            state.f = placed.share
            state.atMs = nowMs
            state.lat = pointScratch[0]
            state.lon = pointScratch[1]
            state.v = placed.speed
            state.prevTrack = null
            state.moving = !reducedMotion && placed.speed > 0.05
            state.glided = !reducedMotion
            return state
        }
        val nextHop = motion.hopAt(tNow)
        if (!nextHop.hasHop) {
            motion.samplePoint(nextHop, 0.0, null, pointScratch, 0)
            val state = s ?: ShownState(nextHop).also { shown[key] = it }
            state.rec = nextHop
            state.f = 0.0
            state.atMs = nowMs
            state.lat = pointScratch[0]
            state.lon = pointScratch[1]
            state.v = 0.0
            state.prevTrack = null
            state.moving = false
            state.glided = !reducedMotion
            return state
        }

        if (reducedMotion) {
            val clampedF = if (nextHop.standing) 0.0 else nextHop.shareAt(tNow).coerceIn(0.0, 1.0)
            val nextSpeed = if (nextHop.standing) 0.0 else nextHop.rateAt(tNow) * nextHop.wayLenM
            val nextPrevTrack =
                when {
                    s == null || !s.rec.hasHop -> null
                    sameHop(s.rec, nextHop) -> s.prevTrack
                    s.rec.to == nextHop.from && !s.rec.standing -> s.rec.track ?: s.prevTrack
                    s.rec.standing && s.rec.from == nextHop.from -> s.prevTrack ?: s.rec.behind
                    else -> null
                }
            nextHop.owner.samplePoint(nextHop, clampedF, nextPrevTrack, pointScratch, 0)
            val state = s ?: ShownState(nextHop).also { shown[key] = it }
            state.rec = nextHop
            state.f = clampedF
            state.atMs = nowMs
            state.lat = pointScratch[0]
            state.lon = pointScratch[1]
            state.v = nextSpeed
            state.prevTrack = nextPrevTrack
            state.moving = false
            state.glided = false
            return state
        }

        val dt =
            if (s != null && s.atMs != Long.MIN_VALUE && nowMs > s.atMs) {
                min(1.0, (nowMs - s.atMs) / 1000.0)
            } else 0.0

        var rec = nextHop
        var goal = 0.0
        var goalRate = 0.0
        var from = s?.f ?: 0.0
        var speed = s?.v ?: 0.0
        var jumped = false
        // Driving into the stop its shown hop ends at while the answer already has it on the next hop.
        var intoStop = false

        if (s == null || !s.rec.hasHop) {
            jumped = true
        } else if (sameHop(s.rec, nextHop)) {
            if (!nextHop.standing) {
                goal = nextHop.shareAt(tNow)
                goalRate = nextHop.rateAt(tNow)
            }
            val prevTrack = s.rec.track
            if (
                prevTrack != null &&
                    s.rec.wayPath.isNotEmpty() &&
                    nextHop.wayPath != s.rec.wayPath &&
                    prevTrack.remainingMetres(s.f) > WAY_KEEP_REMAINING_M
            ) {
                rec = nextHop.withKeptTrack(prevTrack)
            }
        } else if (!s.rec.standing && s.f < 1.0 && reachesOrPassesStop(s.rec, nextHop)) {
            // Answer has it at or already past the stop its hop leads to: finish driving into that stop first.
            rec = s.rec
            goal = 1.0
            goalRate = 0.0
            intoStop = true
        } else if (!nextHop.standing && (s.rec.standing || s.f >= 1.0) && s.rec.to == nextHop.from) {
            // Left the stop it is shown at: drive out along the next hop.
            from = 0.0
            goal = nextHop.shareAt(tNow)
            goalRate = nextHop.rateAt(tNow)
        } else if (nextHop.standing && !s.rec.standing && s.rec.from == nextHop.from) {
            // Shown leaving a stop that a newer answer still has it standing at (delay): brake to a halt, never back.
            rec = s.rec
            goal = s.f
            goalRate = 0.0
        } else {
            jumped = true
        }

        if (s != null && s.rec.hasHop) {
            val candidateShare = if (jumped) (if (rec.standing) 0.0 else rec.shareAt(tNow)) else goal
            if (isBehindShown(s.rec, s.f, rec, candidateShare)) {
                rec = s.rec
                from = s.f
                goal = s.f
                goalRate = 0.0
                jumped = false
                intoStop = false
            }
        }

        val f: Double
        val activelyMoving: Boolean
        if (rec.standing) {
            f = 0.0
            speed = 0.0
            activelyMoving = false
        } else {
            val len = rec.wayLenM
            if (jumped) {
                f = rec.shareAt(tNow)
                speed = rec.rateAt(tNow) * len
                activelyMoving = f < 1.0 && (speed > 0.005 || rec.arr > tNow)
            } else {
                val at = from * len
                val to = goal * len
                val r = goalRate * len
                val err = to - at
                if (err > JUMP_S * max(r, rec.pace * len)) {
                    f = goal
                    speed = r
                    activelyMoving = f < 1.0 && (speed > 0.005 || goalRate > 0.0)
                } else {
                    val cap = maxOf(2.0 * r, 2.0 * rec.pace * len, 1.0)
                    var want =
                        if (err >= 0.0) {
                            min(cap, max(r + err / GLIDE_S, sqrt(2.0 * SHOWN_BRAKE * err)))
                        } else {
                            max(0.0, r + err / GLIDE_S)
                        }
                    want = min(want, sqrt(2.0 * SHOWN_BRAKE * max(0.0, len - at)))
                    if (dt > 0.0) {
                        speed += (want - speed).coerceIn(-SHOWN_ACCEL * dt, SHOWN_ACCEL * dt)
                        speed = max(0.0, speed)
                    }
                    var m = at + speed * dt
                    if (m >= len - 0.02) {
                        m = len
                        speed = 0.0
                    }
                    f = if (len > 0.0) (m / len).coerceIn(0.0, 1.0) else 1.0
                    // Only a vehicle finishing its hop into a stop it then leaves stays "moving" with no glide left;
                    // one waiting for a delayed answer (shown ahead of it) or on a kept way comes to a stand.
                    val continuesPastStop = intoStop && !nextHop.standing
                    activelyMoving = continuesPastStop || (f < 1.0 && (speed > 0.005 || want > 0.005 || goalRate > 0.0))
                }
            }
        }

        val clampedF = f.coerceIn(0.0, 1.0)
        val nextPrevTrack =
            when {
                s == null || !s.rec.hasHop -> null
                s.rec === rec || sameHop(s.rec, rec) -> s.prevTrack
                s.rec.to == rec.from && !s.rec.standing -> s.rec.track ?: s.prevTrack
                s.rec.standing && s.rec.from == rec.from -> s.prevTrack ?: s.rec.behind
                else -> null
            }

        rec.owner.samplePoint(rec, clampedF, nextPrevTrack, pointScratch, 0)
        val state = s ?: ShownState(rec).also { shown[key] = it }
        state.rec = rec
        state.f = clampedF
        state.atMs = nowMs
        state.lat = pointScratch[0]
        state.lon = pointScratch[1]
        state.v = speed
        state.prevTrack = nextPrevTrack
        state.moving = activelyMoving
        state.glided = true
        return state
    }

    /**
     * Begin a queue-spacing batch for `near` vehicles at [nowMs]. Call [addNearCandidate] for each nearby vehicle, then
     * [solveSpacing] to update holdback distances (`backM`) without allocation.
     */
    private var batchCount = 0
    private var batchRefLat = 46.9480
    private var batchMaxCellM = 50.0

    fun beginPlacement() {
        batchCount = 0
        batchMaxCellM = 50.0
    }

    fun addNearCandidate(pieceIndex: Int, key: FleetSlotKey, motion: VehicleMotion, state: ShownState) {
        if (batchCount >= capacity) growCapacity(max(capacity * 2, batchCount + 16))
        val idx = batchCount++
        val len = motion.body.length
        itemPieceIdx[idx] = pieceIndex
        itemKeys[idx] = key
        itemMotions[idx] = motion
        itemShown[idx] = state
        itemLen[idx] = len
        itemWayMask[idx] = wayKindMask(motion.vehicle.line.mode)
        val rec = state.rec
        if (rec.hasHop) {
            itemFromKey[idx] = packStopKey(rec.from)
            itemToKey[idx] = packStopKey(rec.to)
        } else {
            itemFromKey[idx] = NO_STOP_KEY
            itemToKey[idx] = NO_STOP_KEY
        }
        val heldState = if (held.isEmpty()) null else held[key]
        itemHeldState[idx] = heldState
        itemHeldBack[idx] = heldState?.back ?: 0.0
        itemRoom[idx] = Double.POSITIVE_INFINITY
        itemAheadGoes[idx] = 0.0

        val inset = state.rec.owner.samplePose(state.rec, state.f, state.prevTrack, poseScratch)
        if (inset.isFinite()) {
            itemHasTrack[idx] = true
            itemInset[idx] = inset
            itemCLat[idx] = poseScratch[0]
            itemCLon[idx] = poseScratch[1]
            val kx = METRES_PER_DEG * cos(Math.toRadians(poseScratch[2]))
            val dx = (poseScratch[5] - poseScratch[3]) * kx
            val dy = (poseScratch[4] - poseScratch[2]) * METRES_PER_DEG
            val l = hypot(dx, dy)
            if (l > 0.01) {
                itemDirX[idx] = dx / l
                itemDirY[idx] = dy / l
            } else {
                itemDirX[idx] = 0.0
                itemDirY[idx] = 0.0
            }
            batchRefLat = poseScratch[0]
            batchMaxCellM = min(400.0, max(batchMaxCellM, len + ROOM_M + LOOK_M))
        } else {
            itemHasTrack[idx] = false
            itemInset[idx] = 0.0
            itemCLat[idx] = state.lat
            itemCLon[idx] = state.lon
            itemDirX[idx] = 0.0
            itemDirY[idx] = 0.0
        }
    }

    /**
     * Solve same-direction same-track/platform queue spacing (`src/live-layout.ts` `VehicleLayout.place`). Results for
     * `0 until solvedCount` are read via [solvedPieceIndex], [solvedBackMetres], and [solvedQueueMoving].
     */
    var solvedCount: Int = 0
        private set

    fun solvedPieceIndex(i: Int): Int = itemPieceIdx[i]

    fun solvedBackMetres(i: Int): Double = itemSolvedBack[i]

    fun solvedQueueMoving(i: Int): Boolean = itemSolvedMoving[i]

    fun solveSpacing(nowMs: Long, reducedMotion: Boolean = false) {
        val dt =
            if (lastPlaceMs != Long.MIN_VALUE && nowMs > lastPlaceMs) {
                min(1.0, (nowMs - lastPlaceMs) / 1000.0)
            } else 0.0
        lastPlaceMs = nowMs

        val n = batchCount
        solvedCount = n
        if (n == 0) {
            if (held.isNotEmpty()) held.clear()
            return
        }

        val kx = METRES_PER_DEG * cos(Math.toRadians(batchRefLat))
        val cellM = batchMaxCellM
        resetGrid()
        if (n * 2 > gridSize) growGrid(n)
        for (i in 0 until n) {
            if (!itemHasTrack[i] || (itemDirX[i] == 0.0 && itemDirY[i] == 0.0)) {
                nextInCell[i] = -1
                continue
            }
            val cx = floor((itemCLon[i] * kx) / cellM).toInt()
            val cy = floor((itemCLat[i] * METRES_PER_DEG) / cellM).toInt()
            itemCellX[i] = cx
            itemCellY[i] = cy
            insertGrid(packCell(cx, cy), i)
        }

        var pairCount = 0
        for (a in 0 until n) {
            if (!itemHasTrack[a] || (itemDirX[a] == 0.0 && itemDirY[a] == 0.0)) continue
            val cx = itemCellX[a]
            val cy = itemCellY[a]
            for (dxCell in -1..1) {
                for (dyCell in -1..1) {
                    var b = findCellHead(packCell(cx + dxCell, cy + dyCell))
                    while (b != -1) {
                        if (b > a) {
                            pairCount = evaluatePair(a, b, kx, pairCount, reducedMotion)
                        }
                        b = nextInCell[b]
                    }
                }
            }
        }
        resetGrid()

        if (reducedMotion) {
            for (i in 0 until n) {
                itemFreshBack[i] = 0.0
            }
            if (pairCount > 0) {
                val maxIter = min(n, 8)
                for (iter in 0 until maxIter) {
                    var changed = false
                    for (p in 0 until pairCount) {
                        val r = pairRear[p]
                        val f = pairFront[p]
                        val needed = pairNeed[p] - pairRaw[p] + itemFreshBack[f]
                        if (itemKeys[r] == ownKey) continue
                        if (needed > itemFreshBack[r] + 1e-6) {
                            itemFreshBack[r] = needed
                            changed = true
                        }
                    }
                    if (!changed) break
                }
            }
            val stamp = ++seenStamp
            for (i in 0 until n) {
                val key = itemKeys[i]!!
                val state = itemShown[i]!!
                val inset = itemInset[i]
                val back = max(0.0, itemFreshBack[i])
                val existing = itemHeldState[i]
                if (existing == null) {
                    held[key] = HeldState(back, state.v, inset, stamp)
                } else {
                    existing.back = back
                    existing.u = state.v
                    existing.inset = inset
                    existing.seenStamp = stamp
                }
                itemSolvedBack[i] = back
                itemSolvedMoving[i] = false
            }
            if (held.size > n) {
                val it = held.values.iterator()
                while (it.hasNext()) {
                    if (it.next().seenStamp != stamp) it.remove()
                }
            }
            return
        }

        var freshCount = 0
        for (i in 0 until n) {
            val fresh = itemHeldState[i] == null
            itemIsFresh[i] = fresh
            itemFreshBack[i] = 0.0
            if (fresh) freshCount++
        }
        if (freshCount > 0 && pairCount > 0) {
            for (iter in 0 until 4) {
                var changed = false
                for (p in 0 until pairCount) {
                    val r = pairRear[p]
                    if (!itemIsFresh[r] || itemKeys[r] == ownKey) continue
                    val f = pairFront[p]
                    val frontBack = if (itemIsFresh[f]) itemFreshBack[f] else itemHeldBack[f]
                    val needed = pairNeed[p] - pairRaw[p] + frontBack
                    if (needed > itemFreshBack[r] + 1e-6) {
                        itemFreshBack[r] = needed
                        changed = true
                    }
                }
                if (!changed) break
            }
        }

        val stamp = ++seenStamp
        for (i in 0 until n) {
            val key = itemKeys[i]!!
            val state = itemShown[i]!!
            val inset = itemInset[i]
            val r = itemRoom[i]
            val existing = itemHeldState[i]
            val back: Double
            val u: Double
            val queueMoving: Boolean
            if (key == ownKey) {
                // (where the phone has it is where it is: nothing holds it back)
                back = 0.0
                u = state.v
                queueMoving = false
                if (existing == null) held[key] = HeldState(0.0, u, inset, stamp)
                else {
                    existing.back = 0.0
                    existing.u = u
                    existing.inset = inset
                    existing.seenStamp = stamp
                }
            } else if (existing == null) {
                back = max(0.0, itemFreshBack[i])
                u = state.v
                held[key] = HeldState(back, u, inset, stamp)
                queueMoving = back > 0.05 && (r > 0.5 || itemAheadGoes[i] > 0.01)
            } else {
                val gone = max(0.0, state.v * dt + existing.inset - inset)
                val ownSpeed = if (dt > 0.0) gone / dt else state.v
                val free =
                    when {
                        !r.isFinite() -> Double.POSITIVE_INFINITY
                        r < 0.0 -> 0.0
                        else -> itemAheadGoes[i] + sqrt(2.0 * HOLD_BRAKE * 0.8 * max(0.0, r - 0.5))
                    }
                val target = min(ownSpeed + min(MOVE_UP_MPS, existing.back / GLIDE_UP_S), free)
                var nextU =
                    if (dt > 0.0) {
                        max(0.0, existing.u + (target - existing.u).coerceIn(-HOLD_BRAKE * 2.0 * dt, HOLD_ACCEL * dt))
                    } else existing.u
                val nextBack = max(0.0, existing.back + gone - nextU * dt)
                if (nextBack == 0.0) nextU = ownSpeed
                existing.back = nextBack
                existing.u = nextU
                existing.inset = inset
                existing.seenStamp = stamp
                back = nextBack
                u = nextU
                queueMoving = back > 0.05 && (u > 0.01 || target > 0.01)
            }
            itemSolvedBack[i] = back
            itemSolvedMoving[i] = queueMoving
        }

        if (held.size > n) {
            val it = held.values.iterator()
            while (it.hasNext()) {
                if (it.next().seenStamp != stamp) it.remove()
            }
        }
    }

    /**
     * Sample the selected vehicle's glided, queue-adjusted position `ahead` seconds forward without mutating live frame
     * state (`VehicleDrawing.followPoint`).
     */
    fun sampleFollowPoint(
        key: FleetSlotKey,
        motion: VehicleMotion,
        tNow: Double,
        aheadSeconds: Double,
        out: DoubleArray,
    ): Coord? {
        val s = shown[key]
        val backM = held[key]?.back ?: 0.0
        if (s == null || !s.rec.hasHop) {
            val hop = motion.hopAt(tNow + aheadSeconds)
            val share = if (hop.standing) 0.0 else hop.shareAt(tNow + aheadSeconds)
            hop.owner.sampleBody(hop, share, null, backM, out, 0)
        } else {
            var hop = s.rec
            var share = s.f
            var prev = s.prevTrack
            if (aheadSeconds > 0.0) {
                if (!hop.standing && hop.wayLenM > 0.0) {
                    val speed = if (s.v > 0.0) s.v else hop.rateAt(tNow) * hop.wayLenM
                    share = (share + (speed * aheadSeconds) / hop.wayLenM).coerceIn(0.0, 1.0)
                } else if (hop.standing) {
                    val futureHop = motion.hopAt(tNow + aheadSeconds)
                    if (!futureHop.standing && futureHop.from == hop.to) {
                        prev = prev ?: hop.behind
                        hop = futureHop
                        share = futureHop.shareAt(tNow + aheadSeconds)
                    }
                }
            }
            hop.owner.sampleBody(hop, share, prev, backM, out, 0)
        }
        if (out[0] !in -85.0..85.0 || out[1] !in -180.0..180.0) return null
        return coord(out[0], out[1]).takeIf { it.usable() }
    }

    private fun lookupOrder(keyA: FleetSlotKey, keyB: FleetSlotKey): FleetSlotKey? {
        if (order.isEmpty()) return null
        if (keyA < keyB) {
            orderProbe.first = keyA
            orderProbe.second = keyB
        } else {
            orderProbe.first = keyB
            orderProbe.second = keyA
        }
        return order[orderProbe]
    }

    private fun storeOrder(keyA: FleetSlotKey, keyB: FleetSlotKey, front: FleetSlotKey) {
        val k = if (keyA < keyB) OrderPairKey(keyA, keyB) else OrderPairKey(keyB, keyA)
        order[k] = front
    }

    private fun evaluatePair(
        a: Int,
        b: Int,
        kx: Double,
        currentPairCount: Int,
        reducedMotion: Boolean = false,
    ): Int {
        if ((itemWayMask[a] and itemWayMask[b]) == 0) return currentPairCount

        val dot = itemDirX[a] * itemDirX[b] + itemDirY[a] * itemDirY[b]
        if (dot <= 0.0) return currentPairCount

        val need = (itemLen[a] + itemLen[b]) * 0.5 + ROOM_M
        val backA = itemHeldBack[a]
        val backB = itemHeldBack[b]

        // 1. Same direction through a shared boarding point (`src/live-layout.ts` `throughStop`).
        val aFrom = itemFromKey[a]
        val aTo = itemToKey[a]
        val bFrom = itemFromKey[b]
        val bTo = itemToKey[b]
        if (
            aTo != NO_STOP_KEY && (aTo == bTo || aTo == bFrom) ||
                aFrom != NO_STOP_KEY && (aFrom == bTo || aFrom == bFrom)
        ) {
            val shownA = itemShown[a]!!
            val shownB = itemShown[b]!!
            val insetA = itemInset[a]
            val insetB = itemInset[b]
            var ra = Double.NaN
            var rb = Double.NaN
            for (candidate in 0..3) {
                val stopKey =
                    when (candidate) {
                        0 -> aTo
                        1 -> bTo
                        2 -> aFrom
                        else -> bFrom
                    }
                if (stopKey == NO_STOP_KEY) continue
                val stop =
                    when (candidate) {
                        0 -> shownA.rec.to
                        1 -> shownB.rec.to
                        2 -> shownA.rec.from
                        else -> shownB.rec.from
                    }
                val aAlong = alongFrom(shownA, insetA, stop)
                if (!aAlong.isFinite()) continue
                val bAlong = alongFrom(shownB, insetB, stop)
                if (bAlong.isFinite()) {
                    ra = aAlong
                    rb = bAlong
                    break
                }
            }
            if (ra.isFinite() && rb.isFinite() && abs(ra - rb) < need + LOOK_M + backA + backB) {
                val keyA = itemKeys[a]!!
                val keyB = itemKeys[b]!!
                val da = ra - backA
                val db = rb - backB
                var front = lookupOrder(keyA, keyB)
                if (
                    front == null ||
                        (front == keyA && rb > ra + 2.0 && (reducedMotion || db > da + 2.0)) ||
                        (front == keyB && ra > rb + 2.0 && (reducedMotion || da > db + 2.0))
                ) {
                    front =
                        if (abs(ra - rb) > 0.5) {
                            if (ra > rb) keyA else keyB
                        } else {
                            firstAtStop(keyA, shownA, keyB, shownB)
                        }
                    storeOrder(keyA, keyB, front)
                }
                val frontIdx: Int
                val rearIdx: Int
                val gap: Double
                val raw: Double
                if (front == keyA) {
                    frontIdx = a
                    rearIdx = b
                    gap = da - db
                    raw = ra - rb
                } else {
                    frontIdx = b
                    rearIdx = a
                    gap = db - da
                    raw = rb - ra
                }
                return recordPair(rearIdx, frontIdx, raw, gap, need, currentPairCount)
            }
        }

        // 2. Free-track / street-lane check: parallel direction within 1.5 m lateral offset.
        if (dot < SAME_WAY_COS) return currentPairCount
        val dx = (itemCLon[b] - itemCLon[a]) * kx
        val dy = (itemCLat[b] - itemCLat[a]) * METRES_PER_DEG
        val along = dx * itemDirX[a] + dy * itemDirY[a]
        val maxAlong = need + LOOK_M + backA + backB
        if (abs(along) > maxAlong) return currentPairCount
        val side = abs(-dx * itemDirY[a] + dy * itemDirX[a])
        if (side > LANE_SIDE_M) return currentPairCount

        val keyA = itemKeys[a]!!
        val keyB = itemKeys[b]!!
        val drawnAlong = along - backB + backA
        var front = lookupOrder(keyA, keyB)
        if (
            front == null ||
                (front == keyA && along > 2.0 && (reducedMotion || drawnAlong > 2.0)) ||
                (front == keyB && along < -2.0 && (reducedMotion || drawnAlong < -2.0))
        ) {
            front =
                if (abs(along) > 0.5) {
                    if (along > 0.0) keyB else keyA
                } else {
                    firstAtStop(keyA, itemShown[a]!!, keyB, itemShown[b]!!)
                }
            storeOrder(keyA, keyB, front)
        }
        val frontIdx: Int
        val rearIdx: Int
        val raw: Double
        val gap: Double
        if (front == keyA) {
            frontIdx = a
            rearIdx = b
            raw = -along
            gap = raw + backB - backA
        } else {
            frontIdx = b
            rearIdx = a
            raw = along
            gap = raw + backA - backB
        }
        return recordPair(rearIdx, frontIdx, raw, gap, need, currentPairCount)
    }

    private fun recordPair(rearIdx: Int, frontIdx: Int, raw: Double, gap: Double, need: Double, count: Int): Int {
        if (count >= pairCapacity) growPairs(max(pairCapacity * 2, count + 16))
        pairRear[count] = rearIdx
        pairFront[count] = frontIdx
        pairRaw[count] = raw
        pairNeed[count] = need
        val clearRoom = gap - need
        if (clearRoom < itemRoom[rearIdx]) {
            itemRoom[rearIdx] = clearRoom
            itemAheadGoes[rearIdx] = itemHeldState[frontIdx]?.u ?: 0.0
        }
        return count + 1
    }

    private fun alongFrom(shown: ShownState, inset: Double, stop: Coord): Double {
        if (!stop.usable()) return Double.NaN
        val r = shown.rec
        if (!r.hasHop) return Double.NaN
        if (r.standing) return if (r.from == stop) -inset else Double.NaN
        if (r.to == stop) return -(1.0 - shown.f) * r.wayLenM - inset
        if (r.from == stop) return shown.f * r.wayLenM - inset
        return Double.NaN
    }

    private fun firstAtStop(
        keyA: FleetSlotKey,
        shownA: ShownState,
        keyB: FleetSlotKey,
        shownB: ShownState,
    ): FleetSlotKey {
        val tA = if (shownA.rec.standing) shownA.rec.dep else shownA.rec.arr
        val tB = if (shownB.rec.standing) shownB.rec.dep else shownB.rec.arr
        return when {
            tA != tB -> if (tA < tB) keyA else keyB
            else -> if (keyA < keyB) keyA else keyB
        }
    }

    private fun sameHop(a: FleetHop, b: FleetHop): Boolean =
        a.hasHop && b.hasHop && a.nextSeq == b.nextSeq && a.from == b.from && a.to == b.to

    private fun reachesOrPassesStop(shownHop: FleetHop, nextHop: FleetHop): Boolean =
        if (nextHop.standing) {
            if (shownHop.nextSeq > 0 && nextHop.nextSeq > 0) shownHop.nextSeq == nextHop.nextSeq
            else shownHop.to == nextHop.to
        } else {
            shownHop.to == nextHop.from
        }

    private fun progress(hop: FleetHop, f: Double): Double =
        hop.nextSeq.toDouble() - (if (hop.standing) 0.0 else 0.5 * (1.0 - f))

    private fun isBehindShown(shownHop: FleetHop, shownF: Double, candidateHop: FleetHop, candidateF: Double): Boolean {
        if (shownHop.nextSeq > 0 && candidateHop.nextSeq > 0) {
            return progress(candidateHop, candidateF) < progress(shownHop, shownF) - 1e-9
        }
        if (sameHop(shownHop, candidateHop)) {
            return !candidateHop.standing && !shownHop.standing && candidateF < shownF - 1e-9
        }
        if (shownHop.standing && !candidateHop.standing && candidateHop.to == shownHop.from) return true
        if (!shownHop.standing && candidateHop.to == shownHop.from) return true
        return false
    }

    private fun packCell(cx: Int, cy: Int): Long = (cx.toLong() shl 32) or (cy.toLong() and 0xffffffffL)

    private fun hashCell(cellKey: Long): Int {
        val mixed = cellKey xor (cellKey ushr 33)
        return ((mixed * -0xae502812aa7333L).toInt() ushr 1) and gridMask
    }

    private fun insertGrid(cellKey: Long, itemIndex: Int) {
        var slot = hashCell(cellKey)
        while (true) {
            val head = gridHeads[slot]
            if (head == -1) {
                gridKeys[slot] = cellKey
                gridHeads[slot] = itemIndex
                nextInCell[itemIndex] = -1
                touchedSlots[touchedCount++] = slot
                return
            }
            if (gridKeys[slot] == cellKey) {
                nextInCell[itemIndex] = head
                gridHeads[slot] = itemIndex
                return
            }
            slot = (slot + 1) and gridMask
        }
    }

    private fun findCellHead(cellKey: Long): Int {
        var slot = hashCell(cellKey)
        while (true) {
            val head = gridHeads[slot]
            if (head == -1) return -1
            if (gridKeys[slot] == cellKey) return head
            slot = (slot + 1) and gridMask
        }
    }

    private fun resetGrid() {
        for (i in 0 until touchedCount) {
            gridHeads[touchedSlots[i]] = -1
        }
        touchedCount = 0
    }

    private fun growCapacity(newCap: Int) {
        capacity = newCap
        itemPieceIdx = itemPieceIdx.copyOf(newCap)
        itemKeys = itemKeys.copyOf(newCap)
        itemMotions = itemMotions.copyOf(newCap)
        itemShown = itemShown.copyOf(newCap)
        itemLen = itemLen.copyOf(newCap)
        itemInset = itemInset.copyOf(newCap)
        itemCLat = itemCLat.copyOf(newCap)
        itemCLon = itemCLon.copyOf(newCap)
        itemDirX = itemDirX.copyOf(newCap)
        itemDirY = itemDirY.copyOf(newCap)
        itemHasTrack = itemHasTrack.copyOf(newCap)
        itemWayMask = itemWayMask.copyOf(newCap)
        itemFromKey = itemFromKey.copyOf(newCap)
        itemToKey = itemToKey.copyOf(newCap)
        itemHeldBack = itemHeldBack.copyOf(newCap)
        itemHeldState = itemHeldState.copyOf(newCap)
        itemRoom = itemRoom.copyOf(newCap)
        itemAheadGoes = itemAheadGoes.copyOf(newCap)
        itemCellX = itemCellX.copyOf(newCap)
        itemCellY = itemCellY.copyOf(newCap)
        nextInCell = nextInCell.copyOf(newCap)
        itemIsFresh = itemIsFresh.copyOf(newCap)
        itemFreshBack = itemFreshBack.copyOf(newCap)
        itemSolvedBack = itemSolvedBack.copyOf(newCap)
        itemSolvedMoving = itemSolvedMoving.copyOf(newCap)
        touchedSlots = touchedSlots.copyOf(newCap)
    }

    private fun growGrid(minItems: Int) {
        var next = gridSize
        while (next < minItems * 2) next = next shl 1
        gridSize = next
        gridMask = next - 1
        gridKeys = LongArray(next)
        gridHeads = IntArray(next) { -1 }
    }

    private fun growPairs(newCap: Int) {
        pairCapacity = newCap
        pairRear = pairRear.copyOf(newCap)
        pairFront = pairFront.copyOf(newCap)
        pairRaw = pairRaw.copyOf(newCap)
        pairNeed = pairNeed.copyOf(newCap)
    }
}
