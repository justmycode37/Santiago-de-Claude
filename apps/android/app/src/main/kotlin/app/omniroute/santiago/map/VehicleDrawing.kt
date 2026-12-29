package app.omniroute.santiago.map

import android.graphics.Color
import android.graphics.PointF
import android.os.SystemClock
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.map.levels.ActiveLevelFilter
import app.omniroute.santiago.map.levels.VehicleLevelSight
import java.util.concurrent.atomic.AtomicLong
import kante.v1.BBox
import kante.v1.Coord
import kante.v1.LiveState
import kante.v1.Vehicle
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToLong
import kotlin.math.sin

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
internal const val VEHICLE_BADGE_OFFSET_2D_DP = 6f
internal const val VEHICLE_BADGE_OFFSET_3D_DP = 14f
internal const val HEADSIGN_PREWARM_MIN_ZOOM = MarkerRules.PILL_READY_ZOOM
internal const val PREWARM_MAX_BADGES = 48
internal const val PREWARM_MAX_HEADSIGNS = 24
internal const val PREWARM_MAX_HEADSIGNS_LOW_MEM = 8

private const val PREWARM_HEADSIGN_SCAN_LIMIT = 64
private const val QUEUE_NEAR_REACH_M = 260.0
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

/** Gives a vehicle's sprites their place in the vehicle layer's atlas: -1 where there is none. */
internal interface VehicleSprites {
    fun badge(key: VehicleBadgeKey): Int

    fun headsign(key: VehicleHeadsignKey): Int

    fun sector(key: VehicleSectorKey): Int
}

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
    if (!running) return -1L
    if (followAnimating && !reducedMotion) return MIN_VEHICLE_STEP_MS
    if (!hasAnyActiveVehicles) return -1L
    if (!hasVisibleVehicles) return -1L
    if (reducedMotion) return REDUCED_MOTION_STEP_MS
    val arrival =
        if (nextArrivalMs < 0L) Long.MAX_VALUE else nextArrivalMs.coerceIn(MIN_VEHICLE_STEP_MS, MAX_ARRIVAL_WAIT_MS)
    if (hasVisibleMoving) {
        val speedPxPerSec = max(0.5, maxVisibleSpeedMps) * pxPerMetre.toDouble().coerceAtLeast(0.01)
        val stepMs = (1000.0 * TARGET_VEHICLE_STEP_PX / speedPxPerSec).roundToLong()
        return min(stepMs.coerceIn(MIN_VEHICLE_STEP_MS, MAX_MOVING_STEP_MS), arrival)
    }
    val static = if (nextStaticEventMs > 0L) nextStaticEventMs.coerceAtLeast(1_000L) else Long.MAX_VALUE
    return min(static, arrival).let { if (it == Long.MAX_VALUE) -1L else it }
}

/**
 * Steps live vehicle motion and queue spacing into a [MarkerScene], which the vehicle layer draws inside MapLibre's own
 * frame: no drift across pan, zoom, rotation and tilt, and no style source to update when a vehicle moves. Tap
 * hit-testing projects visible candidates on demand at tap time only.
 */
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
        val edgeLight = shadeVehicle(bg, 0.55f)
        val edgeDark = shadeVehicle(night, 0.55f)
        val glyph = vehicleGlyph(motion.vehicle.line.mode)
        val extra = motion.vehicle.extra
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
        val iconLight = VehicleBadgeKey(glyph, bg, fg, "", extra, dark = false)
        val iconDark = VehicleBadgeKey(glyph, bg, fg, "", extra, dark = true)
        val pillLight = VehicleBadgeKey(glyph, bg, fg, motion.label, extra, dark = false)
        val pillDark = VehicleBadgeKey(glyph, bg, fg, motion.label, extra, dark = true)
        private val rawHeadsign = motion.vehicle.headsign.trim().take(VehicleGlyphMetrics.HEADSIGN_MAX_CHARS)
        val headsignText = if (rawHeadsign.isEmpty()) "" else "→ $rawHeadsign"
        private val headsignLight = if (headsignText.isEmpty()) null else VehicleHeadsignKey(headsignText, dark = false)
        private val headsignDark = if (headsignText.isEmpty()) null else VehicleHeadsignKey(headsignText, dark = true)

        val sampledCoords = DoubleArray(motion.len)
        var shownState: ShownState? = null
        var backMetres = 0.0
        var wasNear = true
        var near = false
        var inViewport = false
        var sampledBody = false
        var moving = false
        var speedMps = 0.0
        var expired = false
        var dim = false
        var aside = false
        var hiddenByLevel = false
        var anchorLat = 0.0
        var anchorLon = 0.0

        // Per-atlas-generation cached sprite slots so steady-state steps skip HashMap lookups.
        private var slotSprites: VehicleSprites? = null
        private var slotGen = -1
        private var slotIconLight = -1
        private var slotIconDark = -1
        private var slotPillLight = -1
        private var slotPillDark = -1
        private var slotHeadsignLight = -1
        private var slotHeadsignDark = -1

        private fun syncSlotCache(sprites: VehicleSprites, gen: Int) {
            if (slotSprites === sprites && slotGen == gen) return
            slotSprites = sprites
            slotGen = gen
            slotIconLight = -1
            slotIconDark = -1
            slotPillLight = -1
            slotPillDark = -1
            slotHeadsignLight = -1
            slotHeadsignDark = -1
        }

        fun resolveIcon(sprites: VehicleSprites, gen: Int, dark: Boolean): Int {
            syncSlotCache(sprites, gen)
            val cached = if (dark) slotIconDark else slotIconLight
            if (cached >= 0) return cached
            val resolved = sprites.badge(if (dark) iconDark else iconLight)
            if (resolved >= 0) {
                if (dark) slotIconDark = resolved else slotIconLight = resolved
            }
            return resolved
        }

        fun resolvePill(sprites: VehicleSprites, gen: Int, dark: Boolean): Int {
            syncSlotCache(sprites, gen)
            val cached = if (dark) slotPillDark else slotPillLight
            if (cached >= 0) return cached
            val resolved = sprites.badge(if (dark) pillDark else pillLight)
            if (resolved >= 0) {
                if (dark) slotPillDark = resolved else slotPillLight = resolved
            }
            return resolved
        }

        fun resolveHeadsign(sprites: VehicleSprites, gen: Int, nightMap: Boolean): Int {
            val key = if (nightMap) headsignDark else headsignLight
            if (key == null) return -1
            syncSlotCache(sprites, gen)
            val cached = if (nightMap) slotHeadsignDark else slotHeadsignLight
            if (cached >= 0) return cached
            val resolved = sprites.headsign(key)
            if (resolved >= 0) {
                if (nightMap) slotHeadsignDark = resolved else slotHeadsignLight = resolved
            }
            return resolved
        }

        /** How far the whole vehicle, its last coach included, is outside a box: 0 when any of it is inside. */
        fun metresOutside(south: Double, west: Double, north: Double, east: Double, cosLat: Double): Double {
            var minLat = anchorLat
            var maxLat = anchorLat
            var minLon = anchorLon
            var maxLon = anchorLon
            if (sampledBody) {
                for (i in 0 until sampledCoords.size - 1 step 2) {
                    val lat = sampledCoords[i]
                    val lon = sampledCoords[i + 1]
                    if (!lat.isFinite() || !lon.isFinite()) continue
                    if (lat < minLat) minLat = lat else if (lat > maxLat) maxLat = lat
                    if (lon < minLon) minLon = lon else if (lon > maxLon) maxLon = lon
                }
            }
            val lat = max(south - maxLat, minLat - north)
            val lon = max(west - maxLon, minLon - east) * cosLat
            return max(max(lat, lon) * METRES_PER_DEG, 0.0)
        }

        fun iconKey(dark: Boolean) = if (dark) iconDark else iconLight

        fun pillKey(dark: Boolean) = if (dark) pillDark else pillLight

        fun headsignKey(dark: Boolean) = if (dark) headsignDark else headsignLight

        fun fill(dark: Boolean) = if (dark) night else bg

        fun edge(dark: Boolean) = if (dark) edgeDark else edgeLight

        fun focus(dark: Boolean) = if (dark) night else day
    }

    private var stepped = false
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

    // Reusable buffers for on-demand tap hit-testing (zero allocations per tap once sized).
    private var hitAnchorCoords = DoubleArray(0)
    private var hitAnchorPixels = DoubleArray(0)
    private var hitBodyCoords = DoubleArray(0)
    private var hitBodyPixels = DoubleArray(0)
    private var hitCandidates = IntArray(0)
    private var hitBodyOffsets = IntArray(0)

    /** Bind a retained [FleetLayout] on the UI thread when swapping snapshots in [MapMarkers]. */
    internal fun attachLayout(shared: FleetLayout) {
        layout = shared
        shared.retain(slotKeys)
    }

    internal fun containsKey(key: VehicleKey): Boolean = FleetSlotKey.Stable(key) in slotKeys

    /**
     * Optional off-main-thread warmup for distinct badges (and nearest station headsigns when zoomed in) in this fleet
     * snapshot.
     */
    fun prewarm(
        density: Float,
        dark: Boolean,
        nightMap: Boolean = dark,
        includeHeadsigns: Boolean = true,
        maxNewBadges: Int = PREWARM_MAX_BADGES,
        maxNewHeadsigns: Int = PREWARM_MAX_HEADSIGNS,
        shouldContinue: () -> Boolean = { true },
    ) {
        if (pieces.isEmpty() || !shouldContinue()) return
        if (maxNewBadges > 0) {
            val cap = min(pieces.size * 2, maxNewBadges)
            val seen = HashSet<VehicleBadgeKey>(cap)
            val keys = ArrayList<VehicleBadgeKey>(cap)
            fun consider(key: VehicleBadgeKey): Boolean {
                if (!seen.add(key)) return false
                if (VehicleGlyphCache.peekBadge(key, density) != null) return false
                keys.add(key)
                return keys.size >= maxNewBadges
            }
            var full = selectedEntry?.let { consider(it.iconKey(dark)) } == true
            if (!full) {
                for (item in pieces) {
                    if (consider(item.iconKey(dark))) {
                        full = true
                        break
                    }
                }
            }
            if (!full && selectedEntry != null) {
                full = consider(selectedEntry.pillKey(dark))
            }
            if (!full) {
                for (item in pieces) {
                    if (consider(item.pillKey(dark))) break
                }
            }
            if (keys.isNotEmpty()) {
                VehicleGlyphCache.prewarm(keys, density, maxNew = maxNewBadges, shouldContinue = shouldContinue)
            }
        }
        if (includeHeadsigns && maxNewHeadsigns > 0 && shouldContinue()) {
            prewarmHeadsigns(
                density = density,
                nightMap = nightMap,
                maxNew = maxNewHeadsigns,
                shouldContinue = shouldContinue,
            )
        }
    }

    /** Bounded off-main-thread warmup for selected + nearest headsign sprites in this fleet snapshot. */
    internal fun prewarmHeadsigns(
        density: Float,
        nightMap: Boolean,
        maxNew: Int = PREWARM_MAX_HEADSIGNS,
        shouldContinue: () -> Boolean = { true },
    ): Int {
        if (pieces.isEmpty() || maxNew <= 0 || !shouldContinue()) return 0
        val scanLimit = min(pieces.size, PREWARM_HEADSIGN_SCAN_LIMIT)
        val cap = min(scanLimit + 1, maxNew)
        val seen = HashSet<VehicleHeadsignKey>(cap * 2)
        val keys = ArrayList<VehicleHeadsignKey>(cap)
        fun consider(item: Drawn): Boolean {
            val key = item.headsignKey(nightMap) ?: return false
            if (!seen.add(key)) return false
            if (VehicleGlyphCache.peekHeadsign(key, density) != null) return false
            keys.add(key)
            return keys.size >= maxNew
        }
        val full = selectedEntry?.let { consider(it) } == true
        if (!full) {
            for (i in 0 until scanLimit) {
                if (consider(pieces[i])) break
            }
        }
        return if (keys.isEmpty()) 0
        else
            VehicleGlyphCache.prewarmHeadsigns(
                keys = keys,
                density = density,
                maxNew = maxNew,
                shouldContinue = shouldContinue,
            )
    }

    /** The camera follows the actual glided, queue-adjusted centre, even outside the last drawn frame. */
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

    /**
     * Advance glided vehicle positions and queue spacing, and write the visible + pan-buffer vehicles into [scene]
     * (already begun by the caller): coach outlines, bellows, badges and labels as the vehicle layer draws them. [zoom]
     * decides what is worth laying out, the layer decides per frame what shows. [dark] colours the vehicles, [nightMap]
     * their headsign and sector letters, which read as the map's own labels: over satellite imagery those keep the day
     * colours in dark mode too. [edgeMarginM] is how far outside [visibleBounds] a vehicle still shows by its badge or
     * label while the camera rests: only what reaches that far sets the pace, and only that is compared before the
     * scene is published. Negative: the camera moves, and everything it may bring into view counts. [openBounds] is the
     * part of [visibleBounds] no sheet stands over: what moves under the sheet does not set the pace either. Performs
     * zero screen projections.
     */
    internal fun step(
        scene: MarkerScene,
        sprites: VehicleSprites,
        visibleBounds: BBox?,
        zoom: Double,
        pxPerMetre: Float,
        density: Float,
        dark: Boolean,
        tunnels: TunnelNetwork?,
        nowMs: Long,
        engineNowS: Double,
        reducedMotion: Boolean = false,
        nightMap: Boolean = dark,
        edgeMarginM: Double = -1.0,
        openBounds: BBox? = visibleBounds,
        levelFilter: ActiveLevelFilter? = null,
    ): VehicleStep {
        stepped = false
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

        // Viewport margin for counting visible vehicles (covers a long train partially on screen).
        val visPadLat = 160.0 / METRES_PER_DEG
        val visPadLon = visPadLat / cosLat

        // What can be seen while the camera rests: the screen and the reach of a badge or label over its edge.
        val resting = hasBounds && edgeMarginM >= 0.0
        val edgeLat = if (resting) edgeMarginM / METRES_PER_DEG else 0.0
        val edgeLon = edgeLat / cosLat
        val south = swLat - edgeLat
        val north = neLat + edgeLat
        val west = swLon - edgeLon
        val east = neLon + edgeLon
        if (resting) scene.limit(scene.x(west), scene.y(south), scene.x(east), scene.y(north))
        val open = openBounds?.takeIf {
            resting && it !== visibleBounds && it.southWest.usable() && it.northEast.usable()
        }

        // Wider pan-buffer / queue-reach margin so fast pans slide vehicles already laid out smoothly in.
        val spanLat = if (hasBounds) max(0.004, neLat - swLat) else 1.0
        val spanLon = if (hasBounds) max(0.006, neLon - swLon) else 1.0
        val reachLat = max(spanLat, QUEUE_NEAR_REACH_M / METRES_PER_DEG)
        val reachLon = max(spanLon, QUEUE_NEAR_REACH_M / (METRES_PER_DEG * cosLat))

        var anyActive = false
        var anyVisible = false
        var anyVisibleMoving = false
        var maxVisibleSpeed = 0.0
        var nextStaticMs = Long.MAX_VALUE
        var nextArrivalMs = Long.MAX_VALUE
        val hasHeld = layout.hasHeldStates
        val atlasGen = scene.atlasGeneration

        for (i in pieces.indices) {
            val item = pieces[i]
            val receivedAt = item.motion.receivedAt ?: received
            val age = nowMs - receivedAt
            item.near = false
            item.inViewport = false
            item.sampledBody = false
            item.moving = false
            item.speedMps = 0.0
            item.backMetres = 0.0
            item.hiddenByLevel = false
            item.expired =
                if (item.motion.sourceTrip != null) {
                    isTripSubstituteExpired(item.motion.sourceTrip, receivedAt, nowMs, engineNowS)
                } else {
                    age >= VEHICLE_EXPIRE_MS
                }
            item.dim = age >= VEHICLE_DIM_MS || !item.live || item.motion.estimate
            item.aside = (placesInFocus || selected != null) && !item.motion.selected
            if (item.expired) continue
            anyActive = true

            val seconds = item.motion.elapsedAt(engineNowS, age)
            val tNow = item.motion.answerTime + seconds
            val state =
                layout.stepOrReuse(
                    index = i,
                    key = item.slotKey,
                    wasNear = item.wasNear || !hasBounds,
                    selected = item.motion.selected,
                    motion = item.motion,
                    tNow = tNow,
                    nowMs = nowMs,
                    reducedMotion = reducedMotion,
                )
            item.shownState = state
            item.anchorLat = state.lat
            item.anchorLon = state.lon
            item.moving = !reducedMotion && state.moving
            item.speedMps = if (item.moving) state.v else 0.0

            val holdLat = if (hasHeld) layout.heldBackMetres(item.slotKey) / METRES_PER_DEG else 0.0
            val holdLon = if (hasHeld) holdLat / cosLat else 0.0
            val inView =
                !hasBounds ||
                    item.motion.selected ||
                    (state.lat in (swLat - visPadLat - holdLat)..(neLat + visPadLat + holdLat) &&
                        state.lon in (swLon - visPadLon - holdLon)..(neLon + visPadLon + holdLon))
            val isNear =
                !hasBounds ||
                    item.motion.selected ||
                    (state.lat in (swLat - reachLat - holdLat)..(neLat + reachLat + holdLat) &&
                        state.lon in (swLon - reachLon - holdLon)..(neLon + reachLon + holdLon))
            item.inViewport = inView
            item.wasNear = isNear
            item.near = isNear

            if (inView) {
                anyVisible = true
                if (!item.moving) {
                    val v = item.motion.vehicle
                    if (v.hasOnward()) {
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
            stepped = true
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
            layout.solveSpacing(nowMs, reducedMotion)
            for (s in 0 until layout.solvedCount) {
                val piece = pieces[layout.solvedPieceIndex(s)]
                piece.backMetres = layout.solvedBackMetres(s)
                if (!reducedMotion && layout.solvedQueueMoving(s)) {
                    piece.moving = true
                    piece.speedMps = max(piece.speedMps, 2.0)
                }
            }
        }

        val safePxPerM = pxPerMetre.toDouble().coerceAtLeast(0.01)
        val minBodyWidthM =
            (VehicleGlyphMetrics.minBodyWidthDp(max(zoom, VehicleGlyphMetrics.BODY_MIN_ZOOM)) * density) / safePxPerM
        val needPill = zoom >= MarkerRules.PILL_READY_ZOOM
        val needHeadsign = zoom >= MarkerRules.HEADSIGN_READY_ZOOM

        for (i in pieces.indices) {
            val item = pieces[i]
            if (item.expired || !item.near) continue
            val state = item.shownState ?: continue

            var baseZ = 0f
            var inOpenLevel = false
            if (buildBodies) {
                state.rec.owner.sampleBody(
                    hop = state.rec,
                    share = state.f,
                    prevTrack = state.prevTrack,
                    backM = item.backMetres,
                    out = item.sampledCoords,
                    start = 0,
                )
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
                        item.hiddenByLevel = true
                        continue
                    }
                    is VehicleLevelSight.Show -> {
                        inOpenLevel = true
                        baseZ = sight.baseZ.toFloat()
                    }
                    VehicleLevelSight.Outside -> Unit
                }
            }

            if (buildBodies) {
                if (item.motion.hasDirection) {
                    val emittedAnyCar = addBody(item, minBodyWidthM, dark, tunnels, scene, inOpenLevel, baseZ)
                    if (emittedAnyCar) {
                        // Anchor badge at the middle carriage or joint between middle carriages.
                        val cars = item.motion.body.cars
                        val mid = cars / 2
                        if (cars % 2 == 1) {
                            val fIdx = 2 + mid * 2
                            val rIdx = fIdx + 2
                            item.anchorLat = (item.sampledCoords[fIdx] + item.sampledCoords[rIdx]) * 0.5
                            item.anchorLon = (item.sampledCoords[fIdx + 1] + item.sampledCoords[rIdx + 1]) * 0.5
                        } else if (mid > 0) {
                            val jIdx = 2 + mid * 2
                            item.anchorLat = item.sampledCoords[jIdx]
                            item.anchorLon = item.sampledCoords[jIdx + 1]
                        }
                    } else {
                        addDisc(item, dark, scene, baseZ)
                    }
                } else {
                    addDisc(item, dark, scene, baseZ)
                }

                // Selected vehicle platform sector letters at zoom >= 17.
                val age = nowMs - (item.motion.receivedAt ?: received)
                if (item.motion.selected && needHeadsign && age < VEHICLE_DIM_MS) {
                    val approach = item.motion.approachFor(state.rec)
                    if (approach != null && approach.nearby(item.sampledCoords[0], item.sampledCoords[1])) {
                        val color = item.focus(dark)
                        for (sIdx in approach.labels.indices) {
                            scene.sector(
                                scene.x(approach.coordinates[2 * sIdx + 1]),
                                scene.y(approach.coordinates[2 * sIdx]),
                                sprites.sector(VehicleSectorKey(approach.labels[sIdx].name, color, nightMap)),
                            )
                        }
                    }
                }
            }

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

            val x = scene.x(item.anchorLon)
            val y = scene.y(item.anchorLat)
            if (item.motion.selected) scene.focus(x, y, item.focus(dark), baseZ)

            val iconOpacity =
                when {
                    item.aside -> 0.30f
                    item.dim -> 0.45f
                    else -> 1.0f
                }
            scene.badge(
                x,
                y,
                iconOpacity,
                if (item.dim) 0.70f else 1.0f,
                icon = item.resolveIcon(sprites, atlasGen, dark),
                pill = if (needPill && !item.aside) item.resolvePill(sprites, atlasGen, dark) else -1,
                headsign = if (needHeadsign && !item.aside) item.resolveHeadsign(sprites, atlasGen, nightMap) else -1,
                aside = item.aside,
                baseZ = baseZ,
            )
        }

        animating = anyVisibleMoving
        stepped = true
        return VehicleStep(
            hasVisibleVehicles = anyVisible,
            hasAnyActiveVehicles = true,
            hasVisibleMoving = anyVisibleMoving,
            maxVisibleSpeedMps = maxVisibleSpeed,
            nextStaticEventMs = if (nextStaticMs == Long.MAX_VALUE) -1L else nextStaticMs,
            nextArrivalMs = if (nextArrivalMs == Long.MAX_VALUE) -1L else nextArrivalMs,
        )
    }

    private fun addDisc(item: Drawn, dark: Boolean, scene: MarkerScene, baseZ: Float = 0f) {
        val alpha =
            when {
                item.aside -> 0.30f
                item.dim -> 0.55f
                else -> 1.0f
            }
        scene.disc(scene.x(item.anchorLon), scene.y(item.anchorLat), alpha, item.fill(dark), item.edge(dark), baseZ)
    }

    /**
     * Adds the coach outlines (with tapered end cabs) and the bellows between them to [scene]. Returns true if at least
     * one coach was added.
     */
    private fun addBody(
        item: Drawn,
        minBodyWidthM: Double,
        dark: Boolean,
        tunnels: TunnelNetwork?,
        scene: MarkerScene,
        inOpenLevel: Boolean = false,
        baseZ: Float = 0f,
    ): Boolean {
        val body = item.motion.body
        val cars = body.cars
        val coords = item.sampledCoords
        val onRails = tunnels != null && item.motion.rail
        val widthM = max(body.width, minBodyWidthM)
        val halfW = widthM * 0.5
        val design = body.design
        val baseHeightM = (design?.height ?: 1.8) * min(2.0, widthM / body.width)
        val fill = item.fill(dark)
        val edge = item.edge(dark)
        val baseAlpha =
            when {
                item.aside -> 0.30f
                item.dim -> 0.55f
                else -> 1.0f
            }

        var emitted = false
        var prevRearX = Double.NaN
        var prevRearY = Double.NaN
        var prevUnder = false

        for (car in 0 until cars) {
            val frontIdx = 2 + car * 2
            val rearIdx = frontIdx + 2
            val fLat = coords[frontIdx]
            val fLon = coords[frontIdx + 1]
            val rLat = coords[rearIdx]
            val rLon = coords[rearIdx + 1]
            if (!fLat.isFinite() || !fLon.isFinite() || !rLat.isFinite() || !rLon.isFinite()) {
                prevRearX = Double.NaN
                continue
            }
            val midLat = (fLat + rLat) * 0.5
            val cosMid = cos(Math.toRadians(midLat)).coerceAtLeast(0.1)
            val kx = METRES_PER_DEG * cosMid
            val dx = (fLon - rLon) * kx
            val dy = (fLat - rLat) * METRES_PER_DEG
            val span = hypot(dx, dy)
            if (!span.isFinite() || span < 0.2 || span > 1_000.0) {
                prevRearX = Double.NaN
                continue
            }
            val ux = dx / span
            val uy = dy / span
            val sx = -uy
            val sy = ux
            val halfGap = min(span * 0.2, body.gap * 0.5)
            val backInset = if (car == cars - 1) 0.0 else halfGap
            val frontInset = if (car == 0) 0.0 else halfGap
            val lenM = span - backInset - frontInset
            if (lenM < 0.2) {
                prevRearX = Double.NaN
                continue
            }

            val bx = ux * backInset
            val by = uy * backInset
            val fx = ux * (span - frontInset)
            val fy = uy * (span - frontInset)
            val under = !inOpenLevel && onRails && tunnels.onTunnel(coords, frontIdx)
            val carAlpha = if (under) baseAlpha * 0.5f else baseAlpha
            // Standing, a coach is one of three strengths, as its three extrusion layers were.
            val raisedAlpha =
                when {
                    item.aside -> 0.30f
                    item.dim || under -> 0.50f
                    else -> 0.96f
                }
            val heightM = if (under) 0.2 else baseHeightM

            // The coach is laid out in true metres from its rear end; the scene counts Mercator metres.
            val rearX = scene.x(rLon)
            val rearY = scene.y(rLat)
            val k = 1.0 / cosMid

            // Bellows connector to previous (forward) carriage.
            val curFrontX = rearX + fx * k
            val curFrontY = rearY + fy * k
            if (car > 0 && prevRearX.isFinite()) {
                scene.bellows(
                    curFrontX,
                    curFrontY,
                    prevRearX,
                    prevRearY,
                    if (under || prevUnder) baseAlpha * 0.5f else baseAlpha,
                    baseZ,
                )
            }

            val frontCab = car == 0 && design != null
            val rearCab = car == cars - 1 && body.twoCabs && design != null
            val tipHalfW = halfW * (design?.tipWidth ?: 0.8)
            val rawTaper = design?.nose ?: (halfW * 0.8)
            val frontTaper = if (frontCab) min(rawTaper, lenM * 0.35) else 0.0
            val rearTaper = if (rearCab) min(rawTaper, lenM * 0.35) else 0.0
            val taperedRear = rearTaper > 0.05
            val taperedFront = frontTaper > 0.05

            scene.car(
                n = 4 + (if (taperedRear) 2 else 0) + (if (taperedFront) 2 else 0),
                height = heightM.toFloat(),
                alpha = carAlpha,
                alphaRaised = raisedAlpha,
                fill = fill,
                edge = edge,
                under = under,
                baseZ = baseZ,
            )
            var corner = 0

            if (taperedRear) {
                scene.corner(corner++, rearX + (bx + sx * tipHalfW) * k, rearY + (by + sy * tipHalfW) * k)
                scene.corner(
                    corner++,
                    rearX + (bx + ux * rearTaper + sx * halfW) * k,
                    rearY + (by + uy * rearTaper + sy * halfW) * k,
                )
            } else {
                scene.corner(corner++, rearX + (bx + sx * halfW) * k, rearY + (by + sy * halfW) * k)
            }
            if (taperedFront) {
                scene.corner(
                    corner++,
                    rearX + (fx - ux * frontTaper + sx * halfW) * k,
                    rearY + (fy - uy * frontTaper + sy * halfW) * k,
                )
                scene.corner(corner++, rearX + (fx + sx * tipHalfW) * k, rearY + (fy + sy * tipHalfW) * k)
                scene.corner(corner++, rearX + (fx - sx * tipHalfW) * k, rearY + (fy - sy * tipHalfW) * k)
                scene.corner(
                    corner++,
                    rearX + (fx - ux * frontTaper - sx * halfW) * k,
                    rearY + (fy - uy * frontTaper - sy * halfW) * k,
                )
            } else {
                scene.corner(corner++, rearX + (fx + sx * halfW) * k, rearY + (fy + sy * halfW) * k)
                scene.corner(corner++, rearX + (fx - sx * halfW) * k, rearY + (fy - sy * halfW) * k)
            }
            if (taperedRear) {
                scene.corner(
                    corner++,
                    rearX + (bx + ux * rearTaper - sx * halfW) * k,
                    rearY + (by + uy * rearTaper - sy * halfW) * k,
                )
                scene.corner(corner++, rearX + (bx - sx * tipHalfW) * k, rearY + (by - sy * tipHalfW) * k)
            } else {
                scene.corner(corner++, rearX + (bx - sx * halfW) * k, rearY + (by - sy * halfW) * k)
            }

            prevRearX = rearX + bx * k
            prevRearY = rearY + by * k
            prevUnder = under
            emitted = true
        }
        return emitted
    }

    /**
     * On-demand tap hit-testing: projects visible vehicle anchors (and carriage joints at z >= 15) once at tap time
     * without any per-frame projections during pans or gliding.
     */
    internal fun hitAt(
        point: PointF,
        density: Float,
        pxPerMetre: Float,
        zoom: Double,
        tilt: Double,
        dark: Boolean,
        exact: Boolean = false,
        project: (DoubleArray, DoubleArray) -> Unit,
    ): Vehicle? {
        if (!stepped || pieces.isEmpty()) return null

        var candCount = 0
        if (hitCandidates.size < pieces.size) hitCandidates = IntArray(pieces.size)
        for (i in pieces.indices) {
            val item = pieces[i]
            if (!item.expired && item.near && !item.hiddenByLevel) {
                hitCandidates[candCount++] = i
            }
        }
        if (candCount == 0) return null

        val anchorLen = candCount * 2
        if (hitAnchorCoords.size < anchorLen) {
            hitAnchorCoords = DoubleArray(anchorLen)
            hitAnchorPixels = DoubleArray(anchorLen)
        }
        for (c in 0 until candCount) {
            val item = pieces[hitCandidates[c]]
            hitAnchorCoords[c * 2] = item.anchorLat
            hitAnchorCoords[c * 2 + 1] = item.anchorLon
        }
        project(hitAnchorCoords.copyOf(anchorLen), hitAnchorPixels)

        val aboveBody = zoom >= VehicleGlyphMetrics.BODY_MIN_ZOOM
        val usePill = zoom >= VehicleGlyphMetrics.VEH_PILL_ZOOM
        val badgeScale =
            if (aboveBody) VehicleGlyphMetrics.badgeScaleAboveBody(zoom)
            else VehicleGlyphMetrics.iconScaleBelowBody(zoom)
        val badgeOffsetPx = (if (tilt >= 3.0) VEHICLE_BADGE_OFFSET_3D_DP else VEHICLE_BADGE_OFFSET_2D_DP) * density
        val marginDp = VehicleGlyphMetrics.BADGE_MARGIN_DP

        // 1. Direct tap on a visible floating badge or circular pictogram (topmost wins).
        for (c in candCount - 1 downTo 0) {
            val item = pieces[hitCandidates[c]]
            if (aboveBody && item.aside) continue
            val ax = hitAnchorPixels[c * 2].toFloat()
            val ay = hitAnchorPixels[c * 2 + 1].toFloat()
            if (!ax.isFinite() || !ay.isFinite()) continue
            val key = if (aboveBody && usePill) item.pillKey(dark) else item.iconKey(dark)
            val sprite = VehicleGlyphCache.badge(key, density) ?: continue
            val halfW = (sprite.widthDp - 2f * marginDp) * 0.5f * badgeScale * density
            val drawH = (sprite.heightDp - 2f * marginDp) * badgeScale * density
            val hitBadge =
                if (aboveBody) {
                    val bottom = ay - badgeOffsetPx
                    val top = bottom - drawH
                    point.x in (ax - halfW)..(ax + halfW) && point.y in top..bottom
                } else {
                    val halfH = drawH * 0.5f
                    point.x in (ax - halfW)..(ax + halfW) && point.y in (ay - halfH)..(ay + halfH)
                }
            if (hitBadge) return item.motion.vehicle
        }

        // 2. Tap on or within 16 dp of any pictogram, fallback disc, or carriage footprint.
        var best: Vehicle? = null
        var bestOut = if (exact) 0f else VehicleGlyphMetrics.HIT_MARGIN_DP * density

        if (!aboveBody) {
            for (c in candCount - 1 downTo 0) {
                val item = pieces[hitCandidates[c]]
                val ax = hitAnchorPixels[c * 2].toFloat()
                val ay = hitAnchorPixels[c * 2 + 1].toFloat()
                if (!ax.isFinite() || !ay.isFinite()) continue
                val sprite = VehicleGlyphCache.badge(item.iconKey(dark), density)
                val half =
                    if (sprite != null) {
                        max(sprite.widthDp, sprite.heightDp) * 0.5f * badgeScale * density + 4f * density
                    } else {
                        16f * density
                    }
                val out = hypot(point.x - ax, point.y - ay) - half
                if (out < bestOut) {
                    bestOut = out
                    best = item.motion.vehicle
                }
            }
            return best
        }

        // Pack all sampled carriage joints of candidates for one batched projection.
        if (hitBodyOffsets.size < candCount) hitBodyOffsets = IntArray(candCount)
        var packedDoubles = 0
        for (c in 0 until candCount) {
            val item = pieces[hitCandidates[c]]
            if (item.sampledBody && item.motion.hasDirection) {
                hitBodyOffsets[c] = packedDoubles
                packedDoubles += (item.motion.body.cars + 1) * 2
            } else {
                hitBodyOffsets[c] = -1
            }
        }
        if (packedDoubles > 0) {
            if (hitBodyCoords.size < packedDoubles) {
                hitBodyCoords = DoubleArray(packedDoubles)
                hitBodyPixels = DoubleArray(packedDoubles)
            }
            for (c in 0 until candCount) {
                val off = hitBodyOffsets[c]
                if (off < 0) continue
                val item = pieces[hitCandidates[c]]
                val count = (item.motion.body.cars + 1) * 2
                System.arraycopy(item.sampledCoords, 2, hitBodyCoords, off, count)
            }
            project(hitBodyCoords.copyOf(packedDoubles), hitBodyPixels)
        }

        val minW = VehicleGlyphMetrics.minBodyWidthDp(zoom) * density
        val sinTilt = if (tilt >= 3.0) sin(Math.toRadians(tilt)).toFloat() else 0f

        for (c in candCount - 1 downTo 0) {
            val item = pieces[hitCandidates[c]]
            val body = item.motion.body
            val w = max(body.width.toFloat() * pxPerMetre, minW)
            val off = hitBodyOffsets[c]
            if (off < 0) {
                val ax = hitAnchorPixels[c * 2].toFloat()
                val ay = hitAnchorPixels[c * 2 + 1].toFloat()
                if (!ax.isFinite() || !ay.isFinite()) continue
                val out = hypot(point.x - ax, point.y - ay) - w * 0.8f
                if (out < bestOut) {
                    bestOut = out
                    best = item.motion.vehicle
                }
                continue
            }
            val hitHalf = w * 0.5f + 2f * density
            val liftPx =
                if (sinTilt > 0f && body.design != null) {
                    (body.design.height.toFloat() * sinTilt * pxPerMetre * 0.5f)
                } else {
                    0f
                }
            for (car in 0 until body.cars) {
                val fi = off + car * 2
                val ri = fi + 2
                val fx = hitBodyPixels[fi].toFloat()
                val fy = hitBodyPixels[fi + 1].toFloat()
                val rx = hitBodyPixels[ri].toFloat()
                val ry = hitBodyPixels[ri + 1].toFloat()
                if (!fx.isFinite() || !fy.isFinite() || !rx.isFinite() || !ry.isFinite()) continue
                val dGround = segmentDistance(point.x, point.y, rx, ry, fx, fy) - hitHalf
                val d =
                    if (liftPx > 1f) {
                        min(dGround, segmentDistance(point.x, point.y, rx, ry - liftPx, fx, fy - liftPx) - hitHalf)
                    } else {
                        dGround
                    }
                if (d < bestOut) {
                    bestOut = d
                    best = item.motion.vehicle
                }
            }
        }
        return best
    }

    private fun segmentDistance(px: Float, py: Float, ax: Float, ay: Float, bx: Float, by: Float): Float {
        val dx = bx - ax
        val dy = by - ay
        val len2 = dx * dx + dy * dy
        if (abs(len2) < 0.01f) return hypot(px - ax, py - ay)
        val t = (((px - ax) * dx + (py - ay) * dy) / len2).coerceIn(0f, 1f)
        return hypot(px - (ax + t * dx), py - (ay + t * dy))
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
