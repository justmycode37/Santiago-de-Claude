package app.omniroute.santiago.map

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RadialGradient
import android.graphics.RectF
import android.graphics.Shader
import android.graphics.text.LineBreaker
import android.text.Layout
import android.text.StaticLayout
import android.text.TextDirectionHeuristics
import android.text.TextPaint
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import app.omniroute.santiago.community.communityPinBitmap
import app.omniroute.santiago.community.communityPinStyle
import app.omniroute.santiago.community.isCommunityPin
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import kante.v1.Place
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.maplibre.android.maps.MapLibreMap
import kotlin.math.ceil
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.tan

/**
 * The numbers of the `community-pin`, `place-halo` layers in [MapStyles], so a pin drawn here
 * lands on the same pixels, at the same size and with the same collisions as the GL symbol.
 */
internal object PinMetrics {
    /** The sprite is 96 px at density 480, so MapLibre lays it out as 32 dp before icon-size. */
    const val SPRITE_DP = 32f
    const val LABEL_MIN_ZOOM = 18.0
    const val TEXT_SIZE_DP = 12f
    const val TEXT_OFFSET_EM = 1.15f
    const val TEXT_MAX_WIDTH_EM = 9f
    /** MapLibre's default text-padding. */
    const val TEXT_PADDING_DP = 2f
    const val HALO_WIDTH_DP = 2f
    const val SELECTED_HALO_DP = 25f
    /** MapLibre keeps symbols this far past the viewport in its collision grid. */
    const val VIEWPORT_MARGIN_PX = 100f
    /** Tiles of the community sheet never carry more; past it the cost stops being flat. */
    const val MAX_PINS = 400

    fun iconScale(zoom: Double): Float = curve(zoom, 12.5, 0.65, 17.0, 0.8125)

    fun iconPadding(zoom: Double): Float =
        if (zoom <= 17.0) curve(zoom, 13.0, 16.0, 17.0, 8.0) else curve(zoom, 17.0, 8.0, 18.5, 3.0)

    /** MapLibre's perspective ratio for a viewport-aligned symbol on a pitched map (fov 0.6435 → camera at 1.5 × height). */
    fun perspective(y: Float, focusY: Float, height: Int, tiltDeg: Double): Float {
        if (tiltDeg <= 0.01 || height <= 0) return 1f
        val distance = 1.0 + (y - focusY) * tan(Math.toRadians(tiltDeg)) / (1.5 * height)
        if (distance <= 0.0) return 0f
        return (0.5 + 0.5 * distance).coerceAtMost(4.0).toFloat()
    }

    private fun curve(zoom: Double, z0: Double, v0: Double, z1: Double, v1: Double): Float = when {
        zoom <= z0 -> v0
        zoom >= z1 -> v1
        else -> v0 + (v1 - v0) * (zoom - z0) / (z1 - z0)
    }.toFloat()
}

/** The label of a pin, cut the way [placeShapes] cuts it. */
internal fun pinLabel(name: String, active: Boolean): String {
    val limit = if (active) 64 else 38
    return if (name.length <= limit) name else
        name.take(limit).trimEnd { it.isWhitespace() || it.isHighSurrogate() } + "…"
}

/**
 * Greedy symbol placement in sort-key order, as MapLibre places one symbol layer: an icon must fit
 * (icon-optional false), its label is dropped when it doesn't (text-optional true), and the icon and
 * label of one pin never collide with each other. Pure arithmetic, no allocation once sized.
 */
internal class PinPlacement {
    var count = 0
        private set
    var x = FloatArray(0); private set
    var y = FloatArray(0); private set
    var scale = FloatArray(0); private set
    var half = 0f; private set
    /** Placed, maybe just past the edge (it still pushes neighbours away). */
    var placed = BooleanArray(0); private set
    /** Placed and on screen: drawn and hittable. */
    var visible = BooleanArray(0); private set
    var labeled = BooleanArray(0); private set
    private var boxes = FloatArray(0)
    private var boxCount = 0
    private var textOffset = 0f
    private var labelW = FloatArray(0)
    private var labelH = FloatArray(0)

    fun ensure(n: Int) {
        if (x.size >= n) return
        x = FloatArray(n); y = FloatArray(n); scale = FloatArray(n)
        placed = BooleanArray(n); visible = BooleanArray(n); labeled = BooleanArray(n)
        boxes = FloatArray(n * 8)
    }

    /**
     * @param px screen positions `[x0, y0, x1, y1, …]` in sort order, as `toScreenLocations` writes them
     * @param labelW label width at scale 1 in px, 0 for no label; [labelH] likewise
     */
    fun place(
        n: Int, px: DoubleArray, labelW: FloatArray, labelH: FloatArray,
        zoom: Double, tilt: Double, focusY: Float, width: Int, height: Int, density: Float,
    ) {
        ensure(n)
        count = n
        this.labelW = labelW
        this.labelH = labelH
        boxCount = 0
        half = PinMetrics.SPRITE_DP * PinMetrics.iconScale(zoom) * density / 2f
        val pad = PinMetrics.iconPadding(zoom) * density
        val textPad = PinMetrics.TEXT_PADDING_DP * density
        textOffset = PinMetrics.TEXT_OFFSET_EM * PinMetrics.TEXT_SIZE_DP * density
        val labels = zoom >= PinMetrics.LABEL_MIN_ZOOM
        val margin = PinMetrics.VIEWPORT_MARGIN_PX
        for (i in 0 until n) {
            placed[i] = false; visible[i] = false; labeled[i] = false
            val sx = px[i * 2].toFloat()
            val sy = px[i * 2 + 1].toFloat()
            x[i] = sx; y[i] = sy
            if (!sx.isFinite() || !sy.isFinite() || sx < -margin || sy < -margin || sx > width + margin || sy > height + margin) continue
            val k = PinMetrics.perspective(sy, focusY, height, tilt)
            if (k <= 0f) continue
            scale[i] = k
            val r = (half + pad) * k
            val il = sx - r; val it = sy - r; val ir = sx + r; val ib = sy + r
            if (collides(il, it, ir, ib)) continue
            var text = false
            var tl = 0f; var tt = 0f; var tr = 0f; var tb = 0f
            if (labels && labelW[i] > 0f) {
                val w = labelW[i] * k / 2f
                tl = sx - w - textPad * k
                tr = sx + w + textPad * k
                tt = sy + textOffset * k - textPad * k
                tb = sy + (textOffset + labelH[i]) * k + textPad * k
                text = !collides(tl, tt, tr, tb)
            }
            insert(il, it, ir, ib)
            if (text) insert(tl, tt, tr, tb)
            placed[i] = true
            labeled[i] = text
            val ri = half * k
            visible[i] = sx + ri > 0 && sy + ri > 0 && sx - ri < width && sy - ri < height ||
                text && labelVisible(i, width, height)
        }
    }

    private fun labelVisible(i: Int, width: Int, height: Int): Boolean {
        val k = scale[i]
        val w = labelW[i] * k / 2f
        val top = y[i] + textOffset * k
        return x[i] + w > 0 && x[i] - w < width && top < height && top + labelH[i] * k > 0
    }

    private fun collides(l: Float, t: Float, r: Float, b: Float): Boolean {
        var j = 0
        val end = boxCount * 4
        while (j < end) {
            if (l < boxes[j + 2] && r > boxes[j] && t < boxes[j + 3] && b > boxes[j + 1]) return true
            j += 4
        }
        return false
    }

    private fun insert(l: Float, t: Float, r: Float, b: Float) {
        val j = boxCount * 4
        if (j + 4 > boxes.size) boxes = boxes.copyOf(max(8, boxes.size * 2))
        boxes[j] = l; boxes[j + 1] = t; boxes[j + 2] = r; boxes[j + 3] = b
        boxCount++
    }

    /**
     * The visible pin under (qx, qy): inside its round icon or its shown label, grown by [padding] px.
     * The nearest centre wins; on a tie the one drawn last (on top). −1 for none.
     */
    fun hit(qx: Float, qy: Float, padding: Float): Int {
        var best = -1
        var bestDistance = Float.MAX_VALUE
        for (i in 0 until count) {
            if (!visible[i]) continue
            val k = scale[i]
            val d = hypot(qx - x[i], qy - y[i])
            var inside = d <= half * k + padding
            if (!inside && labeled[i]) {
                val w = labelW[i] * k / 2f
                val top = y[i] + textOffset * k
                inside = qx >= x[i] - w - padding && qx <= x[i] + w + padding &&
                    qy >= top - padding && qy <= top + labelH[i] * k + padding
            }
            if (inside && d <= bestDistance) {
                best = i
                bestDistance = d
            }
        }
        return best
    }
}

/**
 * Community event and place pins drawn as a plain View above the map and its stations, below
 * [MapMarkers]. It replaces the `community-pin` symbol layer when the caller hides that layer, so a
 * tap resolves in Kotlin ([hit]) instead of a `queryRenderedFeatures` JNI round trip.
 *
 * Work happens only on [setPlaces] (sprites and labels off the main thread, the old set stays until
 * the new one is ready) and on [onCamera] (one batched projection, then placement). An idle camera
 * costs nothing; [onDraw] does not allocate.
 *
 * Exact for a flat or pitched, rotated map where all pins in the source are community pins. It does not
 * see other layers' symbols (MapLibre's community-pin also yields to station and road labels), and pins
 * appear without MapLibre's 300 ms fade.
 */
internal class PlaceMarkers(
    context: Context,
    private val scope: CoroutineScope,
    private val work: CoroutineDispatcher = Dispatchers.Default,
) : View(context) {

    private class Entry(val index: Int, val order: Int, val place: Place, val active: Boolean)

    private class Pin(
        val place: Place,
        val key: String,
        /** The night sprite's key, or null when the pin looks the same at night. */
        val nightKey: String?,
        val selected: Boolean,
        val label: StaticLayout?,
        val labelWidth: Float,
    )

    private class PinSet(
        val pins: Array<Pin>,
        val coords: DoubleArray,
        val labelW: FloatArray,
        val labelH: FloatArray,
        /** The paint the labels were laid out with; restyled for halo and fill while drawing. */
        val paint: TextPaint,
    ) {
        val pixels = DoubleArray(coords.size)
    }

    private val dp = resources.displayMetrics.density
    private val spritePx = ceil(PinMetrics.SPRITE_DP * 0.8125f * dp).toInt().coerceAtLeast(8)
    /** One sprite per glyph and palette, kept across sets, viewports and themes. */
    private val atlas = HashMap<String, Bitmap>()
    private var set = PinSet(emptyArray(), DoubleArray(0), FloatArray(0), FloatArray(0), TextPaint())
    private val placement = PinPlacement()
    private val slop = ViewConfiguration.get(context).scaledTouchSlop.toFloat()
    private var downX = 0f
    private var downY = 0f
    internal var pressedPlace: Place? = null
        private set
    private var load: Job? = null
    private val bitmapPaint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
    private val haloPaint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val textSize = PinMetrics.TEXT_SIZE_DP * dp
    private val dst = RectF()
    private var ink = 0
    private var paper = 0

    private var zoom = 0.0
    private var tilt = 0.0
    private var focusY = Float.NaN
    private var project: ((DoubleArray, DoubleArray) -> Unit)? = null

    /** Night palette: swaps sprites and text colours, no new rendering. */
    var dark = false
        set(value) {
            if (field == value) return
            field = value
            applyTheme()
            invalidate()
        }

    init {
        isClickable = false
        isFocusable = false
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        setWillNotDraw(false)
        applyTheme()
    }

    private fun applyTheme() {
        ink = if (dark) 0xFFF2F3F5.toInt() else 0xFF14161A.toInt()
        paper = if (dark) 0xFF14161A.toInt() else 0xFFFFFFFF.toInt()
        val radius = PinMetrics.SELECTED_HALO_DP * dp
        val solid = (ink and 0x00FFFFFF) or (0x38 shl 24)
        haloPaint.shader = RadialGradient(0f, 0f, radius, intArrayOf(solid, solid, ink and 0x00FFFFFF),
            floatArrayOf(0f, 0.6f, 1f), Shader.TileMode.CLAMP)
    }

    val pinCount: Int get() = set.pins.size
    val visibleCount: Int get() {
        var n = 0
        for (i in 0 until placement.count) if (placement.visible[i]) n++
        return n
    }

    /**
     * The places of the PLACES source, in their order (their index is the symbol-sort-key). Only community
     * pins are drawn. The current pins stay on screen until every new sprite and label is ready.
     */
    fun setPlaces(places: List<Place>, selected: Place? = null, language: String = "en") {
        load?.cancel()
        pressedPlace = null
        if (places.isEmpty() && selected == null) {
            // When leaving the home map, do not let old icons compete with
            // search results for even one frame. Keep the reusable sprites.
            load = null
            set = PinSet(emptyArray(), DoubleArray(0), FloatArray(0), FloatArray(0), TextPaint())
            replace()
            return
        }
        val have = HashSet(atlas.keys)
        val width = PinMetrics.TEXT_MAX_WIDTH_EM * PinMetrics.TEXT_SIZE_DP * dp
        val measure = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
            textSize = this@PlaceMarkers.textSize
            strokeJoin = Paint.Join.ROUND
            strokeWidth = PinMetrics.HALO_WIDTH_DP * 2 * dp
        }
        load = scope.launch {
            val built = withContext(work) { build(places, selected, have, width.roundToInt(), measure, language) }
            for ((key, bitmap) in built.second) atlas[key] = bitmap
            set = built.first
            replace()
        }
    }

    private fun build(
        places: List<Place>, selected: Place?, have: Set<String>, labelWidth: Int, measure: TextPaint, language: String,
    ): Pair<PinSet, Map<String, Bitmap>> {
        val chosen = if (selected == null) -1 else places.indexOfFirst {
            if (selected.id.isBlank()) it.name == selected.name && it.pos == selected.pos else it.id == selected.id
        }
        val entries = ArrayList<Entry>()
        for ((index, place) in places.withIndex()) if (index != chosen) entries.add(Entry(index, entries.size, place, false))
        if (selected != null) entries.add(Entry(chosen, entries.size, places.getOrNull(chosen) ?: selected, true))
        entries.sortWith(compareBy<Entry> { it.index }.thenBy { it.order })
        val sprites = HashMap<String, Bitmap>()
        val pins = ArrayList<Pin>()
        for (entry in entries) {
            if (pins.size >= PinMetrics.MAX_PINS) break
            val place = entry.place
            if (!isCommunityPin(place) || !place.pos.usable()) continue
            val style = communityPinStyle(place) ?: continue
            val key = "pin-${style.fill.toString(16)}-${style.ink.toString(16)}-${style.glyph.hashCode()}"
            val navy = style.fill == 0xFF344D77L
            if (key !in have && key !in sprites) {
                val light = runCatching { communityPinBitmap(place, spritePx) }.getOrNull() ?: continue
                sprites[key] = light
                if (navy) sprites[key + NIGHT] = runCatching { communityPinBitmap(place, spritePx, true) }.getOrNull() ?: light
            }
            val name = pinLabel(app.omniroute.santiago.places.localizedPlaceTitle(place, language), entry.active)
            val layout = if (name.isBlank()) null else
                StaticLayout.Builder.obtain(name, 0, name.length, measure, labelWidth)
                    .setAlignment(Layout.Alignment.ALIGN_CENTER)
                    .setTextDirection(TextDirectionHeuristics.FIRSTSTRONG_LTR)
                    // Inlined as 2, the same balanced layout strategy on API 26–28.
                    .setBreakStrategy(LineBreaker.BREAK_STRATEGY_BALANCED)
                    .setIncludePad(false)
                    .build()
            var widest = 0f
            if (layout != null) for (line in 0 until layout.lineCount) widest = max(widest, layout.getLineWidth(line))
            pins.add(Pin(place, key, if (navy) key + NIGHT else null, entry.active, layout, widest))
        }
        val coords = DoubleArray(pins.size * 2)
        val labelW = FloatArray(pins.size)
        val labelH = FloatArray(pins.size)
        for ((i, pin) in pins.withIndex()) {
            coords[i * 2] = pin.place.pos.lat
            coords[i * 2 + 1] = pin.place.pos.lon
            labelW[i] = pin.labelWidth
            labelH[i] = pin.label?.height?.toFloat() ?: 0f
        }
        return PinSet(pins.toTypedArray(), coords, labelW, labelH, measure) to sprites
    }

    /** Camera moved: one batched projection and a fresh placement. Call from the camera-move listener. */
    fun onCamera(map: MapLibreMap) {
        val camera = map.cameraPosition
        val padding = camera.padding
        val top = padding?.getOrNull(1)?.toFloat() ?: 0f
        val bottom = padding?.getOrNull(3)?.toFloat() ?: 0f
        onCamera(camera.zoom, camera.tilt, top + (height - top - bottom) / 2f) { coords, out ->
            map.projection.toScreenLocations(coords, out)
        }
    }

    /** As [onCamera] with a projector of `[lat, lon, …]` to `[x, y, …]`; [focusY] is the camera centre on screen. */
    fun onCamera(zoom: Double, tilt: Double, focusY: Float, project: (DoubleArray, DoubleArray) -> Unit) {
        this.zoom = zoom
        this.tilt = tilt
        this.focusY = focusY
        this.project = project
        replace()
    }

    private fun replace() {
        val projector = project ?: return
        val current = set
        val n = current.pins.size
        if (n > 0) projector(current.coords, current.pixels)
        val center = if (focusY.isFinite()) focusY else height / 2f
        placement.place(n, current.pixels, current.labelW, current.labelH, zoom, tilt, center, width, height, dp)
        invalidate()
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        if (project != null) replace()
    }

    /** The visible community place under (x, y) in view pixels, grown by [padding] px; null when none. */
    fun hit(x: Float, y: Float, padding: Float = 0f): Place? {
        val i = placement.hit(x, y, padding)
        return if (i < 0) null else set.pins.getOrNull(i)?.place
    }

    fun nearby(x: Float, y: Float, padding: Float): MapTapTarget<Place>? {
        val i = placement.hit(x, y, padding)
        val place = set.pins.getOrNull(i)?.place ?: return null
        return MapTapTarget(place, placement.x[i], placement.y[i], x, y)
    }

    /** Anchor the popup to the centre of the drawn symbol, even on a tap on its label. */
    fun select(x: Float, y: Float, padding: Float, show: (Place, Float, Float) -> Unit): Boolean {
        val i = placement.hit(x, y, padding)
        val pin = set.pins.getOrNull(i) ?: return false
        show(pin.place, placement.x[i], placement.y[i])
        return true
    }

    /** Give immediate feedback without delaying the map's own pan, pinch or long press.
     * Keep the tap target unchanged until the gesture recogniser accepts the release. */
    fun onTouchFeedback(event: MotionEvent) {
        val before = pressedPlace
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                downX = event.x
                downY = event.y
                pressedPlace = hit(downX, downY)
            }
            MotionEvent.ACTION_MOVE -> if (before != null && hypot(event.x - downX, event.y - downY) > slop) {
                pressedPlace = null
            }
            MotionEvent.ACTION_CANCEL, MotionEvent.ACTION_UP, MotionEvent.ACTION_POINTER_DOWN -> pressedPlace = null
        }
        if (before !== pressedPlace) invalidate()
    }

    override fun onDraw(canvas: Canvas) {
        val pins = set.pins
        val n = min(placement.count, pins.size)
        if (n == 0) return
        for (i in 0 until n) {
            if (!placement.visible[i] || (!pins[i].selected && pins[i].place !== pressedPlace)) continue
            canvas.save()
            canvas.translate(placement.x[i], placement.y[i])
            canvas.drawCircle(0f, 0f, PinMetrics.SELECTED_HALO_DP * dp, haloPaint)
            canvas.restore()
        }
        val half = placement.half
        for (i in 0 until n) {
            if (!placement.visible[i]) continue
            val pin = pins[i]
            val night = pin.nightKey
            val sprite = (if (dark && night != null) atlas[night] else null) ?: atlas[pin.key] ?: continue
            val k = placement.scale[i]
            val cx = placement.x[i]
            val cy = placement.y[i]
            dst.set(cx - half * k, cy - half * k, cx + half * k, cy + half * k)
            canvas.drawBitmap(sprite, null, dst, bitmapPaint)
            val label = pin.label
            if (placement.labeled[i] && label != null) {
                canvas.save()
                canvas.translate(cx, cy + PinMetrics.TEXT_OFFSET_EM * PinMetrics.TEXT_SIZE_DP * dp * k)
                canvas.scale(k, k)
                canvas.translate(-label.width / 2f, 0f)
                val paint = set.paint
                paint.style = Paint.Style.STROKE
                paint.color = paper
                label.draw(canvas)
                paint.style = Paint.Style.FILL
                paint.color = ink
                label.draw(canvas)
                canvas.restore()
            }
        }
    }

    /** Low memory: drops sprites the current pins don't use. */
    fun onLowMemory() {
        val used = HashSet<String>()
        for (pin in set.pins) { used.add(pin.key); pin.nightKey?.let(used::add) }
        atlas.keys.retainAll(used)
    }

    /** Detach: stops loading and forgets pins, sprites and the map. */
    fun release() {
        load?.cancel()
        pressedPlace = null
        load = null
        project = null
        set = PinSet(emptyArray(), DoubleArray(0), FloatArray(0), FloatArray(0), TextPaint())
        placement.place(0, set.pixels, set.labelW, set.labelH, zoom, tilt, 0f, width, height, dp)
        atlas.clear()
        invalidate()
    }

    private companion object {
        const val NIGHT = "|night"
    }
}
