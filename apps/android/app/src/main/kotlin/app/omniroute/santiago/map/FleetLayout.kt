package app.omniroute.santiago.map

import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import kante.v1.Coord
import kante.v1.Mode
import kante.v1.Trip
import kante.v1.Vehicle
import kotlin.math.roundToInt
import org.json.JSONArray
import org.json.JSONObject

internal const val FLEET_MAX_VEHICLES = 300
internal const val FLEET_MISS_GRACE = 2
internal const val REDUCED_MOTION_STEP_MS = 1_000L
internal const val PAN_RESELECT_METRES = 800.0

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

/** Prefer the latest displayed point, then the location from the feed. */
private fun Vehicle.knownPoint(
    known: Map<VehicleKey, Coord>?,
    out: DoubleArray,
    knownSnapshot: KnownFleetPositions,
): Boolean {
    if (tripId.isNotBlank() && knownSnapshot.writeLatLon(key, out)) return true
    val position = if (tripId.isNotBlank()) known?.get(key)?.takeIf { it.usable() } else null
    val p = position ?: point.takeIf { hasPoint() && it.usable() } ?: return false
    out[0] = p.lat
    out[1] = p.lon
    return true
}

private fun Vehicle.approximation(): JSONObject {
    val start = from.takeIf { it.usable() } ?: to
    val end = to.takeIf { it.usable() } ?: start
    return JSONObject()
        .put("from", JSONArray().put(start.lat).put(start.lon))
        .put("to", JSONArray().put(end.lat).put(end.lon))
        .put("f", frac.toDouble().takeIf { it.isFinite() })
}

private fun approximatePoints(plans: JSONArray) =
    Rules.ask(RuleName.VEHICLE_MAP, JSONObject().put("points", plans)) as JSONArray

internal fun Vehicle.approxLatLon(
    known: Map<VehicleKey, Coord>? = null,
    out: DoubleArray,
    knownSnapshot: KnownFleetPositions = KnownFleetPositions.EMPTY,
) {
    if (knownPoint(known, out, knownSnapshot)) return
    val p = approximatePoints(JSONArray().put(approximation())).getJSONArray(0)
    out[0] = p.getDouble(0)
    out[1] = p.getDouble(1)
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
    val usable = vehicles.filter { it.usableOnMap() }
    val rows = JSONArray()
    val scratch = DoubleArray(2)
    val plans = JSONArray()
    val unresolved = ArrayList<JSONObject>()
    for (v in usable) {
        val key = v.key.takeIf { v.tripId.isNotBlank() }
        val row =
            JSONObject()
                .put("id", key?.wire())
                .put("retained", key != null && (key in knownSnapshot || key in alreadyShown))
        if (v.knownPoint(knownPositions, scratch, knownSnapshot)) {
            row.put("at", JSONArray().put(scratch[0]).put(scratch[1]))
        } else {
            plans.put(v.approximation())
            unresolved.add(row)
        }
        rows.put(row)
    }
    if (unresolved.isNotEmpty()) {
        val points = approximatePoints(plans)
        unresolved.forEachIndexed { i, row -> row.put("at", points.getJSONArray(i)) }
    }
    val center =
        JSONArray().put(centerLat.takeIf { it.isFinite() } ?: 46.9480).put(centerLon.takeIf { it.isFinite() } ?: 7.4474)
    val rank =
        JSONObject()
            .put("rows", rows)
            .put("limit", maxVehicles)
            .put("at", center)
            .put("selected", selectedKey?.wire())
            .put("exclude", excludeKey?.wire())
            .put("journey", JSONArray(journeyKeys.map { it.wire() }))
    val order = Rules.ask(RuleName.VEHICLE_MAP, JSONObject().put("rank", rank)) as JSONArray
    return List(order.length()) { usable[order.getInt(it)] }
}

private fun VehicleKey.wire() = "$tripId\u0000$serviceDate"

private fun retainedVehicles(
    previous: List<FleetMember>,
    incoming: List<Vehicle>,
    nowMs: Long,
    exclude: VehicleKey? = null,
    limit: Int = FLEET_MISS_GRACE,
    expireMs: Long = VEHICLE_EXPIRE_MS,
): List<FleetMember> {
    val present = JSONArray()
    for (v in incoming) if (v.tripId.isNotBlank()) present.put(v.key.wire())
    if (exclude != null) present.put(exclude.wire())
    val rows = JSONArray()
    for (old in previous) {
        val key = old.vehicle.key.takeIf { old.sourceTrip == null && old.vehicle.tripId.isNotBlank() }
        rows.put(
            JSONObject()
                .put("id", key?.wire())
                .put("missed", old.missed)
                .put("remaining", expireMs - (nowMs - old.receivedAt)),
        )
    }
    val q = JSONObject().put("previous", rows).put("present", present).put("limit", limit)
    val kept = Rules.ask(RuleName.VEHICLE_MAP, JSONObject().put("missed", q)) as JSONArray
    return List(kept.length()) {
        val row = kept.getJSONArray(it)
        previous[row.getInt(0)].copy(missed = row.getInt(1))
    }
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
    val fresh = incoming.map { v ->
        FleetMember(v, engineTime, receivedAt, 0, v.tripId.isNotBlank() && v.key == selectedKey)
    }
    val retained = retainedVehicles(previous, incoming, nowMs, excludeKey, maxMisses, expireMs)
    return fresh + retained.map { it.copy(selected = it.vehicle.key == selectedKey) }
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
            curRetainedMissed = retainedVehicles(curFleetMembers, vehicles.filter { it.usableOnMap() }, nowMs)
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

private class HeldState(val back: Double, val aside: Double)

/** Holds renderer keys, Rust's traffic snapshot and the current display results. */
internal class FleetLayout {
    /** The vehicle somebody sits in, where their phone has it; null: it goes by its times, as the others do. */
    var own: ((VehicleKey, VehicleMotion) -> OwnPlaced?)? = null
    private var ownKey: FleetSlotKey? = null

    private val shown = HashMap<FleetSlotKey, ShownState>()
    private val held = HashMap<FleetSlotKey, HeldState>()
    private var frameCounter = 0

    fun clear() {
        shown.clear()
        held.clear()
        traffic = null
        batch.clear()
        solved = JSONArray()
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

    private val pendingKeys = ArrayList<FleetSlotKey>()
    private val pendingHops = ArrayList<FleetHop>()
    private var frames = JSONArray()

    fun stepVehicle(
        key: FleetSlotKey,
        motion: VehicleMotion,
        tNow: Double,
        nowMs: Long,
        reducedMotion: Boolean = false,
    ): ShownState {
        enqueue(key, motion, tNow, nowMs, reducedMotion)
        advance(nowMs, reducedMotion)
        return checkNotNull(shown[key])
    }

    private fun Track?.measured() =
        JSONArray().put(this?.spanStart ?: 0.0).put(this?.spanEnd ?: 1.0).put(this?.length ?: 0.0)

    private data class Pending(val key: FleetSlotKey, val motion: VehicleMotion, val time: Double)

    private val pending = ArrayList<Pending>()
    private val updates = ArrayList<ShownState>()

    fun enqueue(key: FleetSlotKey, motion: VehicleMotion, tNow: Double, nowMs: Long, reducedMotion: Boolean) {
        val placed = (key as? FleetSlotKey.Stable)?.let { own?.invoke(it.key, motion) }
        if (placed == null) {
            pending.add(Pending(key, motion, tNow))
        } else {
            ownKey = key
            update(key, placed.hop, placed.share, placed.speed, null, nowMs, reducedMotion, placed.speed > 0.05)
        }
    }

    private fun frame(input: Pending, hop: FleetHop, nowMs: Long, reducedMotion: Boolean) {
        val (key, motion, tNow) = input
        val s = shown[key]
        if (!hop.hasHop) {
            update(key, hop, 0.0, 0.0, null, nowMs, reducedMotion, false)
            return
        }
        val old = s?.rec?.takeIf { it.hasHop }
        val previous =
            if (s != null && old != null)
                JSONArray().put(s.f).put(s.v).put(if (old === hop) JSONObject.NULL else old.descriptor)
            else JSONObject.NULL
        val replacement =
            if (s != null && old != null && old.wayPath.isNotEmpty() && old.wayPath != hop.wayPath)
                JSONArray()
                    .put(old.track.measured())
                    .put(hop.track.measured())
                    .put(false)
                    .put(false)
                    .put(false)
                    .put(JSONArray().put(JSONArray().put(s.lat).put(s.lon)).put(motion.plan(hop, s.f, null)))
            else JSONObject.NULL
        val dt = if (s == null || s.atMs == Long.MIN_VALUE) 0.0 else (nowMs - s.atMs) / 1000.0
        // Frame in vehicle_map.rs, in field order. Coordinates are latitude first.
        frames.put(
            JSONArray()
                .put(hop.descriptor)
                .put(hop.schedule(tNow))
                .put(dt)
                .put(motion.vehicle.line.mode == Mode.MODE_RAIL)
                .put(reducedMotion)
                .put(previous)
                .put(replacement),
        )
        pendingKeys.add(key)
        pendingHops.add(hop)
    }

    fun advance(nowMs: Long, reducedMotion: Boolean) {
        if (pending.isNotEmpty()) {
            val rows = JSONArray()
            for (input in pending) rows.put(input.motion.phase(input.time))
            val phases = Rules.ask(RuleName.VEHICLE_MAP, JSONObject().put("phase", rows)) as JSONArray
            for ((i, input) in pending.withIndex()) {
                frame(input, input.motion.resolve(phases.getInt(i)), nowMs, reducedMotion)
            }
            pending.clear()
        }
        val steps = Rules.ask(RuleName.VEHICLE_MAP, JSONObject().put("display", frames)) as JSONArray
        for (i in pendingKeys.indices) {
            val key = pendingKeys[i]
            val s = shown[key]
            val next = pendingHops[i]
            val step = steps.getJSONObject(i)
            val hop =
                when (step.getString("source")) {
                    "previous" -> checkNotNull(s).rec
                    "kept",
                    "adjacent" -> next.withKeptTrack(checkNotNull(s?.rec?.track))
                    else -> next
                }
            val rear =
                when (step.getString("rear")) {
                    "keep" -> s?.prevTrack ?: s?.rec?.takeIf { it.standing }?.behind
                    "arrival" -> s?.rec?.track ?: s?.prevTrack
                    else -> null
                }
            update(
                key,
                hop,
                step.getDouble("f"),
                step.getDouble("speed"),
                rear,
                nowMs,
                reducedMotion,
                step.getBoolean("moving"),
            )
        }
        frames = JSONArray()
        pendingKeys.clear()
        pendingHops.clear()
        if (updates.isEmpty()) return
        val samples = JSONArray()
        for (s in updates) samples.put(s.rec.owner.plan(s.rec, s.f, s.prevTrack))
        val points = Rules.ask(RuleName.VEHICLE_MAP, JSONObject().put("points", samples)) as JSONArray
        for ((i, state) in updates.withIndex()) {
            val point = points.getJSONArray(i)
            state.lat = point.getDouble(0)
            state.lon = point.getDouble(1)
        }
        updates.clear()
    }

    private fun update(
        key: FleetSlotKey,
        hop: FleetHop,
        share: Double,
        speed: Double,
        rear: Track?,
        nowMs: Long,
        reducedMotion: Boolean,
        moving: Boolean,
    ) {
        val state = shown.getOrPut(key) { ShownState(hop) }
        state.rec = hop
        state.f = share
        state.atMs = nowMs
        updates.add(state)
        state.v = speed
        state.prevTrack = rear
        state.moving = !reducedMotion && moving
        state.glided = !reducedMotion
    }

    private data class Candidate(val piece: Int, val key: FleetSlotKey, val row: JSONObject)

    private val batch = ArrayList<Candidate>()
    private var solved = JSONArray()
    private var traffic: String? = null

    fun beginPlacement() {
        batch.clear()
    }

    fun addNearCandidate(pieceIndex: Int, key: FleetSlotKey, motion: VehicleMotion, state: ShownState) {
        val hop = state.rec
        val id =
            when (key) {
                is FleetSlotKey.Stable -> "${key.key.tripId}|${key.key.serviceDate}"
                is FleetSlotKey.Transient -> "#${key.snapshotId}:${key.index}"
            }
        val row =
            JSONObject()
                .put("id", id)
                .put("plan", hop.owner.plan(hop, state.f, state.prevTrack, motion.body))
                .put("at", JSONArray().put(state.lat).put(state.lon))
                .put("speed", state.v)
                .put("width", motion.body.width)
                .put("dep", hop.dep)
                .put("own", key == ownKey)
        if (!hop.onwardPhase && hop.owner.vehicle.hasOnward()) {
            row.put("onward", hop.owner.vehicle.onward.dep.toUInt().toDouble())
        }
        batch.add(Candidate(pieceIndex, key, row))
    }

    val solvedCount: Int
        get() = solved.length()

    fun solvedPieceIndex(i: Int): Int = batch[i].piece

    fun solvedBackMetres(i: Int): Double = solved.getJSONObject(i).getDouble("back")

    fun solvedQueueMoving(i: Int): Boolean = solved.getJSONObject(i).getBoolean("moving")

    fun solvedBody(i: Int): JSONObject = solved.getJSONObject(i).getJSONObject("body")

    fun solveSpacing(nowMs: Long, reducedMotion: Boolean = false, tunnels: TunnelNetwork? = null) {
        val items = JSONArray()
        for (candidate in batch) items.put(candidate.row)
        val query =
            JSONObject()
                .put("clock", nowMs / 1000.0)
                .put("state", traffic)
                .put("items", items)
                .put("snap", reducedMotion)
                .put("draw", true)
                .put("clearance", 2.0)
                .put("check", tunnels != null)
        fun arrange() = Rules.ask(RuleName.VEHICLE_MAP, JSONObject().put("arrange", query)) as JSONObject
        var answer = arrange()
        val checks = answer.optJSONArray("checks")
        if (checks != null && tunnels != null) {
            val levels = JSONArray()
            val axis = DoubleArray(4)
            for (i in 0 until checks.length()) {
                val pair = checks.getJSONArray(i)
                val level = JSONArray()
                for (j in 0..1) {
                    val probe = pair.getJSONObject(j)
                    val at = probe.getJSONArray("at")
                    val toward = probe.getJSONArray("toward")
                    axis[0] = at.getDouble(0)
                    axis[1] = at.getDouble(1)
                    axis[2] = toward.getDouble(0)
                    axis[3] = toward.getDouble(1)
                    val rail = shown.getValue(batch[probe.getInt("i")].key).rec.owner.rail
                    level.put(JSONObject().put("under", rail && tunnels.onTunnel(axis, 0)))
                }
                levels.put(level)
            }
            query.put("levels", levels)
            answer = arrange()
        }
        traffic = answer.getString("state")
        solved = answer.getJSONArray("rows")
        held.clear()
        for (i in batch.indices) {
            val row = solved.getJSONObject(i)
            held[batch[i].key] = HeldState(row.getDouble("back"), row.getDouble("aside"))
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
        val s = shown[key]?.takeIf { it.rec.hasHop }
        val future = motion.hopAt(tNow + aheadSeconds)
        val now = s?.rec ?: future
        val forecast =
            JSONObject()
                .put("shown", s?.let { JSONArray().put(it.f).put(it.v) })
                .put("ahead", aheadSeconds)
                .put("len", now.wayLenM)
                .put("time", now.schedule(tNow))
                .put("standing", now.standing)
                .put("onward", future.takeIf { !it.standing && it.from == now.to }?.schedule(tNow))
        val result = Rules.ask(RuleName.VEHICLE_MAP, JSONObject().put("forecast", forecast)) as JSONArray
        val next = result.getBoolean(0)
        val hop = if (next) future else now
        val prev = s?.prevTrack ?: if (next) now.behind else null
        val offset = held[key]
        hop.owner.sampleBody(hop, result.getDouble(1), prev, offset?.back ?: 0.0, out, 0, offset?.aside ?: 0.0)
        return coord(out[0], out[1])
    }
}
