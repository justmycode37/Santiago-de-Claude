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
import kotlin.math.sqrt

internal const val FLEET_MAX_VEHICLES = 300
internal const val FLEET_MISS_GRACE = 2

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
 * Active feed scope. Switching scope (for example from the general map fleet to a single line,
 * between two lines, or turning the live layer off) invalidates missed-answer grace from the old
 * scope immediately while preserving motion state for vehicles actually present in the new scope.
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
 * - [Stable] uses [VehicleKey] (`tripId` + `serviceDate`) whenever `tripId` is non-blank, carrying
 *   glided position, velocity, and queue order across answer swaps.
 * - [Transient] scopes an anonymous (`tripId.isBlank()`) vehicle to its single snapshot index so
 *   unidentified vehicles never collide with one another or falsely link across answers.
 */
internal sealed interface FleetSlotKey : Comparable<FleetSlotKey> {
    data class Stable(val key: VehicleKey) : FleetSlotKey {
        override fun compareTo(other: FleetSlotKey): Int = when (other) {
            is Stable -> {
                val byTrip = key.tripId.compareTo(other.key.tripId)
                if (byTrip != 0) byTrip else key.serviceDate.compareTo(other.key.serviceDate)
            }
            is Transient -> -1
        }
    }

    data class Transient(val snapshotId: Long, val index: Int) : FleetSlotKey {
        override fun compareTo(other: FleetSlotKey): Int = when (other) {
            is Stable -> 1
            is Transient -> {
                val bySnap = snapshotId.compareTo(other.snapshotId)
                if (bySnap != 0) bySnap else index.compareTo(other.index)
            }
        }
    }
}

internal fun slotKeyFor(vehicle: Vehicle, snapshotId: Long, index: Int): FleetSlotKey =
    if (vehicle.tripId.isNotBlank()) FleetSlotKey.Stable(vehicle.key)
    else FleetSlotKey.Transient(snapshotId, index)

internal fun Vehicle.usableOnMap(): Boolean =
    (hasPoint() && point.usable()) || (from.usable() && to.usable())

/** Approximate current coordinates for nearest-first selection without decoding polylines. */
internal fun Vehicle.approxLatLon(known: Map<VehicleKey, Coord>? = null, out: DoubleArray) {
    if (tripId.isNotBlank() && known != null) {
        val shown = known[key]
        if (shown != null && shown.usable()) {
            out[0] = shown.lat
            out[1] = shown.lon
            return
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
 * Deduplicate usable incoming vehicles and cap to [maxVehicles] nearest `(centerLat, centerLon)`,
 * guaranteeing [selectedKey] (and prioritizing [journeyKeys]) with deterministic tie-breaking.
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
        val tier = when {
            k != null && selectedKey != null && k == selectedKey -> 0
            k != null && k in journeyKeys -> 1
            else -> 2
        }
        v.approxLatLon(knownPositions, scratch)
        val dx = (scratch[1] - safeLon) * kx
        val dy = (scratch[0] - safeLat) * METRES_PER_DEG
        val dist2 = dx * dx + dy * dy
        val retainedRank = if (k != null && k in alreadyShown) 0 else 1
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
        if (ak.isNotBlank() && bk.isNotBlank()) {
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
 * Merge a newer fleet answer with the previous fleet (`src/live-layout.ts` `mergeAnswer`),
 * keeping vehicles missing for up to [maxMisses] answers only when they have a stable [VehicleKey],
 * are real fleet vehicles (not trip-only substitutes), and have not exceeded [expireMs] from their
 * original receipt timestamp.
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
            )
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
            )
        )
    }
    return merged
}

/**
 * Stateful fleet answer coordinator owned by [MapMarkers]. Tracks scope invalidation, out-of-order
 * timestamps, nearest-first capping, 2-missed-answer continuity with original age preservation,
 * and [VehicleMotion] reuse across swaps.
 */
internal class FleetContinuity {
    private var scope: FleetScope = FleetScope.Off
    private var lastEngineTime: Int? = null
    private var lastAnswerVehicles: List<Vehicle> = emptyList()
    private var lastAnswerTime: Int? = null
    private var lastAnswerReceivedAt: Long = 0L
    private var retainedMissed: List<FleetMember> = emptyList()
    private var fleetMembers: List<FleetMember> = emptyList()

    fun clear() {
        scope = FleetScope.Off
        lastEngineTime = null
        lastAnswerVehicles = emptyList()
        lastAnswerTime = null
        lastAnswerReceivedAt = 0L
        retainedMissed = emptyList()
        fleetMembers = emptyList()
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
        if (nextScope != scope) {
            scope = nextScope
            lastEngineTime = null
            lastAnswerVehicles = emptyList()
            lastAnswerTime = null
            lastAnswerReceivedAt = 0L
            retainedMissed = emptyList()
            fleetMembers = emptyList()
        }

        val externalFocus = overlayFocus?.takeIf {
            it.vehicle.usableOnMap() && nowMs - it.received < VEHICLE_EXPIRE_MS
        }?.let {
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
            clear()
            if (externalFocus != null) return listOf(externalFocus)
            val fallback = activeTrip?.takeIf { nowMs - tripReceivedAt < VEHICLE_EXPIRE_MS }
                ?.mapVehicle()?.takeIf { it.usableOnMap() }
                ?.let { FleetMember(it, activeTrip.position.t, tripReceivedAt, 0, selected = true, sourceTrip = activeTrip) }
            return listOfNotNull(fallback)
        }

        val outOfOrder = newAnswer &&
            lastEngineTime != null && lastEngineTime != 0 &&
            vehicleTime != null && vehicleTime != 0 &&
            vehicleTime.toUInt() < lastEngineTime!!.toUInt()

        val acceptAnswer = !outOfOrder && (newAnswer || (lastAnswerVehicles.isEmpty() && vehicles.isNotEmpty()))
        if (acceptAnswer) {
            if (vehicleTime != null && vehicleTime != 0) lastEngineTime = vehicleTime
            val incomingKeys = HashSet<VehicleKey>(vehicles.size)
            for (v in vehicles) {
                if (v.tripId.isNotBlank() && v.usableOnMap()) incomingKeys.add(v.key)
            }
            val nextMissed = ArrayList<FleetMember>(min(fleetMembers.size, 32))
            for (old in fleetMembers) {
                if (old.sourceTrip != null || old.vehicle.tripId.isBlank()) continue
                val k = old.vehicle.key
                if (k in incomingKeys) continue
                if (old.missed >= FLEET_MISS_GRACE) continue
                if (nowMs - old.receivedAt >= VEHICLE_EXPIRE_MS) continue
                nextMissed.add(old.copy(missed = old.missed + 1))
            }
            retainedMissed = nextMissed
            lastAnswerVehicles = vehicles
            lastAnswerTime = vehicleTime
            lastAnswerReceivedAt = receivedAt
        }

        val answerExpired = lastAnswerVehicles.isNotEmpty() && (nowMs - lastAnswerReceivedAt >= VEHICLE_EXPIRE_MS)
        val sourceVehicles = if (answerExpired) emptyList() else lastAnswerVehicles

        val keyInSource = overlayKey != null && (
            sourceVehicles.any { it.tripId.isNotBlank() && it.key == overlayKey && it.usableOnMap() } ||
                retainedMissed.any { it.vehicle.key == overlayKey && nowMs - it.receivedAt < VEHICLE_EXPIRE_MS }
            )
        val tripInSource = selectedTripKey != null && (
            sourceVehicles.any { it.tripId.isNotBlank() && it.key == selectedTripKey && it.usableOnMap() } ||
                retainedMissed.any { it.vehicle.key == selectedTripKey && nowMs - it.receivedAt < VEHICLE_EXPIRE_MS }
            )
        val reserveExternal = (externalFocus != null && !keyInSource) || (activeTrip != null && !tripInSource)
        val fleetCap = if (reserveExternal) (maxVehicles - 1).coerceAtLeast(0) else maxVehicles

        val capped = selectFleetVehicles(
            vehicles = sourceVehicles,
            centerLat = centerLat,
            centerLon = centerLon,
            maxVehicles = fleetCap,
            selectedKey = selectedTripKey ?: overlayKey,
            excludeKey = null,
            journeyKeys = journeyKeys,
            alreadyShown = alreadyShown,
            knownPositions = knownPositions,
        )

        val rebuilt = ArrayList<FleetMember>(capped.size + retainedMissed.size)
        val includedKeys = HashSet<VehicleKey>(capped.size + retainedMissed.size)
        for (v in capped) {
            val isSelected = selectedTripKey != null && v.tripId.isNotBlank() && v.key == selectedTripKey
            if (v.tripId.isNotBlank()) includedKeys.add(v.key)
            rebuilt.add(
                FleetMember(
                    vehicle = v,
                    engineTime = lastAnswerTime,
                    receivedAt = lastAnswerReceivedAt,
                    missed = 0,
                    selected = isSelected,
                    sourceTrip = null,
                )
            )
        }
        for (missed in retainedMissed) {
            val k = missed.vehicle.key
            if (k in includedKeys) continue
            if (nowMs - missed.receivedAt >= VEHICLE_EXPIRE_MS) continue
            includedKeys.add(k)
            val isSelected = selectedTripKey != null && k == selectedTripKey
            rebuilt.add(if (missed.selected == isSelected) missed else missed.copy(selected = isSelected))
        }
        fleetMembers = rebuilt

        val result = ArrayList<FleetMember>(rebuilt.size + 1)
        for (member in rebuilt) {
            if (overlayKey != null && member.vehicle.tripId.isNotBlank() && member.vehicle.key == overlayKey) continue
            result.add(member)
        }
        if (externalFocus != null) {
            result.add(externalFocus)
        } else if (activeTrip != null && result.none { it.selected }) {
            if (nowMs - tripReceivedAt < VEHICLE_EXPIRE_MS) {
                activeTrip.mapVehicle()?.takeIf { it.usableOnMap() }?.let { mapped ->
                    result.add(
                        FleetMember(
                            vehicle = mapped,
                            engineTime = activeTrip.position.t,
                            receivedAt = tripReceivedAt,
                            missed = 0,
                            selected = true,
                            sourceTrip = activeTrip,
                        )
                    )
                }
            }
        }
        return result
    }
}

/** Mutable per-vehicle glided motion state (`src/live.ts` `KanteShownVehicle`), updated in place. */
internal class ShownState(
    var rec: FleetHop,
    var f: Double = 0.0,
    var atMs: Long = Long.MIN_VALUE,
    var lat: Double = 0.0,
    var lon: Double = 0.0,
    var v: Double = 0.0,
    var prevTrack: Track? = null,
    var moving: Boolean = false,
)

private class HeldState(
    var back: Double,
    var u: Double,
    var inset: Double,
    var seenStamp: Int,
)

private data class OrderPairKey(val first: FleetSlotKey, val second: FleetSlotKey)

/**
 * Frame-to-frame vehicle continuity and queue spacing (`src/live.ts` `showVehicle` and
 * `src/live-layout.ts` `VehicleLayout`). Retained across [VehicleDrawing] swaps so vehicles
 * never snap on stream updates and never stack on top of one another at the same platform.
 *
 * Frame loop uses pre-allocated primitive arrays and a flat open-addressed spatial grid to avoid
 * per-frame heap allocations and O(n²) pairwise checks.
 */
internal class FleetLayout {
    private val shown = HashMap<FleetSlotKey, ShownState>()
    private val held = HashMap<FleetSlotKey, HeldState>()
    private val order = HashMap<OrderPairKey, FleetSlotKey>()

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

    fun heldBackMetres(key: FleetSlotKey): Double = held[key]?.back ?: 0.0

    fun shouldStepThisFrame(index: Int, key: FleetSlotKey, wasNear: Boolean, selected: Boolean): Boolean {
        if (selected || wasNear) return true
        if (shown[key] == null) return true
        return ((index + frameCounter) and 7) == 0
    }

    fun beginFrame() {
        frameCounter++
    }

    /**
     * Advance one vehicle's glided position to `(tNow, nowMs)` (`src/live.ts` `showVehicle`).
     * Never moves backwards along a trip's path and closes moderate answer gaps over ~3 seconds.
     */
    fun stepVehicle(key: FleetSlotKey, motion: VehicleMotion, tNow: Double, nowMs: Long): ShownState {
        val s = shown[key]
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
            return state
        }

        val dt = if (s != null && s.atMs != Long.MIN_VALUE && nowMs > s.atMs) {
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
            if (prevTrack != null && s.rec.wayPath.isNotEmpty() && nextHop.wayPath != s.rec.wayPath &&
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
                    var want = if (err >= 0.0) {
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
        val nextPrevTrack = when {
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
        return state
    }

    /**
     * Begin a queue-spacing batch for `near` vehicles at [nowMs]. Call [addNearCandidate] for each
     * nearby vehicle, then [solveSpacing] to update holdback distances (`backM`) without allocation.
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
     * Solve same-direction same-track/platform queue spacing (`src/live-layout.ts` `VehicleLayout.place`).
     * Results for `0 until solvedCount` are read via [solvedPieceIndex], [solvedBackMetres], and [solvedQueueMoving].
     */
    var solvedCount: Int = 0
        private set

    fun solvedPieceIndex(i: Int): Int = itemPieceIdx[i]
    fun solvedBackMetres(i: Int): Double = itemSolvedBack[i]
    fun solvedQueueMoving(i: Int): Boolean = itemSolvedMoving[i]

    fun solveSpacing(nowMs: Long) {
        val dt = if (lastPlaceMs != Long.MIN_VALUE && nowMs > lastPlaceMs) {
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
                            pairCount = evaluatePair(a, b, kx, pairCount)
                        }
                        b = nextInCell[b]
                    }
                }
            }
        }
        resetGrid()

        var freshCount = 0
        for (i in 0 until n) {
            val k = itemKeys[i]!!
            val fresh = !held.containsKey(k)
            itemIsFresh[i] = fresh
            itemFreshBack[i] = 0.0
            if (fresh) freshCount++
        }
        if (freshCount > 0 && pairCount > 0) {
            for (iter in 0 until 4) {
                var changed = false
                for (p in 0 until pairCount) {
                    val r = pairRear[p]
                    if (!itemIsFresh[r]) continue
                    val f = pairFront[p]
                    val frontBack = if (itemIsFresh[f]) itemFreshBack[f] else heldBackMetres(itemKeys[f]!!)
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
            val existing = held[key]
            val back: Double
            val u: Double
            val queueMoving: Boolean
            if (existing == null) {
                back = max(0.0, itemFreshBack[i])
                u = state.v
                held[key] = HeldState(back, u, inset, stamp)
                queueMoving = back > 0.05 && (r > 0.5 || itemAheadGoes[i] > 0.01)
            } else {
                val gone = max(0.0, state.v * dt + existing.inset - inset)
                val ownSpeed = if (dt > 0.0) gone / dt else state.v
                val free = when {
                    !r.isFinite() -> Double.POSITIVE_INFINITY
                    r < 0.0 -> 0.0
                    else -> itemAheadGoes[i] + sqrt(2.0 * HOLD_BRAKE * 0.8 * max(0.0, r - 0.5))
                }
                val target = min(ownSpeed + min(MOVE_UP_MPS, existing.back / GLIDE_UP_S), free)
                var nextU = if (dt > 0.0) {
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
     * Sample the selected vehicle's glided, queue-adjusted position `ahead` seconds forward without
     * mutating live frame state (`VehicleDrawing.followPoint`).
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

    private fun evaluatePair(a: Int, b: Int, kx: Double, currentPairCount: Int): Int {
        val modeA = itemMotions[a]!!.vehicle.line.mode
        val modeB = itemMotions[b]!!.vehicle.line.mode
        if (!sharesWayKind(modeA, modeB)) return currentPairCount

        val need = (itemLen[a] + itemLen[b]) * 0.5 + ROOM_M
        val keyA = itemKeys[a]!!
        val keyB = itemKeys[b]!!
        val backA = heldBackMetres(keyA)
        val backB = heldBackMetres(keyB)
        val dot = itemDirX[a] * itemDirX[b] + itemDirY[a] * itemDirY[b]

        // 1. Same direction through a shared boarding point (`src/live-layout.ts` `throughStop`).
        if (dot > 0.0) {
            val shownA = itemShown[a]!!
            val shownB = itemShown[b]!!
            val insetA = itemInset[a]
            val insetB = itemInset[b]
            var ra = Double.NaN
            var rb = Double.NaN
            for (candidate in 0..3) {
                val stop = when (candidate) {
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
                val da = ra - backA
                val db = rb - backB
                val pk = if (keyA < keyB) OrderPairKey(keyA, keyB) else OrderPairKey(keyB, keyA)
                var front = order[pk]
                if (front == null ||
                    (front == keyA && rb > ra + 2.0 && db > da + 2.0) ||
                    (front == keyB && ra > rb + 2.0 && da > db + 2.0)
                ) {
                    front = if (abs(ra - rb) > 0.5) {
                        if (ra > rb) keyA else keyB
                    } else {
                        firstAtStop(keyA, shownA, keyB, shownB)
                    }
                    order[pk] = front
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
        val side = abs(-dx * itemDirY[a] + dy * itemDirX[a])
        if (side > LANE_SIDE_M || abs(along) > need + LOOK_M + backA + backB) return currentPairCount

        val drawnAlong = along - backB + backA
        val pk = if (keyA < keyB) OrderPairKey(keyA, keyB) else OrderPairKey(keyB, keyA)
        var front = order[pk]
        if (front == null ||
            (front == keyA && along > 2.0 && drawnAlong > 2.0) ||
            (front == keyB && along < -2.0 && drawnAlong < -2.0)
        ) {
            front = if (abs(along) > 0.5) {
                if (along > 0.0) keyB else keyA
            } else {
                firstAtStop(keyA, itemShown[a]!!, keyB, itemShown[b]!!)
            }
            order[pk] = front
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
            itemAheadGoes[rearIdx] = held[itemKeys[frontIdx]!!]?.u ?: 0.0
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

    private fun sharesWayKind(a: Mode, b: Mode): Boolean {
        if (a == b) return a.onRails() || a == Mode.MODE_BUS || a == Mode.MODE_ON_DEMAND
        val aStreet = a == Mode.MODE_BUS || a == Mode.MODE_ON_DEMAND || a == Mode.MODE_TRAM
        val bStreet = b == Mode.MODE_BUS || b == Mode.MODE_ON_DEMAND || b == Mode.MODE_TRAM
        if (aStreet && bStreet) return true
        return a.onRails() && b.onRails()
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

    private fun packCell(cx: Int, cy: Int): Long =
        (cx.toLong() shl 32) or (cy.toLong() and 0xffffffffL)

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
