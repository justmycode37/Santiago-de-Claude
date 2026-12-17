package app.omniroute.santiago.map

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PointF
import android.graphics.RadialGradient
import android.graphics.RectF
import android.graphics.Shader
import android.graphics.Typeface
import android.os.Build
import android.util.LruCache
import app.omniroute.santiago.kante.lat
import kante.v1.Coord
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * Raster cache and Canvas renderer for Follow markers matching index.html `.route-now`, `.route-veh`,
 * and `.user-dot`. Uses private glyph paths on the main thread so Skia's internal path cache is never
 * shared concurrently with [VehicleGlyphCache]'s background prewarming.
 */
internal object FollowMarkerSprites {
    private const val BLUE_YOU = 0xff0a84ff.toInt()
    private const val LIGHT_RIM = 0xffffffff.toInt()
    private const val DARK_RIM = 0xff1c1c1e.toInt()
    private const val LIGHT_SHADOW = 0x59000000 // rgba(0,0,0,.35)
    private const val DARK_SHADOW = 0x80000000.toInt() // rgba(0,0,0,.50)
    private const val DOT_SHADOW = 0x4d000000 // rgba(0,0,0,.30)

    // `.route-now`: 18 dp diameter, 3 dp white border, subtle shadow; opacity 0.55 applied when compositing.
    internal const val ROUTE_NOW_DIAMETER_DP = 18f
    private const val ROUTE_NOW_BORDER_DP = 3f
    private const val ROUTE_NOW_MARGIN_DP = 6f

    // `.route-veh`: rounded 8 dp pill, 15 dp icon, 3 dp gap, 12 dp bold text, 2 dp rim, drop shadow.
    private const val VEH_GLYPH_DP = 15f
    private const val VEH_FONT_DP = 12f
    private const val VEH_GAP_DP = 3f
    private const val VEH_PAD_START_DP = 4f
    private const val VEH_PAD_END_DP = 6f
    private const val VEH_PAD_V_DP = 2f
    private const val VEH_MIN_HEIGHT_DP = 20f
    private const val VEH_RADIUS_DP = 8f
    private const val VEH_RIM_DP = 2f
    internal const val VEH_MARGIN_DP = 8f

    internal data class PillKey(
        val glyph: VehicleGlyph,
        val bg: Int,
        val fg: Int,
        val label: String,
        val dark: Boolean,
    )

    internal class Sprite(
        val bitmap: Bitmap,
        val widthDp: Float,
        val heightDp: Float,
        val contentWidthDp: Float,
        val contentHeightDp: Float,
    )

    private val lock = Any()
    private var cachedBucket = -1
    private val cache = object : LruCache<Any, Sprite>(512 * 1024) {
        override fun sizeOf(key: Any, value: Sprite): Int =
            value.bitmap.allocationByteCount.coerceAtLeast(value.bitmap.width * value.bitmap.height * 4)
    }

    private val boldFace: Typeface = if (Build.VERSION.SDK_INT >= 28) {
        Typeface.create(Typeface.SANS_SERIF, 700, false)
    } else {
        Typeface.create("sans-serif", Typeface.BOLD)
    }

    private val shapePaint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val glyphStroke = Paint(Paint.ANTI_ALIAS_FLAG)
    private val glyphFill = Paint(Paint.ANTI_ALIAS_FLAG)
    private val labelPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        typeface = boldFace
        textAlign = Paint.Align.LEFT
    }

    // Dedicated 24×24 paths (same geometry as VehicleGlyphPaths, isolated under FollowMarkerSprites.lock).
    private val railMain = Path().apply {
        moveTo(8f, 2.5f)
        lineTo(16f, 2.5f)
        arcTo(12f, 2.5f, 20f, 10.5f, -90f, 90f, false)
        lineTo(20f, 15f)
        arcTo(16f, 13f, 20f, 17f, 0f, 90f, false)
        lineTo(6f, 17f)
        arcTo(4f, 13f, 8f, 17f, 90f, 90f, false)
        lineTo(4f, 6.5f)
        arcTo(4f, 2.5f, 12f, 10.5f, 180f, 90f, false)
        close()
        moveTo(4f, 10f); lineTo(20f, 10f)
        moveTo(8f, 17f); lineTo(6f, 20f)
        moveTo(16f, 17f); lineTo(18f, 20f)
    }
    private val railTrack = Path().apply { moveTo(3f, 21f); lineTo(21f, 21f) }
    private val tramMain = Path().apply {
        addRoundRect(6f, 5.5f, 18f, 17f, 3f, 3f, Path.Direction.CW)
        moveTo(6f, 11.5f); lineTo(18f, 11.5f)
        moveTo(9.5f, 20.5f); lineTo(10.5f, 17f)
        moveTo(14.5f, 20.5f); lineTo(13.5f, 17f)
        moveTo(12f, 5.5f); lineTo(12f, 3f)
        moveTo(9f, 3f); lineTo(15f, 3f)
    }
    private val busMain = Path().apply {
        addRoundRect(5f, 3.5f, 19f, 17f, 2.5f, 2.5f, Path.Direction.CW)
        moveTo(5f, 10.5f); lineTo(19f, 10.5f)
        moveTo(3f, 6f); lineTo(3f, 9.5f)
        moveTo(21f, 6f); lineTo(21f, 9.5f)
    }
    private val boatMain = Path().apply {
        moveTo(3f, 18.5f)
        rCubicTo(1.5f, 1.4f, 3f, 1.4f, 4.5f, 0f)
        rCubicTo(1.5f, -1.4f, 3f, -1.4f, 4.5f, 0f)
        rCubicTo(1.5f, 1.4f, 3f, 1.4f, 4.5f, 0f)
        rCubicTo(1.5f, -1.4f, 3f, -1.4f, 4.5f, 0f)
        moveTo(5.2f, 15f); lineTo(4.2f, 11f); lineTo(19.8f, 11f); lineTo(18.8f, 15f)
        moveTo(8f, 11f); lineTo(8f, 6.5f); lineTo(16f, 6.5f); lineTo(16f, 11f)
        moveTo(12f, 6.5f); lineTo(12f, 4f)
    }
    private val cableMain = Path().apply {
        moveTo(3f, 5.5f); lineTo(21f, 3f)
        moveTo(12f, 4.3f); lineTo(12f, 8f)
        addRoundRect(7f, 8f, 17f, 18.5f, 2.5f, 2.5f, Path.Direction.CW)
        moveTo(7f, 13f); lineTo(17f, 13f)
    }
    private val funicularMain = Path().apply {
        moveTo(3f, 20.5f); lineTo(21f, 9.5f)
        moveTo(6.5f, 16.6f); lineTo(6.5f, 11f); lineTo(15.5f, 5.5f); lineTo(15.5f, 11.1f)
        moveTo(6.5f, 13.4f); lineTo(15.5f, 7.9f)
    }

    fun trim() {
        synchronized(lock) { cache.evictAll() }
    }

    private fun ratioBucket(density: Float): Int = (density.coerceIn(1.5f, 3f) * 4f).roundToInt()

    private fun ensureBucket(bucket: Int) {
        if (cachedBucket != bucket) {
            cache.evictAll()
            cachedBucket = bucket
        }
    }

    /** Rasterize `.route-now` once so border, fill and shadow composite cleanly at 0.55 alpha. */
    fun routeNow(density: Float): Sprite {
        val bucket = ratioBucket(density)
        synchronized(lock) {
            ensureBucket(bucket)
            cache.get("route-now")?.let { return it }
            val ratio = bucket / 4f
            val totalDp = ROUTE_NOW_DIAMETER_DP + ROUTE_NOW_MARGIN_DP * 2f
            val px = ceil(totalDp * ratio).toInt().coerceAtLeast(1)
            val bitmap = Bitmap.createBitmap(px, px, Bitmap.Config.ARGB_8888)
            val canvas = Canvas(bitmap)
            canvas.scale(ratio, ratio)
            val c = totalDp * 0.5f
            val outerR = ROUTE_NOW_DIAMETER_DP * 0.5f
            val innerR = outerR - ROUTE_NOW_BORDER_DP

            shapePaint.style = Paint.Style.FILL
            shapePaint.color = Color.WHITE
            shapePaint.setShadowLayer(4f, 0f, 1f, DOT_SHADOW)
            canvas.drawCircle(c, c, outerR, shapePaint)
            shapePaint.clearShadowLayer()

            shapePaint.color = BLUE_YOU
            canvas.drawCircle(c, c, innerR, shapePaint)

            return Sprite(bitmap, px / ratio, px / ratio, ROUTE_NOW_DIAMETER_DP, ROUTE_NOW_DIAMETER_DP)
                .also { cache.put("route-now", it) }
        }
    }

    /** Rasterize `.route-veh` rounded pill once per (glyph, bg, fg, label, dark). */
    fun routeVehicle(key: PillKey, density: Float): Sprite {
        val bucket = ratioBucket(density)
        synchronized(lock) {
            ensureBucket(bucket)
            cache.get(key)?.let { return it }
            val ratio = bucket / 4f
            labelPaint.textSize = VEH_FONT_DP
            val hasLabel = key.label.isNotEmpty()
            val textW = if (hasLabel) labelPaint.measureText(key.label) else 0f
            val contentW = if (hasLabel) {
                VEH_PAD_START_DP + VEH_GLYPH_DP + VEH_GAP_DP + textW + VEH_PAD_END_DP
            } else {
                VEH_PAD_START_DP + VEH_GLYPH_DP + VEH_PAD_START_DP
            }
            val contentH = max(VEH_MIN_HEIGHT_DP, VEH_GLYPH_DP + VEH_PAD_V_DP * 2f)
            val totalW = contentW + VEH_MARGIN_DP * 2f
            val totalH = contentH + VEH_MARGIN_DP * 2f
            val pxW = ceil(totalW * ratio).toInt().coerceAtLeast(1)
            val pxH = ceil(totalH * ratio).toInt().coerceAtLeast(1)

            val bitmap = Bitmap.createBitmap(pxW, pxH, Bitmap.Config.ARGB_8888)
            val canvas = Canvas(bitmap)
            canvas.scale(ratio, ratio)

            val m = VEH_MARGIN_DP
            val r = VEH_RADIUS_DP
            val rim = VEH_RIM_DP

            // Outer 2 dp rim (#fff light / #1c1c1e dark) + drop shadow matching index.html .route-veh.
            shapePaint.style = Paint.Style.FILL
            shapePaint.color = if (key.dark) DARK_RIM else LIGHT_RIM
            shapePaint.setShadowLayer(4.5f, 0f, 1.8f, if (key.dark) DARK_SHADOW else LIGHT_SHADOW)
            canvas.drawRoundRect(
                m - rim, m - rim, m + contentW + rim, m + contentH + rim,
                r + rim, r + rim, shapePaint,
            )
            shapePaint.clearShadowLayer()

            shapePaint.color = key.bg
            canvas.drawRoundRect(m, m, m + contentW, m + contentH, r, r, shapePaint)

            val save = canvas.save()
            val gx = m + VEH_PAD_START_DP
            val gy = m + (contentH - VEH_GLYPH_DP) * 0.5f
            canvas.translate(gx, gy)
            canvas.scale(VEH_GLYPH_DP / 24f, VEH_GLYPH_DP / 24f)
            drawGlyph(canvas, key.glyph, key.fg)
            canvas.restoreToCount(save)

            if (hasLabel) {
                labelPaint.color = key.fg
                val baseline = -(labelPaint.ascent() + labelPaint.descent()) * 0.5f
                canvas.drawText(
                    key.label,
                    m + VEH_PAD_START_DP + VEH_GLYPH_DP + VEH_GAP_DP,
                    m + contentH * 0.5f + baseline,
                    labelPaint,
                )
            }

            return Sprite(bitmap, pxW / ratio, pxH / ratio, contentW, contentH)
                .also { cache.put(key, it) }
        }
    }

    private fun drawGlyph(canvas: Canvas, glyph: VehicleGlyph, fg: Int) {
        glyphStroke.style = Paint.Style.STROKE
        glyphStroke.color = fg
        glyphStroke.strokeCap = Paint.Cap.ROUND
        glyphStroke.strokeJoin = Paint.Join.ROUND
        glyphStroke.strokeWidth = 2.2f
        glyphFill.style = Paint.Style.FILL
        glyphFill.color = fg
        when (glyph) {
            VehicleGlyph.RAIL -> {
                canvas.drawPath(railMain, glyphStroke)
                glyphStroke.strokeWidth = 2.4f
                canvas.drawPath(railTrack, glyphStroke)
                canvas.drawCircle(8.6f, 13.6f, 1.3f, glyphFill)
                canvas.drawCircle(15.4f, 13.6f, 1.3f, glyphFill)
            }
            VehicleGlyph.TRAM -> {
                canvas.drawPath(tramMain, glyphStroke)
                canvas.drawCircle(9.5f, 14.2f, 1.3f, glyphFill)
                canvas.drawCircle(14.5f, 14.2f, 1.3f, glyphFill)
            }
            VehicleGlyph.BUS -> {
                canvas.drawPath(busMain, glyphStroke)
                canvas.drawCircle(8.2f, 19f, 1.9f, glyphFill)
                canvas.drawCircle(15.8f, 19f, 1.9f, glyphFill)
                canvas.drawCircle(8.6f, 13.8f, 1.3f, glyphFill)
                canvas.drawCircle(15.4f, 13.8f, 1.3f, glyphFill)
            }
            VehicleGlyph.BOAT -> canvas.drawPath(boatMain, glyphStroke)
            VehicleGlyph.CABLE -> canvas.drawPath(cableMain, glyphStroke)
            VehicleGlyph.FUNICULAR -> canvas.drawPath(funicularMain, glyphStroke)
        }
    }
}

/**
 * Reusable zero-allocation Canvas painter for `.route-now`, `.route-veh`, and `.user-dot`.
 * Decoupled from `MapLibreMap` JNI via [project] so Robolectric tests verify pixels, alpha,
 * dark rims, hit targets, and absence of GPS cone/halo directly.
 */
internal class FollowMarkerPainter {
    private val blue = Color.rgb(10, 132, 255)
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val bitmapPaint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
    private val beam = RadialGradient(0f, 0f, 57f, 0x990a84ff.toInt(), 0x000a84ff, Shader.TileMode.CLAMP)
    private val dst = RectF()

    /** Visible screen rect of the active-ride `.route-veh` pill (in view pixels), or empty if not drawn. */
    val vehicleBounds = RectF()
    var vehicleSpec: FollowVehicleSpec? = null
        private set

    fun draw(
        canvas: Canvas,
        rendered: RenderedFollowMarkers,
        dp: Float,
        scalePxPerMetre: Double,
        mapBearingDeg: Float,
        dark: Boolean,
        viewWidth: Int,
        viewHeight: Int,
        project: (Coord) -> PointF,
    ) {
        vehicleBounds.setEmpty()
        vehicleSpec = null

        // z-index 3: `.route-now` (fainter estimated dot, no halo / no heading cone / no accuracy ring)
        val estCoord = rendered.estimatedCoord
        if (estCoord != null && rendered.estimatedAlpha > 0.01f) {
            val p = project(estCoord)
            val sprite = FollowMarkerSprites.routeNow(dp)
            val w = sprite.widthDp * dp
            val h = sprite.heightDp * dp
            dst.set(p.x - w * 0.5f, p.y - h * 0.5f, p.x + w * 0.5f, p.y + h * 0.5f)
            bitmapPaint.alpha = (rendered.estimatedAlpha * 255f).roundToInt().coerceIn(0, 255)
            canvas.drawBitmap(sprite.bitmap, null, dst, bitmapPaint)
        }

        // z-index 3: `.route-veh` (active ride vehicle badge, dimmed at 0.55 when timetable-only/stale)
        val vehCoord = rendered.vehicleCoord
        val spec = rendered.vehicleSpec
        if (vehCoord != null && spec != null && rendered.vehicleAlpha > 0.01f) {
            val p = project(vehCoord)
            val sprite = FollowMarkerSprites.routeVehicle(
                FollowMarkerSprites.PillKey(spec.glyph, spec.bg, spec.fg, spec.label, dark),
                dp,
            )
            val w = sprite.widthDp * dp
            val h = sprite.heightDp * dp
            dst.set(p.x - w * 0.5f, p.y - h * 0.5f, p.x + w * 0.5f, p.y + h * 0.5f)
            bitmapPaint.alpha = (rendered.vehicleAlpha * 255f).roundToInt().coerceIn(0, 255)
            canvas.drawBitmap(sprite.bitmap, null, dst, bitmapPaint)

            val contentW = sprite.contentWidthDp * dp
            val contentH = sprite.contentHeightDp * dp
            val left = p.x - contentW * 0.5f
            val top = p.y - contentH * 0.5f
            val right = p.x + contentW * 0.5f
            val bottom = p.y + contentH * 0.5f
            if (rendered.vehicleInteractive && right >= 0f && left <= viewWidth && bottom >= 0f && top <= viewHeight) {
                vehicleBounds.set(left, top, right, bottom)
                vehicleSpec = spec
            }
        }

        // z-index 4: `.user-dot` (solid accurate GPS dot + halo + accuracy ring + heading cone)
        val gpsCoord = rendered.gpsCoord
        if (gpsCoord != null && rendered.gpsAlpha > 0.01f) {
            drawGpsDot(
                canvas = canvas,
                coord = gpsCoord,
                accuracy = rendered.gpsAccuracyM,
                heading = rendered.gpsHeading,
                alpha = rendered.gpsAlpha,
                dp = dp,
                scalePxPerMetre = scalePxPerMetre,
                mapBearingDeg = mapBearingDeg,
                viewWidth = viewWidth,
                viewHeight = viewHeight,
                project = project,
            )
        }
    }

    /** Hit-test the `.route-veh` pill with an accessible minimum 48 dp tap target. */
    fun hitVehicle(at: PointF, dp: Float, exact: Boolean = false): FollowVehicleSpec? {
        val spec = vehicleSpec ?: return null
        if (vehicleBounds.isEmpty) return null
        val minTouch = if (exact) 0f else 48f * dp
        val padX = max(0f, (minTouch - vehicleBounds.width()) * 0.5f)
        val padY = max(0f, (minTouch - vehicleBounds.height()) * 0.5f)
        return if (
            at.x in (vehicleBounds.left - padX)..(vehicleBounds.right + padX) &&
            at.y in (vehicleBounds.top - padY)..(vehicleBounds.bottom + padY)
        ) spec else null
    }

    private fun drawGpsDot(
        canvas: Canvas,
        coord: Coord,
        accuracy: Float?,
        heading: Float?,
        alpha: Float,
        dp: Float,
        scalePxPerMetre: Double,
        mapBearingDeg: Float,
        viewWidth: Int,
        viewHeight: Int,
        project: (Coord) -> PointF,
    ) {
        val p = project(coord)
        val a = alpha.coerceIn(0f, 1f)
        val save = canvas.save()
        canvas.translate(p.x, p.y)
        canvas.scale(dp, dp)

        if (accuracy != null && accuracy.isFinite() && accuracy > 0f) {
            // Coordinates inside this canvas save are in dp, whereas scalePxPerMetre is in screen pixels.
            val radius = accuracy * scalePxPerMetre / dp / cos(Math.toRadians(coord.lat))
            if (radius in 12.0..(2.0 * maxOf(viewWidth, viewHeight) / dp)) {
                paint.style = Paint.Style.STROKE
                paint.color = 0x730a84ff
                paint.alpha = (0x73 * a).roundToInt()
                paint.strokeWidth = 1f
                canvas.drawCircle(0f, 0f, radius.toFloat(), paint)
            }
        }

        paint.style = Paint.Style.FILL
        paint.color = 0x360a84ff
        paint.alpha = (0x36 * a).roundToInt()
        canvas.drawCircle(0f, 0f, 22f, paint)

        if (heading != null && heading.isFinite()) {
            val coneSave = canvas.save()
            canvas.rotate(heading - mapBearingDeg)
            paint.color = Color.WHITE
            paint.alpha = (255f * a).roundToInt()
            paint.shader = beam
            canvas.drawArc(-57f, -57f, 57f, 57f, -120f, 60f, true, paint)
            paint.shader = null
            canvas.restoreToCount(coneSave)
        }

        val shadowAlpha = (0x66 * a).roundToInt()
        paint.color = Color.WHITE
        paint.alpha = (255f * a).roundToInt()
        paint.setShadowLayer(3f, 0f, 1f, Color.argb(shadowAlpha, 0, 0, 0))
        canvas.drawCircle(0f, 0f, 11f, paint)
        paint.clearShadowLayer()

        paint.color = blue
        paint.alpha = (255f * a).roundToInt()
        canvas.drawCircle(0f, 0f, 7.5f, paint)
        paint.alpha = 255
        canvas.restoreToCount(save)
    }
}
