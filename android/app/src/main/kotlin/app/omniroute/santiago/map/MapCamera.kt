package app.omniroute.santiago.map

import android.animation.ValueAnimator
import android.os.Bundle
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import kante.v1.BBox
import kante.v1.Coord
import kante.v1.Place
import org.maplibre.android.camera.CameraPosition
import org.maplibre.android.camera.CameraUpdateFactory
import org.maplibre.android.geometry.LatLng
import org.maplibre.android.geometry.LatLngBounds
import org.maplibre.android.maps.MapLibreMap
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

internal fun Coord.latLng() = LatLng(lat, lon)
internal fun LatLng.coord() = coord(latitude, longitude)
internal fun LatLngBounds.asBBox(): BBox = BBox.newBuilder()
    .setSouthWest(southWest.coord()).setNorthEast(northEast.coord()).build()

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
    southWest.lon <= other.southWest.lon && southWest.lat <= other.southWest.lat &&
        northEast.lon >= other.northEast.lon && northEast.lat >= other.northEast.lat

// The mobile list frames up to eight places only if none of its first five is
// visible. Test screen positions, since the sheet can cover the map centre.
internal fun searchFrame(items: List<Place>): List<Coord> = items.asSequence()
    .filter { it.hasPos() && it.pos.usable() }.map { it.pos }.take(8).toList()

internal fun searchNeedsFit(
    points: List<Coord>, width: Int, height: Int, padding: IntArray,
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
    return (pixels.indices step 2).none { i ->
        val x = pixels[i]
        val y = pixels[i + 1]
        x >= padding[0] && x <= width - padding[2] && y >= padding[1] && y <= height - padding[3]
    }
}

/** Room above a fitted point for the head of a start or end pin (dp). */
internal const val FIT_MARGIN_TOP = 40f
/** Room below a fitted point for the swisstopo credit chip, which sits on the bottom panel and is
 * up to two lines (about 36dp) tall, plus a gap (dp). */
internal const val FIT_MARGIN_BOTTOM = 48f
internal const val FIT_MARGIN_SIDE = 32f

/**
 * The panels (top, bottom) are covered by UI, so a fitted point must stay clear of them. When
 * space runs short the margins shrink first. Only when the panels alone take more than 78% of
 * the height (landscape with a tall sheet) are the panels themselves scaled down.
 */
internal fun cameraInsets(
    width: Int,
    height: Int,
    density: Float,
    top: Float,
    bottom: Float,
    controlsAtEnd: Boolean = false,
    rtl: Boolean = false,
): IntArray {
    val side = min(width * 0.2f, FIT_MARGIN_SIDE * density)
    // Keep a pin clear of the 48dp end controls and their inset, even in a compact window.
    val end = if (controlsAtEnd) min(width * 0.32f, 84f * density) else side
    val left = if (rtl) end else side
    val right = if (rtl) side else end
    val panelTop = max(0f, top) * density
    val panelBottom = max(0f, bottom) * density
    val panels = panelTop + panelBottom
    val head: Float
    val foot: Float
    if (panels <= height * 0.78f) {
        val margins = (FIT_MARGIN_TOP + FIT_MARGIN_BOTTOM) * density
        val keep = ((height * 0.86f - panels) / margins).coerceIn(0f, 1f)
        head = panelTop + FIT_MARGIN_TOP * density * keep
        foot = panelBottom + FIT_MARGIN_BOTTOM * density * keep
    } else {
        val scale = height * 0.78f / panels
        head = panelTop * scale
        foot = panelBottom * scale
    }
    return intArrayOf(left.roundToInt(), head.roundToInt(), right.roundToInt(), foot.roundToInt())
}

/** Saved target coordinates are relative to the padded map centre. Restore the same alignment
 * on return, clamping a tall portrait panel when the window is now in landscape. */
internal fun restoredInsets(padding: DoubleArray?, width: Int, height: Int): DoubleArray? {
    if (padding == null || padding.size != 4 || padding.any { !it.isFinite() || it < 0.0 }) return null
    if (width <= 0 || height <= 0) return null
    val x = min(1.0, width * 0.78 / max(1.0, padding[0] + padding[2]))
    val y = min(1.0, height * 0.78 / max(1.0, padding[1] + padding[3]))
    return doubleArrayOf(padding[0] * x, padding[1] * y, padding[2] * x, padding[3] * y)
}

internal class CameraState(private val saved: Bundle) {
    fun initial(width: Int, height: Int): CameraPosition = CameraPosition.Builder()
        .target(LatLng(saved.getDouble("lat", 46.9480), saved.getDouble("lon", 7.4474)))
        .zoom(saved.getDouble("zoom", 13.0))
        .tilt(saved.getDouble("pitch", 0.0))
        .bearing(saved.getDouble("bearing", 0.0))
        .padding(restoredInsets(saved.getDoubleArray("insets"), width, height))
        .build()

    fun save(position: CameraPosition) {
        val target = position.target ?: return
        saved.putDouble("lat", target.latitude)
        saved.putDouble("lon", target.longitude)
        saved.putDouble("zoom", position.zoom)
        saved.putDouble("pitch", position.tilt)
        saved.putDouble("bearing", position.bearing)
        saved.putDoubleArray("insets", position.padding?.copyOf())
    }

    fun pending(request: MapCamera) = !saved.containsKey("command") || request.id != saved.getLong("command")

    /** An automatic fit belongs to the space it was computed for. Refit it on rotation, split
     * screen or a remeasured search bar, but never as the bottom sheet is being dragged. */
    fun needsRefit(command: MapCamera, width: Int, height: Int, top: Float): Boolean =
        command.fit && !pending(command) && saved.containsKey("fitWidth") &&
            (saved.getInt("fitWidth") != width || saved.getInt("fitHeight") != height ||
                saved.getFloat("fitTop") != top)

    fun record(command: MapCamera, width: Int, height: Int, top: Float) {
        saved.putLong("command", command.id)
        if (command.fit && command.searchPoints.isEmpty()) {
            saved.putInt("fitWidth", width)
            saved.putInt("fitHeight", height)
            saved.putFloat("fitTop", top)
        } else keepManualView()
    }

    fun keepManualView() {
        saved.remove("fitWidth")
        saved.remove("fitHeight")
        saved.remove("fitTop")
    }

    fun apply(
        map: MapLibreMap,
        command: MapCamera,
        area: Bounds,
        padding: IntArray,
        width: Int,
        height: Int,
        top: Float,
    ) {
        val now = map.cameraPosition
        val target = command.target?.takeIf { it.usable() }
        if (command.fit && area.empty && target == null) return
        val bearing = command.bearing?.takeIf { it.isFinite() }?.rem(360.0)
        val tilt = command.tilt?.takeIf { it.isFinite() }?.coerceIn(0.0, 60.0)
        val fit = if (command.fit && !area.empty && (area.east - area.west + area.north - area.south) > 0.00005) {
            val bounds = LatLngBounds.from(area.north, area.east, area.south, area.west)
            map.getCameraForLatLngBounds(bounds, padding, bearing ?: 0.0, tilt ?: 0.0)
        } else null

        val position = CameraPosition.Builder(fit ?: now).apply {
            if (fit != null) {
                zoom(fit.zoom.coerceIn(6.0, if (command.searchPoints.isEmpty()) 18.0 else 16.0))
            } else if (target != null || command.fit) {
                target((target ?: area.center).latLng())
                if (command.fit) zoom(if (command.searchPoints.isEmpty()) 16.2 else 16.0)
                padding(DoubleArray(padding.size) { padding[it].toDouble() })
            }
            command.zoom?.takeIf { it.isFinite() }?.let { zoom(it.coerceIn(6.0, 20.0)) }
            if (bearing != null) bearing(bearing)
            if (tilt != null) tilt(tilt)
        }.build()
        record(command, width, height, top)
        val change = CameraUpdateFactory.newCameraPosition(position)
        if (command.animate && ValueAnimator.areAnimatorsEnabled()) {
            map.easeCamera(change, if (command.fit) 480 else 340)
        } else map.moveCamera(change)
    }

    fun togglePitch(map: MapLibreMap) {
        val current = map.cameraPosition
        val pitch = if (current.tilt > 22.5) 0.0 else 45.0
        val update = CameraUpdateFactory.newCameraPosition(CameraPosition.Builder(current).tilt(pitch).build())
        if (ValueAnimator.areAnimatorsEnabled()) map.easeCamera(update, 250) else map.moveCamera(update)
    }
}
