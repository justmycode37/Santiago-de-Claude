package app.omniroute.santiago.map

import app.omniroute.santiago.journeys.lineColors
import app.omniroute.santiago.journeys.lineLabel
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.decodePath
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.storage.metres
import app.omniroute.santiago.tracking.FollowState
import kante.v1.Coord
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.Line
import kante.v1.Mode
import kante.v1.RideLeg
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max

/** Localized words for active-ride vehicle labels and tap honesty hints, matching apps/web/src/app/tracking.ts. */
internal data class FollowMarkerText(
    val train: String = "Train",
    val tram: String = "Tram",
    val bus: String = "Bus",
    val boat: String = "Boat",
    val cableCar: String = "Cable car",
    val vehicle: String = "Vehicle",
    val timetableOnly: String = "Timetable only",
    val livePaused: String = "Live updates paused",
    val estimatedPosition: String = "Estimated position",
) {
    fun modeName(mode: Mode): String =
        when (mode) {
            Mode.MODE_RAIL,
            Mode.MODE_RACK -> train
            Mode.MODE_TRAM,
            Mode.MODE_METRO -> tram
            Mode.MODE_BUS,
            Mode.MODE_ON_DEMAND -> bus
            Mode.MODE_BOAT -> boat
            Mode.MODE_CABLEWAY,
            Mode.MODE_FUNICULAR,
            Mode.MODE_LIFT -> cableCar
            else -> vehicle
        }
}

internal enum class FollowVehicleHonesty {
    LIVE,
    TIMETABLE_ONLY,
    PAUSED,
}

/** Identifies the leg a marker belongs to so motion glides within a leg and snaps across leg changes. */
internal data class FollowLegKey(
    val legIndex: Int,
    val isRide: Boolean,
    val tripId: String = "",
    val serviceDate: String = "",
    val legCount: Int = 0,
)

internal data class GpsDotSpec(
    val coord: Coord,
    val accuracyM: Float?,
    val heading: Float?,
    val legKey: FollowLegKey?,
    val smooth: Boolean,
)

internal data class EstimatedDotSpec(
    val coord: Coord,
    val legKey: FollowLegKey,
)

internal data class FollowVehicleSpec(
    val coord: Coord,
    val legKey: FollowLegKey,
    val glyph: VehicleGlyph,
    val label: String,
    val bg: Int,
    val fg: Int,
    val dim: Boolean,
    val honesty: FollowVehicleHonesty,
    val accessibilityLabel: String,
    val tapMessage: String,
    val mode: Mode,
)

internal data class FollowMarkerPlan(
    val gpsDot: GpsDotSpec? = null,
    val estimatedDot: EstimatedDotSpec? = null,
    val rideVehicle: FollowVehicleSpec? = null,
)

internal object FollowMarkerConstants {
    /** Matches index.html `.route-now::after { opacity: .55 }` and `.route-veh.dim { opacity: .55 }`. */
    const val ESTIMATED_ALPHA = 0.55f
    const val FADE_DURATION_MS = 220L
    const val HEADING_DURATION_MS = 240L
    const val GPS_MIN_GLIDE_MS = 300L
    const val GPS_MAX_GLIDE_MS = 1_200L
    const val GPS_DEFAULT_GLIDE_MS = 600L
    const val ESTIMATE_MIN_GLIDE_MS = 450L
    const val ESTIMATE_MAX_GLIDE_MS = 5_000L
    const val ESTIMATE_DEFAULT_GLIDE_MS = 1_200L
    const val GPS_MAX_GLIDE_M = 500.0
    const val WALK_MAX_GLIDE_M = 250.0
    const val ROAD_MAX_GLIDE_M = 600.0
    const val RAIL_MAX_GLIDE_M = 1_500.0
    const val BACKWARD_HOLD_M = 300.0
    const val SAME_TARGET_EPS_M = 0.25
    const val ON_WALK_TRACK_M = 25.0
    const val ON_RIDE_TRACK_M = 60.0
}

private fun parseHexColor(hex: String, fallback: Int): Int =
    hex.removePrefix("#").toIntOrNull(16)?.let { (0xff shl 24) or it } ?: fallback

internal fun RideLeg.hasLiveForecast(): Boolean = from.live || to.live || intermediateList.any { it.live }

private fun maxGlideForMode(mode: Mode): Double =
    when (mode) {
        Mode.MODE_RAIL,
        Mode.MODE_RACK -> FollowMarkerConstants.RAIL_MAX_GLIDE_M
        else -> FollowMarkerConstants.ROAD_MAX_GLIDE_M
    }

/**
 * Pure web-parity marker resolver matching apps/web/src/app/tracking.ts updateNowMarker(), apps/web/src/app/location.ts
 * userMarker, and index.html `.user-dot` / `.route-now` / `.route-veh`.
 *
 * - Outside Follow (`follow == null`): renders the normal GPS dot from `userLocation`/`heading`/`accuracy`.
 * - During Follow with fresh GPS (`follow.gps || follow.accuracyM != null`): renders the solid GPS dot (snapped to the
 *   route when `follow.gps`, raw fix when off-route or starting elsewhere). Suppresses `.route-now`; shows `.route-veh`
 *   only for an active ride not drawn by the live fleet and not already represented by an on-board GPS dot.
 * - During Follow without fresh GPS (`!follow.gps && follow.accuracyM == null`): NEVER renders the solid GPS dot,
 *   accuracy ring, or heading cone. Shows `.route-veh` when on (or tracking) an active ride not already drawn by the
 *   live fleet, else `.route-now` (fainter 0.55 dot) while the trip is under way.
 */
internal fun resolveFollowMarkers(
    follow: FollowState?,
    userLocation: Coord?,
    heading: Float?,
    accuracy: Float?,
    drawnFleetKeys: Set<VehicleKey>,
    text: FollowMarkerText = FollowMarkerText(),
): FollowMarkerPlan {
    if (follow == null) {
        val gps =
            userLocation
                ?.takeIf { it.usable() }
                ?.let { point ->
                    GpsDotSpec(
                        coord = point,
                        accuracyM = accuracy?.takeIf { it.isFinite() && it > 0f },
                        heading = heading?.takeIf { it.isFinite() },
                        legKey = null,
                        smooth = false,
                    )
                }
        return FollowMarkerPlan(gpsDot = gps)
    }

    val legs = follow.journey.legsList
    val currentLegIndex = follow.legIndex.coerceIn(0, max(0, legs.size - 1))
    val currentLeg = legs.getOrNull(currentLegIndex)
    val hasFollowGps = follow.gps || follow.accuracyM != null

    val gpsDot =
        if (hasFollowGps) {
            val point = (follow.position ?: userLocation)?.takeIf { it.usable() }
            if (point != null) {
                val legKey = currentLeg?.let { legKeyOf(currentLegIndex, it, legs.size) }
                GpsDotSpec(
                    coord = point,
                    accuracyM = (follow.accuracyM ?: accuracy)?.takeIf { it.isFinite() && it > 0f },
                    heading = heading?.takeIf { it.isFinite() },
                    legKey = legKey,
                    smooth = true,
                )
            } else null
        } else null

    // Identify the active ride leg and its position (either the current ride leg, or the next ride leg
    // when FollowState.vehicle reports that it is already running while the user is still on a walk leg).
    var activeRideIndex = -1
    var activeRideLeg: RideLeg? = null
    var activeRideCoord: Coord? = null
    if (!follow.arrived) {
        if (currentLeg != null && currentLeg.hasRide()) {
            val candidate =
                follow.vehicle?.takeIf { it.usable() }
                    ?: if (!hasFollowGps && follow.onBoard) follow.position?.takeIf { it.usable() } else null
            if (candidate != null) {
                activeRideIndex = currentLegIndex
                activeRideLeg = currentLeg.ride
                activeRideCoord = candidate
            }
        } else {
            val vehicleCoord = follow.vehicle?.takeIf { it.usable() }
            if (vehicleCoord != null) {
                val nextIndex = (currentLegIndex + 1 until legs.size).firstOrNull { legs[it].hasRide() }
                if (nextIndex != null) {
                    activeRideIndex = nextIndex
                    activeRideLeg = legs[nextIndex].ride
                    activeRideCoord = vehicleCoord
                }
            }
        }
    }

    val activeRideDrawnByFleet =
        activeRideLeg != null && activeRideLeg.tripId.isNotBlank() && activeRideLeg.key in drawnFleetKeys

    val gpsOnBoardActiveRide =
        hasFollowGps &&
            follow.gps &&
            !follow.offRoute &&
            follow.onBoard &&
            follow.missedLeg == null &&
            activeRideIndex == currentLegIndex

    val rideVehicle =
        if (activeRideLeg != null && activeRideCoord != null && !activeRideDrawnByFleet && !gpsOnBoardActiveRide) {
            val line: Line = activeRideLeg.line
            val label = lineLabel(line)
            val colors = lineColors(line, activeRideLeg.headsign)
            val stale = follow.offline || follow.liveStale
            val hasLive = activeRideLeg.hasLiveForecast()
            val honesty =
                when {
                    stale -> FollowVehicleHonesty.PAUSED
                    !hasLive -> FollowVehicleHonesty.TIMETABLE_ONLY
                    else -> FollowVehicleHonesty.LIVE
                }
            val dim = honesty != FollowVehicleHonesty.LIVE
            val tapMessage =
                when (honesty) {
                    FollowVehicleHonesty.PAUSED -> text.livePaused
                    FollowVehicleHonesty.TIMETABLE_ONLY -> text.timetableOnly
                    FollowVehicleHonesty.LIVE -> ""
                }
            val modeWord = text.modeName(line.mode)
            val baseLabel = if (label.isNotEmpty()) "$modeWord $label" else modeWord
            val accessibilityLabel = if (tapMessage.isNotEmpty()) "$baseLabel: $tapMessage" else baseLabel
            FollowVehicleSpec(
                coord = activeRideCoord,
                legKey =
                    FollowLegKey(
                        legIndex = activeRideIndex,
                        isRide = true,
                        tripId = activeRideLeg.tripId,
                        serviceDate = activeRideLeg.serviceDate,
                        legCount = legs.size,
                    ),
                glyph = vehicleGlyph(line.mode),
                label = label,
                bg = parseHexColor(colors.bg, 0xff8e8e93.toInt()),
                fg = parseHexColor(colors.fg, 0xffffffff.toInt()),
                dim = dim,
                honesty = honesty,
                accessibilityLabel = accessibilityLabel,
                tapMessage = tapMessage,
                mode = line.mode,
            )
        } else null

    // Without GPS, `.route-now` shows the estimated position on walks or while waiting before a ride departs.
    // Once on an active ride leg, either the live fleet or `.route-veh` represents the ride instead.
    val onActiveRideLeg = activeRideLeg != null && activeRideIndex == currentLegIndex
    val estimatedDot =
        if (!hasFollowGps && !follow.arrived && !follow.upcoming && !onActiveRideLeg) {
            val point = follow.position?.takeIf { it.usable() }
            if (point != null && currentLeg != null) {
                EstimatedDotSpec(
                    coord = point,
                    legKey = legKeyOf(currentLegIndex, currentLeg, legs.size),
                )
            } else null
        } else null

    return FollowMarkerPlan(
        gpsDot = gpsDot,
        estimatedDot = estimatedDot,
        rideVehicle = rideVehicle,
    )
}

private fun legKeyOf(index: Int, leg: Leg, count: Int): FollowLegKey =
    if (leg.hasRide()) FollowLegKey(index, true, leg.ride.tripId, leg.ride.serviceDate, count)
    else FollowLegKey(index, false, legCount = count)

/** Decoded polyline for one leg, used to glide markers along curved tracks/footpaths without allocations. */
internal class LegTrack(val points: List<Coord>) {
    private val cumM = DoubleArray(points.size)
    val lengthM: Double

    init {
        for (i in 1 until points.size) {
            cumM[i] = cumM[i - 1] + metres(points[i - 1], points[i])
        }
        lengthM = cumM.lastOrNull() ?: 0.0
    }

    val usable: Boolean
        get() = points.size >= 2 && lengthM > 0.5

    /** Project [point] onto this polyline, returning `(distanceM, alongM)` or null if empty. */
    fun project(point: Coord): Pair<Double, Double>? {
        if (!usable || !point.usable()) return null
        val cosLat = cos(Math.toRadians(point.lat))
        val mPerDeg = 111_195.0
        var bestDist = Double.POSITIVE_INFINITY
        var bestAlong = 0.0
        for (i in 0 until points.size - 1) {
            val a = points[i]
            val b = points[i + 1]
            val ax = (a.lon - point.lon) * cosLat * mPerDeg
            val ay = (a.lat - point.lat) * mPerDeg
            val bx = (b.lon - point.lon) * cosLat * mPerDeg
            val by = (b.lat - point.lat) * mPerDeg
            val dx = bx - ax
            val dy = by - ay
            val len2 = dx * dx + dy * dy
            val t = if (len2 > 1e-6) (-(ax * dx + ay * dy) / len2).coerceIn(0.0, 1.0) else 0.0
            val px = ax + t * dx
            val py = ay + t * dy
            val d = hypot(px, py)
            if (d < bestDist) {
                bestDist = d
                bestAlong = cumM[i] + t * (cumM[i + 1] - cumM[i])
            }
        }
        return if (bestDist.isFinite()) bestDist to bestAlong else null
    }

    /** Sample the coordinate at [alongM] metres along the polyline. */
    fun pointAt(alongM: Double): Coord {
        val m = alongM.coerceIn(0.0, lengthM)
        var lo = 0
        var hi = points.lastIndex
        while (hi - lo > 1) {
            val mid = (lo + hi) ushr 1
            if (cumM[mid] < m) lo = mid else hi = mid
        }
        val span = cumM[hi] - cumM[lo]
        val f = if (span > 1e-6) ((m - cumM[lo]) / span).coerceIn(0.0, 1.0) else 0.0
        val a = points[lo]
        val b = points[hi]
        return coord(a.lat + (b.lat - a.lat) * f, a.lon + (b.lon - a.lon) * f)
    }

    companion object {
        fun forLeg(leg: Leg?): LegTrack? {
            if (leg == null) return null
            val pts: List<Coord> =
                when {
                    leg.hasRide() -> {
                        val r = leg.ride
                        decodePath(r.path).takeIf { it.size >= 2 && it.all(Coord::usable) }
                            ?: decodePath(r.geometry).takeIf { it.size >= 2 && it.all(Coord::usable) }
                            ?: (listOf(r.from) + r.intermediateList + r.to)
                                .filter { !it.skipped && it.quay.pos.usable() }
                                .map { it.quay.pos }
                    }
                    leg.hasWalk() -> {
                        val w = leg.walk
                        decodePath(w.geometry).takeIf { it.size >= 2 && it.all(Coord::usable) }
                            ?: listOfNotNull(
                                w.from.takeIf { it.hasPos() && it.pos.usable() }?.pos,
                                w.to.takeIf { it.hasPos() && it.pos.usable() }?.pos,
                            )
                    }
                    else -> emptyList()
                }
            return LegTrack(pts).takeIf { it.usable }
        }
    }
}

/** Smooth single-channel coordinate glide with leg-boundary snapping, monotonic option, and reduced-motion support. */
internal class MarkerMotion(
    private val monotonicOnTrack: Boolean,
    private val easeOut: Boolean,
    private val minDurationMs: Long,
    private val maxDurationMs: Long,
    private val defaultDurationMs: Long,
    private val trackToleranceM: Double,
) {
    private var legKey: FollowLegKey? = null
    private var track: LegTrack? = null
    private var startCoord: Coord? = null
    private var endCoord: Coord? = null
    private var startAlongM: Double? = null
    private var endAlongM: Double? = null
    private var startAtMs: Long = 0L
    private var durationMs: Long = defaultDurationMs
    private var lastUpdateAtMs: Long = 0L
    var shown: Coord? = null
        private set

    private var shownAlongM: Double? = null
    var animating: Boolean = false
        private set

    fun clear() {
        legKey = null
        track = null
        startCoord = null
        endCoord = null
        startAlongM = null
        endAlongM = null
        shown = null
        shownAlongM = null
        startAtMs = 0L
        lastUpdateAtMs = 0L
        animating = false
    }

    fun update(
        target: Coord?,
        nextLegKey: FollowLegKey?,
        legTrack: LegTrack?,
        maxGlideMetres: Double,
        smooth: Boolean,
        reducedMotion: Boolean,
        nowMs: Long,
    ) {
        if (target == null || !target.usable()) {
            // Keep the last shown position so fade-out happens cleanly in place without jumping.
            animating = false
            return
        }
        val prevShown = sample(nowMs)
        val targetAlong = legTrack?.project(target)?.takeIf { it.first <= trackToleranceM }?.second
        val sameLeg = nextLegKey == legKey
        val mustSnap =
            prevShown == null || !smooth || reducedMotion || !sameLeg || metres(prevShown, target) > maxGlideMetres

        if (mustSnap) {
            snap(target, nextLegKey, legTrack, targetAlong, nowMs)
            return
        }

        // Ignore repeated binds carrying the same target coordinate so the active glide cadence isn't reset.
        val prevEnd = endCoord
        if (prevEnd != null && metres(prevEnd, target) < FollowMarkerConstants.SAME_TARGET_EPS_M) {
            if (legTrack !== track) {
                track = legTrack
                endAlongM = targetAlong
            }
            return
        }

        // Compute current shown along the same track so mid-glide updates continue seamlessly.
        val currentTrack = legTrack ?: track
        val currentAlong =
            shownAlongM ?: currentTrack?.project(prevShown)?.takeIf { it.first <= trackToleranceM }?.second

        // Timetable/vehicle estimates never slide backwards on small delay corrections (matching KANTE_LIVE.glide).
        if (monotonicOnTrack && currentAlong != null && targetAlong != null && targetAlong < currentAlong - 0.5) {
            if (currentAlong - targetAlong <= FollowMarkerConstants.BACKWARD_HOLD_M) {
                track = currentTrack
                startCoord = prevShown
                endCoord = prevShown
                startAlongM = currentAlong
                endAlongM = currentAlong
                shown = prevShown
                shownAlongM = currentAlong
                animating = false
                lastUpdateAtMs = nowMs
                return
            } else {
                snap(target, nextLegKey, legTrack, targetAlong, nowMs)
                return
            }
        }

        val cadence =
            if (lastUpdateAtMs > 0L && nowMs > lastUpdateAtMs) {
                (nowMs - lastUpdateAtMs).coerceIn(minDurationMs, maxDurationMs)
            } else {
                defaultDurationMs
            }
        legKey = nextLegKey
        track = currentTrack
        startCoord = prevShown
        endCoord = target
        startAlongM = if (currentAlong != null && targetAlong != null) currentAlong else null
        endAlongM = if (currentAlong != null && targetAlong != null) targetAlong else null
        startAtMs = nowMs
        durationMs = cadence
        lastUpdateAtMs = nowMs
        animating = true
    }

    private fun snap(
        target: Coord,
        nextLegKey: FollowLegKey?,
        legTrack: LegTrack?,
        targetAlong: Double?,
        nowMs: Long,
    ) {
        legKey = nextLegKey
        track = legTrack
        startCoord = target
        endCoord = target
        startAlongM = targetAlong
        endAlongM = targetAlong
        shown = target
        shownAlongM = targetAlong
        startAtMs = nowMs
        durationMs = defaultDurationMs
        lastUpdateAtMs = nowMs
        animating = false
    }

    fun sample(nowMs: Long): Coord? {
        val from = startCoord ?: return shown
        val to = endCoord ?: return shown
        if (!animating || durationMs <= 0L) {
            shown = to
            shownAlongM = endAlongM
            animating = false
            return to
        }
        val rawT = ((nowMs - startAtMs).toDouble() / durationMs.toDouble()).coerceIn(0.0, 1.0)
        if (rawT >= 1.0) {
            shown = to
            shownAlongM = endAlongM
            animating = false
            return to
        }
        val t =
            if (easeOut) {
                val inv = 1.0 - rawT
                1.0 - inv * inv * inv
            } else rawT

        val tTrack = track
        val a0 = startAlongM
        val a1 = endAlongM
        if (tTrack != null && a0 != null && a1 != null) {
            val along = a0 + (a1 - a0) * t
            shownAlongM = along
            shown = tTrack.pointAt(along)
        } else {
            shownAlongM = null
            shown = coord(from.lat + (to.lat - from.lat) * t, from.lon + (to.lon - from.lon) * t)
        }
        return shown
    }
}

/** Shortest-angle heading smoother wrapping cleanly across 359° <-> 0°. */
internal class AngleMotion(private val durationMs: Long = FollowMarkerConstants.HEADING_DURATION_MS) {
    private var startDeg: Float? = null
    private var targetDeg: Float? = null
    private var startAtMs: Long = 0L
    var shown: Float? = null
        private set

    var animating: Boolean = false
        private set

    fun clear() {
        startDeg = null
        targetDeg = null
        shown = null
        animating = false
    }

    fun update(next: Float?, smooth: Boolean, reducedMotion: Boolean, nowMs: Long) {
        if (next == null || !next.isFinite()) {
            clear()
            return
        }
        val normalized = ((next % 360f) + 360f) % 360f
        val current = sample(nowMs)
        if (current == null || !smooth || reducedMotion) {
            startDeg = normalized
            targetDeg = normalized
            shown = normalized
            animating = false
            return
        }
        val prevTarget = targetDeg
        if (prevTarget != null && abs(shortestDelta(prevTarget, normalized)) < 0.5f) return
        val delta = shortestDelta(current, normalized)
        if (abs(delta) < 0.5f) {
            startDeg = normalized
            targetDeg = normalized
            shown = normalized
            animating = false
            return
        }
        startDeg = current
        targetDeg = normalized
        startAtMs = nowMs
        animating = true
    }

    fun sample(nowMs: Long): Float? {
        val from = startDeg ?: return shown
        val to = targetDeg ?: return shown
        if (!animating || durationMs <= 0L) {
            shown = to
            animating = false
            return to
        }
        val rawT = ((nowMs - startAtMs).toFloat() / durationMs.toFloat()).coerceIn(0f, 1f)
        if (rawT >= 1f) {
            shown = to
            animating = false
            return to
        }
        val inv = 1f - rawT
        val t = 1f - inv * inv * inv
        val delta = shortestDelta(from, to)
        shown = (((from + delta * t) % 360f) + 360f) % 360f
        return shown
    }

    companion object {
        internal fun shortestDelta(fromDeg: Float, toDeg: Float): Float {
            var d = (toDeg - fromDeg + 540f) % 360f - 180f
            if (d < -180f) d += 360f
            return d
        }
    }
}

/** Smooth opacity transition respecting reduced motion. */
internal class AlphaMotion(private val durationMs: Long = FollowMarkerConstants.FADE_DURATION_MS) {
    private var startAlpha: Float = 0f
    private var targetAlpha: Float = 0f
    private var startAtMs: Long = 0L
    var current: Float = 0f
        private set

    var animating: Boolean = false
        private set

    fun setTarget(next: Float, smooth: Boolean, reducedMotion: Boolean, nowMs: Long) {
        val clamped = next.coerceIn(0f, 1f)
        if (abs(clamped - targetAlpha) < 0.005f) {
            if (!smooth || reducedMotion) {
                startAlpha = clamped
                current = clamped
                animating = false
            }
            return
        }
        val cur = sample(nowMs)
        targetAlpha = clamped
        if (!smooth || reducedMotion) {
            startAlpha = clamped
            current = clamped
            animating = false
            return
        }
        startAlpha = cur
        startAtMs = nowMs
        animating = abs(targetAlpha - startAlpha) >= 0.005f
    }

    fun sample(nowMs: Long): Float {
        if (!animating || durationMs <= 0L) {
            current = targetAlpha
            animating = false
            return current
        }
        val t = ((nowMs - startAtMs).toFloat() / durationMs.toFloat()).coerceIn(0f, 1f)
        if (t >= 1f) {
            current = targetAlpha
            animating = false
            return current
        }
        current = startAlpha + (targetAlpha - startAlpha) * t
        return current
    }
}

/** Snapshot ready for Canvas rendering and accessibility inspection. */
internal data class RenderedFollowMarkers(
    val gpsCoord: Coord?,
    val gpsAccuracyM: Float?,
    val gpsHeading: Float?,
    val gpsAlpha: Float,
    val estimatedCoord: Coord?,
    val estimatedAlpha: Float,
    val vehicleCoord: Coord?,
    val vehicleSpec: FollowVehicleSpec?,
    val vehicleAlpha: Float,
    val vehicleInteractive: Boolean,
    val animating: Boolean,
)

/**
 * Owns per-channel smooth motion, fade transitions, and single-leg polyline caching for Follow markers. Lives entirely
 * on the View/Canvas layer so motion never triggers Compose recompositions.
 */
internal class FollowMarkerController {
    private val gpsMotion =
        MarkerMotion(
            monotonicOnTrack = false,
            easeOut = true,
            minDurationMs = FollowMarkerConstants.GPS_MIN_GLIDE_MS,
            maxDurationMs = FollowMarkerConstants.GPS_MAX_GLIDE_MS,
            defaultDurationMs = FollowMarkerConstants.GPS_DEFAULT_GLIDE_MS,
            trackToleranceM = FollowMarkerConstants.ON_WALK_TRACK_M,
        )
    private val headingMotion = AngleMotion()
    private val gpsFade = AlphaMotion()

    private val estimatedMotion =
        MarkerMotion(
            monotonicOnTrack = true,
            easeOut = false,
            minDurationMs = FollowMarkerConstants.ESTIMATE_MIN_GLIDE_MS,
            maxDurationMs = FollowMarkerConstants.ESTIMATE_MAX_GLIDE_MS,
            defaultDurationMs = FollowMarkerConstants.ESTIMATE_DEFAULT_GLIDE_MS,
            trackToleranceM = FollowMarkerConstants.ON_WALK_TRACK_M,
        )
    private val estimatedFade = AlphaMotion()

    private val vehicleMotion =
        MarkerMotion(
            monotonicOnTrack = true,
            easeOut = false,
            minDurationMs = FollowMarkerConstants.ESTIMATE_MIN_GLIDE_MS,
            maxDurationMs = FollowMarkerConstants.ESTIMATE_MAX_GLIDE_MS,
            defaultDurationMs = FollowMarkerConstants.ESTIMATE_DEFAULT_GLIDE_MS,
            trackToleranceM = FollowMarkerConstants.ON_RIDE_TRACK_M,
        )
    private val vehicleFade = AlphaMotion()

    private val trackCache = HashMap<FollowLegKey, Pair<String, LegTrack?>>(4)

    private var lastGpsSpec: GpsDotSpec? = null
    private var lastVehicleSpec: FollowVehicleSpec? = null
    private var lastPlan: FollowMarkerPlan = FollowMarkerPlan()
    private var lastFollowActive = false

    val animating: Boolean
        get() =
            gpsMotion.animating ||
                headingMotion.animating ||
                gpsFade.animating ||
                estimatedMotion.animating ||
                estimatedFade.animating ||
                vehicleMotion.animating ||
                vehicleFade.animating

    private fun trackFor(journey: Journey?, legKey: FollowLegKey?): LegTrack? {
        if (journey == null || legKey == null) return null
        val leg = journey.legsList.getOrNull(legKey.legIndex) ?: return null
        val pathKey =
            when {
                leg.hasRide() -> leg.ride.path.ifEmpty { leg.ride.geometry }
                leg.hasWalk() -> leg.walk.geometry
                else -> ""
            }
        val cached = trackCache[legKey]
        if (cached != null && cached.first == pathKey) return cached.second
        if (trackCache.size >= 4) trackCache.clear()
        val built = LegTrack.forLeg(leg)
        trackCache[legKey] = pathKey to built
        return built
    }

    /** Bind new frame state. Returns true if visual output changed and the view should redraw. */
    fun bind(
        follow: FollowState?,
        userLocation: Coord?,
        heading: Float?,
        accuracy: Float?,
        drawnFleetKeys: Set<VehicleKey>,
        reducedMotion: Boolean,
        text: FollowMarkerText,
        nowMs: Long,
    ): Boolean {
        val plan = resolveFollowMarkers(follow, userLocation, heading, accuracy, drawnFleetKeys, text)
        val followActive = follow != null
        val fadeSmooth = followActive || lastFollowActive
        val planChanged = plan != lastPlan
        lastPlan = plan
        lastFollowActive = followActive

        val journey = follow?.journey

        // 1. Real GPS dot (`.user-dot`)
        val gps = plan.gpsDot
        if (gps != null) {
            val gpsTrack = if (follow?.gps == true) trackFor(journey, gps.legKey) else null
            gpsMotion.update(
                target = gps.coord,
                nextLegKey = gps.legKey,
                legTrack = gpsTrack,
                maxGlideMetres = FollowMarkerConstants.GPS_MAX_GLIDE_M,
                smooth = gps.smooth,
                reducedMotion = reducedMotion,
                nowMs = nowMs,
            )
            headingMotion.update(gps.heading, gps.smooth, reducedMotion, nowMs)
            gpsFade.setTarget(1f, smooth = fadeSmooth && gps.smooth, reducedMotion = reducedMotion, nowMs = nowMs)
            lastGpsSpec = gps
        } else {
            gpsFade.setTarget(0f, smooth = fadeSmooth, reducedMotion = reducedMotion, nowMs = nowMs)
            gpsMotion.update(null, null, null, FollowMarkerConstants.GPS_MAX_GLIDE_M, false, reducedMotion, nowMs)
            if (gpsFade.current <= 0.01f) {
                gpsMotion.clear()
                headingMotion.clear()
                lastGpsSpec = null
            }
        }

        // 2. Estimated timetable dot (`.route-now`)
        val est = plan.estimatedDot
        if (est != null) {
            val estTrack = trackFor(journey, est.legKey)
            estimatedMotion.update(
                target = est.coord,
                nextLegKey = est.legKey,
                legTrack = estTrack,
                maxGlideMetres = FollowMarkerConstants.WALK_MAX_GLIDE_M,
                smooth = true,
                reducedMotion = reducedMotion,
                nowMs = nowMs,
            )
            estimatedFade.setTarget(
                FollowMarkerConstants.ESTIMATED_ALPHA,
                smooth = true,
                reducedMotion = reducedMotion,
                nowMs = nowMs,
            )
        } else {
            estimatedFade.setTarget(0f, smooth = fadeSmooth, reducedMotion = reducedMotion, nowMs = nowMs)
            estimatedMotion.update(
                null,
                null,
                null,
                FollowMarkerConstants.WALK_MAX_GLIDE_M,
                false,
                reducedMotion,
                nowMs,
            )
            if (estimatedFade.current <= 0.01f) {
                estimatedMotion.clear()
            }
        }

        // 3. Active ride vehicle pill (`.route-veh`)
        val veh = plan.rideVehicle
        if (veh != null) {
            val vehTrack = trackFor(journey, veh.legKey)
            vehicleMotion.update(
                target = veh.coord,
                nextLegKey = veh.legKey,
                legTrack = vehTrack,
                maxGlideMetres = maxGlideForMode(veh.mode),
                smooth = true,
                reducedMotion = reducedMotion,
                nowMs = nowMs,
            )
            val targetAlpha = if (veh.dim) FollowMarkerConstants.ESTIMATED_ALPHA else 1f
            vehicleFade.setTarget(targetAlpha, smooth = true, reducedMotion = reducedMotion, nowMs = nowMs)
            lastVehicleSpec = veh
        } else {
            vehicleFade.setTarget(0f, smooth = fadeSmooth, reducedMotion = reducedMotion, nowMs = nowMs)
            vehicleMotion.update(null, null, null, FollowMarkerConstants.RAIL_MAX_GLIDE_M, false, reducedMotion, nowMs)
            if (vehicleFade.current <= 0.01f) {
                vehicleMotion.clear()
                lastVehicleSpec = null
            }
        }

        if (!followActive) {
            trackCache.clear()
        }

        return planChanged || animating
    }

    /** Sample current positions and alphas at [nowMs] for drawing (zero allocations except the small value wrapper). */
    fun sample(nowMs: Long): RenderedFollowMarkers {
        val gAlpha = gpsFade.sample(nowMs)
        val gCoord = if (gAlpha > 0.01f) gpsMotion.sample(nowMs) else null
        val gHeading = if (gAlpha > 0.01f) headingMotion.sample(nowMs) else null
        if (gAlpha <= 0.01f && lastPlan.gpsDot == null) {
            gpsMotion.clear()
            headingMotion.clear()
            lastGpsSpec = null
        }

        val eAlpha = estimatedFade.sample(nowMs)
        val eCoord = if (eAlpha > 0.01f) estimatedMotion.sample(nowMs) else null
        if (eAlpha <= 0.01f && lastPlan.estimatedDot == null) {
            estimatedMotion.clear()
        }

        val vAlpha = vehicleFade.sample(nowMs)
        val vCoord = if (vAlpha > 0.01f) vehicleMotion.sample(nowMs) else null
        val vSpec = if (vAlpha > 0.01f) lastVehicleSpec else null
        if (vAlpha <= 0.01f && lastPlan.rideVehicle == null) {
            vehicleMotion.clear()
            lastVehicleSpec = null
        }

        return RenderedFollowMarkers(
            gpsCoord = gCoord,
            gpsAccuracyM = lastGpsSpec?.accuracyM,
            gpsHeading = gHeading,
            gpsAlpha = gAlpha,
            estimatedCoord = eCoord,
            estimatedAlpha = eAlpha,
            vehicleCoord = vCoord,
            vehicleSpec = vSpec,
            vehicleAlpha = vAlpha,
            vehicleInteractive = lastPlan.rideVehicle != null && vSpec != null && vAlpha > 0.01f,
            animating = animating,
        )
    }
}
