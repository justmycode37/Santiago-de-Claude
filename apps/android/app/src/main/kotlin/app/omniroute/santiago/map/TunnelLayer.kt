package app.omniroute.santiago.map

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import app.omniroute.santiago.kante.coord
import kante.v1.BBox
import kante.v1.Coord
import kotlin.math.abs
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.maplibre.android.maps.MapLibreMap
import org.maplibre.android.maps.Style
import org.maplibre.geojson.Feature
import org.maplibre.geojson.LineString
import org.maplibre.geojson.MultiLineString
import org.maplibre.geojson.Point

/** Filtered map queries use Native's spatial index. Never download a second set of tiles. */
internal class TunnelLayer(
    private val scope: CoroutineScope,
    private val change: (List<Coord>, TunnelNetwork?) -> Unit,
) {
    private class Scan(val box: BBox, val zoom: Double, val trains: Boolean) {
        val roads = zoom >= 14
        val rails = trains && zoom >= 11
        val active = roads || rails

        fun covers(other: Scan): Boolean {
            if (roads != other.roads || rails != other.rails) return false
            if (zoom.toInt().coerceAtMost(14) != other.zoom.toInt().coerceAtMost(14)) return false
            if (abs(zoom - other.zoom) > 0.4) return false
            val x = (box.northEast.lonE7 - box.southWest.lonE7) * 0.18
            val y = (box.northEast.latE7 - box.southWest.latE7) * 0.18
            return abs(box.southWest.lonE7 - other.box.southWest.lonE7) <= x &&
                abs(box.southWest.latE7 - other.box.southWest.latE7) <= y &&
                abs(box.northEast.lonE7 - other.box.northEast.lonE7) <= x &&
                abs(box.northEast.latE7 - other.box.northEast.latE7) <= y
        }
    }

    private var previous: Scan? = null
    /** The scan [job] is about to make. */
    private var pending: Scan? = null
    private var job: Job? = null

    fun cancel() {
        job?.cancel()
        job = null
        pending = null
    }

    fun clear() {
        cancel()
        if (previous != null) {
            previous = null
            change(emptyList(), null)
        }
    }

    fun update(
        map: MapLibreMap,
        style: Style,
        box: BBox,
        zoom: Double,
        width: Int,
        height: Int,
        trains: Boolean,
    ) {
        val next = Scan(box, zoom, trains)
        if (!next.active) return clear()
        if (previous?.covers(next) == true) return
        // The map is idle again after every redraw, and live vehicles ask for many a second: a query already
        // waiting for this view keeps its turn, or it would be put back for as long as anything moves.
        if (job?.isActive == true && pending?.covers(next) == true) return
        cancel()
        pending = next
        job = scope.launch {
            // The native idle event also fires after a source update. Coalesce it and query
            // outside the renderer callback. Camera motion cancels the pending query.
            delay(125L)
            val rect = RectF(0f, 0f, width.toFloat(), height.toFloat())
            // These layers have the same names in both official styles. A missing layer must
            // never turn into a query for *all* features, which is expensive in a city.
            fun read(ids: List<String>): List<Feature> {
                val layers = ids.filter { style.getLayer(it) != null }
                if (layers.isEmpty()) return emptyList()
                return map.queryRenderedFeatures(rect, *layers.toTypedArray())
            }
            val mouths =
                read(
                    buildList {
                        if (next.roads) add("tunnel_road")
                        if (next.rails) add("tunnel_public_transport")
                    },
                )
            val network =
                if (mouths.isEmpty()) null
                else {
                    val open = read(listOf("public_transport", "l1_public_transport", "l2_public_transport_aerialway"))
                    withContext(Dispatchers.Default) {
                        val lines = ArrayList<TransportLine>()
                        for (item in mouths) lines.include(item, tunnel = true)
                        for (item in open) lines.include(item, tunnel = false)
                        TunnelNetwork(box, zoom, lines)
                    }
                }
            previous = next
            change(network?.roads.orEmpty(), network?.takeIf { next.rails && it.hasRailTunnels })
        }
    }
}

private fun MutableList<TransportLine>.include(feature: Feature, tunnel: Boolean) {
    val kind = feature.getStringProperty("class") ?: return
    if (!tunnel && kind != "rail" && kind != "transit") return
    fun addLine(points: List<Point>) {
        if (points.size < 2 || points.any { it.latitude() !in 44.0..49.0 || it.longitude() !in 3.0..14.0 }) return
        add(TransportLine(kind, tunnel, points.map { coord(it.latitude(), it.longitude()) }))
    }
    when (val geometry = feature.geometry()) {
        is LineString -> addLine(geometry.coordinates())
        is MultiLineString -> geometry.coordinates().forEach(::addLine)
    }
}

/** 22 dp swisstopo road-tunnel symbol, matching the day and night badges in xray.ts. */
internal fun roadPortalIcon(dark: Boolean): Bitmap {
    val paper = if (dark) 0xff262b38.toInt() else Color.WHITE
    val ink = if (dark) 0xffd6dcec.toInt() else 0xff3e4760.toInt()
    val brush = Paint(Paint.ANTI_ALIAS_FLAG)
    val image = Bitmap.createBitmap(44, 44, Bitmap.Config.ARGB_8888)
    image.density = 320
    Canvas(image).apply {
        scale(2f, 2f)
        brush.color = paper
        drawCircle(11f, 11f, 10f, brush)
        brush.color = if (dark) 0xff8d97b0.toInt() else 0xff6b7489.toInt()
        brush.style = Paint.Style.STROKE
        brush.strokeWidth = 1.2f
        drawCircle(11f, 11f, 10f, brush)
        brush.style = Paint.Style.FILL
        brush.color = ink
        drawPath(
            Path().apply {
                moveTo(5.2f, 16f)
                arcTo(5.2f, 4.7f, 16.8f, 16.3f, 180f, 180f, false)
                lineTo(16.8f, 16f)
                close()
            },
            brush,
        )
        brush.color = paper
        drawPath(
            Path().apply {
                moveTo(8.4f, 16f)
                lineTo(13.6f, 16f)
                lineTo(12f, 10.8f)
                lineTo(10f, 10.8f)
                close()
            },
            brush,
        )
    }
    return image
}
