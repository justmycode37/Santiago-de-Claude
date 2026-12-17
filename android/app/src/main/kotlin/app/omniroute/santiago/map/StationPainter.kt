package app.omniroute.santiago.map

import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.os.Build
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

internal fun ramp(value: Double, low: Double, high: Double): Float {
    val x = ((value - low) / (high - low)).coerceIn(0.0, 1.0)
    return (x * x * (3.0 - 2.0 * x)).toFloat()
}

/** Smooth arrival fade-in (260 ms) for stations loaded while already tilted; instant when animators are off. */
internal fun arrivalFade(elapsedMs: Long, animate: Boolean): Float {
    if (!animate) return 1f
    if (elapsedMs <= 0L) return 0f
    val t = (elapsedMs.toDouble() / STATION_ARRIVAL_MS).coerceIn(0.0, 1.0)
    return (t * t * (3.0 - 2.0 * t)).toFloat()
}

internal const val STATION_ARRIVAL_MS = 260.0

/**
 * Per-frame tilt and zoom fades matching `src/app/ghost-layer.ts`:
 * shell/glass lead (5..20°), then floors (14..30°), links (18..36°), rooms (24..42°),
 * and columns (26..44°). Fine interior kinds are gated by `FINE_ZOOM` (15.5..16.5), and
 * all glass strokes thin out at lower zoom so outlines stay separated on mobile screens.
 */
internal class StationFades {
    var shell = 0f; private set
    var ridge = 0f; private set
    var floor = 0f; private set
    var link = 0f; private set
    var room = 0f; private set
    var column = 0f; private set
    var thin = 1f; private set

    fun update(zoom: Double, pitch: Double, hasRoute: Boolean, arrival: Float = 1f) {
        val blend = ramp(zoom, 14.3, 15.3) * arrival.coerceIn(0f, 1f) * if (hasRoute) 0.62f else 1f
        val zoomDetail = ramp(zoom, 15.0, 16.5)
        val fineZoom = ramp(zoom, 15.5, 16.5)
        shell = ramp(pitch, 5.0, 20.0) * blend
        ridge = shell * (0.4f + 0.6f * zoomDetail)
        floor = ramp(pitch, 14.0, 30.0) * blend
        link = ramp(pitch, 18.0, 36.0) * fineZoom * blend
        room = ramp(pitch, 24.0, 42.0) * fineZoom * blend
        column = ramp(pitch, 26.0, 44.0) * fineZoom * blend
        thin = 0.55f + 0.45f * zoomDetail
    }
}

/** Pure-Kotlin palette and shading constants matching `LOOKS` in `src/app/ghost-layer.ts`. */
internal object StationLook {
    const val SHELL_WIDTH = 1.6f
    const val RIDGE_WIDTH = 0.95f
    const val FLOOR_WIDTH = 0.95f
    const val LINK_WIDTH = 1.35f
    const val ROOM_WIDTH = 0.7f
    const val COLUMN_WIDTH = 0.7f

    class Palette(
        val shellColor: Int, val shellAlpha: Float,
        val ridgeColor: Int, val ridgeAlpha: Float,
        val floorColor: Int, val floorAlpha: Float,
        val linkColor: Int, val linkAlpha: Float,
        val roomColor: Int, val roomAlpha: Float,
        val columnColor: Int, val columnAlpha: Float,
        val plateColor: Int, val plateAlpha: Float,
        val maxGlassAlpha: Float,
        val shades: IntArray,
    )

    val darkAbove = Palette(
        shellColor = 0xffc8ebff.toInt(), shellAlpha = 0.88f,
        ridgeColor = 0xffbee4ff.toInt(), ridgeAlpha = 0.54f,
        floorColor = 0xff96c3ff.toInt(), floorAlpha = 0.40f,
        linkColor = 0xff78ebdc.toInt(), linkAlpha = 0.55f,
        roomColor = 0xffa0c3f0.toInt(), roomAlpha = 0.30f,
        columnColor = 0xffaacdfa.toInt(), columnAlpha = 0.30f,
        plateColor = 0xff96beff.toInt(), plateAlpha = 0.06f,
        maxGlassAlpha = 0.24f,
        shades = buildShades(150, 200, 255, wallAlpha = 0.17, roofAlpha = 0.20, maxGlass = 0.24),
    )

    val darkUnder = Palette(
        shellColor = 0xffbeafff.toInt(), shellAlpha = 0.80f,
        ridgeColor = 0xffb9aaff.toInt(), ridgeAlpha = 0.46f,
        floorColor = 0xffaa9bff.toInt(), floorAlpha = 0.45f,
        linkColor = 0xff78ebdc.toInt(), linkAlpha = 0.50f,
        roomColor = 0xffaaa0fa.toInt(), roomAlpha = 0.28f,
        columnColor = 0xffafa5fa.toInt(), columnAlpha = 0.28f,
        plateColor = 0xffaa9bff.toInt(), plateAlpha = 0.08f,
        maxGlassAlpha = 0.14f,
        shades = buildShades(170, 160, 255, wallAlpha = 0.12, roofAlpha = 0.14, maxGlass = 0.14),
    )

    val lightAbove = Palette(
        shellColor = 0xff101014.toInt(), shellAlpha = 0.94f,
        ridgeColor = 0xff121218.toInt(), ridgeAlpha = 0.70f,
        floorColor = 0xff282830.toInt(), floorAlpha = 0.50f,
        linkColor = 0xff1c1c24.toInt(), linkAlpha = 0.62f,
        roomColor = 0xff2d2d37.toInt(), roomAlpha = 0.40f,
        columnColor = 0xff282832.toInt(), columnAlpha = 0.44f,
        plateColor = 0xff1e1e28.toInt(), plateAlpha = 0.08f,
        maxGlassAlpha = 0.19f,
        shades = buildShades(20, 20, 26, wallAlpha = 0.12, roofAlpha = 0.16, maxGlass = 0.19),
    )

    val lightUnder = Palette(
        shellColor = 0xff464654.toInt(), shellAlpha = 0.80f,
        ridgeColor = 0xff464654.toInt(), ridgeAlpha = 0.48f,
        floorColor = 0xff50505f.toInt(), floorAlpha = 0.55f,
        linkColor = 0xff3c3c4b.toInt(), linkAlpha = 0.55f,
        roomColor = 0xff585866.toInt(), roomAlpha = 0.36f,
        columnColor = 0xff50505f.toInt(), columnAlpha = 0.38f,
        plateColor = 0xff464658.toInt(), plateAlpha = 0.10f,
        maxGlassAlpha = 0.12f,
        shades = buildShades(60, 60, 75, wallAlpha = 0.10, roofAlpha = 0.12, maxGlass = 0.12),
    )

    val DARK_VEIL_COLOR = 0xff465276.toInt()
    val LIGHT_VEIL_COLOR = 0xffffffff.toInt()
    // Three concentric softness bands combine to ~0.42 (dark) / ~0.45 (light) inside the veil.
    val DARK_VEIL_BANDS = floatArrayOf(0.12f, 0.16f, 0.22f)
    val LIGHT_VEIL_BANDS = floatArrayOf(0.13f, 0.17f, 0.24f)

    fun palette(dark: Boolean, under: Boolean): Palette = when {
        dark && under -> darkUnder
        dark -> darkAbove
        under -> lightUnder
        else -> lightAbove
    }

    private fun packArgb(a: Int, r: Int, g: Int, b: Int): Int =
        ((a and 0xff) shl 24) or ((r and 0xff) shl 16) or ((g and 0xff) shl 8) or (b and 0xff)

    private fun buildShades(
        r: Int, g: Int, b: Int,
        wallAlpha: Double, roofAlpha: Double, maxGlass: Double,
    ): IntArray = IntArray(512) { code ->
        val light = (code and 255) / 255.0
        val roof = code >= 256
        fun mix(channel: Int) = (channel * (0.55 + 0.10 * light) + 89.25 * light).roundToInt().coerceIn(0, 255)
        val rawAlpha = (if (roof) roofAlpha else wallAlpha) * (0.7 + 0.7 * light)
        val relAlpha = ((rawAlpha / maxGlass).coerceIn(0.0, 1.0) * 255.0).roundToInt()
        packArgb(relAlpha, mix(r), mix(g), mix(b))
    }
}

/**
 * Translucent architectural station overlay matching `src/app/ghost-layer.ts`:
 * 1. Underground pass (single-pane glass layer + chained lines in softer underground tones)
 * 2. Frosted ground veil at `z = 0` over underground floors
 * 3. Above-ground pass (single-pane glass layer + chained lines in `LINE_ORDER`)
 *
 * Projects once per camera frame, composites overlapping glass faces inside a tight-bounded
 * hardware layer so overlapping walls and roofs never stack to opaque, and reuses all buffers
 * with zero per-frame allocations.
 */
internal class StationPainter(val mesh: StationMesh) {
    private val screen = FloatArray(mesh.vertices.size / 3 * 2)
    private val clip = IntArray(mesh.vertices.size / 3)
    private val maxPassTris = max(mesh.underTriangles / 3, (mesh.triangles.size - mesh.underTriangles) / 3)
    private val corners = FloatArray(maxPassTris * 6)
    private val colors = IntArray(maxPassTris * 3)
    private val path = Path().apply { fillType = Path.FillType.EVEN_ODD }
    private val brush = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        strokeJoin = Paint.Join.MITER
        strokeMiter = 2.0f
        strokeCap = Paint.Cap.ROUND
    }
    private val layerPaint = Paint()
    private val fades = StationFades()

    fun draw(
        canvas: Canvas,
        view: MapProjection3d,
        dp: Float,
        zoom: Double,
        pitch: Double,
        dark: Boolean,
        hasRoute: Boolean,
        arrival: Float = 1f,
    ) {
        fades.update(zoom, pitch, hasRoute, arrival)
        if (fades.shell < 0.01f || !view.project(mesh.frame, mesh.vertices, screen, clip)) return

        val widthPx = dp * fades.thin
        if (mesh.hasUnder) {
            drawPass(canvas, dark, under = true, widthPx = widthPx)
        }
        if (mesh.veil.isNotEmpty()) {
            drawVeil(canvas, dark, fades.shell)
        }
        drawPass(canvas, dark, under = false, widthPx = widthPx)
    }

    private fun drawPass(canvas: Canvas, dark: Boolean, under: Boolean, widthPx: Float) {
        val look = StationLook.palette(dark, under)
        drawGlass(canvas, look, under)

        // Exact Web LINE_ORDER: column -> room -> link -> floor -> ridge -> shell.
        val colStart = if (under) 0 else mesh.underColumns
        val colEnd = if (under) mesh.underColumns else mesh.columns.size
        strokeChained(canvas, mesh.columns, colStart, colEnd, StationLook.COLUMN_WIDTH * widthPx, look.columnColor, fades.column * look.columnAlpha)

        val wallStart = if (under) 0 else mesh.underWalls
        val wallEnd = if (under) mesh.underWalls else mesh.walls.size
        strokeChained(canvas, mesh.walls, wallStart, wallEnd, StationLook.ROOM_WIDTH * widthPx, look.roomColor, fades.room * look.roomAlpha)

        val linkStart = if (under) 0 else mesh.underLinks
        val linkEnd = if (under) mesh.underLinks else mesh.links.size
        strokeChained(canvas, mesh.links, linkStart, linkEnd, StationLook.LINK_WIDTH * widthPx, look.linkColor, fades.link * look.linkAlpha)

        strokeFloorOutlines(canvas, under, StationLook.FLOOR_WIDTH * widthPx, look.floorColor, fades.floor * look.floorAlpha)

        val creaseStart = if (under) 0 else mesh.underCreases
        val creaseEnd = if (under) mesh.underCreases else mesh.creases.size
        strokeChained(canvas, mesh.creases, creaseStart, creaseEnd, StationLook.RIDGE_WIDTH * widthPx, look.ridgeColor, fades.ridge * look.ridgeAlpha)

        val outStart = if (under) 0 else mesh.underOutlines
        val outEnd = if (under) mesh.underOutlines else mesh.outlines.size
        strokeChained(canvas, mesh.outlines, outStart, outEnd, StationLook.SHELL_WIDTH * widthPx, look.shellColor, fades.shell * look.shellAlpha)
    }

    /**
     * Composites all translucent faces (`plate`, `wall`, `roof`) of one pass into a tight-bounded
     * hardware layer whose alpha is `maxGlassAlpha * shellFade`, capping overlapping glass to a
     * single translucent pane (matching Web's MAX-blended glass buffer).
     */
    private fun drawGlass(canvas: Canvas, look: StationLook.Palette, under: Boolean) {
        val shellAlpha = fades.shell
        if (shellAlpha < 0.01f) return
        val cw = canvas.width.toFloat()
        val ch = canvas.height.toFloat()
        if (cw <= 0f || ch <= 0f) return

        val hwVertices = canvas.isHardwareAccelerated && Build.VERSION.SDK_INT >= 29
        var triVertCount = 0
        var minX = Float.POSITIVE_INFINITY
        var minY = Float.POSITIVE_INFINITY
        var maxX = Float.NEGATIVE_INFINITY
        var maxY = Float.NEGATIVE_INFINITY

        if (hwVertices) {
            val triStart = if (under) 0 else mesh.underTriangles / 3
            val triEnd = if (under) mesh.underTriangles / 3 else mesh.shades.size
            val shades = look.shades
            for (i in triStart until triEnd) {
                val a = mesh.triangles[3 * i]
                val b = mesh.triangles[3 * i + 1]
                val c = mesh.triangles[3 * i + 2]
                if (clip[a] == BEHIND_EYE || clip[b] == BEHIND_EYE || clip[c] == BEHIND_EYE) continue
                if ((clip[a] and clip[b] and clip[c]) != 0) continue
                val x = screen[a * 2]; val y = screen[a * 2 + 1]
                val u = screen[b * 2]; val v = screen[b * 2 + 1]
                val s = screen[c * 2]; val t = screen[c * 2 + 1]
                if (abs((x - s) * (v - t) - (y - t) * (u - s)) < 0.35f) continue
                val shade = shades[mesh.shades[i]]
                val offset = triVertCount / 2
                colors[offset] = shade
                colors[offset + 1] = shade
                colors[offset + 2] = shade
                corners[triVertCount++] = x; corners[triVertCount++] = y
                corners[triVertCount++] = u; corners[triVertCount++] = v
                corners[triVertCount++] = s; corners[triVertCount++] = t
                if (x < minX) minX = x; if (x > maxX) maxX = x
                if (u < minX) minX = u; if (u > maxX) maxX = u
                if (s < minX) minX = s; if (s > maxX) maxX = s
                if (y < minY) minY = y; if (y > maxY) maxY = y
                if (v < minY) minY = v; if (v > maxY) maxY = v
                if (t < minY) minY = t; if (t > maxY) maxY = t
            }
        }

        // Gather visible floor plate bounds too so the single-pane layer covers both plates and shells.
        var hasPlates = false
        if (fades.floor >= 0.01f) {
            for (pi in mesh.plates.indices) {
                val plate = mesh.plates[pi]
                if ((plate.z < UNDER_GROUND) != under) continue
                val rings = plate.rings
                var visible = true
                for (ri in rings.indices) {
                    val ring = rings[ri]
                    for (vi in ring.indices) {
                        val v = ring[vi]
                        if (clip[v] == BEHIND_EYE) { visible = false; break }
                        val x = screen[v * 2]; val y = screen[v * 2 + 1]
                        if (x < minX) minX = x; if (x > maxX) maxX = x
                        if (y < minY) minY = y; if (y > maxY) maxY = y
                    }
                    if (!visible) break
                }
                if (visible) hasPlates = true
            }
        }

        if (triVertCount == 0 && !hasPlates) return
        val left = max(0f, minX)
        val top = max(0f, minY)
        val right = min(cw, maxX)
        val bottom = min(ch, maxY)
        if (right <= left || bottom <= top) return

        val layerAlpha = (look.maxGlassAlpha * shellAlpha * 255f).roundToInt().coerceIn(0, 255)
        if (layerAlpha <= 0) return

        if (hwVertices && triVertCount > 0) {
            layerPaint.alpha = layerAlpha
            val save = canvas.saveLayer(left, top, right, bottom, layerPaint)
            if (hasPlates) {
                val relPlate = ((look.plateAlpha / look.maxGlassAlpha) * (fades.floor / shellAlpha)).coerceIn(0f, 1f)
                fillFloorPlates(canvas, under, look.plateColor, (relPlate * 255f).roundToInt())
            }
            brush.style = Paint.Style.FILL
            brush.color = Color.WHITE
            brush.alpha = 255
            canvas.drawVertices(
                Canvas.VertexMode.TRIANGLES, triVertCount, corners, 0,
                null, 0, colors, 0, null, 0, 0, brush,
            )
            canvas.restoreToCount(save)
        } else if (hasPlates) {
            // Graceful fallback when drawVertices is unavailable: draw subtle floor fills directly.
            val plateAlpha = (look.plateAlpha * fades.floor * 255f).roundToInt().coerceIn(0, 255)
            fillFloorPlates(canvas, under, look.plateColor, plateAlpha)
        }
    }

    private fun fillFloorPlates(canvas: Canvas, under: Boolean, color: Int, alpha: Int) {
        if (alpha <= 0) return
        brush.style = Paint.Style.FILL
        brush.color = color
        brush.alpha = alpha
        for (pi in mesh.plates.indices) {
            val plate = mesh.plates[pi]
            if ((plate.z < UNDER_GROUND) != under) continue
            if (!buildRingsPath(plate.rings)) continue
            canvas.drawPath(path, brush)
        }
    }

    private fun strokeFloorOutlines(canvas: Canvas, under: Boolean, width: Float, color: Int, alpha: Float) {
        if (alpha < 0.01f) return
        val a = (alpha * 255f).roundToInt().coerceIn(0, 255)
        if (a <= 0) return
        brush.style = Paint.Style.STROKE
        brush.strokeWidth = width
        brush.color = color
        brush.alpha = a
        for (pi in mesh.plates.indices) {
            val plate = mesh.plates[pi]
            if ((plate.z < UNDER_GROUND) != under) continue
            if (!buildRingsPath(plate.rings)) continue
            canvas.drawPath(path, brush)
        }
    }

    private fun drawVeil(canvas: Canvas, dark: Boolean, alpha: Float) {
        if (alpha < 0.01f) return
        val color = if (dark) StationLook.DARK_VEIL_COLOR else StationLook.LIGHT_VEIL_COLOR
        val bandAlphas = if (dark) StationLook.DARK_VEIL_BANDS else StationLook.LIGHT_VEIL_BANDS
        brush.style = Paint.Style.FILL
        brush.color = color
        for (bi in mesh.veil.indices) {
            val rings = mesh.veil[bi]
            if (rings.isEmpty()) continue
            val bandAlpha = (bandAlphas[min(bi, bandAlphas.lastIndex)] * alpha * 255f).roundToInt().coerceIn(0, 255)
            if (bandAlpha <= 0) continue
            path.rewind()
            var any = false
            for (ri in rings.indices) {
                val ring = rings[ri]
                if (ring.size < 3) continue
                var visible = true
                var shared = 15
                for (vi in ring.indices) {
                    val c = clip[ring[vi]]
                    if (c == BEHIND_EYE) { visible = false; break }
                    shared = shared and c
                }
                if (!visible || shared != 0) continue
                for (vi in ring.indices) {
                    val v = ring[vi]
                    val x = screen[v * 2]; val y = screen[v * 2 + 1]
                    if (vi == 0) path.moveTo(x, y) else path.lineTo(x, y)
                }
                path.close()
                any = true
            }
            if (any) {
                brush.alpha = bandAlpha
                canvas.drawPath(path, brush)
            }
        }
    }

    private fun buildRingsPath(rings: List<IntArray>): Boolean {
        path.rewind()
        var any = false
        for (ri in rings.indices) {
            val ring = rings[ri]
            if (ring.size < 3) continue
            var visible = true
            var shared = 15
            for (vi in ring.indices) {
                val c = clip[ring[vi]]
                if (c == BEHIND_EYE) { visible = false; break }
                shared = shared and c
            }
            if (!visible || shared != 0) continue
            for (vi in ring.indices) {
                val v = ring[vi]
                val x = screen[v * 2]; val y = screen[v * 2 + 1]
                if (vi == 0) path.moveTo(x, y) else path.lineTo(x, y)
            }
            path.close()
            any = true
        }
        return any
    }

    /**
     * Strokes polyline-ordered segment pairs in a single `Canvas.drawPath` call, eliminating
     * overlapping round caps at shared vertices and avoiding alpha double-stacking on crossings.
     */
    private fun strokeChained(
        canvas: Canvas,
        segments: IntArray,
        start: Int,
        end: Int,
        width: Float,
        color: Int,
        alpha: Float,
    ) {
        if (alpha < 0.01f || end - start < 2) return
        val aInt = (alpha * 255f).roundToInt().coerceIn(0, 255)
        if (aInt <= 0) return

        path.rewind()
        val minStep = max(0.75f, width * 0.7f)
        var prevVertex = -1
        var anchorX = 0f
        var anchorY = 0f
        var pendingX = 0f
        var pendingY = 0f
        var hasPending = false
        var chainStarted = false
        var hasStroke = false

        var i = start
        while (i + 1 < end) {
            val a = segments[i]
            val b = segments[i + 1]
            i += 2
            if (clip[a] == BEHIND_EYE || clip[b] == BEHIND_EYE || (clip[a] and clip[b]) != 0) {
                if (hasPending && chainStarted) {
                    path.lineTo(pendingX, pendingY)
                    hasStroke = true
                }
                hasPending = false
                chainStarted = false
                prevVertex = -1
                continue
            }
            val x = screen[a * 2]; val y = screen[a * 2 + 1]
            val u = screen[b * 2]; val v = screen[b * 2 + 1]
            if (a != prevVertex) {
                if (hasPending && chainStarted) {
                    path.lineTo(pendingX, pendingY)
                    hasStroke = true
                }
                hasPending = false
                if (abs(u - x) + abs(v - y) >= minStep) {
                    path.moveTo(x, y)
                    path.lineTo(u, v)
                    anchorX = u; anchorY = v
                    chainStarted = true
                    hasStroke = true
                } else {
                    anchorX = x; anchorY = y
                    pendingX = u; pendingY = v
                    hasPending = true
                    chainStarted = false
                }
                prevVertex = b
            } else {
                if (abs(u - anchorX) + abs(v - anchorY) >= minStep) {
                    if (!chainStarted) {
                        path.moveTo(anchorX, anchorY)
                        chainStarted = true
                    }
                    path.lineTo(u, v)
                    anchorX = u; anchorY = v
                    hasPending = false
                    hasStroke = true
                } else {
                    pendingX = u; pendingY = v
                    hasPending = true
                }
                prevVertex = b
            }
        }
        if (hasPending && chainStarted) {
            path.lineTo(pendingX, pendingY)
            hasStroke = true
        }
        if (!hasStroke) return

        brush.style = Paint.Style.STROKE
        brush.strokeWidth = width
        brush.color = color
        brush.alpha = aInt
        canvas.drawPath(path, brush)
    }
}
