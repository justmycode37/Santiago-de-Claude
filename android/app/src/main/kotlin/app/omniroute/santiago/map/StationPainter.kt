package app.omniroute.santiago.map

import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.os.Build
import kotlin.math.abs
import kotlin.math.roundToInt

internal fun ramp(value: Double, low: Double, high: Double): Float {
    val x = ((value - low) / (high - low)).coerceIn(0.0, 1.0)
    return (x * x * (3.0 - 2.0 * x)).toFloat()
}

/**
 * A station is translucent on purpose, like app/ghost-layer.ts. Android's hardware canvas
 * can composite this directly above the map without a second EGL surface, a depth pass or
 * native host pointer. Project once per camera frame, batch faces/edges, reuse the buffers.
 */
internal class StationPainter(val mesh: StationMesh) {
    private val screen = FloatArray(mesh.vertices.size / 3 * 2)
    private val clip = IntArray(mesh.vertices.size / 3)
    private val corners = FloatArray(mesh.triangles.size * 2)
    private val colors = IntArray(mesh.triangles.size)
    private val lines = FloatArray(maxOf(mesh.outlines.size, mesh.creases.size, mesh.links.size, mesh.walls.size) * 2)
    private val path = Path().apply { fillType = Path.FillType.EVEN_ODD }
    private val brush = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        strokeJoin = Paint.Join.ROUND
        strokeCap = Paint.Cap.ROUND
    }

    fun draw(
        canvas: Canvas,
        view: MapProjection3d,
        dp: Float,
        zoom: Double,
        pitch: Double,
        dark: Boolean,
        hasRoute: Boolean,
    ) {
        val blend = ramp(zoom, 14.3, 15.3) * if (hasRoute) 0.62f else 1f
        val shell = ramp(pitch, 5.0, 20.0) * blend
        if (shell < 0.01f || !view.project(mesh.frame, mesh.vertices, screen, clip)) return

        val interior = ramp(pitch, 14.0, 30.0) * ramp(zoom, 14.8, 16.0) * blend
        if (interior > 0.01f) {
            floors(canvas, dp, dark, interior)
            val detail = ramp(pitch, 24.0, 42.0) * ramp(zoom, 16.0, 17.5) * interior
            stroke(canvas, mesh.walls, dp * 0.8f, if (dark) 0xffa0c3f0 else 0xff2d2d37, detail * 0.38f)
            stroke(canvas, mesh.links, dp * 1.5f, if (dark) 0xff78ebdc else 0xff1c1c24,
                interior * ramp(zoom, 15.7, 17.0) * 0.54f)
        }
        if (canvas.isHardwareAccelerated && Build.VERSION.SDK_INT >= 29) faces(canvas, dark, shell)
        val fine = shell * ramp(zoom, 15.0, 16.5)
        stroke(canvas, mesh.creases, dp * 0.95f, if (dark) 0xffbee4ff else 0xff121218, fine * 0.56f)
        // A thin contrasting halo keeps the silhouette legible above railways and aerial imagery.
        stroke(canvas, mesh.outlines, dp * 3.3f, if (dark) 0xff10141b else 0xffffffff, shell * 0.25f)
        stroke(canvas, mesh.outlines, dp * 1.55f, if (dark) 0xffc8ebff else 0xff101014, shell * 0.8f)
    }

    private fun floors(canvas: Canvas, dp: Float, dark: Boolean, blend: Float) {
        for (plate in mesh.plates) {
            path.rewind()
            var visible = true
            for (ring in plate.rings) {
                for (i in ring.indices) {
                    val v = ring[i]
                    if (clip[v] == BEHIND_EYE) {
                        visible = false
                        break
                    }
                    val x = screen[v * 2]
                    val y = screen[v * 2 + 1]
                    if (i == 0) path.moveTo(x, y) else path.lineTo(x, y)
                }
                if (!visible) break
                path.close()
            }
            if (!visible) continue
            val below = plate.z < 0.0
            val color = if (below) {
                if (dark) 0xffaa9bff else 0xff50505f
            } else if (dark) 0xff96c3ff else 0xff282830
            brush.style = Paint.Style.FILL
            brush.color = if (below && !dark) Color.WHITE else color.toInt()
            brush.alpha = ((if (below && !dark) 64 else 19) * blend).roundToInt()
            canvas.drawPath(path, brush)
            brush.style = Paint.Style.STROKE
            brush.color = color.toInt()
            brush.strokeWidth = 1.1f * dp
            brush.alpha = (116 * blend).roundToInt()
            canvas.drawPath(path, brush)
        }
    }

    private fun faces(canvas: Canvas, dark: Boolean, blend: Float) {
        val shades = if (dark) darkGlass else lightGlass
        var count = 0
        for (i in mesh.shades.indices) {
            val a = mesh.triangles[3 * i]
            val b = mesh.triangles[3 * i + 1]
            val c = mesh.triangles[3 * i + 2]
            if (clip[a] == BEHIND_EYE || clip[b] == BEHIND_EYE || clip[c] == BEHIND_EYE) continue
            if ((clip[a] and clip[b] and clip[c]) != 0) continue
            val x = screen[a * 2]
            val y = screen[a * 2 + 1]
            val u = screen[b * 2]
            val v = screen[b * 2 + 1]
            val s = screen[c * 2]
            val t = screen[c * 2 + 1]
            if (abs((x - s) * (v - t) - (y - t) * (u - s)) < 0.35f) continue
            val shade = shades[mesh.shades[i]]
            val offset = count / 2
            colors[offset] = shade
            colors[offset + 1] = shade
            colors[offset + 2] = shade
            corners[count++] = x
            corners[count++] = y
            corners[count++] = u
            corners[count++] = v
            corners[count++] = s
            corners[count++] = t
        }
        if (count == 0) return
        brush.style = Paint.Style.FILL
        brush.color = Color.WHITE
        brush.alpha = (255 * blend).roundToInt()
        canvas.drawVertices(Canvas.VertexMode.TRIANGLES, count, corners, 0, null, 0, colors, 0, null, 0, 0, brush)
    }

    private fun stroke(canvas: Canvas, segments: IntArray, width: Float, color: Long, alpha: Float) {
        if (alpha < 0.01f) return
        var count = 0
        for (i in segments.indices step 2) {
            val a = segments[i]
            val b = segments[i + 1]
            if (clip[a] == BEHIND_EYE || clip[b] == BEHIND_EYE || (clip[a] and clip[b]) != 0) continue
            val x = screen[a * 2]
            val y = screen[a * 2 + 1]
            val u = screen[b * 2]
            val v = screen[b * 2 + 1]
            if (abs(x - u) + abs(y - v) < width) continue
            lines[count++] = x
            lines[count++] = y
            lines[count++] = u
            lines[count++] = v
        }
        if (count == 0) return
        brush.style = Paint.Style.STROKE
        brush.strokeWidth = width
        brush.color = color.toInt()
        brush.alpha = (alpha * 255).roundToInt()
        canvas.drawLines(lines, 0, count, brush)
    }

    private companion object {
        val lightGlass = shades(false)
        val darkGlass = shades(true)

        fun shades(dark: Boolean) = IntArray(512) { code ->
            val light = (code and 255) / 255.0
            val roof = code >= 256
            fun mix(channel: Int) = (channel * 0.55 + (channel * 0.1 + 89.25) * light).roundToInt()
            val strength = if (roof) 39 else 26
            val alpha = (strength * (0.7 + 0.7 * light)).roundToInt()
            if (dark) Color.argb(alpha, mix(150), mix(200), mix(255))
            else Color.argb(alpha, mix(20), mix(20), mix(26))
        }
    }
}
