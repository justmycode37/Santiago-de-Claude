package app.omniroute.santiago.map

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Typeface
import android.os.Build
import android.util.LruCache
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.roundToInt

/** Cached vehicle badge or headsign bitmap paired with its logical size in dp. */
internal class CachedVehicleSprite(
    val bitmap: Bitmap,
    val widthDp: Float,
    val heightDp: Float,
)

/**
 * Byte-bounded, thread-safe sprite cache for vehicle mode badges and headsign halos. Mirrors src/app/sprites.ts
 * vehicleSprite() and apps/web/src/app/live-vehicles.ts headsignImage(): rasterizes once into a compact ARGB_8888
 * bitmap (so shadows, glyphs and text outlines are never recomputed per frame), keeps RAM bounded on low-memory
 * devices, and clears on [trim].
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
    private val mediumFace: Typeface =
        if (Build.VERSION.SDK_INT >= 28) {
            Typeface.create(Typeface.SANS_SERIF, 600, false)
        } else {
            Typeface.create("sans-serif-medium", Typeface.NORMAL)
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
    private val headsignPaint =
        Paint(Paint.ANTI_ALIAS_FLAG).apply {
            typeface = mediumFace
            textAlign = Paint.Align.CENTER
            strokeJoin = Paint.Join.ROUND
        }

    private val sectorPaint =
        Paint(Paint.ANTI_ALIAS_FLAG).apply {
            typeface = boldFace
            textAlign = Paint.Align.CENTER
            strokeJoin = Paint.Join.ROUND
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

    /** Zero-allocation cache lookup for headsigns; returns null on a miss without rasterizing. */
    fun peekHeadsign(key: VehicleHeadsignKey, density: Float): CachedVehicleSprite? {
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

    fun headsign(key: VehicleHeadsignKey, density: Float, allowCreate: Boolean = true): CachedVehicleSprite? {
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
            renderHeadsign(key, ratio).also { cache.put(key, it) }
        }
    }

    fun sector(key: VehicleSectorKey, density: Float): CachedVehicleSprite {
        val bucket = ratioBucket(density)
        ensureBucket(bucket)
        cache.get(key)?.let {
            return it
        }
        val ratio = bucket / 4f
        return synchronized(lock) {
            if (cachedBucket != bucket) {
                cache.evictAll()
                cachedBucket = bucket
            }
            cache.get(key)?.let {
                return it
            }
            renderSector(key, ratio).also { cache.put(key, it) }
        }
    }

    /** Safe to call from Dispatchers.Default to warm badge bitmaps off the main thread. */
    fun prewarm(
        keys: List<VehicleBadgeKey>,
        density: Float,
        maxNew: Int = 32,
        shouldContinue: () -> Boolean = { true },
    ) {
        if (maxNew <= 0 || keys.isEmpty()) return
        var created = 0
        for (key in keys) {
            if (created >= maxNew || !shouldContinue()) break
            if (peekBadge(key, density) != null) continue
            badge(key, density, allowCreate = true)
            created++
        }
    }

    /**
     * Safe to call from Dispatchers.Default to warm headsign bitmaps off the main thread. Bounded by both item count
     * and a fraction of the cache byte budget so dense stations never evict active mode badges on low-memory devices.
     */
    fun prewarmHeadsigns(
        keys: List<VehicleHeadsignKey>,
        density: Float,
        maxNew: Int = 24,
        shouldContinue: () -> Boolean = { true },
    ): Int {
        if (maxNew <= 0 || keys.isEmpty()) return 0
        val maxBytes = (cache.maxSize() / 3).coerceAtLeast(128 * 1024)
        var created = 0
        var bytes = 0
        for (key in keys) {
            if (created >= maxNew || bytes >= maxBytes || !shouldContinue()) break
            if (peekHeadsign(key, density) != null) continue
            val sprite = headsign(key, density, allowCreate = true) ?: continue
            bytes += sprite.bitmap.allocationByteCount.coerceAtLeast(sprite.bitmap.width * sprite.bitmap.height * 4)
            created++
        }
        return created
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

    private fun renderHeadsign(key: VehicleHeadsignKey, ratio: Float): CachedVehicleSprite {
        headsignPaint.textSize = VehicleGlyphMetrics.HEADSIGN_FONT_DP
        val lines = wrapHeadsign(key.text) { headsignPaint.measureText(it) }
        var widest = 0f
        for (line in lines) widest = max(widest, headsignPaint.measureText(line))
        val w = ceil(widest) + 6f
        val h = VehicleGlyphMetrics.HEADSIGN_HEIGHT_DP + (lines.size - 1) * VehicleGlyphMetrics.HEADSIGN_LINE_DP
        val pxW = ceil(w * ratio).toInt().coerceAtLeast(1)
        val pxH = ceil(h * ratio).toInt().coerceAtLeast(1)

        val bitmap = Bitmap.createBitmap(pxW, pxH, Bitmap.Config.ARGB_8888)
        bitmap.density = (160f * ratio).roundToInt().coerceAtLeast(160)
        val canvas = Canvas(bitmap)
        canvas.scale(ratio, ratio)

        // (the last line keeps its place above the badge, earlier ones stack upwards)
        val last = h - 1f - headsignPaint.descent()
        headsignPaint.style = Paint.Style.STROKE
        headsignPaint.strokeWidth = VehicleGlyphMetrics.HEADSIGN_HALO_DP
        headsignPaint.color =
            if (key.dark) VehicleGlyphMetrics.HEADSIGN_DARK_HALO else VehicleGlyphMetrics.HEADSIGN_LIGHT_HALO
        for (i in lines.indices) {
            canvas.drawText(
                lines[i],
                w / 2f,
                last - (lines.size - 1 - i) * VehicleGlyphMetrics.HEADSIGN_LINE_DP,
                headsignPaint,
            )
        }

        headsignPaint.style = Paint.Style.FILL
        headsignPaint.color =
            if (key.dark) VehicleGlyphMetrics.HEADSIGN_DARK_INK else VehicleGlyphMetrics.HEADSIGN_LIGHT_INK
        for (i in lines.indices) {
            canvas.drawText(
                lines[i],
                w / 2f,
                last - (lines.size - 1 - i) * VehicleGlyphMetrics.HEADSIGN_LINE_DP,
                headsignPaint,
            )
        }
        return CachedVehicleSprite(bitmap, pxW / ratio, pxH / ratio)
    }

    /**
     * A headsign wider than [VehicleGlyphMetrics.HEADSIGN_WRAP_DP] in lines of about equal width, broken at spaces:
     * each line takes the next word while that brings it closer to the even share.
     */
    internal fun wrapHeadsign(text: String, width: (String) -> Float): List<String> {
        val total = width(text)
        if (total <= VehicleGlyphMetrics.HEADSIGN_WRAP_DP || ' ' !in text) return listOf(text)
        val share = total / ceil(total / VehicleGlyphMetrics.HEADSIGN_WRAP_DP)
        val lines = ArrayList<String>(2)
        var line = ""
        for (word in text.split(' ')) {
            if (word.isEmpty()) continue
            if (line.isEmpty()) {
                line = word
                continue
            }
            val joined = "$line $word"
            if (width(joined) - share <= share - width(line)) line = joined
            else {
                lines += line
                line = word
            }
        }
        if (line.isNotEmpty()) lines += line
        return lines
    }

    /** A sector letter as the map's `vehicle-sector` label drew it: bold, in the line's colour on a paper halo. */
    private fun renderSector(key: VehicleSectorKey, ratio: Float): CachedVehicleSprite {
        sectorPaint.textSize = VehicleGlyphMetrics.HEADSIGN_FONT_DP
        val w = ceil(sectorPaint.measureText(key.text)) + 6f
        val h = VehicleGlyphMetrics.HEADSIGN_HEIGHT_DP
        val pxW = ceil(w * ratio).toInt().coerceAtLeast(1)
        val pxH = ceil(h * ratio).toInt().coerceAtLeast(1)

        val bitmap = Bitmap.createBitmap(pxW, pxH, Bitmap.Config.ARGB_8888)
        bitmap.density = (160f * ratio).roundToInt().coerceAtLeast(160)
        val canvas = Canvas(bitmap)
        canvas.scale(ratio, ratio)

        val y = h / 2f - (sectorPaint.ascent() + sectorPaint.descent()) / 2f
        sectorPaint.style = Paint.Style.STROKE
        sectorPaint.strokeWidth = VehicleGlyphMetrics.HEADSIGN_HALO_DP
        sectorPaint.color =
            if (key.dark) VehicleGlyphMetrics.SECTOR_DARK_HALO else VehicleGlyphMetrics.SECTOR_LIGHT_HALO
        canvas.drawText(key.text, w / 2f, y, sectorPaint)

        sectorPaint.style = Paint.Style.FILL
        sectorPaint.color = key.color or (0xff shl 24)
        canvas.drawText(key.text, w / 2f, y, sectorPaint)
        return CachedVehicleSprite(bitmap, pxW / ratio, pxH / ratio)
    }
}
