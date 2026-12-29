package app.omniroute.santiago.rendering

import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.pow
import kotlin.math.sin

private const val METRES_AROUND = 2 * PI * 6_378_137.0

/**
 * The map's camera for one frame, for placing markers in clip space on the CPU: in doubles, so a marker sits on the
 * very pixel MapLibre puts its own features on, however far the map is zoomed in. Marker positions are Web Mercator
 * metres east and north of an [origin], heights plain metres.
 */
internal class MarkerCamera {
    private val p = DoubleArray(16)
    private val m = DoubleArray(16)
    private var size = 0.0
    /** The map's size in MapLibre's logical pixels. */
    var width = 1.0
        private set

    var height = 1.0
        private set

    var zoom = 0.0
        private set

    /** Degrees from straight down. */
    var pitch = 0.0
        private set

    /** World pixels a Mercator metre. */
    var world = 0.0
        private set

    /** Clip-space depth of the map's middle, MapLibre's camera-to-centre distance. */
    var centreW = 1.0
        private set

    /** Framebuffer pixels a logical pixel. */
    var ratio = 1.0
    /** The last [project]ed point. */
    var cx = 0.0
        private set

    var cy = 0.0
        private set

    var cw = 0.0
        private set

    fun set(frame: MapLayerFrame) {
        System.arraycopy(frame.values, 8, p, 0, 16)
        width = frame.width.coerceAtLeast(1.0)
        height = frame.height.coerceAtLeast(1.0)
        zoom = frame.zoom
        pitch = frame.pitch
        size = 512.0 * 2.0.pow(zoom)
        world = size / METRES_AROUND
        val x = frame.worldX(frame.longitude)
        val y = frame.worldY(frame.latitude)
        centreW = (p[3] * x + p[7] * y + p[15]).takeIf { it.isFinite() && it > 0.0 } ?: 1.0
    }

    /** Positions are measured from here on: [mercX] and [mercY] in Web Mercator metres. */
    fun origin(mercX: Double, mercY: Double) {
        val x0 = (mercX / METRES_AROUND + 0.5) * size
        val y0 = (0.5 - mercY / METRES_AROUND) * size
        for (r in 0..3) {
            m[r] = p[r] * world
            m[4 + r] = -p[4 + r] * world
            m[8 + r] = p[8 + r]
            m[12 + r] = p[r] * x0 + p[4 + r] * y0 + p[12 + r]
        }
    }

    /** Clip-space [cx], [cy] and depth [cw] of a point; false when it lies behind the eye. */
    fun project(x: Double, y: Double, z: Double): Boolean {
        cx = m[0] * x + m[4] * y + m[8] * z + m[12]
        cy = m[1] * x + m[5] * y + m[9] * z + m[13]
        cw = m[3] * x + m[7] * y + m[11] * z + m[15]
        return cw > 1e-6
    }

    /** Clip-space depth [cw] of a point without computing [cx] or [cy]. */
    fun projectW(x: Double, y: Double, z: Double): Double = m[3] * x + m[7] * y + m[11] * z + m[15]

    /** How MapLibre sizes a symbol that faces the screen at depth [w]: half as much smaller as the ground there. */
    fun symbolScale(w: Double) = (0.5 + 0.5 * centreW / w).coerceIn(0.0, 4.0)

    /** The same for a symbol lying on the map. */
    fun groundSymbolScale(w: Double) = (0.5 + 0.5 * w / centreW).coerceIn(0.0, 4.0)

    /** How MapLibre sizes a circle at depth [w]: as the ground there. */
    fun circleScale(w: Double) = (centreW / w).coerceIn(0.0, 4.0)
}

/**
 * One frame's marker triangles, ready for the GPU: clip-space position, two texture or shape coordinates, two colours
 * and four shape values a vertex, [STRIDE] ints each (floats as their bits, colours as four bytes).
 */
internal class MarkerBatch {
    var data = IntArray(STRIDE * 3 * 512)
        private set

    /** Vertices written. */
    var count = 0
        private set

    fun clear() {
        count = 0
    }

    fun vertex(
        x: Double,
        y: Double,
        w: Double,
        u: Float,
        v: Float,
        color: Int,
        color2: Int,
        mode: Float,
        a: Float,
        b: Float,
        c: Float,
    ) {
        var i = count * STRIDE
        if (i + STRIDE > data.size) data = data.copyOf(data.size * 2)
        data[i++] = x.toFloat().toRawBits()
        data[i++] = y.toFloat().toRawBits()
        data[i++] = 0
        data[i++] = w.toFloat().toRawBits()
        data[i++] = u.toRawBits()
        data[i++] = v.toRawBits()
        data[i++] = color
        data[i++] = color2
        data[i++] = mode.toRawBits()
        data[i++] = a.toRawBits()
        data[i++] = b.toRawBits()
        data[i] = c.toRawBits()
        count++
    }

    /** Whether a triangle's box reaches into this one, both in clip space divided by w (-1..1). */
    fun touches(x0: Float, y0: Float, x1: Float, y1: Float): Boolean {
        for (first in 0..count - 3 step 3) {
            var left = Float.POSITIVE_INFINITY
            var low = Float.POSITIVE_INFINITY
            var right = Float.NEGATIVE_INFINITY
            var high = Float.NEGATIVE_INFINITY
            for (index in first..first + 2) {
                val w = w(index)
                // (behind the eye there is no place on the screen to compare)
                if (!(w > 0f)) return true
                val x = x(index) / w
                val y = y(index) / w
                if (x < left) left = x
                if (x > right) right = x
                if (y < low) low = y
                if (y > high) high = y
            }
            if (left < x1 && right > x0 && low < y1 && high > y0) return true
        }
        return false
    }

    /** Test access: the clip-space x, y and w of vertex [index], and its packed colour. */
    fun x(index: Int) = Float.fromBits(data[index * STRIDE])

    fun y(index: Int) = Float.fromBits(data[index * STRIDE + 1])

    fun w(index: Int) = Float.fromBits(data[index * STRIDE + 3])

    fun u(index: Int) = Float.fromBits(data[index * STRIDE + 4])

    fun v(index: Int) = Float.fromBits(data[index * STRIDE + 5])

    fun color(index: Int) = data[index * STRIDE + 6]

    fun mode(index: Int) = Float.fromBits(data[index * STRIDE + 8])

    companion object {
        const val STRIDE = 12
        const val SOLID = 0f
        const val SPRITE = 1f
        const val CIRCLE = 2f

        /** [argb]'s colour with [alpha] (0..1) as the four bytes red, green, blue, alpha in memory order. */
        fun rgba(argb: Int, alpha: Float): Int {
            val a = (alpha.coerceIn(0f, 1f) * 255f + 0.5f).toInt()
            return ((argb ushr 16) and 0xff) or (argb and 0xff00) or ((argb and 0xff) shl 16) or (a shl 24)
        }
    }
}

/** Where a sprite sits in the atlas and how large it is drawn, in logical pixels. */
internal class MarkerSprite {
    var u0 = 0f
    var v0 = 0f
    var u1 = 0f
    var v1 = 0f
    var width = 0f
    var height = 0f
}

/**
 * Draws marker shapes into a [MarkerBatch] as MapLibre would draw the matching style layers: flat shapes lie on the
 * map, sprites and circles face the screen at a size in logical pixels, and every edge is smoothed in the shader
 * (MapLibre's framebuffer has no multisampling).
 */
internal class MarkerPen(val camera: MarkerCamera, val batch: MarkerBatch) {
    private val ring = DoubleArray(MAX_POINTS * 2)
    private val projX = DoubleArray(MAX_POINTS)
    private val projY = DoubleArray(MAX_POINTS)
    private val projW = DoubleArray(MAX_POINTS)
    private val along = FloatArray(MAX_POINTS + 1)
    private val bottom = DoubleArray(MAX_POINTS * 3)
    private val top = DoubleArray(MAX_POINTS * 3)
    private val botNdcX = DoubleArray(MAX_POINTS)
    private val botNdcY = DoubleArray(MAX_POINTS)
    private val topNdcX = DoubleArray(MAX_POINTS)
    private val topNdcY = DoubleArray(MAX_POINTS)
    private val shown = BooleanArray(MAX_POINTS)

    /**
     * A convex outline of [n] points ([points] from [offset], x and y each) lying on the map at height [z]: filled with
     * [fill], and with a [linePx] wide line of [line] centred on its edge when [linePx] is above zero, dashed when
     * [dashed]. Alphas are in the colours ([MarkerBatch.rgba]).
     */
    fun polygon(
        points: FloatArray,
        offset: Int,
        n: Int,
        z: Double,
        fill: Int,
        line: Int = 0,
        linePx: Float = 0f,
        dashed: Boolean = false,
    ) {
        if (n < 3 || n > MAX_POINTS) return
        var area = 0.0
        var mx = 0.0
        var my = 0.0
        for (i in 0 until n) {
            val x = points[offset + 2 * i].toDouble()
            val y = points[offset + 2 * i + 1].toDouble()
            val k = if (i + 1 == n) 0 else i + 1
            area += x * points[offset + 2 * k + 1] - points[offset + 2 * k] * y
            mx += x
            my += y
        }
        mx /= n
        my /= n
        val turn = if (area >= 0) 1.0 else -1.0
        // The line is centred on the edge, so the shape reaches half its width further out.
        val grow = if (linePx > 0f) 0.5 * linePx / camera.world else 0.0
        for (i in 0 until n) {
            val x = points[offset + 2 * i].toDouble()
            val y = points[offset + 2 * i + 1].toDouble()
            var ox = 0.0
            var oy = 0.0
            if (grow > 0.0) {
                val h = if (i == 0) n - 1 else i - 1
                val k = if (i + 1 == n) 0 else i + 1
                var ax = x - points[offset + 2 * h]
                var ay = y - points[offset + 2 * h + 1]
                var bx = points[offset + 2 * k] - x
                var by = points[offset + 2 * k + 1] - y
                val al = hypot(ax, ay).coerceAtLeast(1e-9)
                val bl = hypot(bx, by).coerceAtLeast(1e-9)
                ax /= al
                ay /= al
                bx /= bl
                by /= bl
                // (outward normals of the two edges at this corner, and the corner moved out along both)
                val nx = turn * (ay + by)
                val ny = -turn * (ax + bx)
                val d = (1.0 + ax * bx + ay * by).coerceAtLeast(0.25)
                ox = nx / d * grow
                oy = ny / d * grow
            }
            ring[2 * i] = x + ox
            ring[2 * i + 1] = y + oy
        }
        val scalePx = camera.world * camera.ratio
        var s = 0f
        for (i in 0 until n) {
            along[i] = s
            val k = if (i + 1 == n) 0 else i + 1
            s += (hypot(ring[2 * k] - ring[2 * i], ring[2 * k + 1] - ring[2 * i + 1]) * scalePx).toFloat()
            camera.project(ring[2 * i], ring[2 * i + 1], z)
            projX[i] = camera.cx
            projY[i] = camera.cy
            projW[i] = camera.cw
        }
        along[n] = s
        val widthPx = (linePx * camera.ratio).toFloat()
        val period = if (dashed) DASH_PERIOD * widthPx else 0f
        val on = if (dashed) DASH_ON * widthPx else 0f
        camera.project(mx, my, z)
        val ccx = camera.cx
        val ccy = camera.cy
        val ccw = camera.cw
        val solid = MarkerBatch.SOLID
        for (i in 0 until n) {
            val k = if (i + 1 == n) 0 else i + 1
            batch.vertex(ccx, ccy, ccw, 1f, (along[i] + along[i + 1]) * 0.5f, fill, line, solid, widthPx, period, on)
            batch.vertex(projX[i], projY[i], projW[i], 0f, along[i], fill, line, solid, widthPx, period, on)
            batch.vertex(projX[k], projY[k], projW[k], 0f, along[i + 1], fill, line, solid, widthPx, period, on)
        }
    }

    /** A straight band on the map, [widthPx] logical pixels wide at the map's middle, its long sides smoothed. */
    fun band(x0: Double, y0: Double, x1: Double, y1: Double, widthPx: Double, color: Int, z: Double = 0.0) {
        val dx = x1 - x0
        val dy = y1 - y0
        val length = hypot(dx, dy)
        if (length < 1e-6) return
        val h = 0.5 * widthPx / camera.world
        val invLen = h / length
        val nx = -dy * invLen
        val ny = dx * invLen
        val mx = (x0 + x1) * 0.5
        val my = (y0 + y1) * 0.5
        // Project centre and four corners once (5 projections instead of 12).
        camera.project(mx, my, z)
        val mcx = camera.cx
        val mcy = camera.cy
        val mcw = camera.cw
        camera.project(x0 + nx, y0 + ny, z)
        val ax = camera.cx
        val ay = camera.cy
        val aw = camera.cw
        camera.project(x1 + nx, y1 + ny, z)
        val bx = camera.cx
        val by = camera.cy
        val bw = camera.cw
        camera.project(x1 - nx, y1 - ny, z)
        val cx = camera.cx
        val cy = camera.cy
        val cw = camera.cw
        camera.project(x0 - nx, y0 - ny, z)
        val dxp = camera.cx
        val dyp = camera.cy
        val dwp = camera.cw
        val solid = MarkerBatch.SOLID
        // Four triangles round the middle: the two along the long sides fade out, the two at the ends are cut square.
        batch.vertex(mcx, mcy, mcw, 1f, 0f, color, 0, solid, 0f, 0f, 0f)
        batch.vertex(ax, ay, aw, 0f, 0f, color, 0, solid, 0f, 0f, 0f)
        batch.vertex(bx, by, bw, 0f, 0f, color, 0, solid, 0f, 0f, 0f)

        batch.vertex(mcx, mcy, mcw, 1f, 0f, color, 0, solid, 0f, 0f, 0f)
        batch.vertex(cx, cy, cw, 0f, 0f, color, 0, solid, 0f, 0f, 0f)
        batch.vertex(dxp, dyp, dwp, 0f, 0f, color, 0, solid, 0f, 0f, 0f)

        batch.vertex(mcx, mcy, mcw, 1f, 0f, color, 0, solid, 0f, 0f, 0f)
        batch.vertex(bx, by, bw, 1f, 0f, color, 0, solid, 0f, 0f, 0f)
        batch.vertex(cx, cy, cw, 1f, 0f, color, 0, solid, 0f, 0f, 0f)

        batch.vertex(mcx, mcy, mcw, 1f, 0f, color, 0, solid, 0f, 0f, 0f)
        batch.vertex(dxp, dyp, dwp, 1f, 0f, color, 0, solid, 0f, 0f, 0f)
        batch.vertex(ax, ay, aw, 1f, 0f, color, 0, solid, 0f, 0f, 0f)
    }

    /**
     * The same outline as [polygon] standing [height] metres tall: the roof in [argb], the walls shaded by the
     * north-west light the vehicles have always worn and darker towards the ground. Only the faces towards the eye are
     * drawn, so a see-through body shows no inside. False when a corner lies behind the eye: nothing was drawn.
     */
    fun prism(
        points: FloatArray,
        offset: Int,
        n: Int,
        height: Double,
        argb: Int,
        alpha: Float,
        baseZ: Double = 0.0,
    ): Boolean {
        if (n < 3 || n > MAX_POINTS) return false
        var area = 0.0
        var mx = 0.0
        var my = 0.0
        for (i in 0 until n) {
            val x = points[offset + 2 * i].toDouble()
            val y = points[offset + 2 * i + 1].toDouble()
            val k = if (i + 1 == n) 0 else i + 1
            area += x * points[offset + 2 * k + 1] - points[offset + 2 * k] * y
            mx += x
            my += y
            if (!camera.project(x, y, baseZ)) return false
            val bOff = 3 * i
            bottom[bOff] = camera.cx
            bottom[bOff + 1] = camera.cy
            bottom[bOff + 2] = camera.cw
            botNdcX[i] = camera.cx / camera.cw
            botNdcY[i] = camera.cy / camera.cw
            if (!camera.project(x, y, baseZ + height)) return false
            top[bOff] = camera.cx
            top[bOff + 1] = camera.cy
            top[bOff + 2] = camera.cw
            topNdcX[i] = camera.cx / camera.cw
            topNdcY[i] = camera.cy / camera.cw
        }
        mx /= n
        my /= n
        val turn = if (area >= 0) 1.0 else -1.0
        // The roof always faces the eye (it looks down on the map), so a wall does when it turns the same way on
        // screen.
        var roof = 0.0
        for (i in 0 until n) {
            val k = if (i + 1 == n) 0 else i + 1
            roof += topNdcX[i] * topNdcY[k] - topNdcX[k] * topNdcY[i]
        }
        val side = MarkerBatch.SOLID
        for (i in 0 until n) {
            val k = if (i + 1 == n) 0 else i + 1
            val ax = botNdcX[i]
            val ay = botNdcY[i]
            val bx = botNdcX[k]
            val by = botNdcY[k]
            val cx = topNdcX[k]
            val cy = topNdcY[k]
            val dx = topNdcX[i]
            val dy = topNdcY[i]
            val wall = (ax * by - bx * ay) + (bx * cy - cx * by) + (cx * dy - dx * cy) + (dx * ay - ax * dy)
            shown[i] = wall * roof > 0.0 && abs(wall) > 1e-12
            if (!shown[i]) continue
            val ex = points[offset + 2 * k] - points[offset + 2 * i].toDouble()
            val ey = points[offset + 2 * k + 1] - points[offset + 2 * i + 1].toDouble()
            val el = hypot(ex, ey).coerceAtLeast(1e-9)
            val nx = turn * ey / el
            val ny = -turn * ex / el
            val light = (AMBIENT + DIFFUSE * (LIGHT_EAST * nx + LIGHT_NORTH * ny).coerceAtLeast(0.0)) / ROOF_LIGHT
            val high = MarkerBatch.rgba(shade(argb, light), alpha)
            val low = MarkerBatch.rgba(shade(argb, light * GROUND_SHADE), alpha)
            val bi = 3 * i
            val bk = 3 * k
            // (the wall fades out along the ground, where it is an outer edge)
            batch.vertex(bottom[bi], bottom[bi + 1], bottom[bi + 2], 0f, 0f, low, 0, side, 0f, 0f, 0f)
            batch.vertex(bottom[bk], bottom[bk + 1], bottom[bk + 2], 0f, 0f, low, 0, side, 0f, 0f, 0f)
            batch.vertex(top[bk], top[bk + 1], top[bk + 2], 1f, 0f, high, 0, side, 0f, 0f, 0f)
            batch.vertex(bottom[bi], bottom[bi + 1], bottom[bi + 2], 0f, 0f, low, 0, side, 0f, 0f, 0f)
            batch.vertex(top[bk], top[bk + 1], top[bk + 2], 1f, 0f, high, 0, side, 0f, 0f, 0f)
            batch.vertex(top[bi], top[bi + 1], top[bi + 2], 1f, 0f, high, 0, side, 0f, 0f, 0f)
        }
        camera.project(mx, my, baseZ + height)
        val ccx = camera.cx
        val ccy = camera.cy
        val ccw = camera.cw
        val color = MarkerBatch.rgba(argb, alpha)
        for (i in 0 until n) {
            val k = if (i + 1 == n) 0 else i + 1
            val bi = 3 * i
            val bk = 3 * k
            // (a roof edge above a wall that shows is no outer edge)
            val edge = if (shown[i]) 1f else 0f
            batch.vertex(ccx, ccy, ccw, 1f, 0f, color, 0, side, 0f, 0f, 0f)
            batch.vertex(top[bi], top[bi + 1], top[bi + 2], edge, 0f, color, 0, side, 0f, 0f, 0f)
            batch.vertex(top[bk], top[bk + 1], top[bk + 2], edge, 0f, color, 0, side, 0f, 0f, 0f)
        }
        return true
    }

    /**
     * A sprite facing the screen at a point of the map: [scale] times its size, its [anchorX], [anchorY] (0..1 of its
     * width and height) on the point moved by [offsetX], [offsetY] logical pixels (scaled too, as MapLibre scales
     * icon-offset with icon-size).
     */
    fun sprite(
        x: Double,
        y: Double,
        z: Double,
        sprite: MarkerSprite,
        scale: Double,
        anchorX: Double,
        anchorY: Double,
        offsetX: Double,
        offsetY: Double,
        alpha: Float,
    ) {
        if (alpha <= 0.003f || !camera.project(x, y, z)) return
        val cx = camera.cx
        val cy = camera.cy
        val cw = camera.cw
        val k = scale * camera.symbolScale(cw)
        val left = (offsetX - anchorX * sprite.width) * k
        val up = (offsetY - anchorY * sprite.height) * k
        val right = left + sprite.width * k
        val down = up + sprite.height * k
        val sx = 2.0 / camera.width * cw
        val sy = -2.0 / camera.height * cw
        val color = MarkerBatch.rgba(0, alpha)
        val mode = MarkerBatch.SPRITE
        batch.vertex(cx + left * sx, cy + up * sy, cw, sprite.u0, sprite.v0, color, 0, mode, 0f, 0f, 0f)
        batch.vertex(cx + right * sx, cy + up * sy, cw, sprite.u1, sprite.v0, color, 0, mode, 0f, 0f, 0f)
        batch.vertex(cx + right * sx, cy + down * sy, cw, sprite.u1, sprite.v1, color, 0, mode, 0f, 0f, 0f)
        batch.vertex(cx + left * sx, cy + up * sy, cw, sprite.u0, sprite.v0, color, 0, mode, 0f, 0f, 0f)
        batch.vertex(cx + right * sx, cy + down * sy, cw, sprite.u1, sprite.v1, color, 0, mode, 0f, 0f, 0f)
        batch.vertex(cx + left * sx, cy + down * sy, cw, sprite.u0, sprite.v1, color, 0, mode, 0f, 0f, 0f)
    }

    /** A sprite lying on the map round a point, its top turned [degrees] clockwise from north. */
    fun groundSprite(x: Double, y: Double, sprite: MarkerSprite, degrees: Double, alpha: Float) {
        if (alpha <= 0.003f || !camera.project(x, y, 0.0)) return
        val k = camera.groundSymbolScale(camera.cw) / camera.world
        val hw = sprite.width * 0.5 * k
        val hh = sprite.height * 0.5 * k
        val c = cos(Math.toRadians(degrees))
        val s = sin(Math.toRadians(degrees))
        val color = MarkerBatch.rgba(0, alpha)
        // (corner [i]: east and north of the middle before the turn, image y running south)
        fun corner(east: Double, north: Double, u: Float, v: Float) {
            camera.project(x + east * c + north * s, y - east * s + north * c, 0.0)
            batch.vertex(camera.cx, camera.cy, camera.cw, u, v, color, 0, MarkerBatch.SPRITE, 0f, 0f, 0f)
        }
        corner(-hw, hh, sprite.u0, sprite.v0)
        corner(hw, hh, sprite.u1, sprite.v0)
        corner(hw, -hh, sprite.u1, sprite.v1)
        corner(-hw, hh, sprite.u0, sprite.v0)
        corner(hw, -hh, sprite.u1, sprite.v1)
        corner(-hw, -hh, sprite.u0, sprite.v1)
    }

    /**
     * A circle facing the screen, [radius] logical pixels at the map's middle and smaller further away as MapLibre's
     * circles are, with a [stroke] wide ring outside it. Alphas are in the colours.
     */
    fun circle(x: Double, y: Double, radius: Double, stroke: Double, fill: Int, line: Int, z: Double = 0.0) {
        if (!camera.project(x, y, z)) return
        val cx = camera.cx
        val cy = camera.cy
        val cw = camera.cw
        val k = camera.circleScale(cw)
        val r = radius * k
        val half = r + stroke * k + 1.0
        val sx = 2.0 / camera.width * cw
        val sy = -2.0 / camera.height * cw
        val h = half.toFloat()
        val rf = r.toFloat()
        val sf = (stroke * k * camera.ratio).toFloat()
        val mode = MarkerBatch.CIRCLE
        batch.vertex(cx - half * sx, cy - half * sy, cw, -h, -h, fill, line, mode, rf, sf, 0f)
        batch.vertex(cx + half * sx, cy - half * sy, cw, h, -h, fill, line, mode, rf, sf, 0f)
        batch.vertex(cx + half * sx, cy + half * sy, cw, h, h, fill, line, mode, rf, sf, 0f)
        batch.vertex(cx - half * sx, cy - half * sy, cw, -h, -h, fill, line, mode, rf, sf, 0f)
        batch.vertex(cx + half * sx, cy + half * sy, cw, h, h, fill, line, mode, rf, sf, 0f)
        batch.vertex(cx - half * sx, cy + half * sy, cw, -h, h, fill, line, mode, rf, sf, 0f)
    }

    /** A ring lying on the map, [radius] Mercator metres round a point, its line [linePx] logical pixels wide. */
    fun groundRing(x: Double, y: Double, radius: Double, linePx: Double, line: Int) {
        if (radius <= 0.0) return
        val half = radius + (linePx + 2.0) / camera.world
        val rf = radius.toFloat()
        val sf = (linePx * camera.ratio).toFloat()
        fun corner(dx: Double, dy: Double) {
            camera.project(x + dx, y + dy, 0.0)
            batch.vertex(
                camera.cx,
                camera.cy,
                camera.cw,
                dx.toFloat(),
                dy.toFloat(),
                0,
                line,
                MarkerBatch.CIRCLE,
                rf,
                sf,
                0f,
            )
        }
        corner(-half, -half)
        corner(half, -half)
        corner(half, half)
        corner(-half, -half)
        corner(half, half)
        corner(-half, half)
    }

    companion object {
        const val MAX_POINTS = 8
        // MapLibre's dash [2.5, 1.5] in line widths.
        private const val DASH_PERIOD = 4f
        private const val DASH_ON = 2.5f
        // North-west sunlight as the vehicles' web renderer has it (vehicle-3d.ts LIGHT), over a roof at full colour.
        private const val LIGHT_EAST = -0.4191625
        private const val LIGHT_NORTH = 0.49900296
        private const val AMBIENT = 0.42
        private const val DIFFUSE = 0.62
        private const val ROOF_LIGHT = AMBIENT + DIFFUSE * 0.7584845
        private const val GROUND_SHADE = 0.8

        /** [argb] moved towards black by [factor] (at most 1). */
        fun shade(argb: Int, factor: Double): Int {
            val f = factor.coerceIn(0.0, 1.0)
            val r = (((argb ushr 16) and 255) * f + 0.5).toInt()
            val g = (((argb ushr 8) and 255) * f + 0.5).toInt()
            val b = ((argb and 255) * f + 0.5).toInt()
            return (0xff shl 24) or (r shl 16) or (g shl 8) or b
        }
    }
}
