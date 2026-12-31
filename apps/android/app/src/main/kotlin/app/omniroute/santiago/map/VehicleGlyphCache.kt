package app.omniroute.santiago.map

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Typeface
import android.os.Build
import android.util.LruCache
import kotlin.math.ceil
import kotlin.math.roundToInt

/** Cached vehicle badge bitmap paired with its logical size in dp. */
internal class CachedVehicleSprite(
    val bitmap: Bitmap,
    val widthDp: Float,
    val heightDp: Float,
)

/**
 * Byte-bounded, thread-safe badge sprites of the 3D terrain's fleet. (The map itself draws its vehicles in Rust.) Each
 * is rasterized once into a compact ARGB_8888 bitmap, and [trim] clears them.
 */
internal object VehicleGlyphCache {
    private const val DEFAULT_BYTES = 3 * 1024 * 1024
    private const val LOW_MEM_BYTES = 1 * 1024 * 1024

    private val lock = Any()
    @Volatile private var cachedBucket = -1
    private val cache =
        object : LruCache<Any, CachedVehicleSprite>(DEFAULT_BYTES) {
            override fun sizeOf(key: Any, value: CachedVehicleSprite): Int =
                value.bitmap.allocationByteCount.coerceAtLeast(value.bitmap.width * value.bitmap.height * 4)
        }

    private val boldFace: Typeface =
        if (Build.VERSION.SDK_INT >= 28) {
            Typeface.create(Typeface.SANS_SERIF, 800, false)
        } else {
            Typeface.create("sans-serif", Typeface.BOLD)
        }

    // Reused solely inside synchronized(lock) — zero per-sprite Paint allocations.
    private val shapePaint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val glyphStroke = Paint(Paint.ANTI_ALIAS_FLAG)
    private val glyphFill = Paint(Paint.ANTI_ALIAS_FLAG)
    private val labelPaint =
        Paint(Paint.ANTI_ALIAS_FLAG).apply {
            typeface = boldFace
            textAlign = Paint.Align.LEFT
        }

    fun configure(lowMemory: Boolean) {
        synchronized(lock) {
            cache.resize(if (lowMemory) LOW_MEM_BYTES else DEFAULT_BYTES)
        }
    }

    fun trim() {
        synchronized(lock) {
            cache.evictAll()
        }
    }

    internal fun spriteRatio(density: Float): Float = density.coerceIn(1.5f, 2.5f)

    private fun ratioBucket(density: Float): Int = (spriteRatio(density) * 4f).roundToInt()

    private fun ensureBucket(bucket: Int) {
        if (cachedBucket != bucket) {
            synchronized(lock) {
                if (cachedBucket != bucket) {
                    cache.evictAll()
                    cachedBucket = bucket
                }
            }
        }
    }

    /** Zero-allocation cache lookup; returns null on a miss without rasterizing. */
    fun peekBadge(key: VehicleBadgeKey, density: Float): CachedVehicleSprite? {
        val bucket = ratioBucket(density)
        if (cachedBucket != bucket) return null
        return cache.get(key)
    }

    fun badge(key: VehicleBadgeKey, density: Float, allowCreate: Boolean = true): CachedVehicleSprite? {
        val bucket = ratioBucket(density)
        ensureBucket(bucket)
        cache.get(key)?.let {
            return it
        }
        if (!allowCreate) return null
        val ratio = bucket / 4f
        return synchronized(lock) {
            if (cachedBucket != bucket) {
                cache.evictAll()
                cachedBucket = bucket
            }
            cache.get(key)?.let {
                return it
            }
            renderBadge(key, ratio).also { cache.put(key, it) }
        }
    }

    private fun renderBadge(key: VehicleBadgeKey, ratio: Float): CachedVehicleSprite {
        val h = VehicleGlyphMetrics.BADGE_HEIGHT_DP
        val g = VehicleGlyphMetrics.GLYPH_SIZE_DP
        val m = VehicleGlyphMetrics.BADGE_MARGIN_DP
        val hasLabel = key.label.isNotEmpty()
        labelPaint.textSize = VehicleGlyphMetrics.LABEL_FONT_DP
        val tw = if (hasLabel) labelPaint.measureText(key.label) else 0f
        val w = VehicleGlyphMetrics.badgeWidthDp(tw, hasLabel)
        val totalW = w + m * 2f
        val totalH = h + m * 2f
        val pxW = ceil(totalW * ratio).toInt().coerceAtLeast(1)
        val pxH = ceil(totalH * ratio).toInt().coerceAtLeast(1)

        val bitmap = Bitmap.createBitmap(pxW, pxH, Bitmap.Config.ARGB_8888)
        bitmap.density = (160f * ratio).roundToInt().coerceAtLeast(160)
        val canvas = Canvas(bitmap)
        canvas.scale(ratio, ratio)

        val rim = VehicleGlyphMetrics.rimColor(key.bg, key.fg, key.extra, key.dark)
        val e = VehicleGlyphMetrics.rimWidthDp(key.extra)
        shapePaint.style = Paint.Style.FILL
        shapePaint.color = rim
        shapePaint.setShadowLayer(
            VehicleGlyphMetrics.SHADOW_BLUR_DP,
            0f,
            VehicleGlyphMetrics.SHADOW_OFFSET_Y_DP,
            VehicleGlyphMetrics.SHADOW_COLOR,
        )
        canvas.drawRoundRect(
            m - e,
            m - e,
            m + w + e,
            m + h + e,
            h / 2f + e,
            h / 2f + e,
            shapePaint,
        )
        shapePaint.clearShadowLayer()

        shapePaint.color = key.bg
        canvas.drawRoundRect(m, m, m + w, m + h, h / 2f, h / 2f, shapePaint)

        val save = canvas.save()
        val gx = m + if (hasLabel) 5f else (w - g) / 2f
        val gy = m + (h - g) / 2f
        canvas.translate(gx, gy)
        canvas.scale(g / 24f, g / 24f)
        VehicleGlyphPaths.draw(canvas, key.glyph, key.fg, glyphStroke, glyphFill)
        canvas.restoreToCount(save)

        if (hasLabel) {
            labelPaint.color = key.fg
            val baseline = -(labelPaint.ascent() + labelPaint.descent()) / 2f
            canvas.drawText(key.label, m + 5f + g + 4f, m + h / 2f + 0.5f + baseline, labelPaint)
        }
        return CachedVehicleSprite(bitmap, pxW / ratio, pxH / ratio)
    }
}
