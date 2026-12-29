package app.omniroute.santiago.map

import android.animation.ValueAnimator
import android.content.res.Resources
import android.os.Bundle
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import kante.v1.BBox
import kante.v1.Coord
import kante.v1.Place
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.ln
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.sqrt
import kotlin.math.tan
import org.maplibre.android.camera.CameraPosition
import org.maplibre.android.camera.CameraUpdateFactory
import org.maplibre.android.geometry.LatLng
import org.maplibre.android.geometry.LatLngBounds
import org.maplibre.android.maps.MapLibreMap

internal fun Coord.latLng() = LatLng(lat, lon)

internal fun LatLng.coord() = coord(latitude, longitude)

internal fun LatLngBounds.asBBox(): BBox =
    BBox.newBuilder().setSouthWest(southWest.coord()).setNorthEast(northEast.coord()).build()

/** A cache margin means street-level boarding points don't flash during a short pan. */
internal fun BBox.buffered(): BBox {
    val dx = (northEast.lon - southWest.lon).coerceIn(0.002, 0.05)
    val dy = (northEast.lat - southWest.lat).coerceIn(0.002, 0.05)
    return BBox.newBuilder()
        .setSouthWest(coord(southWest.lat - dy, southWest.lon - dx))
        .setNorthEast(coord(northEast.lat + dy, northEast.lon + dx))
        .build()
}

internal fun BBox.covers(other: BBox) =
    southWest.lon <= other.southWest.lon &&
        southWest.lat <= other.southWest.lat &&
        northEast.lon >= other.northEast.lon &&
        northEast.lat >= other.northEast.lat

// As in the mobile list, frame up to eight places when none of the top five
// is visible. Also uncover the first pin if a sheet or control is on top of it.
internal fun searchFrame(items: List<Place>): List<Coord> =
    items.asSequence().filter { it.hasPos() && it.pos.usable() }.map { it.pos }.take(8).toList()

internal fun searchNeedsFit(
    points: List<Coord>,
    width: Int,
    height: Int,
    padding: IntArray,
    project: (DoubleArray, DoubleArray) -> Unit,
): Boolean {
    if (points.isEmpty()) return false
    val input = DoubleArray(min(5, points.size) * 2)
    for (i in input.indices step 2) {
        input[i] = points[i / 2].lat
        input[i + 1] = points[i / 2].lon
    }
    val pixels = DoubleArray(input.size)
    project(input, pixels)
    fun visible(i: Int): Boolean {
        val x = pixels[i]
        val y = pixels[i + 1]
        return x >= padding[0] && x <= width - padding[2] && y >= padding[1] && y <= height - padding[3]
    }
    if (pixels[0] in 0.0..width.toDouble() && pixels[1] in 0.0..height.toDouble() && !visible(0)) return true
    return (pixels.indices step 2).none { visible(it) }
}

/** Room above a fitted point for the head of a start or end pin (dp). */
internal const val FIT_MARGIN_TOP = 40f
/**
 * Room below a fitted point for the swisstopo credit chip, which sits on the bottom panel and is up to two lines (about
 * 36dp) tall, plus a gap (dp).
 */
internal const val FIT_MARGIN_BOTTOM = 48f
internal const val FIT_MARGIN_SIDE = 32f
/** Essential top clearance for the 34dp start/end pin head and its stroke on compact screens (dp). */
internal const val FIT_MIN_MARGIN_TOP = 36f
/** Essential bottom clearance above the single-line 24dp attribution chip plus a gap (dp). */
internal const val FIT_MIN_MARGIN_BOTTOM = 28f
/** Minimum vertical span kept for fitted bounds before shrinking essential margins (dp). */
internal const val FIT_MIN_VERTICAL_SPAN = 68f

/**
 * The panels (top, bottom) are covered by UI, so a fitted point must stay clear of them. On spacious viewports full
 * margins ([FIT_MARGIN_TOP], [FIT_MARGIN_BOTTOM]) apply within 86% of the height. As space tightens (such as expanded
 * planner + half sheet on a 360x640dp phone), optional breathing room shrinks first so the pin head
 * ([FIT_MIN_MARGIN_TOP]) and the 24dp attribution chip ([FIT_MIN_MARGIN_BOTTOM]) stay clear while preserving at least
 * [FIT_MIN_VERTICAL_SPAN] (capped at 22% on tiny heights) for the fitted route. Only when the panels alone leave less
 * than that span are the panels themselves scaled down continuously.
 */
internal fun cameraInsets(
    width: Int,
    height: Int,
    density: Float,
    top: Float,
    bottom: Float,
    controlsAtEnd: Boolean = false,
    rtl: Boolean = false,
    creditHeightPx: Int = 0,
): IntArray {
    val safeWidth = max(0, width)
    val safeHeight = max(0, height)
    val scaleDensity = if (density.isFinite() && density > 0f) density else 1f
    val side = min(safeWidth * 0.2f, FIT_MARGIN_SIDE * scaleDensity)
    // Keep a pin clear of the 48dp end controls and their inset, even in a compact window.
    val end = if (controlsAtEnd) min(safeWidth * 0.32f, 84f * scaleDensity) else side
    val left = if (rtl) end else side
    val right = if (rtl) side else end
    val panelTop = (if (top.isFinite()) max(0f, top) else 0f) * scaleDensity
    val panelBottom = (if (bottom.isFinite()) max(0f, bottom) else 0f) * scaleDensity
    val panels = panelTop + panelBottom
    val minSpan = min(safeHeight * 0.22f, FIT_MIN_VERTICAL_SPAN * scaleDensity)
    val tightCap = safeHeight - minSpan
    val extraCap = min(tightCap, safeHeight * 0.86f)
    val coreTop = FIT_MIN_MARGIN_TOP * scaleDensity
    // The text can span more than one line or use Android's accessibility scaling.
    val coreBottom = max(FIT_MIN_MARGIN_BOTTOM * scaleDensity, creditHeightPx + 6f * scaleDensity)
    val core = coreTop + coreBottom
    val extraTop = (FIT_MARGIN_TOP - FIT_MIN_MARGIN_TOP) * scaleDensity
    val extraBottom = max(0f, FIT_MARGIN_BOTTOM * scaleDensity - coreBottom)
    val extra = extraTop + extraBottom
    val head: Float
    val foot: Float
    if (panels <= tightCap) {
        val keepCore = ((tightCap - panels) / core).coerceIn(0f, 1f)
        val keepExtra = ((extraCap - panels - core) / extra).coerceIn(0f, 1f)
        head = panelTop + coreTop * keepCore + extraTop * keepExtra
        foot = panelBottom + coreBottom * keepCore + extraBottom * keepExtra
    } else {
        val scale = tightCap / panels
        head = panelTop * scale
        foot = panelBottom * scale
    }
    return intArrayOf(left.roundToInt(), head.roundToInt(), right.roundToInt(), foot.roundToInt())
}

/**
 * Saved target coordinates are relative to the padded map centre. Restore the same alignment on return, clamping a tall
 * portrait panel when the window is now in landscape.
 */
internal fun restoredInsets(padding: DoubleArray?, width: Int, height: Int): DoubleArray? {
    if (padding == null || padding.size != 4 || padding.any { !it.isFinite() || it < 0.0 }) return null
    if (width <= 0 || height <= 0) return null
    val x = min(1.0, width * 0.78 / max(1.0, padding[0] + padding[2]))
    val y = min(1.0, height * 0.78 / max(1.0, padding[1] + padding[3]))
    return doubleArrayOf(padding[0] * x, padding[1] * y, padding[2] * x, padding[3] * y)
}

internal enum class CameraMoveKind {
    HOLD,
    JUMP,
    EASE,
    FLY,
}

internal data class CameraMotion(
    val kind: CameraMoveKind,
    val durationMs: Int = 0,
)

internal data class CameraPose(
    val lat: Double,
    val lon: Double,
    val zoom: Double,
    val bearing: Double = 0.0,
    val tilt: Double = 0.0,
    val padding: DoubleArray? = null,
)

internal const val SHORT_EASE_MS = 340
internal const val FIT_EASE_MS = 480
/** Web place-sheet.ts reveal duration when a selected pin sits behind a panel or control (ms). */
internal const val REVEAL_EASE_MS = 600
/** Web platforms.ts maxDuration: flights longer than 2.5 s jump instead of streaming intermediate towns (ms). */
internal const val MAX_FLY_MS = 2500
/** Web map-controls.ts / pill.ts / trip-ends.ts flight speed in rho-screenfulls per second. */
internal const val FLY_SPEED = 1.4
/** Van Wijk & Nuij (2003) optimal zoom-pan curve used by MapLibre flyTo. */
internal const val FLY_CURVE = 1.42
internal const val MIN_CAMERA_ZOOM = 6.0
internal const val MAX_CAMERA_ZOOM = 20.0

private const val MAX_MERCATOR_LAT = 85.05112877980659
private const val LOCAL_EASE_VIEW_WIDTHS = 1.0
private const val REVEAL_EASE_START_VIEW_WIDTHS = 2.0
private const val REVEAL_EASE_END_VIEW_WIDTHS = 3.0
private const val JUMP_MIN_END_VIEW_WIDTHS = 6.0

private fun systemDensity(): Float =
    runCatching { Resources.getSystem()?.displayMetrics?.density }.getOrNull()?.takeIf { it.isFinite() && it > 0f }
        ?: 1f

private fun normalizeBearing(degrees: Double): Double {
    val wrapped = degrees % 360.0
    val positive = if (wrapped < 0.0) wrapped + 360.0 else wrapped
    return if (positive == 360.0) 0.0 else positive
}

private fun angularDelta(a: Double, b: Double): Double {
    val diff = abs((a - b) % 360.0)
    return if (diff > 180.0) 360.0 - diff else diff
}

private fun paddingDelta(a: DoubleArray?, b: DoubleArray?): Double {
    var maxDiff = 0.0
    for (i in 0..3) {
        val av = a?.getOrNull(i)?.takeIf { it.isFinite() } ?: 0.0
        val bv = b?.getOrNull(i)?.takeIf { it.isFinite() } ?: 0.0
        maxDiff = max(maxDiff, abs(av - bv))
    }
    return maxDiff
}

private fun mercatorY(lat: Double): Double {
    val clamped = lat.coerceIn(-MAX_MERCATOR_LAT, MAX_MERCATOR_LAT)
    return (180.0 - Math.toDegrees(ln(tan(Math.PI / 4.0 + Math.toRadians(clamped) / 2.0)))) / 360.0
}

/**
 * Web Mercator ground distance in physical Android pixels at [zoom]. NativeMapView divides view pixels by [density]
 * (pixelRatio) so world width is `512 * density * 2^zoom` physical pixels.
 */
internal fun cameraDistancePixels(
    fromLat: Double,
    fromLon: Double,
    toLat: Double,
    toLon: Double,
    zoom: Double,
    density: Float,
): Double {
    if (!fromLat.isFinite() || !fromLon.isFinite() || !toLat.isFinite() || !toLon.isFinite()) return 0.0
    val ratio = if (density.isFinite() && density > 0f) density.toDouble() else 1.0
    val z = if (zoom.isFinite()) zoom.coerceIn(MIN_CAMERA_ZOOM, MAX_CAMERA_ZOOM) else 13.0
    val worldPx = 512.0 * ratio * 2.0.pow(z)
    var dLon = (toLon - fromLon) % 360.0
    if (dLon > 180.0) dLon -= 360.0 else if (dLon < -180.0) dLon += 360.0
    val dx = (dLon / 360.0) * worldPx
    val dy = (mercatorY(toLat) - mercatorY(fromLat)) * worldPx
    return hypot(dx, dy)
}

internal fun freeViewSpanPx(width: Int, height: Int, padding: IntArray): Double {
    if (width <= 0 || height <= 0) return 1.0
    val left = padding.getOrElse(0) { 0 }.coerceAtLeast(0)
    val top = padding.getOrElse(1) { 0 }.coerceAtLeast(0)
    val right = padding.getOrElse(2) { 0 }.coerceAtLeast(0)
    val bottom = padding.getOrElse(3) { 0 }.coerceAtLeast(0)
    val freeW = width - left - right
    val freeH = height - top - bottom
    return max(min(width, height) * 0.22, max(freeW, freeH).toDouble()).coerceAtLeast(1.0)
}

internal fun distanceInViewWidths(
    fromLat: Double,
    fromLon: Double,
    toLat: Double,
    toLon: Double,
    zoom: Double,
    width: Int,
    height: Int,
    padding: IntArray,
    density: Float,
): Double {
    if (width <= 0 || height <= 0) return 0.0
    return cameraDistancePixels(fromLat, fromLon, toLat, toLon, zoom, density) / freeViewSpanPx(width, height, padding)
}

internal fun isPointInFreeArea(
    x: Double,
    y: Double,
    width: Int,
    height: Int,
    padding: IntArray,
): Boolean {
    if (!x.isFinite() || !y.isFinite() || width <= 0 || height <= 0) return false
    val left = padding.getOrElse(0) { 0 }.coerceAtLeast(0).toDouble()
    val top = padding.getOrElse(1) { 0 }.coerceAtLeast(0).toDouble()
    val right = width - padding.getOrElse(2) { 0 }.coerceAtLeast(0).toDouble()
    val bottom = height - padding.getOrElse(3) { 0 }.coerceAtLeast(0).toDouble()
    if (right <= left || bottom <= top) return false
    return x in left..right && y in top..bottom
}

internal fun samePose(from: CameraPose, to: CameraPose, density: Float): Boolean {
    if (abs(from.zoom - to.zoom) > 1e-4) return false
    if (angularDelta(from.bearing, to.bearing) > 1e-3) return false
    if (abs(from.tilt - to.tilt) > 1e-3) return false
    if (paddingDelta(from.padding, to.padding) > 0.5) return false
    val zoom = max(from.zoom, to.zoom)
    return cameraDistancePixels(from.lat, from.lon, to.lat, to.lon, zoom, density) < 1e-2
}

/** Van Wijk & Nuij (2003) flight duration matching MapLibre GL JS Camera.flyTo. */
internal fun flyDurationMs(
    fromLat: Double,
    fromLon: Double,
    fromZoom: Double,
    toLat: Double,
    toLon: Double,
    toZoom: Double,
    width: Int,
    height: Int,
    density: Float,
    minZoom: Double = MIN_CAMERA_ZOOM,
    speed: Double = FLY_SPEED,
    curve: Double = FLY_CURVE,
): Int {
    if (width <= 0 || height <= 0 || speed <= 0.0 || curve <= 0.0) return 0
    val z0 = if (fromZoom.isFinite()) fromZoom.coerceIn(MIN_CAMERA_ZOOM, MAX_CAMERA_ZOOM) else 13.0
    val z1 = if (toZoom.isFinite()) toZoom.coerceIn(MIN_CAMERA_ZOOM, MAX_CAMERA_ZOOM) else z0
    val w0 = max(width, height).toDouble()
    val w1 = w0 / 2.0.pow(z1 - z0)
    val u1 = cameraDistancePixels(fromLat, fromLon, toLat, toLon, z0, density)
    val effectiveMinZoom = min(max(minZoom, MIN_CAMERA_ZOOM), min(z0, z1))
    val wMax = w0 / 2.0.pow(effectiveMinZoom - z0)
    val rho = if (u1 > 0.0) min(curve, sqrt(wMax / u1 * 2.0)) else curve
    if (!rho.isFinite() || rho <= 0.0) return 0
    val pathLength =
        if (u1 < 1e-6) {
            if (abs(w0 - w1) < 1e-6) return 0
            abs(ln(w1 / w0)) / rho
        } else {
            val rho2 = rho * rho
            fun zoomOutFactor(descent: Boolean): Double {
                val span = if (descent) w1 else w0
                val sign = if (descent) -1.0 else 1.0
                val b = (w1 * w1 - w0 * w0 + sign * rho2 * rho2 * u1 * u1) / (2.0 * span * rho2 * u1)
                return if (b > 0.0) -ln(hypot(b, 1.0) + b) else ln(hypot(b, 1.0) - b)
            }
            (zoomOutFactor(true) - zoomOutFactor(false)) / rho
        }
    if (!pathLength.isFinite() || pathLength <= 0.0) return 0
    return (1000.0 * pathLength / speed).coerceAtMost(1_000_000.0).roundToInt()
}

internal fun cameraMotion(
    from: CameraPose,
    to: CameraPose,
    command: MapCamera,
    width: Int,
    height: Int,
    padding: IntArray,
    density: Float,
    animationsEnabled: Boolean = true,
    targetX: Double = Double.NaN,
    targetY: Double = Double.NaN,
    inFlight: Boolean = false,
): CameraMotion {
    val hasTarget = command.target?.usable() == true
    if (
        command.revealOnly &&
            !command.fit &&
            hasTarget &&
            !inFlight &&
            isPointInFreeArea(targetX, targetY, width, height, padding)
    ) {
        return CameraMotion(CameraMoveKind.HOLD)
    }
    if (samePose(from, to, density)) return CameraMotion(CameraMoveKind.HOLD)
    if (!command.animate || !animationsEnabled || width <= 0 || height <= 0) {
        return CameraMotion(CameraMoveKind.JUMP)
    }
    if (command.fit) return CameraMotion(CameraMoveKind.EASE, FIT_EASE_MS)

    val startWidths =
        distanceInViewWidths(
            from.lat,
            from.lon,
            to.lat,
            to.lon,
            from.zoom,
            width,
            height,
            padding,
            density,
        )
    val endWidths =
        distanceInViewWidths(
            from.lat,
            from.lon,
            to.lat,
            to.lon,
            to.zoom,
            width,
            height,
            padding,
            density,
        )
    if (command.revealOnly) {
        if (startWidths <= REVEAL_EASE_START_VIEW_WIDTHS && endWidths <= REVEAL_EASE_END_VIEW_WIDTHS) {
            return CameraMotion(CameraMoveKind.EASE, REVEAL_EASE_MS)
        }
        val duration =
            flyDurationMs(
                from.lat,
                from.lon,
                from.zoom,
                to.lat,
                to.lon,
                to.zoom,
                width,
                height,
                density,
            )
        if (
            duration > MAX_FLY_MS &&
                (startWidths > REVEAL_EASE_START_VIEW_WIDTHS || endWidths > JUMP_MIN_END_VIEW_WIDTHS)
        ) {
            return CameraMotion(CameraMoveKind.JUMP)
        }
        return CameraMotion(CameraMoveKind.FLY, duration.coerceIn(REVEAL_EASE_MS, MAX_FLY_MS))
    }

    if (startWidths <= LOCAL_EASE_VIEW_WIDTHS && endWidths <= LOCAL_EASE_VIEW_WIDTHS) {
        return CameraMotion(CameraMoveKind.EASE, SHORT_EASE_MS)
    }
    val duration =
        flyDurationMs(
            from.lat,
            from.lon,
            from.zoom,
            to.lat,
            to.lon,
            to.zoom,
            width,
            height,
            density,
        )
    if (duration > MAX_FLY_MS && (startWidths > LOCAL_EASE_VIEW_WIDTHS || endWidths > JUMP_MIN_END_VIEW_WIDTHS)) {
        return CameraMotion(CameraMoveKind.JUMP)
    }
    return CameraMotion(CameraMoveKind.FLY, duration.coerceIn(SHORT_EASE_MS, MAX_FLY_MS))
}

private fun CameraPosition.asPose(fallback: LatLng): CameraPose {
    val point = target ?: fallback
    return CameraPose(point.latitude, point.longitude, zoom, bearing, tilt, padding)
}

internal const val MIN_HOME_TOP_INSET_DP = 60f

internal fun isEmptyMainMap(frame: MapFrame): Boolean =
    frame.foreground &&
        frame.route.journey == null &&
        frame.route.trip == null &&
        frame.origin == null &&
        frame.destination == null &&
        frame.trails.isEmpty() &&
        frame.places.isEmpty() &&
        frame.selectedPlace == null &&
        frame.platform == null &&
        frame.hikePins == null &&
        !frame.hiking &&
        !frame.searchPins &&
        frame.follow == null &&
        frame.explorer?.active != true &&
        frame.onPinMove != null &&
        frame.onBaseStop != null

internal fun shouldClearRouteFitBounds(frame: MapFrame, emptyMainMap: Boolean): Boolean {
    if (!frame.foreground || emptyMainMap) return false
    val noRoute =
        frame.route.journey == null && frame.route.trip == null && frame.origin == null && frame.destination == null
    if (!noRoute) return false
    return frame.hiking ||
        frame.hikePins != null ||
        frame.trails.isNotEmpty() ||
        frame.searchPins ||
        frame.explorer?.active == true ||
        frame.follow != null ||
        frame.selectedPlace != null ||
        frame.platform != null ||
        frame.places.isNotEmpty() ||
        frame.onPinMove == null
}

/**
 * When a journey or trip is dismissed back to the empty main map while the camera is still at its automatic route fit,
 * refit the last route bounds once with home insets and release auto-fit so later rotations, drags or views never snap
 * back.
 */
internal fun shouldReleaseRouteFit(
    command: MapCamera,
    hasAutoFit: Boolean,
    hasRouteBounds: Boolean,
    emptyMainMap: Boolean,
    vehicleActive: Boolean,
    shapeJobsPending: Boolean,
): Boolean =
    command.fit &&
        command.searchPoints.isEmpty() &&
        command.target == null &&
        hasAutoFit &&
        hasRouteBounds &&
        emptyMainMap &&
        !vehicleActive &&
        !shapeJobsPending

internal fun resolveHomeTopInset(
    currentTop: Float,
    observedTop: Float,
    sameViewport: Boolean,
): Float {
    val safeCurrent = if (currentTop.isFinite() && currentTop >= 0f) currentTop else 0f
    if (!sameViewport || !observedTop.isFinite() || observedTop < MIN_HOME_TOP_INSET_DP) return safeCurrent
    return min(safeCurrent, observedTop)
}

internal class CameraState(
    private val saved: Bundle,
    private val density: Float = systemDensity(),
) {
    private var animating = false

    fun initial(width: Int, height: Int): CameraPosition =
        CameraPosition.Builder()
            .target(LatLng(saved.getDouble("lat", 46.9480), saved.getDouble("lon", 7.4474)))
            .zoom(saved.getDouble("zoom", 13.0))
            .tilt(saved.getDouble("pitch", 0.0))
            .bearing(saved.getDouble("bearing", 0.0))
            .padding(restoredInsets(saved.getDoubleArray("insets"), width, height))
            .build()

    fun save(position: CameraPosition) {
        animating = false
        val target = position.target ?: return
        saved.putDouble("lat", target.latitude)
        saved.putDouble("lon", target.longitude)
        saved.putDouble("zoom", position.zoom)
        saved.putDouble("pitch", position.tilt)
        saved.putDouble("bearing", position.bearing)
        saved.putDoubleArray("insets", position.padding?.copyOf())
    }

    fun pending(request: MapCamera) = !saved.containsKey("command") || request.id != saved.getLong("command")

    /**
     * An automatic fit belongs to the space it was computed for. Refit it on rotation, split screen or a remeasured
     * search bar, but never as the bottom sheet is being dragged.
     */
    fun needsRefit(command: MapCamera, width: Int, height: Int, top: Float): Boolean =
        command.fit &&
            !pending(command) &&
            saved.containsKey("fitWidth") &&
            (saved.getInt("fitWidth") != width ||
                saved.getInt("fitHeight") != height ||
                saved.getFloat("fitTop") != top)

    fun hasAutoFit(): Boolean = saved.containsKey("fitWidth")

    fun routeFitBounds(): Bounds? {
        if (
            !saved.containsKey("fitWidth") ||
                !saved.containsKey("fitWest") ||
                !saved.containsKey("fitSouth") ||
                !saved.containsKey("fitEast") ||
                !saved.containsKey("fitNorth")
        )
            return null
        val west = saved.getDouble("fitWest")
        val south = saved.getDouble("fitSouth")
        val east = saved.getDouble("fitEast")
        val north = saved.getDouble("fitNorth")
        if (
            !west.isFinite() ||
                !south.isFinite() ||
                !east.isFinite() ||
                !north.isFinite() ||
                west > east ||
                south > north
        )
            return null
        return Bounds()
            .apply {
                add(coord(south, west))
                add(coord(north, east))
            }
            .takeUnless { it.empty }
    }

    fun record(
        command: MapCamera,
        width: Int,
        height: Int,
        top: Float,
        routeBounds: Bounds? = null,
        trackFit: Boolean = true,
    ) {
        saved.putLong("command", command.id)
        if (trackFit && command.fit && command.searchPoints.isEmpty()) {
            saved.putInt("fitWidth", width)
            saved.putInt("fitHeight", height)
            saved.putFloat("fitTop", top)
            if (
                routeBounds != null &&
                    !routeBounds.empty &&
                    routeBounds.west.isFinite() &&
                    routeBounds.south.isFinite() &&
                    routeBounds.east.isFinite() &&
                    routeBounds.north.isFinite()
            ) {
                saved.putDouble("fitWest", routeBounds.west)
                saved.putDouble("fitSouth", routeBounds.south)
                saved.putDouble("fitEast", routeBounds.east)
                saved.putDouble("fitNorth", routeBounds.north)
            } else clearRouteFitBounds()
        } else {
            if (trackFit) animating = false
            clearAutoFit()
        }
    }

    fun clearRouteFitBounds() {
        saved.remove("fitWest")
        saved.remove("fitSouth")
        saved.remove("fitEast")
        saved.remove("fitNorth")
    }

    private fun clearAutoFit() {
        saved.remove("fitWidth")
        saved.remove("fitHeight")
        saved.remove("fitTop")
        clearRouteFitBounds()
    }

    fun keepManualView() {
        animating = false
        clearAutoFit()
    }

    fun apply(
        map: MapLibreMap,
        command: MapCamera,
        area: Bounds,
        padding: IntArray,
        width: Int,
        height: Int,
        top: Float,
        routeBounds: Bounds? = null,
        trackFit: Boolean = true,
    ) {
        val now = map.cameraPosition
        val target = command.target?.takeIf { it.usable() }
        if (command.fit && area.empty && target == null) return
        val wasAnimating = animating
        var projectedX = Double.NaN
        var projectedY = Double.NaN
        if (command.revealOnly && !command.fit && target != null && !wasAnimating) {
            val screen = map.projection.toScreenLocation(target.latLng())
            projectedX = screen.x.toDouble()
            projectedY = screen.y.toDouble()
        }
        val bearing = command.bearing?.takeIf { it.isFinite() }?.let(::normalizeBearing)
        val tilt = command.tilt?.takeIf { it.isFinite() }?.coerceIn(0.0, 60.0)
        val fit =
            if (command.fit && !area.empty && (area.east - area.west + area.north - area.south) > 0.00005) {
                val bounds = LatLngBounds.from(area.north, area.east, area.south, area.west)
                map.getCameraForLatLngBounds(bounds, padding, bearing ?: 0.0, tilt ?: 0.0)
            } else null

        val position =
            CameraPosition.Builder(fit ?: now)
                .apply {
                    if (fit != null) {
                        zoom(fit.zoom.coerceIn(MIN_CAMERA_ZOOM, if (command.searchPoints.isEmpty()) 18.0 else 16.0))
                    } else if (target != null || command.fit) {
                        target((target ?: area.center).latLng())
                        if (command.fit) zoom(if (command.searchPoints.isEmpty()) 16.2 else 16.0)
                        padding(DoubleArray(padding.size) { padding[it].toDouble() })
                    }
                    command.zoom?.takeIf { it.isFinite() }?.let { zoom(it.coerceIn(MIN_CAMERA_ZOOM, MAX_CAMERA_ZOOM)) }
                    if (bearing != null) bearing(bearing)
                    if (tilt != null) tilt(tilt)
                }
                .build()

        val fallback = position.target ?: now.target ?: return
        val motion =
            cameraMotion(
                from = now.asPose(fallback),
                to = position.asPose(fallback),
                command = command,
                width = width,
                height = height,
                padding = padding,
                density = density,
                animationsEnabled = ValueAnimator.areAnimatorsEnabled(),
                targetX = projectedX,
                targetY = projectedY,
                inFlight = wasAnimating,
            )
        record(command, width, height, top, routeBounds = routeBounds, trackFit = trackFit)
        if (motion.kind == CameraMoveKind.HOLD) {
            if (wasAnimating) {
                animating = false
                map.cancelTransitions()
            }
            return
        }
        val change = CameraUpdateFactory.newCameraPosition(position)
        when (motion.kind) {
            CameraMoveKind.HOLD -> Unit
            CameraMoveKind.JUMP -> {
                animating = false
                if (position == now && wasAnimating) map.cancelTransitions() else map.moveCamera(change)
            }
            CameraMoveKind.EASE -> {
                if (position == now) {
                    animating = false
                    if (wasAnimating) map.cancelTransitions()
                } else {
                    animating = true
                    map.easeCamera(change, motion.durationMs)
                }
            }
            CameraMoveKind.FLY -> {
                if (position == now) {
                    animating = false
                    if (wasAnimating) map.cancelTransitions()
                } else {
                    animating = true
                    map.animateCamera(change, motion.durationMs)
                }
            }
        }
    }

    fun togglePitch(map: MapLibreMap) {
        val current = map.cameraPosition
        val pitch = if (current.tilt > 22.5) 0.0 else 45.0
        val next = CameraPosition.Builder(current).tilt(pitch).build()
        val update = CameraUpdateFactory.newCameraPosition(next)
        if (ValueAnimator.areAnimatorsEnabled()) {
            animating = next != current
            map.easeCamera(update, 250)
        } else {
            animating = false
            map.moveCamera(update)
        }
    }
}
