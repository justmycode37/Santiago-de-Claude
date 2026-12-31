package app.omniroute.santiago.map

import android.os.Bundle
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import kante.v1.BBox
import kante.v1.Coord
import kante.v1.Place
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import org.maplibre.android.camera.CameraPosition
import org.maplibre.android.geometry.LatLng
import org.maplibre.android.geometry.LatLngBounds

/** As near and as far as the engine lets the camera go (its `LEAST_ZOOM` and `MOST_ZOOM`). */
internal const val MIN_CAMERA_ZOOM = 6.0
internal const val MAX_CAMERA_ZOOM = 20.0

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

internal const val FIT_SECONDS = 0.48
private const val MOST_TILT = 60.0

/** What a command asks of the engine, which decides how the camera gets there. */
internal class CameraPlan(
    val to: MapEngineLook,
    /** Pixels, or as now. */
    val covered: IntArray?,
    val way: MapWay,
    val seconds: Double = 0.0,
    /** It changes how the map is chosen to lie from near, not only this one view. */
    val tilted: Boolean?,
)

/**
 * - [area]: what a fit has to show
 * - [fit]: the engine's: the view that shows all places between the insets, no nearer than a zoom
 */
internal fun cameraPlan(
    command: MapCamera,
    area: Bounds,
    insets: IntArray,
    fit: (places: List<Coord>, nearest: Double, bearing: Double) -> MapEngineLook?,
): CameraPlan? {
    val target = command.target?.takeIf { it.usable() }
    if (command.fit && area.empty && target == null) return null
    val zoom = command.zoom?.takeIf { it.isFinite() } ?: Double.NaN
    val bearing = command.bearing?.takeIf { it.isFinite() } ?: Double.NaN
    val tilt = command.tilt?.takeIf { it.isFinite() }?.coerceIn(0.0, MOST_TILT)
    val searches = command.searchPoints.isNotEmpty()
    val isWide = !area.empty && area.east - area.west + area.north - area.south > 0.00005
    val fitted =
        if (command.fit && isWide)
            fit(area.corners, if (searches) 16.0 else 18.0, if (bearing.isNaN()) 0.0 else bearing)
        else null
    val to =
        when {
            fitted != null -> fitted.copy(zoom = if (zoom.isNaN()) fitted.zoom else zoom, pitch = tilt ?: fitted.pitch)
            target != null || command.fit -> {
                val at = target ?: area.center
                val near = if (!command.fit || !zoom.isNaN()) zoom else if (searches) 16.0 else 16.2
                MapEngineLook(at.lon, at.lat, near, bearing, tilt ?: Double.NaN)
            }
            else -> MapEngineLook(zoom = zoom, bearing = bearing, pitch = tilt ?: Double.NaN)
        }
    val way =
        when {
            !command.animate -> MapWay.AT_ONCE
            command.fit -> MapWay.GLIDES
            command.revealOnly && target != null -> MapWay.REVEALS
            else -> MapWay.SUITS
        }
    val covered = insets.takeIf { fitted == null && (target != null || command.fit) }
    return CameraPlan(to, covered, way, if (way == MapWay.GLIDES) FIT_SECONDS else 0.0, tilt?.let { it > FLAT })
}

/** Less than this is no tilted map. */
internal const val FLAT = 5.0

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

internal class CameraState(private val saved: Bundle) {
    fun initial(width: Int, height: Int): CameraPosition =
        CameraPosition.Builder()
            .target(LatLng(saved.getDouble("lat", 46.9480), saved.getDouble("lon", 7.4474)))
            .zoom(saved.getDouble("zoom", 13.0))
            .tilt(saved.getDouble("pitch", 0.0))
            .bearing(saved.getDouble("bearing", 0.0))
            .padding(restoredInsets(saved.getDoubleArray("insets"), width, height))
            .build()

    /** [insets]: what covers the edges, pixels. */
    fun save(look: MapEngineLook, insets: DoubleArray) {
        saved.putDouble("lat", look.lat)
        saved.putDouble("lon", look.lon)
        saved.putDouble("zoom", look.zoom)
        saved.putDouble("pitch", look.pitch)
        saved.putDouble("bearing", look.bearing)
        saved.putDoubleArray("insets", insets.copyOf())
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
        clearAutoFit()
    }
}
