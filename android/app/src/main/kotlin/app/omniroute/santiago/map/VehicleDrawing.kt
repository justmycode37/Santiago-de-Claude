package app.omniroute.santiago.map

import android.graphics.Color
import android.graphics.PointF
import android.os.SystemClock
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import kante.v1.BBox
import kante.v1.Coord
import kante.v1.LiveState
import kante.v1.Vehicle
import org.json.JSONObject
import java.util.Locale
import java.util.concurrent.atomic.AtomicLong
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
internal const val VEHICLE_BODY_BUILD_MIN_ZOOM = 14.2
internal const val VEHICLE_BADGE_OFFSET_2D_DP = 6f
internal const val VEHICLE_BADGE_OFFSET_3D_DP = 14f

private const val QUEUE_NEAR_REACH_M = 260.0
private val NEXT_SNAPSHOT_ID = AtomicLong(1L)

/** Output of one bounded vehicle motion step for MapLibre's [VEHICLES_BODY] and [VEHICLES] sources. */
internal class VehicleGeoJsonFrame(
    val bodyJson: String,
    val symbolJson: String,
    val neededBadges: List<VehicleBadgeKey>,
    val hasVisibleVehicles: Boolean,
    val hasAnyActiveVehicles: Boolean,
    val hasVisibleMoving: Boolean,
    val maxVisibleSpeedMps: Double,
    val nextStaticEventMs: Long,
)

/**
 * Computes the next MapLibre source update delay from on-screen vehicle speed:
 * - Capped at ~30 updates/sec ([MIN_VEHICLE_STEP_MS]) and chosen for at most ~[TARGET_VEHICLE_STEP_PX] px per step.
 * - Returns `-1L` when paused, when no vehicle is active, or when nothing visible is moving or due to change.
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
): Long {
    if (!running) return -1L
    if (followAnimating && !reducedMotion) return MIN_VEHICLE_STEP_MS
    if (!hasAnyActiveVehicles) return -1L
    if (!hasVisibleVehicles) return -1L
    if (reducedMotion) return REDUCED_MOTION_STEP_MS
    if (hasVisibleMoving) {
        val speedPxPerSec = max(0.5, maxVisibleSpeedMps) * pxPerMetre.toDouble().coerceAtLeast(0.01)
        val stepMs = (1000.0 * TARGET_VEHICLE_STEP_PX / speedPxPerSec).roundToLong()
        return stepMs.coerceIn(MIN_VEHICLE_STEP_MS, MAX_MOVING_STEP_MS)
    }
    return if (nextStaticEventMs > 0L) nextStaticEventMs.coerceAtLeast(1_000L) else -1L
}

/**
 * Steps live vehicle motion and queue spacing into MapLibre GeoJSON sources ([VEHICLES_BODY] and
 * [VEHICLES]) so vehicles render inside MapLibre's own frame with zero drift across pan, zoom,
 * rotation and tilt. Tap hit-testing projects visible candidates on demand at tap time only.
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
        // Every string a step writes is quoted once here: a step serializes each vehicle up to 30 times a second.
        val fillLightJson = colorJson(bg)
        val fillDarkJson = colorJson(night)
        val focusLightJson = colorJson(day)
        val focusDarkJson = colorJson(night)
        val edgeLightJson = colorJson(shadeVehicle(bg, 0.55f))
        val edgeDarkJson = colorJson(shadeVehicle(night, 0.55f))
        val glyph = vehicleGlyph(motion.vehicle.line.mode)
        val extra = motion.vehicle.extra
        val live: Boolean = run {
            val v = motion.vehicle
            val state = if (v.hasLiveInfo() && v.liveInfo.state != LiveState.LIVE_STATE_UNSPECIFIED) {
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
        val iconLightId = iconLight.styleImageId()
        val iconDarkId = iconDark.styleImageId()
        val pillLightId = pillLight.styleImageId()
        val pillDarkId = pillDark.styleImageId()
        private val iconLightJson = JSONObject.quote(iconLightId)
        private val iconDarkJson = JSONObject.quote(iconDarkId)
        private val pillLightJson = JSONObject.quote(pillLightId)
        private val pillDarkJson = JSONObject.quote(pillDarkId)
        private val rawHeadsign = motion.vehicle.headsign.trim().take(VehicleGlyphMetrics.HEADSIGN_MAX_CHARS)
        val headsignText = if (rawHeadsign.isEmpty()) "" else "→ $rawHeadsign"
        val headsignJson: String = JSONObject.quote(headsignText)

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
        var anchorLat = 0.0
        var anchorLon = 0.0

        fun iconKey(dark: Boolean) = if (dark) iconDark else iconLight
        fun pillKey(dark: Boolean) = if (dark) pillDark else pillLight
        fun iconJson(dark: Boolean) = if (dark) iconDarkJson else iconLightJson
        fun pillJson(dark: Boolean) = if (dark) pillDarkJson else pillLightJson
        fun fillJson(dark: Boolean) = if (dark) fillDarkJson else fillLightJson
        fun edgeJson(dark: Boolean) = if (dark) edgeDarkJson else edgeLightJson
        fun focusJson(dark: Boolean) = if (dark) focusDarkJson else focusLightJson
    }

    private var stepped = false
    private var lastReducedMotion = false
    // Keep vehicles moving behind a place list. Its pins take label priority just
    // like a focused ride does, without removing or rebuilding the live fleet.
    var placesInFocus = false
    var animating = false
        private set
    internal val vehicleCount: Int get() = pieces.size
    private val pieces: List<Drawn>
    private val slotKeys: Set<FleetSlotKey>

    init {
        val sorted = motions.sortedBy { it.selected }
        val assigned = HashSet<FleetSlotKey>(sorted.size)
        val list = ArrayList<Drawn>(sorted.size)
        for (i in sorted.indices) {
            val motion = sorted[i]
            val candidate = slotKeyFor(motion.vehicle, snapshotId, i)
            val key = if (assigned.add(candidate)) candidate
                else FleetSlotKey.Transient(snapshotId, i).also { assigned.add(it) }
            list.add(Drawn(motion, key))
        }
        pieces = list
        slotKeys = assigned
    }

    private val selectedEntry = pieces.lastOrNull { it.motion.selected }
    private val selected = selectedEntry?.motion
    private val aim = DoubleArray(selected?.len ?: 0)
    private val bodyBuilder = StringBuilder(4096)
    private val symbolBuilder = StringBuilder(4096)
    private val neededBadgeKeys = ArrayList<VehicleBadgeKey>(64)
    private val neededBadgeSet = HashSet<VehicleBadgeKey>(64)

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

    /** Optional off-main-thread warmup for distinct icon and pill badges in this fleet snapshot. */
    fun prewarm(density: Float, dark: Boolean) {
        if (pieces.isEmpty()) return
        val cap = min(pieces.size * 2, 48)
        val seen = HashSet<VehicleBadgeKey>(cap)
        val keys = ArrayList<VehicleBadgeKey>(cap)
        for (item in pieces) {
            val icon = item.iconKey(dark)
            if (seen.add(icon)) keys.add(icon)
        }
        for (item in pieces) {
            val pill = item.pillKey(dark)
            if (seen.add(pill)) keys.add(pill)
        }
        VehicleGlyphCache.prewarm(keys, density, maxNew = 48)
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
        val expired = if (motion.sourceTrip != null) {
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
     * Advance glided vehicle positions and queue spacing, and serialize the visible + pan-buffer
     * vehicles into MapLibre GeoJSON (`bodyJson` for [VEHICLES_BODY], `symbolJson` for [VEHICLES]).
     * Performs zero screen projections.
     */
    internal fun stepGeoJson(
        visibleBounds: BBox?,
        zoom: Double,
        pxPerMetre: Float,
        density: Float,
        dark: Boolean,
        tunnels: TunnelNetwork?,
        nowMs: Long,
        engineNowS: Double,
        reducedMotion: Boolean = false,
    ): VehicleGeoJsonFrame {
        stepped = false
        animating = false
        lastReducedMotion = reducedMotion
        if (pieces.isEmpty()) {
            return VehicleGeoJsonFrame(
                bodyJson = EMPTY_FEATURES,
                symbolJson = EMPTY_FEATURES,
                neededBadges = emptyList(),
                hasVisibleVehicles = false,
                hasAnyActiveVehicles = false,
                hasVisibleMoving = false,
                maxVisibleSpeedMps = 0.0,
                nextStaticEventMs = -1L,
            )
        }

        layout.beginFrame()

        val hasBounds = visibleBounds != null &&
            visibleBounds.southWest.usable() && visibleBounds.northEast.usable()
        val swLat = if (hasBounds) visibleBounds.southWest.lat else -90.0
        val swLon = if (hasBounds) visibleBounds.southWest.lon else -180.0
        val neLat = if (hasBounds) visibleBounds.northEast.lat else 90.0
        val neLon = if (hasBounds) visibleBounds.northEast.lon else 180.0
        val midLat = if (hasBounds) (swLat + neLat) * 0.5 else 47.0
        val cosLat = cos(Math.toRadians(midLat)).coerceAtLeast(0.1)

        // Viewport margin for counting visible vehicles (covers a long train partially on screen).
        val visPadLat = 160.0 / METRES_PER_DEG
        val visPadLon = visPadLat / cosLat

        // Wider pan-buffer / queue-reach margin so fast pans slide pre-uploaded vehicles smoothly in.
        val spanLat = if (hasBounds) max(0.004, neLat - swLat) else 1.0
        val spanLon = if (hasBounds) max(0.006, neLon - swLon) else 1.0
        val reachLat = max(spanLat, QUEUE_NEAR_REACH_M / METRES_PER_DEG)
        val reachLon = max(spanLon, QUEUE_NEAR_REACH_M / (METRES_PER_DEG * cosLat))

        var anyActive = false
        var anyVisible = false
        var anyVisibleMoving = false
        var maxVisibleSpeed = 0.0
        var nextStaticMs = Long.MAX_VALUE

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
            item.expired = if (item.motion.sourceTrip != null) {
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
            val state = if (layout.shouldStepThisFrame(
                    i, item.slotKey, item.wasNear || !hasBounds, item.motion.selected,
                    item.motion, nowMs, reducedMotion,
                )
            ) {
                layout.stepVehicle(item.slotKey, item.motion, tNow, nowMs, reducedMotion)
            } else {
                layout.shownState(item.slotKey)
                    ?: layout.stepVehicle(item.slotKey, item.motion, tNow, nowMs, reducedMotion)
            }
            item.shownState = state
            item.anchorLat = state.lat
            item.anchorLon = state.lon
            item.moving = !reducedMotion && state.moving
            item.speedMps = if (item.moving) state.v else 0.0

            val holdLat = layout.heldBackMetres(item.slotKey) / METRES_PER_DEG
            val holdLon = holdLat / cosLat
            val inView = !hasBounds || item.motion.selected || (
                state.lat in (swLat - visPadLat - holdLat)..(neLat + visPadLat + holdLat) &&
                    state.lon in (swLon - visPadLon - holdLon)..(neLon + visPadLon + holdLon)
                )
            val isNear = !hasBounds || item.motion.selected || (
                state.lat in (swLat - reachLat - holdLat)..(neLat + reachLat + holdLat) &&
                    state.lon in (swLon - reachLon - holdLon)..(neLon + reachLon + holdLon)
                )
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
            return VehicleGeoJsonFrame(
                bodyJson = EMPTY_FEATURES,
                symbolJson = EMPTY_FEATURES,
                neededBadges = emptyList(),
                hasVisibleVehicles = false,
                hasAnyActiveVehicles = false,
                hasVisibleMoving = false,
                maxVisibleSpeedMps = 0.0,
                nextStaticEventMs = -1L,
            )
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

        bodyBuilder.setLength(0)
        bodyBuilder.append("""{"type":"FeatureCollection","features":[""")
        var bodyFirst = true

        symbolBuilder.setLength(0)
        symbolBuilder.append("""{"type":"FeatureCollection","features":[""")
        var symbolFirst = true

        neededBadgeKeys.clear()
        neededBadgeSet.clear()

        val safePxPerM = pxPerMetre.toDouble().coerceAtLeast(0.01)
        val minBodyWidthM = (VehicleGlyphMetrics.minBodyWidthDp(max(zoom, VehicleGlyphMetrics.BODY_MIN_ZOOM)) * density) / safePxPerM
        val bellowsColor = if (dark) "\"#3a4049\"" else "\"#59606b\""
        val needPill = zoom >= VehicleGlyphMetrics.BODY_MIN_ZOOM

        for (i in pieces.indices) {
            val item = pieces[i]
            if (item.expired || !item.near) continue
            val state = item.shownState ?: continue

            if (item.inViewport && item.moving) {
                anyVisibleMoving = true
                if (item.speedMps > maxVisibleSpeed) maxVisibleSpeed = item.speedMps
            }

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

                if (item.motion.hasDirection) {
                    val emittedAnyCar = appendVehicleBodyFeatures(
                        item = item,
                        minBodyWidthM = minBodyWidthM,
                        dark = dark,
                        tunnels = tunnels,
                        bellowsColor = bellowsColor,
                        out = bodyBuilder,
                        firstRef = bodyFirst,
                    )
                    if (emittedAnyCar) {
                        bodyFirst = false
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
                        symbolFirst = appendFallbackDisc(item, dark, symbolBuilder, symbolFirst)
                    }
                } else {
                    symbolFirst = appendFallbackDisc(item, dark, symbolBuilder, symbolFirst)
                }

                // Selected vehicle platform sector letters at zoom >= 17.
                val age = nowMs - (item.motion.receivedAt ?: received)
                if (item.motion.selected && zoom >= VehicleGlyphMetrics.DEST_MIN_ZOOM && age < VEHICLE_DIM_MS) {
                    val approach = item.motion.approachFor(state.rec)
                    if (approach != null && approach.nearby(item.sampledCoords[0], item.sampledCoords[1])) {
                        val colorJson = item.focusJson(dark)
                        for (sIdx in approach.labels.indices) {
                            val sLat = approach.coordinates[2 * sIdx]
                            val sLon = approach.coordinates[2 * sIdx + 1]
                            if (!symbolFirst) symbolBuilder.append(',')
                            symbolFirst = false
                            symbolBuilder.append("""{"type":"Feature","properties":{"kind":"sector","label":""")
                                .append(JSONObject.quote(approach.labels[sIdx].name))
                                .append(""","color":""").append(colorJson)
                                .append("""},"geometry":{"type":"Point","coordinates":[""")
                                .append(sLon).append(',').append(sLat).append("]}}")
                        }
                    }
                }
            }

            if (item.motion.selected) {
                if (!symbolFirst) symbolBuilder.append(',')
                symbolFirst = false
                symbolBuilder.append("""{"type":"Feature","properties":{"kind":"focus","color":""")
                    .append(item.focusJson(dark))
                    .append("""},"geometry":{"type":"Point","coordinates":[""")
                    .append(item.anchorLon).append(',').append(item.anchorLat).append("]}}")
            }

            val iconKey = item.iconKey(dark)
            if (neededBadgeSet.add(iconKey)) neededBadgeKeys.add(iconKey)
            val pillJson = if (needPill && !item.aside) {
                val pk = item.pillKey(dark)
                if (neededBadgeSet.add(pk)) neededBadgeKeys.add(pk)
                item.pillJson(dark)
            } else {
                item.iconJson(dark)
            }

            val iconOpacity = when {
                item.aside -> 0.30f
                item.dim -> 0.45f
                else -> 1.0f
            }
            val badgeOpacity = if (item.dim) 0.70f else 1.0f
            val sort = when {
                item.motion.selected -> 10_000
                item.aside -> i
                else -> 1_000 + i
            }

            if (!symbolFirst) symbolBuilder.append(',')
            symbolFirst = false
            symbolBuilder.append("""{"type":"Feature","properties":{"kind":"badge","icon":""")
                .append(item.iconJson(dark))
                .append(""","pill":""").append(pillJson)
                .append(""","headsign":""").append(item.headsignJson)
                .append(""","aside":""").append(item.aside)
                .append(""","opacity":""").appendFixed2(iconOpacity)
                .append(""","badgeOpacity":""").appendFixed2(badgeOpacity)
                .append(""","sort":""").append(sort)
                .append("""},"geometry":{"type":"Point","coordinates":[""")
                .append(item.anchorLon).append(',').append(item.anchorLat).append("]}}")
        }

        bodyBuilder.append("]}")
        symbolBuilder.append("]}")

        animating = anyVisibleMoving
        stepped = true
        return VehicleGeoJsonFrame(
            bodyJson = if (bodyFirst) EMPTY_FEATURES else bodyBuilder.toString(),
            symbolJson = if (symbolFirst) EMPTY_FEATURES else symbolBuilder.toString(),
            neededBadges = ArrayList(neededBadgeKeys),
            hasVisibleVehicles = anyVisible,
            hasAnyActiveVehicles = true,
            hasVisibleMoving = anyVisibleMoving,
            maxVisibleSpeedMps = maxVisibleSpeed,
            nextStaticEventMs = if (nextStaticMs == Long.MAX_VALUE) -1L else nextStaticMs,
        )
    }

    private fun appendFallbackDisc(item: Drawn, dark: Boolean, out: StringBuilder, first: Boolean): Boolean {
        val alpha = when {
            item.aside -> 0.30f
            item.dim -> 0.55f
            else -> 1.0f
        }
        if (!first) out.append(',')
        out.append("""{"type":"Feature","properties":{"kind":"disc","color":""")
            .append(item.fillJson(dark))
            .append(""","edge":""").append(item.edgeJson(dark))
            .append(""","opacity":""").appendFixed2(alpha)
            .append("""},"geometry":{"type":"Point","coordinates":[""")
            .append(item.anchorLon).append(',').append(item.anchorLat).append("]}}")
        return false
    }

    /**
     * Emits geographic coach polygons (with tapered end cabs) and inter-car bellows connectors
     * for [VEHICLES_BODY]. Returns true if at least one carriage polygon was emitted.
     */
    private fun appendVehicleBodyFeatures(
        item: Drawn,
        minBodyWidthM: Double,
        dark: Boolean,
        tunnels: TunnelNetwork?,
        bellowsColor: String,
        out: StringBuilder,
        firstRef: Boolean,
    ): Boolean {
        val body = item.motion.body
        val cars = body.cars
        val coords = item.sampledCoords
        val onRails = tunnels != null && item.motion.vehicle.line.mode.onRails()
        val widthM = max(body.width, minBodyWidthM)
        val halfW = widthM * 0.5
        val design = body.design
        val baseHeightM = (design?.height ?: 1.8) * min(2.0, widthM / body.width)
        val fillJson = item.fillJson(dark)
        val edgeJson = item.edgeJson(dark)
        val baseAlpha = when {
            item.aside -> 0.30f
            item.dim -> 0.55f
            else -> 1.0f
        }

        var first = firstRef
        var emitted = false
        var prevRearLat = Double.NaN
        var prevRearLon = Double.NaN
        var prevUnder = false

        for (car in 0 until cars) {
            val frontIdx = 2 + car * 2
            val rearIdx = frontIdx + 2
            val fLat = coords[frontIdx]
            val fLon = coords[frontIdx + 1]
            val rLat = coords[rearIdx]
            val rLon = coords[rearIdx + 1]
            if (!fLat.isFinite() || !fLon.isFinite() || !rLat.isFinite() || !rLon.isFinite()) {
                prevRearLat = Double.NaN
                continue
            }
            val midLat = (fLat + rLat) * 0.5
            val kx = METRES_PER_DEG * cos(Math.toRadians(midLat)).coerceAtLeast(0.1)
            val dx = (fLon - rLon) * kx
            val dy = (fLat - rLat) * METRES_PER_DEG
            val span = hypot(dx, dy)
            if (!span.isFinite() || span < 0.2 || span > 1_000.0) {
                prevRearLat = Double.NaN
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
                prevRearLat = Double.NaN
                continue
            }

            val bx = ux * backInset
            val by = uy * backInset
            val fx = ux * (span - frontInset)
            val fy = uy * (span - frontInset)
            val under = onRails && tunnels.onTunnel(coords, frontIdx)
            val carAlpha = if (under) baseAlpha * 0.5f else baseAlpha
            val tone = when {
                item.aside -> "\"aside\""
                item.dim || under -> "\"dim\""
                else -> "\"solid\""
            }
            val heightM = if (under) 0.2 else baseHeightM

            // Bellows connector to previous (forward) carriage.
            val curFrontLat = rLat + fy / METRES_PER_DEG
            val curFrontLon = rLon + fx / kx
            if (car > 0 && prevRearLat.isFinite()) {
                val bAlpha = if (under || prevUnder) baseAlpha * 0.5f else baseAlpha
                if (!first) out.append(',')
                first = false
                out.append("""{"type":"Feature","properties":{"kind":"bellows","color":""")
                    .append(bellowsColor)
                    .append(""","opacity":""").appendFixed2(bAlpha)
                    .append("""},"geometry":{"type":"LineString","coordinates":[[""")
                    .append(curFrontLon).append(',').append(curFrontLat)
                    .append("],[").append(prevRearLon).append(',').append(prevRearLat).append("]]}}")
            }

            val frontCab = car == 0 && design != null
            val rearCab = car == cars - 1 && body.twoCabs && design != null
            val tipHalfW = halfW * (design?.tipWidth ?: 0.8)
            val rawTaper = design?.nose ?: (halfW * 0.8)
            val frontTaper = if (frontCab) min(rawTaper, lenM * 0.35) else 0.0
            val rearTaper = if (rearCab) min(rawTaper, lenM * 0.35) else 0.0

            if (!first) out.append(',')
            first = false
            out.append("""{"type":"Feature","properties":{"kind":"car","color":""")
                .append(fillJson)
                .append(""","edge":""").append(edgeJson)
                .append(""","height":""").appendFixed2(heightM.toFloat())
                .append(""","tone":""").append(tone)
                .append(""","opacity":""").appendFixed2(carAlpha)
                .append(""","under":""").append(under)
                .append("""},"geometry":{"type":"Polygon","coordinates":[[""")

            fun pt(mx: Double, my: Double, comma: Boolean) {
                if (comma) out.append(',')
                out.append('[').append(rLon + mx / kx).append(',').append(rLat + my / METRES_PER_DEG).append(']')
            }

            val firstX: Double
            val firstY: Double
            if (rearTaper > 0.05) {
                firstX = bx + sx * tipHalfW
                firstY = by + sy * tipHalfW
                pt(firstX, firstY, false)
                pt(bx + ux * rearTaper + sx * halfW, by + uy * rearTaper + sy * halfW, true)
            } else {
                firstX = bx + sx * halfW
                firstY = by + sy * halfW
                pt(firstX, firstY, false)
            }
            if (frontTaper > 0.05) {
                pt(fx - ux * frontTaper + sx * halfW, fy - uy * frontTaper + sy * halfW, true)
                pt(fx + sx * tipHalfW, fy + sy * tipHalfW, true)
                pt(fx - sx * tipHalfW, fy - sy * tipHalfW, true)
                pt(fx - ux * frontTaper - sx * halfW, fy - uy * frontTaper - sy * halfW, true)
            } else {
                pt(fx + sx * halfW, fy + sy * halfW, true)
                pt(fx - sx * halfW, fy - sy * halfW, true)
            }
            if (rearTaper > 0.05) {
                pt(bx + ux * rearTaper - sx * halfW, by + uy * rearTaper - sy * halfW, true)
                pt(bx - sx * tipHalfW, by - sy * tipHalfW, true)
            } else {
                pt(bx - sx * halfW, by - sy * halfW, true)
            }
            pt(firstX, firstY, true)
            out.append("]]}}")

            prevRearLat = rLat + by / METRES_PER_DEG
            prevRearLon = rLon + bx / kx
            prevUnder = under
            emitted = true
        }
        return emitted
    }

    /**
     * On-demand tap hit-testing: projects visible vehicle anchors (and carriage joints at z >= 15)
     * once at tap time without any per-frame projections during pans or gliding.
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
            if (!item.expired && item.near) {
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
        val badgeScale = if (aboveBody) VehicleGlyphMetrics.badgeScaleAboveBody(zoom)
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
            val hitBadge = if (aboveBody) {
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
                val half = if (sprite != null) {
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
            val liftPx = if (sinTilt > 0f && body.design != null) {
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
                val d = if (liftPx > 1f) {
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
        fun colorJson(argb: Int): String = String.format(Locale.US, "\"#%06x\"", argb and 0xffffff)

        /** Two decimals without [String.format], which allocates a Formatter per call. */
        fun StringBuilder.appendFixed2(v: Float): StringBuilder {
            if (!v.isFinite()) return append('0')
            var hundredths = Math.round(abs(v) * 100.0)
            if (v < 0f && hundredths != 0L) append('-')
            append(hundredths / 100).append('.')
            hundredths %= 100
            if (hundredths < 10) append('0')
            return append(hundredths)
        }
    }
}
