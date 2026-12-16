package app.omniroute.santiago.map

import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import kotlin.math.hypot
import kotlin.math.roundToInt

/** The raised part of a journey is always above the translucent station, even below grade. */
internal class StationWalkPainter(private val walk: StationWalk) {
    private val xy = FloatArray(walk.vertices.size / 3 * 2)
    private val clip = IntArray(walk.vertices.size / 3)
    private val outline = Path()
    private val above = Path()
    private val under = Path()
    private val arrows = Path()
    private val steps = Path()
    private val brush = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.ROUND
        strokeJoin = Paint.Join.ROUND
    }

    fun draw(canvas: Canvas, view: MapProjection3d, dp: Float, zoom: Double) {
        if (!view.project(walk.frame, walk.vertices, xy, clip)) return
        val band = dp * (3.5f + 4.5f * ((zoom - 10) / 7).coerceIn(0.0, 1.0).toFloat())
        val spacing = dp * (18f + 12f * ((zoom - 14.5) / 3.5).coerceIn(0.0, 1.0).toFloat())
        outline.rewind()
        above.rewind()
        under.rewind()
        arrows.rewind()
        steps.rewind()
        var last: Path? = null
        var toArrow = spacing / 2
        for (i in 0 until clip.lastIndex) {
            if (clip[i] == BEHIND_EYE || clip[i + 1] == BEHIND_EYE || (clip[i] and clip[i + 1]) != 0) {
                last = null
                continue
            }
            val x = xy[i * 2]
            val y = xy[i * 2 + 1]
            val endX = xy[i * 2 + 2]
            val endY = xy[i * 2 + 3]
            val len = hypot(endX - x, endY - y)
            if (len < 0.01f) continue
            val dx = (endX - x) / len
            val dy = (endY - y) / len
            val below = minOf(walk.vertices[i * 3 + 2], walk.vertices[i * 3 + 5]) < 0
            val path = if (below) under else above
            if (last == null) outline.moveTo(x, y)
            outline.lineTo(endX, endY)
            if (last != path) path.moveTo(x, y)
            path.lineTo(endX, endY)
            last = path
            // A hatch represents the stair flight, never an inferred count of physical steps.
            if (walk.stairs[i]) {
                val stride = dp * 4.5f
                var d = stride / 2
                val half = band * 0.48f
                while (d < len) {
                    val a = x + d * dx
                    val b = y + d * dy
                    steps.moveTo(a - half * dy, b + half * dx)
                    steps.lineTo(a + half * dy, b - half * dx)
                    d += stride
                }
            }
            val size = band * 0.32f
            while (toArrow < len) {
                val a = x + toArrow * dx
                val b = y + toArrow * dy
                arrows.moveTo(a - size * (dy + dx), b + size * (dx - dy))
                arrows.lineTo(a + size * 0.6f * dx, b + size * 0.6f * dy)
                arrows.lineTo(a + size * (dy - dx), b - size * (dx + dy))
                toArrow += spacing
            }
            toArrow -= len
        }
        fun stroke(path: Path, width: Float, color: Int, alpha: Double) {
            if (path.isEmpty) return
            brush.strokeWidth = width
            brush.color = color
            brush.alpha = (255 * walk.opacity * alpha).roundToInt()
            canvas.drawPath(path, brush)
        }
        val ink = 0xff14161a.toInt()
        stroke(outline, band + 2.5f * dp, ink, 0.8)
        stroke(above, band, 0xffffd34b.toInt(), 1.0)
        stroke(under, band, 0xffffe199.toInt(), 1.0)
        stroke(steps, dp, ink, 0.42)
        stroke(arrows, dp * 1.5f, ink, 1.0)
    }
}
