package app.omniroute.santiago.map

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RadialGradient
import android.graphics.Shader
import android.graphics.Typeface
import android.os.Build
import android.util.LruCache
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import kante.v1.Coord
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.roundToInt
import org.json.JSONObject

/**
 * Raster cache for Follow markers matching index.html `.route-now`, `.route-veh`, and `.user-dot`. Uses private glyph
 * paths on the main thread so Skia's internal path cache is never shared concurrently with [VehicleGlyphCache]'s
 * background prewarming.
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

    internal const val PIN_ORIGIN_IMAGE = "santiago-pin-origin"
    internal const val PIN_DEST_IMAGE = "santiago-pin-dest"
    internal const val PIN_BOTTOM_PAD_DP = 5f

    internal class Sprite(
        val bitmap: Bitmap,
        val widthDp: Float,
        val heightDp: Float,
        val contentWidthDp: Float,
        val contentHeightDp: Float,
    )

    private val lock = Any()
    private var cachedBucket = -1
    private val cache =
        object : LruCache<Any, Sprite>(512 * 1024) {
            override fun sizeOf(key: Any, value: Sprite): Int =
                value.bitmap.allocationByteCount.coerceAtLeast(value.bitmap.width * value.bitmap.height * 4)
        }

    private val boldFace: Typeface =
        if (Build.VERSION.SDK_INT >= 28) {
            Typeface.create(Typeface.SANS_SERIF, 700, false)
        } else {
            Typeface.create("sans-serif", Typeface.BOLD)
        }

    private val shapePaint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val glyphStroke = Paint(Paint.ANTI_ALIAS_FLAG)
    private val glyphFill = Paint(Paint.ANTI_ALIAS_FLAG)
    private val labelPaint =
        Paint(Paint.ANTI_ALIAS_FLAG).apply {
            typeface = boldFace
            textAlign = Paint.Align.LEFT
        }

    // Dedicated 24×24 paths (same geometry as VehicleGlyphPaths, isolated under FollowMarkerSprites.lock).
    private val railMain =
        Path().apply {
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
            moveTo(4f, 10f)
            lineTo(20f, 10f)
            moveTo(8f, 17f)
            lineTo(6f, 20f)
            moveTo(16f, 17f)
            lineTo(18f, 20f)
        }
    private val railTrack =
        Path().apply {
            moveTo(3f, 21f)
            lineTo(21f, 21f)
        }
    private val tramMain =
        Path().apply {
            addRoundRect(6f, 5.5f, 18f, 17f, 3f, 3f, Path.Direction.CW)
            moveTo(6f, 11.5f)
            lineTo(18f, 11.5f)
            moveTo(9.5f, 20.5f)
            lineTo(10.5f, 17f)
            moveTo(14.5f, 20.5f)
            lineTo(13.5f, 17f)
            moveTo(12f, 5.5f)
            lineTo(12f, 3f)
            moveTo(9f, 3f)
            lineTo(15f, 3f)
        }
    private val busMain =
        Path().apply {
            addRoundRect(5f, 3.5f, 19f, 17f, 2.5f, 2.5f, Path.Direction.CW)
            moveTo(5f, 10.5f)
            lineTo(19f, 10.5f)
            moveTo(3f, 6f)
            lineTo(3f, 9.5f)
            moveTo(21f, 6f)
            lineTo(21f, 9.5f)
        }
    private val boatMain =
        Path().apply {
            moveTo(3f, 18.5f)
            rCubicTo(1.5f, 1.4f, 3f, 1.4f, 4.5f, 0f)
            rCubicTo(1.5f, -1.4f, 3f, -1.4f, 4.5f, 0f)
            rCubicTo(1.5f, 1.4f, 3f, 1.4f, 4.5f, 0f)
            rCubicTo(1.5f, -1.4f, 3f, -1.4f, 4.5f, 0f)
            moveTo(5.2f, 15f)
            lineTo(4.2f, 11f)
            lineTo(19.8f, 11f)
            lineTo(18.8f, 15f)
            moveTo(8f, 11f)
            lineTo(8f, 6.5f)
            lineTo(16f, 6.5f)
            lineTo(16f, 11f)
            moveTo(12f, 6.5f)
            lineTo(12f, 4f)
        }
    private val cableMain =
        Path().apply {
            moveTo(3f, 5.5f)
            lineTo(21f, 3f)
            moveTo(12f, 4.3f)
            lineTo(12f, 8f)
            addRoundRect(7f, 8f, 17f, 18.5f, 2.5f, 2.5f, Path.Direction.CW)
            moveTo(7f, 13f)
            lineTo(17f, 13f)
        }
    private val funicularMain =
        Path().apply {
            moveTo(3f, 20.5f)
            lineTo(21f, 9.5f)
            moveTo(6.5f, 16.6f)
            lineTo(6.5f, 11f)
            lineTo(15.5f, 5.5f)
            lineTo(15.5f, 11.1f)
            moveTo(6.5f, 13.4f)
            lineTo(15.5f, 7.9f)
        }

    private val pinPath =
        Path().apply {
            moveTo(0f, 0f)
            cubicTo(-3f, -9f, -13f, -14f, -13f, -21f)
            arcTo(-13f, -34f, 13f, -8f, 180f, 180f, false)
            cubicTo(13f, -14f, 3f, -9f, 0f, 0f)
            close()
        }
    private val coneShader = RadialGradient(0f, 0f, 57f, 0x990a84ff.toInt(), 0x000a84ff, Shader.TileMode.CLAMP)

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
            cache.get("route-now")?.let {
                return it
            }
            val ratio = bucket / 4f
            val totalDp = ROUTE_NOW_DIAMETER_DP + ROUTE_NOW_MARGIN_DP * 2f
            val px = ceil(totalDp * ratio).toInt().coerceAtLeast(1)
            val bitmap = Bitmap.createBitmap(px, px, Bitmap.Config.ARGB_8888)
            bitmap.density = (160f * ratio).roundToInt().coerceAtLeast(160)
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

            return Sprite(bitmap, px / ratio, px / ratio, ROUTE_NOW_DIAMETER_DP, ROUTE_NOW_DIAMETER_DP).also {
                cache.put("route-now", it)
            }
        }
    }

    /** Rasterize `.route-veh` rounded pill once per (glyph, bg, fg, label, dark). */
    fun routeVehicle(key: PillKey, density: Float): Sprite {
        val bucket = ratioBucket(density)
        synchronized(lock) {
            ensureBucket(bucket)
            cache.get(key)?.let {
                return it
            }
            val ratio = bucket / 4f
            labelPaint.textSize = VEH_FONT_DP
            val hasLabel = key.label.isNotEmpty()
            val textW = if (hasLabel) labelPaint.measureText(key.label) else 0f
            val contentW =
                if (hasLabel) {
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
            bitmap.density = (160f * ratio).roundToInt().coerceAtLeast(160)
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
                m - rim,
                m - rim,
                m + contentW + rim,
                m + contentH + rim,
                r + rim,
                r + rim,
                shapePaint,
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

            return Sprite(bitmap, pxW / ratio, pxH / ratio, contentW, contentH).also { cache.put(key, it) }
        }
    }

    /** Rasterize `.user-dot` white-rimmed blue dot with soft shadow. */
    fun gpsDot(density: Float): Sprite {
        val bucket = ratioBucket(density)
        synchronized(lock) {
            ensureBucket(bucket)
            cache.get("gps-dot")?.let {
                return it
            }
            val ratio = bucket / 4f
            val totalDp = 32f
            val px = ceil(totalDp * ratio).toInt().coerceAtLeast(1)
            val bitmap = Bitmap.createBitmap(px, px, Bitmap.Config.ARGB_8888)
            bitmap.density = (160f * ratio).roundToInt().coerceAtLeast(160)
            val canvas = Canvas(bitmap)
            canvas.scale(ratio, ratio)
            val c = totalDp * 0.5f

            shapePaint.style = Paint.Style.FILL
            shapePaint.color = Color.WHITE
            shapePaint.setShadowLayer(3f, 0f, 1f, 0x66000000)
            canvas.drawCircle(c, c, 11f, shapePaint)
            shapePaint.clearShadowLayer()

            shapePaint.color = BLUE_YOU
            canvas.drawCircle(c, c, 7.5f, shapePaint)

            return Sprite(bitmap, px / ratio, px / ratio, 22f, 22f).also { cache.put("gps-dot", it) }
        }
    }

    /** Rasterize the 60-degree north-pointing heading cone (the Follow layer turns it on the map). */
    fun headingCone(density: Float): Sprite {
        val bucket = ratioBucket(density)
        synchronized(lock) {
            ensureBucket(bucket)
            cache.get("gps-cone")?.let {
                return it
            }
            val ratio = bucket / 4f
            val totalDp = 114f
            val px = ceil(totalDp * ratio).toInt().coerceAtLeast(1)
            val bitmap = Bitmap.createBitmap(px, px, Bitmap.Config.ARGB_8888)
            bitmap.density = (160f * ratio).roundToInt().coerceAtLeast(160)
            val canvas = Canvas(bitmap)
            canvas.scale(ratio, ratio)
            val c = totalDp * 0.5f
            canvas.translate(c, c)
            shapePaint.style = Paint.Style.FILL
            shapePaint.color = Color.WHITE
            shapePaint.shader = coneShader
            canvas.drawArc(-57f, -57f, 57f, 57f, -120f, 60f, true, shapePaint)
            shapePaint.shader = null

            return Sprite(bitmap, px / ratio, px / ratio, totalDp, totalDp).also { cache.put("gps-cone", it) }
        }
    }

    /** Rasterize the origin/destination teardrop pin so MapLibre anchors its tip on the map coordinate. */
    fun tripPin(start: Boolean, dark: Boolean, density: Float): Sprite {
        val bucket = ratioBucket(density)
        val cacheKey = "pin:$start:$dark"
        synchronized(lock) {
            ensureBucket(bucket)
            cache.get(cacheKey)?.let {
                return it
            }
            val ratio = bucket / 4f
            val totalW = 36f
            val totalH = 44f
            val pxW = ceil(totalW * ratio).toInt().coerceAtLeast(1)
            val pxH = ceil(totalH * ratio).toInt().coerceAtLeast(1)
            val bitmap = Bitmap.createBitmap(pxW, pxH, Bitmap.Config.ARGB_8888)
            bitmap.density = (160f * ratio).roundToInt().coerceAtLeast(160)
            val canvas = Canvas(bitmap)
            canvas.scale(ratio, ratio)
            // Tip sits PIN_BOTTOM_PAD_DP above the bottom edge so the drop shadow fits without clipping.
            canvas.translate(totalW * 0.5f, totalH - PIN_BOTTOM_PAD_DP)

            val ink = Color.rgb(20, 22, 26)
            val paper = Color.rgb(242, 243, 245)
            val sun = Color.rgb(255, 211, 75)
            val main = if (dark) paper else ink

            shapePaint.style = Paint.Style.FILL
            shapePaint.color = if (start) (if (dark) ink else Color.WHITE) else main
            shapePaint.setShadowLayer(3f, 0f, 1.5f, 0x66000000)
            canvas.drawPath(pinPath, shapePaint)
            shapePaint.clearShadowLayer()
            if (start) {
                shapePaint.color = main
                shapePaint.style = Paint.Style.STROKE
                shapePaint.strokeJoin = Paint.Join.ROUND
                shapePaint.strokeWidth = 3.5f
                canvas.drawPath(pinPath, shapePaint)
            }
            shapePaint.style = Paint.Style.FILL
            shapePaint.color =
                when {
                    start -> main
                    dark -> ink
                    else -> sun
                }
            canvas.drawCircle(0f, -21f, 5f, shapePaint)

            return Sprite(bitmap, pxW / ratio, pxH / ratio, 26f, 34f).also { cache.put(cacheKey, it) }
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
 * Serializes stationary origin/destination teardrop pins and hike trail/cursor dots for [TRIP_PINS]. When a pin is
 * actively dragged under the user's finger, pass [hideOrigin] or [hideDestination] so only the live dragged overlay
 * renders at the finger until dropped.
 */
internal fun buildTripPinsGeoJson(
    origin: kante.v1.Place?,
    destination: kante.v1.Place?,
    hikePins: HikePins?,
    hiking: Boolean,
    hideOrigin: Boolean = false,
    hideDestination: Boolean = false,
): String {
    val sb = StringBuilder(256)
    sb.append("""{"type":"FeatureCollection","features":[""")
    var first = true

    fun sep() {
        if (!first) sb.append(',')
        first = false
    }

    fun trailPoint(coord: Coord?, radius: Int, kind: String) {
        if (coord == null || !coord.usable()) return
        sep()
        sb.append("""{"type":"Feature","properties":{"kind":""")
            .append(JSONObject.quote(kind))
            .append(""","radius":""")
            .append(radius)
            .append("""},"geometry":{"type":"Point","coordinates":[""")
            .append(coord.lon)
            .append(',')
            .append(coord.lat)
            .append("]}}")
    }

    if (!hiking && hikePins != null) {
        trailPoint(hikePins.start.pos, 5, "trail")
        trailPoint(hikePins.end.pos, 5, "trail")
    }
    if (!hideOrigin && origin != null && origin.pos.usable()) {
        sep()
        sb.append("""{"type":"Feature","properties":{"kind":"pin","icon":""")
            .append(JSONObject.quote(FollowMarkerSprites.PIN_ORIGIN_IMAGE))
            .append(""","sort":0},"geometry":{"type":"Point","coordinates":[""")
            .append(origin.pos.lon)
            .append(',')
            .append(origin.pos.lat)
            .append("]}}")
    }
    if (!hideDestination && destination != null && destination.pos.usable()) {
        sep()
        sb.append("""{"type":"Feature","properties":{"kind":"pin","icon":""")
            .append(JSONObject.quote(FollowMarkerSprites.PIN_DEST_IMAGE))
            .append(""","sort":1},"geometry":{"type":"Point","coordinates":[""")
            .append(destination.pos.lon)
            .append(',')
            .append(destination.pos.lat)
            .append("]}}")
    }
    hikePins?.cursor?.let { trailPoint(it, 8, "cursor") }

    sb.append("]}")
    return if (first) EMPTY_FEATURES else sb.toString()
}
