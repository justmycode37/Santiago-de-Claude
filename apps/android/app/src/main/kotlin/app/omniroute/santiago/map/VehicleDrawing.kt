package app.omniroute.santiago.map

import android.graphics.Color
import android.os.SystemClock
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.map.levels.ActiveLevelFilter
import app.omniroute.santiago.map.levels.VehicleLevelSight
import java.util.concurrent.atomic.AtomicLong
import kante.v1.BBox
import kante.v1.Coord
import kante.v1.LiveState
import kante.v1.Vehicle
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import org.json.JSONArray
import org.json.JSONObject

internal const val MIN_VEHICLE_STEP_MS = 33L
internal const val MAX_MOVING_STEP_MS = 500L
internal const val TARGET_VEHICLE_STEP_PX = 1.5
/** While nothing on the screen moves, a vehicle outside it is looked at again after this long at the latest. */
internal const val MAX_ARRIVAL_WAIT_MS = 1_000L
/** What moves behind a sheet is only kept from falling far behind, for the moment the sheet is pulled down. */
internal const val HIDDEN_STEP_MS = 500L
/** The speed a vehicle outside the screen may pick up before it is looked at again. */
private const val ARRIVAL_MPS = 4.0
internal const val VEHICLE_BODY_BUILD_MIN_ZOOM = 14.2
private val NEXT_SNAPSHOT_ID = AtomicLong(1L)

/** What one bounded vehicle motion step found, for pacing the next one. */
internal class VehicleStep(
    val hasVisibleVehicles: Boolean,
    val hasAnyActiveVehicles: Boolean,
    val hasVisibleMoving: Boolean,
    val maxVisibleSpeedMps: Double,
    val nextStaticEventMs: Long,
    /**
     * The soonest a vehicle that moves out of sight, outside the screen or under a sheet, needs a look (-1: none does).
     */
    val nextArrivalMs: Long = -1L,
)

/**
 * Computes the delay to the next motion step from on-screen vehicle speed:
 * - Capped at ~30 steps/sec ([MIN_VEHICLE_STEP_MS]) and chosen for at most ~[TARGET_VEHICLE_STEP_PX] px per step.
 * - Returns `-1L` when paused, when no vehicle is active, or when nothing visible is moving or due to change.
 * - Vehicles moving outside the screen do not set the pace: the next step comes when the first can reach the edge.
 * - Uses [REDUCED_MOTION_STEP_MS] (1 Hz) when reduced motion is enabled.
 */
internal fun vehicleUpdateDelayMs(
    running: Boolean,
    reducedMotion: Boolean,
    hasAnyActiveVehicles: Boolean,
    hasVisibleVehicles: Boolean,
    hasVisibleMoving: Boolean,
    maxVisibleSpeedMps: Double,
    pxPerMetre: Float,
    nextStaticEventMs: Long,
    followAnimating: Boolean,
    nextArrivalMs: Long = -1L,
): Long {
    val frame =
        JSONObject()
            .put("running", running)
            .put("reduced", reducedMotion)
            .put("active", hasAnyActiveVehicles)
            .put("visible", hasVisibleVehicles)
            .put("moving", hasVisibleMoving)
            .put("speed", maxVisibleSpeedMps)
            .put("scale", pxPerMetre.toDouble())
            .put("event", nextStaticEventMs)
            .put("follow", followAnimating)
            .put("arrival", nextArrivalMs)
    return (Rules.ask(RuleName.VEHICLE_MAP, JSONObject().put("delay", frame)) as Number).toLong()
}

/** Samples the local vehicle feed and measured tracks for the Rust map layer. */
internal class VehicleDrawing(
    motions: List<VehicleMotion>,
    private val received: Long,
    private var layout: FleetLayout = FleetLayout(),
) {
    private val snapshotId = NEXT_SNAPSHOT_ID.getAndIncrement()

    private class Drawn(val motion: VehicleMotion, val slotKey: FleetSlotKey) {
        val bg = Color.parseColor(motion.colors.bg)
        val fg = Color.parseColor(motion.colors.fg)
        val day = Color.parseColor(motion.colors.line)
        val night = Color.parseColor(motion.colors.dline)
        val live: Boolean = run {
            val v = motion.vehicle
            val state =
                if (v.hasLiveInfo() && v.liveInfo.state != LiveState.LIVE_STATE_UNSPECIFIED) {
                    v.liveInfo.state
                } else {
                    v.live
                }
            state != LiveState.LIVE_STATE_STALE && state != LiveState.LIVE_STATE_TIMETABLE
        }
        val id =
            when (slotKey) {
                is FleetSlotKey.Stable -> "${slotKey.key.tripId}|${slotKey.key.serviceDate}"
                is FleetSlotKey.Transient -> "#${slotKey.snapshotId}:${slotKey.index}"
            }
        val row =
            JSONObject()
                .put("id", id)
                .put("mode", motion.vehicle.line.modeValue)
                .put("label", motion.label)
                .put("headsign", motion.vehicle.headsign)
                .put("colors", JSONArray(listOf(bg, fg, day, night).map { it and 0xffffff }))
                .put("live", live && !motion.estimate)
                .put("extra", motion.vehicle.extra)
                .put("make", motion.body.appearance)
        var body: JSONObject? = null
        val sampledCoords = DoubleArray(motion.len)
        var shownState: ShownState? = null
        var wasNear = true
        var near = false
        var inViewport = false
        var sampledBody = false
        var moving = false
        var speedMps = 0.0
        var expired = false
        var anchorLat = 0.0
        var anchorLon = 0.0

        fun metresOutside(south: Double, west: Double, north: Double, east: Double, cosLat: Double): Double {
            var minLat = anchorLat
            var maxLat = anchorLat
            var minLon = anchorLon
            var maxLon = anchorLon
            if (sampledBody) {
                for (i in 0 until sampledCoords.size - 1 step 2) {
                    val lat = sampledCoords[i]
                    val lon = sampledCoords[i + 1]
                    if (lat < minLat) minLat = lat else if (lat > maxLat) maxLat = lat
                    if (lon < minLon) minLon = lon else if (lon > maxLon) maxLon = lon
                }
            }
            val lat = max(south - maxLat, minLat - north)
            val lon = max(west - maxLon, minLon - east) * cosLat
            return max(max(lat, lon) * METRES_PER_DEG, 0.0)
        }
    }

    internal var picture = "{}"
        private set

    fun vehicle(id: String): Vehicle? = pieces.firstOrNull { it.id == id && !it.expired }?.motion?.vehicle

    private var lastReducedMotion = false
    // Keep vehicles moving behind a place list. Its pins take label priority just
    // like a focused ride does, without removing or rebuilding the live fleet.
    var placesInFocus = false
    var animating = false
        private set

    internal val vehicleCount: Int
        get() = pieces.size

    private val pieces: List<Drawn>
    private val slotKeys: Set<FleetSlotKey>

    init {
        val sorted = motions.sortedBy { it.selected }
        val assigned = HashSet<FleetSlotKey>(sorted.size)
        val list = ArrayList<Drawn>(sorted.size)
        for (i in sorted.indices) {
            val motion = sorted[i]
            val candidate = slotKeyFor(motion.vehicle, snapshotId, i)
            val key =
                if (assigned.add(candidate)) candidate
                else FleetSlotKey.Transient(snapshotId, i).also { assigned.add(it) }
            list.add(Drawn(motion, key))
        }
        pieces = list
        slotKeys = assigned
    }

    private val selectedEntry = pieces.lastOrNull { it.motion.selected }
    private val selected = selectedEntry?.motion
    private val aim = DoubleArray(selected?.len ?: 0)

    /** Bind a retained [FleetLayout] on the UI thread when swapping snapshots in [MapMarkers]. */
    internal fun attachLayout(shared: FleetLayout) {
        layout = shared
        shared.retain(slotKeys)
    }

    internal fun containsKey(key: VehicleKey): Boolean = FleetSlotKey.Stable(key) in slotKeys

    fun followPoint(key: VehicleKey, ahead: Double): Coord? =
        followPointAt(key, ahead, SystemClock.elapsedRealtime(), EngineClock.engineNow(), lastReducedMotion)

    internal fun followPointAt(
        key: VehicleKey,
        ahead: Double,
        nowMs: Long,
        engineNowS: Double,
        reducedMotion: Boolean = lastReducedMotion,
    ): Coord? {
        val entry = selectedEntry?.takeIf { it.motion.vehicle.key == key } ?: return null
        val motion = entry.motion
        val receivedAt = motion.receivedAt ?: received
        val expired =
            if (motion.sourceTrip != null) {
                isTripSubstituteExpired(motion.sourceTrip, receivedAt, nowMs, engineNowS)
            } else {
                nowMs - receivedAt >= VEHICLE_EXPIRE_MS
            }
        if (expired) return null
        val seconds = motion.elapsedAt(engineNowS, nowMs - receivedAt)
        return layout.sampleFollowPoint(
            key = entry.slotKey,
            motion = motion,
            tNow = motion.answerTime + seconds,
            aheadSeconds = if (reducedMotion) 0.0 else ahead,
            out = aim,
        )
    }

    internal fun step(
        visibleBounds: BBox?,
        zoom: Double,
        tunnels: TunnelNetwork?,
        nowMs: Long,
        engineNowS: Double,
        reducedMotion: Boolean = false,
        edgeMarginM: Double = -1.0,
        openBounds: BBox? = visibleBounds,
        levelFilter: ActiveLevelFilter? = null,
    ): VehicleStep {
        picture = "{}"
        animating = false
        lastReducedMotion = reducedMotion
        if (pieces.isEmpty()) return NOTHING

        layout.beginFrame()

        val hasBounds = visibleBounds != null && visibleBounds.southWest.usable() && visibleBounds.northEast.usable()
        val swLat = if (hasBounds) visibleBounds.southWest.lat else -90.0
        val swLon = if (hasBounds) visibleBounds.southWest.lon else -180.0
        val neLat = if (hasBounds) visibleBounds.northEast.lat else 90.0
        val neLon = if (hasBounds) visibleBounds.northEast.lon else 180.0
        val midLat = if (hasBounds) (swLat + neLat) * 0.5 else 47.0
        val cosLat = cos(Math.toRadians(midLat)).coerceAtLeast(0.1)

        // What can be seen while the camera rests: the screen and the reach of a badge or label over its edge.
        val resting = hasBounds && edgeMarginM >= 0.0
        val edgeLat = if (resting) edgeMarginM / METRES_PER_DEG else 0.0
        val edgeLon = edgeLat / cosLat
        val south = swLat - edgeLat
        val north = neLat + edgeLat
        val west = swLon - edgeLon
        val east = neLon + edgeLon
        val open = openBounds?.takeIf {
            resting && it !== visibleBounds && it.southWest.usable() && it.northEast.usable()
        }

        var anyActive = false
        var anyVisible = false
        var anyVisibleMoving = false
        var maxVisibleSpeed = 0.0
        var nextStaticMs = Long.MAX_VALUE
        var nextArrivalMs = Long.MAX_VALUE

        for (i in pieces.indices) {
            val item = pieces[i]
            val receivedAt = item.motion.receivedAt ?: received
            val age = nowMs - receivedAt
            item.near = false
            item.inViewport = false
            item.body = null
            item.sampledBody = false
            item.moving = false
            item.speedMps = 0.0
            item.expired =
                if (item.motion.sourceTrip != null) {
                    isTripSubstituteExpired(item.motion.sourceTrip, receivedAt, nowMs, engineNowS)
                } else {
                    age >= VEHICLE_EXPIRE_MS
                }
            if (item.expired) continue
            anyActive = true

            if (
                layout.shouldStepThisFrame(
                    i,
                    item.slotKey,
                    item.wasNear || !hasBounds,
                    item.motion.selected,
                    item.motion,
                    nowMs,
                    reducedMotion,
                )
            ) {
                val tNow = item.motion.answerTime + item.motion.elapsedAt(engineNowS, age)
                layout.enqueue(item.slotKey, item.motion, tNow, nowMs, reducedMotion)
            }
        }
        layout.advance(nowMs, reducedMotion)
        val rows = JSONArray()
        for (item in pieces) {
            if (item.expired) continue
            val state = checkNotNull(layout.shownState(item.slotKey))
            rows.put(
                JSONArray()
                    .put(JSONArray().put(state.lat).put(state.lon))
                    .put(layout.heldBackMetres(item.slotKey))
                    .put(item.motion.selected),
            )
        }
        val bounds = JSONArray().put(swLat).put(swLon).put(neLat).put(neLon)
        val viewport = JSONObject().put("bounds", bounds).put("rows", rows)
        val visibility = Rules.ask(RuleName.VEHICLE_MAP, JSONObject().put("viewport", viewport)) as JSONArray
        var index = 0
        for (item in pieces) {
            if (item.expired) continue
            val age = nowMs - (item.motion.receivedAt ?: received)
            val state = checkNotNull(layout.shownState(item.slotKey))
            item.shownState = state
            item.anchorLat = state.lat
            item.anchorLon = state.lon
            item.moving = !reducedMotion && state.moving
            item.speedMps = if (item.moving) state.v else 0.0

            val sight = visibility.getInt(index++)
            val inView = sight == 2
            val isNear = sight != 0
            item.inViewport = inView
            item.wasNear = isNear
            item.near = isNear

            if (inView) {
                anyVisible = true
                if (!item.moving) {
                    val v = item.motion.vehicle
                    if (v.hasOnward()) {
                        val tNow = item.motion.answerTime + item.motion.elapsedAt(engineNowS, age)
                        val depS = v.onward.dep.toUInt().toDouble()
                        if (depS > tNow) {
                            val waitMs = ceil((depS - tNow) * 1000.0).toLong().coerceAtLeast(100L)
                            if (waitMs < nextStaticMs) nextStaticMs = waitMs
                        }
                    }
                    if (age < VEHICLE_DIM_MS) {
                        val toDim = VEHICLE_DIM_MS - age
                        if (toDim < nextStaticMs) nextStaticMs = toDim
                    }
                    val toExpire = VEHICLE_EXPIRE_MS - age
                    if (toExpire in 1L until nextStaticMs) nextStaticMs = toExpire
                }
            }
        }

        if (!anyActive) {
            return NOTHING
        }

        val buildBodies = zoom >= VEHICLE_BODY_BUILD_MIN_ZOOM
        if (buildBodies) {
            layout.beginPlacement()
            for (i in pieces.indices) {
                val item = pieces[i]
                if (item.expired || !item.near) continue
                val state = item.shownState ?: continue
                layout.addNearCandidate(i, item.slotKey, item.motion, state)
            }
            layout.solveSpacing(nowMs, reducedMotion, tunnels)
            for (s in 0 until layout.solvedCount) {
                val piece = pieces[layout.solvedPieceIndex(s)]
                val result = layout.solvedBody(s)
                result.writeBody(piece.sampledCoords, 0)
                piece.body = result
                if (!reducedMotion && layout.solvedQueueMoving(s)) {
                    piece.moving = true
                    piece.speedMps = max(piece.speedMps, 2.0)
                }
            }
        }

        val vehicles = JSONArray()
        for (i in pieces.indices) {
            val item = pieces[i]
            if (item.expired || !item.near) continue
            val state = item.shownState ?: continue

            var baseZ: Double? = null
            var inOpenLevel = false
            if (buildBodies) {
                item.sampledBody = true
                item.anchorLat = item.sampledCoords[0]
                item.anchorLon = item.sampledCoords[1]
            }

            if (levelFilter != null) {
                val sampleCount = if (item.sampledBody) (item.motion.body.cars + 1) else 1
                val sampleBuf =
                    if (item.sampledBody) item.sampledCoords else doubleArrayOf(item.anchorLat, item.anchorLon)
                val sampleOff = if (item.sampledBody) 2 else 0
                val probeCoords =
                    if (sampleOff == 0) sampleBuf
                    else {
                        val slice = DoubleArray(sampleCount * 2)
                        System.arraycopy(sampleBuf, sampleOff, slice, 0, min(slice.size, sampleBuf.size - sampleOff))
                        slice
                    }
                val isTunnel =
                    tunnels != null && item.motion.rail && item.sampledBody && tunnels.onTunnel(item.sampledCoords, 2)
                when (
                    val sight =
                        levelFilter.classify(
                            mode = item.motion.vehicle.line.mode,
                            coordsLatLon = probeCoords,
                            coordCount = sampleCount,
                            onTunnel = isTunnel,
                        )
                ) {
                    VehicleLevelSight.Hide -> {
                        continue
                    }
                    is VehicleLevelSight.Show -> {
                        inOpenLevel = true
                        baseZ = sight.baseZ.toDouble()
                    }
                    VehicleLevelSight.Outside -> Unit
                }
            }

            val body = item.body
            val row =
                item.row
                    .put("at", JSONArray().put(item.anchorLat).put(item.anchorLon))
                    .put("stale", nowMs - (item.motion.receivedAt ?: received) >= VEHICLE_DIM_MS)
                    .put("z", baseZ)
                    .put("cars", if (item.motion.hasDirection) body?.optJSONArray("cars") else null)
                    .put("seen", body?.optJSONArray("seen"))
            val under = JSONArray()
            if (!inOpenLevel && tunnels != null && item.sampledBody && item.motion.rail) {
                for (car in item.motion.body.cars - 1 downTo 0) {
                    under.put(tunnels.onTunnel(item.sampledCoords, 2 + car * 2))
                }
            }
            row.put("tunnel", under)
            if (item.motion.selected) {
                val approach = item.motion.approachFor(state.rec)
                row.put(
                    "platform",
                    approach?.let {
                        val sectors = JSONArray()
                        for ((j, label) in it.labels.withIndex()) {
                            val at = JSONArray().put(it.coordinates[j * 2]).put(it.coordinates[j * 2 + 1])
                            sectors.put(JSONArray().put(label.name).put(at))
                        }
                        JSONObject().put("to", JSONArray().put(it.point.lat).put(it.point.lon)).put("sectors", sectors)
                    },
                )
            }
            vehicles.put(row)

            if (item.inViewport && item.moving) {
                val seen = !resting || item.motion.selected
                val outside = if (seen) 0.0 else item.metresOutside(south, west, north, east, cosLat)
                val away =
                    if (seen || open == null) outside
                    else
                        item.metresOutside(
                            open.southWest.lat - edgeLat,
                            open.southWest.lon - edgeLon,
                            open.northEast.lat + edgeLat,
                            open.northEast.lon + edgeLon,
                            cosLat,
                        )
                if (away > 0.0) {
                    var ms = (away / max(item.speedMps * 1.5, ARRIVAL_MPS) * 1000.0).toLong()
                    if (outside <= 0.0) ms = min(ms, HIDDEN_STEP_MS)
                    if (ms < nextArrivalMs) nextArrivalMs = ms
                } else {
                    anyVisibleMoving = true
                    if (item.speedMps > maxVisibleSpeed) maxVisibleSpeed = item.speedMps
                }
            }
        }
        picture =
            JSONObject()
                .put("rows", vehicles)
                .put("anyZoom", true)
                .put("focus", selectedEntry?.id)
                .put("aside", placesInFocus || selected != null)
                .put("reduced", reducedMotion)
                .toString()
        animating = anyVisibleMoving
        return VehicleStep(
            hasVisibleVehicles = anyVisible,
            hasAnyActiveVehicles = true,
            hasVisibleMoving = anyVisibleMoving,
            maxVisibleSpeedMps = maxVisibleSpeed,
            nextStaticEventMs = if (nextStaticMs == Long.MAX_VALUE) -1L else nextStaticMs,
            nextArrivalMs = if (nextArrivalMs == Long.MAX_VALUE) -1L else nextArrivalMs,
        )
    }

    private companion object {
        val NOTHING =
            VehicleStep(
                hasVisibleVehicles = false,
                hasAnyActiveVehicles = false,
                hasVisibleMoving = false,
                maxVisibleSpeedMps = 0.0,
                nextStaticEventMs = -1L,
            )
    }
}
