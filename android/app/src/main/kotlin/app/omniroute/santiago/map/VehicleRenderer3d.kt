package app.omniroute.santiago.map

import android.graphics.Canvas
import android.graphics.Color
import android.graphics.DashPathEffect
import android.graphics.Paint
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min

/**
 * Retained by the view across vehicle feed updates. Allocate only for visible bodies, cap the
 * number in dense yards and keep a train's worth of space for the selected trip. Additional
 * vehicles and low-memory devices continue to use the inexpensive flat renderer.
 */
internal class VehicleRenderer3d(private val density: Float) {
    private val pool = arrayOfNulls<ProjectedCar>(216)
    private val order = IntArray(pool.size)
    private val mesh = VehicleMesh()
    private val brush = Paint(Paint.ANTI_ALIAS_FLAG)
    private val dashed = DashPathEffect(floatArrayOf(4f * density, 3f * density), 0f)
    private val segment = FloatArray(4)
    private var count = 0
    private var plane = DoubleArray(28)
    private var roof = FloatArray(plane.size)
    private var lifts = FloatArray(plane.size / 2)
    private var jointValid = BooleanArray(plane.size / 2)

    /** Number of carriages written into the caller's hit buffers by the last [add] call. */
    var lastHitCount: Int = 0
        private set

    fun begin() {
        count = 0
        lastHitCount = 0
    }

    /**
     * Returns the projected roof/side hit radius, or 0 when the caller should use the flat renderer.
     * When [hitSegments], [hitHalves], and [anchor] are provided, populates each carriage's 3D roof
     * hit segment and the middle carriage's roof anchor without allocating.
     */
    fun add(
        view: MapProjection3d, motion: VehicleMotion, color: Int, index: Int,
        coordinates: DoubleArray, pixels: DoubleArray, scale: Float, zoom: Double,
        canvasWidth: Int, canvasHeight: Int, tunnels: TunnelNetwork?,
        opacity: Int = 255,
        hitSegments: FloatArray? = null,
        hitHalves: FloatArray? = null,
        anchor: FloatArray? = null,
    ): Float {
        lastHitCount = 0
        val body = motion.body
        val design = body.design ?: return 0f
        val limit = if (motion.selected) pool.size else pool.size - 12
        if (count + body.cars > limit || scale <= 0f) return 0f
        val minimum = (5.0 + ((zoom - 15) * 1.5).coerceIn(0.0, 3.0)) * density
        val width = max(body.width, minimum / scale)
        val height = design.height * min(2.0, width / body.width)
        if (plane.size < motion.len) {
            plane = DoubleArray(motion.len)
            roof = FloatArray(motion.len)
            lifts = FloatArray(motion.len / 2)
            jointValid = BooleanArray(motion.len / 2)
        }

        // Each joint is converted once even when the adjacent carriages turn a corner.
        // A long train whose tail passes behind the camera keeps its visible front coaches in 3D.
        var radius = 0f
        var anyJointValid = false
        for (at in 0 until motion.len step 2) {
            val east = view.east(coordinates[index + at + 1])
            val north = view.north(coordinates[index + at])
            plane[at] = east
            plane[at + 1] = north
            val j = at / 2
            if (view.projectMetres(east, north, height, roof, at) < 0.0) {
                jointValid[j] = false
                lifts[j] = 0f
                continue
            }
            jointValid[j] = true
            anyJointValid = true
            val lift = hypot(pixels[index + at] - roof[at], pixels[index + at + 1] - roof[at + 1])
            lifts[j] = lift.toFloat()
            radius = max(radius, ((width * scale + lift) * 0.5).toFloat())
        }
        if (!anyJointValid) return 0f
        val margin = 2 * radius + 6 * density
        val minCoarsePx = (VehicleHull.SIMPLE_MAX_DP * density).toFloat()
        val promoteFloorPx = 2f * density
        var promoteCoarse = false
        for (i in 0 until body.cars) {
            val front = 2 * (i + 1)
            val rear = front + 2
            if (!jointValid[front / 2] || !jointValid[rear / 2]) continue
            val x = roof[front]
            val y = roof[front + 1]
            val u = roof[rear]
            val v = roof[rear + 1]
            if (max(x, u) < -margin || min(x, u) > canvasWidth + margin ||
                max(y, v) < -margin || min(y, v) > canvasHeight + margin) continue
            val length = hypot(x - u, y - v)
            if (length < 0.5f || length > canvasWidth + canvasHeight) continue
            val carSpan = max(length, max(lifts[front / 2], lifts[rear / 2]))
            if (carSpan >= minCoarsePx) {
                promoteCoarse = true
                break
            }
        }
        val before = count
        val midCar = body.cars / 2
        val evenCars = body.cars > 0 && body.cars % 2 == 0
        var hits = 0
        var anchorSet = false
        var hitRadius = 0f
        for (i in 0 until body.cars) {
            val front = 2 * (i + 1)
            val rear = front + 2
            if (!jointValid[front / 2] || !jointValid[rear / 2]) continue
            val x = roof[front]
            val y = roof[front + 1]
            val u = roof[rear]
            val v = roof[rear + 1]
            if (max(x, u) < -margin || min(x, u) > canvasWidth + margin ||
                max(y, v) < -margin || min(y, v) > canvasHeight + margin) continue
            val length = hypot(x - u, y - v)
            if (length < 0.5f || length > canvasWidth + canvasHeight) continue
            val carSpan = max(length, max(lifts[front / 2], lifts[rear / 2]))
            val detailSpan = if (promoteCoarse && carSpan >= promoteFloorPx) max(carSpan, minCoarsePx) else carSpan
            val car = pool[count] ?: ProjectedCar().also { pool[count] = it }
            if (!car.project(view, body, i, detailSpan.toDouble() / density, width, height,
                    plane[rear], plane[rear + 1], plane[front], plane[front + 1])) continue
            car.color = color
            car.opacity = opacity
            car.underground = tunnels != null && motion.vehicle.line.mode.onRails() &&
                tunnels.onTunnel(coordinates, index + front)

            val carHalf = car.roofSegment(segment, 0)
            hitRadius = max(hitRadius, carHalf)
            if (hitSegments != null && hitHalves != null && hits < hitHalves.size && (hits + 1) * 4 <= hitSegments.size) {
                val base = hits * 4
                hitSegments[base] = segment[0]
                hitSegments[base + 1] = segment[1]
                hitSegments[base + 2] = segment[2]
                hitSegments[base + 3] = segment[3]
                hitHalves[hits] = carHalf
                hits++
            }
            if (anchor != null && anchor.size >= 2) {
                if (evenCars && (i == midCar - 1 || i == midCar)) {
                    val midJoint = 2 * (midCar + 1)
                    if (jointValid[midJoint / 2]) {
                        anchor[0] = roof[midJoint]
                        anchor[1] = roof[midJoint + 1]
                        anchorSet = true
                    } else if (!anchorSet) {
                        anchor[0] = (segment[0] + segment[2]) * 0.5f
                        anchor[1] = (segment[1] + segment[3]) * 0.5f
                    }
                } else if (!anchorSet || (!evenCars && i == midCar)) {
                    anchor[0] = (segment[0] + segment[2]) * 0.5f
                    anchor[1] = (segment[1] + segment[3]) * 0.5f
                    if (!evenCars && i == midCar) anchorSet = true
                }
            }

            // Back to front, including where two trains cross or curve around one another.
            var slot = count
            while (slot > 0 && pool[order[slot - 1]]!!.depth < car.depth) {
                order[slot] = order[slot - 1]
                slot--
            }
            order[slot] = count++
        }
        if (count == before) return 0f
        lastHitCount = hits
        if (hitSegments == null) {
            // Preserve legacy pixel update when a caller does not supply dedicated hit buffers.
            for (at in 0 until motion.len step 2) {
                if (jointValid[at / 2]) {
                    pixels[index + at] = (pixels[index + at] + roof[at]) / 2
                    pixels[index + at + 1] = (pixels[index + at + 1] + roof[at + 1]) / 2
                }
            }
        }
        return if (hitRadius > 0f) hitRadius else radius
    }

    fun draw(canvas: Canvas, dark: Boolean, alpha: Int) {
        val glass = if (dark) 0xff9fc3ea.toInt() else 0xff1c2a3d.toInt()
        for (i in 0 until count) {
            val car = pool[order[i]]!!
            mesh.build(car, glass)
            if (mesh.count == 0) continue
            val opacity = alpha * car.opacity / if (car.underground) 510 else 255
            brush.isAntiAlias = false
            brush.style = Paint.Style.FILL
            brush.color = Color.WHITE
            brush.alpha = opacity
            brush.pathEffect = null
            canvas.drawVertices(Canvas.VertexMode.TRIANGLES, mesh.count, mesh.vertices, 0,
                null, 0, mesh.colors, 0, null, 0, 0, brush)
            if (mesh.lineCount == 0) continue
            brush.isAntiAlias = true
            brush.style = Paint.Style.STROKE
            brush.strokeWidth = if (car.hull.detail == 0) 0.75f * density else density
            brush.color = shadeVehicle(car.color, 0.55f)
            brush.alpha = opacity
            brush.strokeJoin = Paint.Join.ROUND
            brush.strokeCap = Paint.Cap.ROUND
            if (car.underground) brush.pathEffect = dashed
            canvas.drawLines(mesh.lines, 0, mesh.lineCount, brush)
        }
    }
}
