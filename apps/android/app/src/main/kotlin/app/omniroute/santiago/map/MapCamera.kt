package app.omniroute.santiago.map

import android.os.Bundle
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import kante.v1.BBox
import kante.v1.Coord
import kante.v1.Place
import kotlin.math.max

/** As near and as far as the engine lets the camera go (its `LEAST_ZOOM` and `MOST_ZOOM`). */
internal const val MIN_CAMERA_ZOOM = 6.0
internal const val MAX_CAMERA_ZOOM = 20.0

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

/** What lies over the edges of the map, dp from left, top, right and bottom: the planner and the sheet. */
internal fun MapFrame.edges() = doubleArrayOf(0.0, topInset.value.orNothing(), 0.0, bottomInset.value.orNothing())

private fun Float.orNothing() = if (isFinite()) max(0.0, toDouble()) else 0.0

/**
 * Room between what is fitted and what lies over the edges, dp: for the head of a pin above, for the [controls] at the
 * end, and below for the credit on the sheet, which is [credit] high. Where there is not enough the engine takes less.
 */
internal fun fitRoom(controls: Boolean = true, rtl: Boolean = false, credit: Float = 0f): DoubleArray {
    val end = if (controls) 84.0 else SIDE
    return doubleArrayOf(if (rtl) end else SIDE, 40.0, if (rtl) SIDE else end, max(48.0, credit + 6.0))
}

private const val SIDE = 32.0

internal const val FIT_SECONDS = 0.48
private const val MOST_TILT = 60.0

/**
 * What a command asks of the engine, which decides how the camera gets there and what becomes of it as the sheet moves.
 */
internal fun MapEngineView.go(command: MapCamera, area: Bounds, room: DoubleArray, tilted: Boolean) {
    val way = command.way
    command.tilted?.let { if (it != tilted) tilt(it) }
    // (only laid otherwise, it goes along with whom it did)
    if (command == MapCamera(command.id, tilt = command.tilt)) return
    if (!command.fit) return travel(command.look, way)
    val isWide = area.east - area.west + area.north - area.south > 0.00005
    val nearest = if (command.searchPoints.isNotEmpty()) 16.0 else if (isWide) 18.0 else 16.2
    fit(area.corners, room, nearest, 0.0, way, FIT_SECONDS)
}

internal val MapCamera.way
    get() =
        when {
            !animate -> MapWay.AT_ONCE
            fit -> MapWay.GLIDES
            revealOnly && target != null -> MapWay.REVEALS
            else -> MapWay.SUITS
        }

internal val MapCamera.look: MapEngineLook
    get() {
        fun Double?.orAsItIs() = this?.takeIf { it.isFinite() } ?: Double.NaN
        val at = target?.takeIf { it.usable() }
        return MapEngineLook(
            at?.lon ?: Double.NaN,
            at?.lat ?: Double.NaN,
            zoom.orAsItIs(),
            bearing.orAsItIs(),
            tilt.orAsItIs().coerceIn(0.0, MOST_TILT),
        )
    }

/** It changes how the map is chosen to lie from near, not only this one view. */
internal val MapCamera.tilted
    get() = look.pitch.takeIf { it.isFinite() }?.let { it > FLAT }

/** Less than this is no tilted map. */
internal const val FLAT = 5.0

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

internal class CameraState(private val saved: Bundle) {
    /** Where the map begins: as it was left, or over Bern. */
    val look
        get() =
            MapEngineLook(
                saved.getDouble("lon", 7.4474),
                saved.getDouble("lat", 46.9480),
                saved.getDouble("zoom", 13.0),
                saved.getDouble("bearing", 0.0),
                saved.getDouble("pitch", 0.0),
            )

    fun save(look: MapEngineLook) {
        saved.putDouble("lat", look.lat)
        saved.putDouble("lon", look.lon)
        saved.putDouble("zoom", look.zoom)
        saved.putDouble("pitch", look.pitch)
        saved.putDouble("bearing", look.bearing)
    }

    fun pending(request: MapCamera) = !saved.containsKey("command") || request.id != saved.getLong("command")

    /** The map still shows what it was fitted to. */
    fun hasAutoFit(): Boolean = saved.getBoolean("isFitted")

    fun routeFitBounds(): Bounds? {
        if (
            !hasAutoFit() ||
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
        routeBounds: Bounds? = null,
        trackFit: Boolean = true,
    ) {
        saved.putLong("command", command.id)
        if (trackFit && command.fit && command.searchPoints.isEmpty()) {
            saved.putBoolean("isFitted", true)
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
        saved.remove("isFitted")
        clearRouteFitBounds()
    }

    fun keepManualView() {
        clearAutoFit()
    }
}
