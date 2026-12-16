package app.omniroute.santiago.map

import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.PointF
import android.graphics.RectF
import android.graphics.Typeface
import android.os.SystemClock
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.coord
import kante.v1.Coord
import kante.v1.Vehicle
import org.maplibre.android.maps.MapLibreMap
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin

/**
 * Project the whole fleet once per frame. At street zoom the joints are sampled separately,
 * so a train follows bends and its hit area is its actual footprint rather than one icon.
 */
internal class VehicleDrawing(motions: List<VehicleMotion>, private val received: Long) {
    private class Drawn(val motion: VehicleMotion, val offset: Int) {
        val bg = Color.parseColor(motion.colors.bg)
        val fg = Color.parseColor(motion.colors.fg)
        val day = Color.parseColor(motion.colors.line)
        val night = Color.parseColor(motion.colors.dline)
        val full = if (motion.vehicle.headsign.isBlank()) motion.label
            else motion.label + "  " + motion.vehicle.headsign.take(22)
        val label = RectF()
        var show = false
        var moving = false
        var opacity = 255
        var halfWidth = 0f
        var raised = false
    }

    private val coordinates = DoubleArray(motions.sumOf { it.len })
    private val pixels = DoubleArray(coordinates.size)
    private var drawn = false
    var animating = false
        private set
    private val pieces = buildList {
        var index = 0
        for (motion in motions.sortedBy { it.selected }) {
            add(Drawn(motion, index))
            index += motion.len
        }
    }
    private val brush = Paint(Paint.ANTI_ALIAS_FLAG)
    private val text = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        typeface = Typeface.create("sans-serif-medium", Typeface.BOLD)
        textAlign = Paint.Align.CENTER
    }
    private val used = ArrayList<RectF>()
    private val shadow = 0x550a1220
    private val ink = 0xff14161a.toInt()
    private val selected = pieces.lastOrNull { it.motion.selected }?.motion
    private val aim = DoubleArray(selected?.len ?: 0)

    /** The camera follows the actual joints' centre, even outside the last drawn frame. */
    fun followPoint(key: VehicleKey, ahead: Double): Coord? {
        val motion = selected?.takeIf { it.vehicle.key == key } ?: return null
        val age = SystemClock.elapsedRealtime() - (motion.receivedAt ?: received)
        if (age >= VEHICLE_EXPIRE_MS) return null
        val seconds = motion.elapsedAt(EngineClock.engineNow(), age) + ahead
        motion.sample(seconds, aim, 0)
        if (aim[0] !in -85.0..85.0 || aim[1] !in -180.0..180.0) return null
        return coord(aim[0], aim[1]).takeIf { it.usable() }
    }

    fun draw(
        canvas: Canvas,
        map: MapLibreMap,
        density: Float,
        pxPerMetre: Float,
        zoom: Double,
        tilt: Double,
        dark: Boolean,
        bodies: VehicleRenderer3d?,
        tunnels: TunnelNetwork?,
    ): Boolean {
        drawn = false
        animating = false
        if (pieces.isEmpty()) return false
        val now = SystemClock.elapsedRealtime()
        val engineNow = EngineClock.engineNow()
        var available = false
        for (item in pieces) {
            val age = now - (item.motion.receivedAt ?: received)
            item.show = false
            item.opacity = when {
                age >= VEHICLE_EXPIRE_MS -> 0
                !item.motion.selected && selected != null -> 95
                age >= VEHICLE_DIM_MS -> 135
                item.motion.estimate -> 178
                else -> 255
            }
            if (item.opacity == 0) continue
            available = true
            val seconds = item.motion.elapsedAt(engineNow, age)
            item.moving = item.motion.sample(seconds, coordinates, item.offset)
            if (item.motion.selected && zoom >= 17 && age < VEHICLE_DIM_MS) {
                val approach = item.motion.approachAt(seconds)
                if (approach != null && approach.nearby(coordinates[item.offset], coordinates[item.offset + 1])) {
                    drawSectors(canvas, map, approach, density, dark, item)
                }
            }
        }
        if (!available) return false
        map.projection.toScreenLocations(coordinates, pixels)
        val lift = (sin(Math.toRadians(tilt)) * pxPerMetre * 2.7).toFloat().coerceAtMost(16 * density)
        val border = if (dark) ink else Color.WHITE
        val view = if (bodies == null) null else
            map.projection3d(map.cameraPosition, canvas.width, canvas.height, density)
        bodies?.begin()

        for (item in pieces) {
            if (item.opacity == 0) continue
            item.label.setEmpty()
            item.halfWidth = 0f
            item.raised = false
            val index = item.offset
            val x = pixels[index].toFloat()
            val y = pixels[index + 1].toFloat()
            val margin = max(24 * density, pxPerMetre * item.motion.body.length.toFloat() * 0.55f)
            item.show = x in -margin..(canvas.width + margin) && y in -margin..(canvas.height + margin)
            if (!item.show) continue
            if (item.moving) animating = true
            if (zoom >= 15 && item.motion.hasDirection) {
                if (view != null && bodies != null) {
                    val color = if (dark) item.night else item.bg
                    item.halfWidth = bodies.add(view, item.motion, color, index, coordinates, pixels,
                        pxPerMetre, zoom, canvas.width, canvas.height, tunnels, item.opacity)
                    item.raised = item.halfWidth > 0
                }
                if (!item.raised) drawCars(canvas, item, dark, density, pxPerMetre, lift, item.opacity)
            }
        }
        bodies?.draw(canvas, dark, 255)
        for (item in pieces) if (item.motion.selected && item.show) {
            brush.style = Paint.Style.STROKE
            brush.strokeWidth = density * 3
            brush.color = 0xff0a84ff.toInt()
            canvas.drawCircle(pixels[item.offset].toFloat(), pixels[item.offset + 1].toFloat(),
                max(17 * density, item.halfWidth + 4 * density), brush)
            brush.style = Paint.Style.FILL
        }

        // Selected vehicles and the frontmost labels have priority at busy stations.
        used.clear()
        text.textSize = 11.5f * density
        val h = 18 * density
        val baseline = -(text.ascent() + text.descent()) / 2
        for (i in pieces.indices.reversed()) {
            val item = pieces[i]
            if (!item.show || (!item.motion.selected && item.halfWidth > 0f && zoom < 16)) continue
            val alpha = item.opacity
            val label = if (zoom >= 17) item.full else item.motion.label
            val w = max(h, text.measureText(label) + density * 10)
            val x = pixels[item.offset].toFloat()
            val y = pixels[item.offset + 1].toFloat() -
                if (item.halfWidth > 0) item.halfWidth + density * 11 + (if (item.raised) 0f else lift) else 0f
            val rect = item.label
            rect.set(x - w / 2, y - h / 2, x + w / 2, y + h / 2)
            if (used.any { RectF.intersects(it, rect) }) {
                rect.setEmpty()
                continue
            }
            used.add(rect)
            brush.style = Paint.Style.STROKE
            brush.strokeWidth = 3f * density
            brush.color = border
            brush.alpha = alpha
            canvas.drawRoundRect(rect, 6 * density, 6 * density, brush)
            brush.style = Paint.Style.FILL
            brush.color = item.bg
            brush.alpha = alpha
            canvas.drawRoundRect(rect, 6 * density, 6 * density, brush)
            text.color = item.fg
            text.alpha = alpha
            canvas.drawText(label, x, y + baseline, text)
        }
        drawn = true
        return true
    }

    /** ATLAS locates the individual signs. Never infer a continuous kerb from their positions. */
    private fun drawSectors(canvas: Canvas, map: MapLibreMap, approach: PlatformApproach, dp: Float,
                            dark: Boolean, item: Drawn) {
        map.projection.toScreenLocations(approach.coordinates, approach.pixels)
        text.textSize = 11f * dp
        text.strokeWidth = 3f * dp
        text.strokeJoin = Paint.Join.ROUND
        for (i in approach.labels.indices) {
            val x = approach.pixels[2 * i].toFloat()
            val y = approach.pixels[2 * i + 1].toFloat() - 3 * dp
            if (x !in 0f..canvas.width.toFloat() || y !in 0f..canvas.height.toFloat()) continue
            val letter = approach.labels[i].name
            text.style = Paint.Style.STROKE
            text.color = if (dark) ink else Color.WHITE
            canvas.drawText(letter, x, y, text)
            text.style = Paint.Style.FILL
            text.color = if (dark) item.night else item.day
            canvas.drawText(letter, x, y, text)
        }
    }

    private fun drawCars(
        canvas: Canvas,
        item: Drawn,
        dark: Boolean,
        dp: Float,
        pxPerMetre: Float,
        lift: Float,
        alpha: Int,
    ) {
        val cars = item.motion.body.cars
        val color = if (dark) item.night else item.day
        val half = max(1.4f * dp, pxPerMetre * item.motion.body.width.toFloat() / 2)
        val trim = min(0.85f * dp, pxPerMetre * 0.35f)
        for (car in 0 until cars) {
            val n = item.offset + 2 + car * 2
            val x = pixels[n].toFloat()
            val y = pixels[n + 1].toFloat()
            val rx = pixels[n + 2].toFloat() - x
            val ry = pixels[n + 3].toFloat() - y
            val length = hypot(rx, ry)
            if (!length.isFinite() || length < 0.5f || length > canvas.width + canvas.height) continue
            val end = length - trim
            if (end <= trim) continue
            item.halfWidth = half
            val angle = Math.toDegrees(atan2(ry, rx).toDouble()).toFloat()
            val save = canvas.save()
            canvas.translate(x, y)
            canvas.rotate(angle)
            brush.color = shadow
            brush.style = Paint.Style.FILL
            canvas.drawRoundRect(0f, -half - dp, length, half + dp, half, half, brush)
            if (lift > 0.75f * dp) {
                canvas.rotate(-angle)
                canvas.translate(0f, -lift)
                canvas.rotate(angle)
            }
            brush.color = if (dark) ink else Color.WHITE
            brush.alpha = alpha
            canvas.drawRoundRect(0f, -half, length, half, half * 0.55f, half * 0.55f, brush)
            brush.color = color
            brush.alpha = alpha
            val roof = half * 0.83f
            canvas.drawRoundRect(trim, -roof, end, roof, roof * 0.5f, roof * 0.5f, brush)
            if (length > 5f * dp) {
                val gap = min(length * 0.15f, dp * 3)
                brush.color = if (item.bg == Color.WHITE) 0xffeceff5.toInt() else 0xffd4dde4.toInt()
                brush.alpha = alpha
                canvas.drawRoundRect(gap, -half * 0.5f, length - gap, half * 0.5f, dp, dp, brush)
                if (car == 0) {
                    brush.color = ink
                    brush.alpha = alpha
                    canvas.drawRoundRect(trim, -roof * 0.75f, gap * 1.3f, roof * 0.75f, dp, dp, brush)
                }
            }
            canvas.restoreToCount(save)
        }
    }

    fun hit(point: PointF, dp: Float): Vehicle? {
        if (!drawn) return null
        var best: Vehicle? = null
        var closest = 15f * dp
        for (i in pieces.indices.reversed()) {
            val item = pieces[i]
            if (!item.show) continue
            if (!item.label.isEmpty && item.label.contains(point.x, point.y)) return item.motion.vehicle
            if (item.halfWidth == 0f && item.label.isEmpty()) continue
            val index = item.offset
            var distance = hypot(point.x - pixels[index].toFloat(), point.y - pixels[index + 1].toFloat())
            if (item.halfWidth > 0f) {
                for (n in (index + 2) until index + item.motion.len - 2 step 2) {
                    val dx = (pixels[n + 2] - pixels[n]).toFloat()
                    val dy = (pixels[n + 3] - pixels[n + 1]).toFloat()
                    val len2 = dx * dx + dy * dy
                    if (abs(len2) < 0.01f) continue
                    val ax = point.x - pixels[n].toFloat()
                    val ay = point.y - pixels[n + 1].toFloat()
                    val t = ((ax * dx + ay * dy) / len2).coerceIn(0f, 1f)
                    distance = min(distance, hypot(ax - t * dx, ay - t * dy))
                }
            }
            distance = max(0f, distance - item.halfWidth)
            if (distance < closest) {
                best = item.motion.vehicle
                closest = distance
            }
        }
        return best
    }
}
