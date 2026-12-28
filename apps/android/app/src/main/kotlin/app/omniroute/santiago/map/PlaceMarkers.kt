package app.omniroute.santiago.map

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Paint
import android.graphics.text.LineBreaker
import android.text.Layout
import android.text.StaticLayout
import android.text.TextDirectionHeuristics
import android.text.TextPaint
import android.view.MotionEvent
import android.view.ViewConfiguration
import app.omniroute.santiago.community.communityPinBitmap
import app.omniroute.santiago.community.communityPinStyle
import app.omniroute.santiago.community.isCommunityPin
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import kante.v1.Place
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.tan
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject
import org.maplibre.android.maps.MapLibreMap
import org.maplibre.android.maps.Style
import org.maplibre.android.style.sources.GeoJsonSource

/**
 * The numbers of the `community-pin`, `place-halo` layers in [MapStyles], so Kotlin hit-testing agrees with the GL
 * symbol layer's sizes, padding and collisions.
 */
internal object PinMetrics {
    /** The sprite is 96 px at density 480, so MapLibre lays it out as 32 dp before icon-size. */
    const val SPRITE_DP = 32f
    const val SPRITE_PX = 96
    const val SPRITE_DENSITY = 480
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

    /**
     * MapLibre's perspective ratio for a viewport-aligned symbol on a pitched map (fov 0.6435 → camera at 1.5 ×
     * height).
     */
    fun perspective(y: Float, focusY: Float, height: Int, tiltDeg: Double): Float {
        if (tiltDeg <= 0.01 || height <= 0) return 1f
        val distance = 1.0 + (y - focusY) * tan(Math.toRadians(tiltDeg)) / (1.5 * height)
        if (distance <= 0.0) return 0f
        return (0.5 + 0.5 * distance).coerceAtMost(4.0).toFloat()
    }

    private fun curve(zoom: Double, z0: Double, v0: Double, z1: Double, v1: Double): Float =
        when {
            zoom <= z0 -> v0
            zoom >= z1 -> v1
            else -> v0 + (v1 - v0) * (zoom - z0) / (z1 - z0)
        }.toFloat()
}

/** The label of a pin, cut the way [placeShapes] cuts it. */
internal fun pinLabel(name: String, active: Boolean): String {
    val limit = if (active) 64 else 38
    return if (name.length <= limit) name
    else name.take(limit).trimEnd { it.isWhitespace() || it.isHighSurrogate() } + "…"
}

/**
 * Greedy symbol placement in sort-key order, as MapLibre places one symbol layer: an icon must fit (icon-optional
 * false), its label is dropped when it doesn't (text-optional true), and the icon and label of one pin never collide
 * with each other. Pure arithmetic, no allocation once sized.
 */
internal class PinPlacement {
    var count = 0
        private set

    var x = FloatArray(0)
        private set

    var y = FloatArray(0)
        private set

    var scale = FloatArray(0)
        private set

    var half = 0f
        private set

    /** Placed, maybe just past the edge (it still pushes neighbours away). */
    var placed = BooleanArray(0)
        private set

    /** Placed and on screen: drawn and hittable. */
    var visible = BooleanArray(0)
        private set

    var labeled = BooleanArray(0)
        private set

    private var boxes = FloatArray(0)
    private var boxCount = 0
    private var textOffset = 0f
    private var labelW = FloatArray(0)
    private var labelH = FloatArray(0)
    /** Pin 0 is selected and drawn above the rest, so it also wins a tie under the finger. */
    private var firstOnTop = false

    fun ensure(n: Int) {
        if (x.size >= n) return
        x = FloatArray(n)
        y = FloatArray(n)
        scale = FloatArray(n)
        placed = BooleanArray(n)
        visible = BooleanArray(n)
        labeled = BooleanArray(n)
        boxes = FloatArray(n * 8)
    }

    /**
     * @param px screen positions `[x0, y0, x1, y1, …]` in sort order, as `toScreenLocations` writes them
     * @param labelW label width at scale 1 in px, 0 for no label; [labelH] likewise
     * @param selectedFirst pin 0 is the selected one: its own layer is placed before the others, so it is always shown
     *   and keeps its neighbours away, and it is drawn on top of them
     */
    fun place(
        n: Int,
        px: DoubleArray,
        labelW: FloatArray,
        labelH: FloatArray,
        zoom: Double,
        tilt: Double,
        focusY: Float,
        width: Int,
        height: Int,
        density: Float,
        selectedFirst: Boolean = false,
    ) {
        ensure(n)
        count = n
        firstOnTop = selectedFirst && n > 0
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
            placed[i] = false
            visible[i] = false
            labeled[i] = false
            val sx = px[i * 2].toFloat()
            val sy = px[i * 2 + 1].toFloat()
            x[i] = sx
            y[i] = sy
            if (
                !sx.isFinite() ||
                    !sy.isFinite() ||
                    sx < -margin ||
                    sy < -margin ||
                    sx > width + margin ||
                    sy > height + margin
            )
                continue
            val k = PinMetrics.perspective(sy, focusY, height, tilt)
            if (k <= 0f) continue
            scale[i] = k
            val r = (half + pad) * k
            val il = sx - r
            val it = sy - r
            val ir = sx + r
            val ib = sy + r
            if (collides(il, it, ir, ib)) continue
            var text = false
            var tl = 0f
            var tt = 0f
            var tr = 0f
            var tb = 0f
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
            visible[i] =
                sx + ri > 0 && sy + ri > 0 && sx - ri < width && sy - ri < height ||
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
        boxes[j] = l
        boxes[j + 1] = t
        boxes[j + 2] = r
        boxes[j + 3] = b
        boxCount++
    }

    /**
     * The visible pin under (qx, qy): inside its round icon or its shown label, grown by [padding] px. The nearest
     * centre wins; on a tie the one drawn on top (the selected pin, else the last). −1 for none.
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
                inside =
                    qx >= x[i] - w - padding &&
                        qx <= x[i] + w + padding &&
                        qy >= top - padding &&
                        qy <= top + labelH[i] * k + padding
            }
            if (inside && (d < bestDistance || d == bestDistance && !(firstOnTop && best == 0))) {
                best = i
                bestDistance = d
            }
        }
        return best
    }
}

/**
 * MapLibre-backed controller for community event and place pins.
 *
 * All rendering happens in MapLibre's own frame via the [COMMUNITY_PINS] and [PIN_FEEDBACK] GeoJSON sources and their
 * style layers (`community-direct-pin`, `community-direct-pin-selected`, `community-direct-halo`, `pin-press-halo`),
 * with sprites registered as style images. Zero work happens during camera moves; candidate projection runs once at
 * touch/tap time so taps resolve in Kotlin without a `queryRenderedFeatures` GL round trip.
 */
internal class PlaceMarkers(
    context: Context,
    private val scope: CoroutineScope,
    private val work: CoroutineDispatcher = Dispatchers.Default,
) {
    private class Entry(val index: Int, val order: Int, val place: Place, val active: Boolean)

    private class Pin(
        val place: Place,
        val index: Int,
        val key: String,
        /** The night sprite's key, or null when the pin looks the same at night. */
        val nightKey: String?,
        val selected: Boolean,
        val label: String,
    )

    private class PinSet(
        val pins: Array<Pin>,
        val coords: DoubleArray,
        val labelW: FloatArray,
        val labelH: FloatArray,
        val geoJson: String,
    ) {
        val pixels = DoubleArray(coords.size)
    }

    private data class CameraStamp(
        val zoom: Double,
        val tilt: Double,
        val bearing: Double,
        val lat: Double,
        val lon: Double,
        val width: Int,
        val height: Int,
        val setId: Long,
    )

    private val dp = context.resources.displayMetrics.density
    /** One 96 px @ 480 dpi sprite per glyph and palette, kept across sets, viewports and themes. */
    private val atlas = HashMap<String, Bitmap>()
    private val installedInStyle = HashSet<String>()
    private var style: Style? = null
    private var set = emptySet()
    private var setGeneration = 0L
    private val placement = PinPlacement()
    private val slop = ViewConfiguration.get(context).scaledTouchSlop.toFloat()
    private var downX = 0f
    private var downY = 0f
    internal var pressedPlace: Place? = null
        private set

    private var load: Job? = null
    private val textSize = PinMetrics.TEXT_SIZE_DP * dp

    private var viewportW = 0
    private var viewportH = 0
    private var zoom = 0.0
    private var tilt = 0.0
    private var focusY = Float.NaN
    private var manualProject: ((DoubleArray, DoubleArray) -> Unit)? = null
    private var lastStamp: CameraStamp? = null
    private var lastUploadedGeoJson = EMPTY_FEATURES
    private var lastUploadedPressJson = EMPTY_FEATURES

    /** Night palette: swaps navy sprites in the active style without re-rendering bitmaps. */
    var dark = false
        set(value) {
            if (field == value) return
            field = value
            syncStyleImages(forceSwapNight = true)
        }

    val pinCount: Int
        get() = set.pins.size

    val visibleCount: Int
        get() {
            var n = 0
            for (i in 0 until placement.count) if (placement.visible[i]) n++
            return n
        }

    internal val currentGeoJson: String
        get() = set.geoJson

    internal val currentPressGeoJson: String
        get() = pressHaloGeoJson(pressedPlace)

    fun setViewportSize(width: Int, height: Int) {
        if (viewportW == width && viewportH == height) return
        viewportW = width
        viewportH = height
        lastStamp = null
        if (manualProject != null) replaceManual()
    }

    /** Re-install sprites and current GeoJSON after a MapLibre style load or theme switch. */
    fun attachStyle(loaded: Style?, night: Boolean) {
        style = null
        dark = night
        style = loaded
        installedInStyle.clear()
        lastUploadedGeoJson = ""
        lastUploadedPressJson = ""
        if (loaded == null) return
        syncStyleImages(forceSwapNight = false)
        pushSource(COMMUNITY_PINS, set.geoJson)?.let { lastUploadedGeoJson = it }
        pushSource(PIN_FEEDBACK, pressHaloGeoJson(pressedPlace))?.let { lastUploadedPressJson = it }
    }

    /**
     * The community pins in their sort-key order. Sprites, label widths and GeoJSON are prepared off the main thread;
     * the previous pins stay on screen until the new set is ready.
     */
    fun setPlaces(places: List<Place>, selected: Place? = null, language: String = "en") {
        load?.cancel()
        setPressedPlace(null)
        if (places.isEmpty() && selected == null) {
            // When leaving the home map, do not let old icons compete with
            // search results for even one frame. Keep the reusable sprites.
            load = null
            set = emptySet()
            setGeneration++
            lastStamp = null
            if (manualProject != null) replaceManual()
            else placement.place(0, set.pixels, set.labelW, set.labelH, zoom, tilt, 0f, viewportW, viewportH, dp)
            pushSourceIfChanged(COMMUNITY_PINS, EMPTY_FEATURES)
            return
        }
        val have = HashSet(atlas.keys)
        val width = PinMetrics.TEXT_MAX_WIDTH_EM * PinMetrics.TEXT_SIZE_DP * dp
        val measure =
            TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
                textSize = this@PlaceMarkers.textSize
                strokeJoin = Paint.Join.ROUND
                strokeWidth = PinMetrics.HALO_WIDTH_DP * 2 * dp
            }
        load = scope.launch {
            val built = withContext(work) { build(places, selected, have, width.roundToInt(), measure, language) }
            for ((key, bitmap) in built.second) atlas[key] = bitmap
            set = built.first
            setGeneration++
            lastStamp = null
            syncStyleImages(forceSwapNight = false)
            pushSourceIfChanged(COMMUNITY_PINS, set.geoJson)
            if (manualProject != null) replaceManual()
        }
    }

    private fun build(
        places: List<Place>,
        selected: Place?,
        have: Set<String>,
        labelWidth: Int,
        measure: TextPaint,
        language: String,
    ): Pair<PinSet, Map<String, Bitmap>> {
        val chosen =
            if (selected == null) -1
            else
                places.indexOfFirst {
                    if (selected.id.isBlank()) it.name == selected.name && it.pos == selected.pos
                    else it.id == selected.id
                }
        val entries = ArrayList<Entry>()
        for ((index, place) in places.withIndex()) if (index != chosen)
            entries.add(Entry(index, entries.size, place, false))
        if (selected != null) entries.add(Entry(chosen, entries.size, places.getOrNull(chosen) ?: selected, true))
        // The selected pin has its own layer, placed before the others: hit-test it first too.
        entries.sortWith(compareBy<Entry> { !it.active }.thenBy { it.index }.thenBy { it.order })
        val sprites = HashMap<String, Bitmap>()
        val pins = ArrayList<Pin>()
        for (entry in entries) {
            if (pins.size >= PinMetrics.MAX_PINS) break
            val place = entry.place
            if (!isCommunityPin(place) || !place.pos.usable()) continue
            val style = communityPinStyle(place) ?: continue
            val key = "cpin-${style.fill.toString(16)}-${style.ink.toString(16)}-${style.glyph.hashCode()}"
            val navy = style.fill == 0xFF344D77L
            if (key !in have && key !in sprites) {
                val light = runCatching { communityPinBitmap(place, PinMetrics.SPRITE_PX) }.getOrNull() ?: continue
                light.density = PinMetrics.SPRITE_DENSITY
                sprites[key] = light
                if (navy) {
                    val darkBmp =
                        runCatching { communityPinBitmap(place, PinMetrics.SPRITE_PX, true) }.getOrNull() ?: light
                    darkBmp.density = PinMetrics.SPRITE_DENSITY
                    sprites[key + NIGHT] = darkBmp
                }
            }
            val name = pinLabel(app.omniroute.santiago.places.localizedPlaceTitle(place, language), entry.active)
            pins.add(Pin(place, entry.index, key, if (navy) key + NIGHT else null, entry.active, name))
        }
        val coords = DoubleArray(pins.size * 2)
        val labelW = FloatArray(pins.size)
        val labelH = FloatArray(pins.size)
        val out = StringBuilder(max(64, pins.size * 140))
        out.append("""{"type":"FeatureCollection","features":[""")
        for ((i, pin) in pins.withIndex()) {
            val lat = pin.place.pos.lat
            val lon = pin.place.pos.lon
            coords[i * 2] = lat
            coords[i * 2 + 1] = lon
            if (pin.label.isNotBlank()) {
                val layout =
                    StaticLayout.Builder.obtain(pin.label, 0, pin.label.length, measure, labelWidth)
                        .setAlignment(Layout.Alignment.ALIGN_CENTER)
                        .setTextDirection(TextDirectionHeuristics.FIRSTSTRONG_LTR)
                        .setBreakStrategy(LineBreaker.BREAK_STRATEGY_BALANCED)
                        .setIncludePad(false)
                        .build()
                var widest = 0f
                for (line in 0 until layout.lineCount) widest = max(widest, layout.getLineWidth(line))
                labelW[i] = widest
                labelH[i] = layout.height.toFloat()
            }
            if (i > 0) out.append(',')
            out.append("""{"type":"Feature","properties":{"index":""")
                .append(pin.index)
                .append(""","id":""")
                .append(JSONObject.quote(pin.place.id))
                .append(""","name":""")
                .append(JSONObject.quote(pin.place.name))
                .append(""","icon":""")
                .append(JSONObject.quote(pin.key))
                .append(""","label":""")
                .append(JSONObject.quote(pin.label))
                .append(""","selected":""")
                .append(pin.selected)
                .append("""},"geometry":{"type":"Point","coordinates":[""")
                .append(lon)
                .append(',')
                .append(lat)
                .append("]}}")
        }
        out.append("]}")
        return PinSet(pins.toTypedArray(), coords, labelW, labelH, out.toString()) to sprites
    }

    /** Testable projector overload for Robolectric/JVM tests without MapLibre JNI. */
    fun onCamera(zoom: Double, tilt: Double, focusY: Float, project: (DoubleArray, DoubleArray) -> Unit) {
        this.zoom = zoom
        this.tilt = tilt
        this.focusY = focusY
        this.manualProject = project
        replaceManual()
    }

    private fun replaceManual() {
        val projector = manualProject ?: return
        val current = set
        val n = current.pins.size
        if (n > 0) projector(current.coords, current.pixels)
        val center = if (focusY.isFinite()) focusY else viewportH / 2f
        placement.place(
            n,
            current.pixels,
            current.labelW,
            current.labelH,
            zoom,
            tilt,
            center,
            viewportW,
            viewportH,
            dp,
            current.pins.firstOrNull()?.selected == true,
        )
    }

    /** Project community pins at most once per tap/touch, reusing if the camera has not moved. */
    private fun ensurePlacement(map: MapLibreMap?) {
        if (map == null) return
        val current = set
        val n = current.pins.size
        if (n == 0) {
            placement.place(0, current.pixels, current.labelW, current.labelH, 0.0, 0.0, 0f, viewportW, viewportH, dp)
            return
        }
        val camera = map.cameraPosition
        val target = camera.target
        val stamp =
            CameraStamp(
                zoom = camera.zoom,
                tilt = camera.tilt,
                bearing = camera.bearing,
                lat = target?.latitude ?: 0.0,
                lon = target?.longitude ?: 0.0,
                width = viewportW,
                height = viewportH,
                setId = setGeneration,
            )
        if (stamp == lastStamp) return
        lastStamp = stamp
        map.projection.toScreenLocations(current.coords, current.pixels)
        val padding = camera.padding
        val top = padding?.getOrNull(1)?.toFloat() ?: 0f
        val bottom = padding?.getOrNull(3)?.toFloat() ?: 0f
        val center = top + (viewportH - top - bottom) / 2f
        placement.place(
            n,
            current.pixels,
            current.labelW,
            current.labelH,
            camera.zoom,
            camera.tilt,
            center,
            viewportW,
            viewportH,
            dp,
            current.pins[0].selected,
        )
    }

    /** The visible community place under (x, y) in view pixels, grown by [padding] px; null when none. */
    fun hit(x: Float, y: Float, padding: Float = 0f, map: MapLibreMap? = null): Place? {
        if (map != null) ensurePlacement(map)
        val i = placement.hit(x, y, padding)
        return if (i < 0) null else set.pins.getOrNull(i)?.place
    }

    fun nearby(x: Float, y: Float, padding: Float, map: MapLibreMap? = null): MapTapTarget<Place>? {
        if (map != null) ensurePlacement(map)
        val i = placement.hit(x, y, padding)
        val place = set.pins.getOrNull(i)?.place ?: return null
        return MapTapTarget(place, placement.x[i], placement.y[i], x, y)
    }

    /** Anchor the popup to the centre of the drawn symbol, even on a tap on its label. */
    fun select(
        x: Float,
        y: Float,
        padding: Float,
        show: (Place, Float, Float) -> Unit,
        map: MapLibreMap? = null,
    ): Boolean {
        if (map != null) ensurePlacement(map)
        val i = placement.hit(x, y, padding)
        val pin = set.pins.getOrNull(i) ?: return false
        show(pin.place, placement.x[i], placement.y[i])
        return true
    }

    /** Give immediate feedback via the MapLibre press-halo layer without delaying pan, pinch or long press. */
    fun onTouchFeedback(event: MotionEvent, map: MapLibreMap? = null) {
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                downX = event.x
                downY = event.y
                setPressedPlace(hit(downX, downY, 0f, map))
            }
            MotionEvent.ACTION_MOVE ->
                if (pressedPlace != null && hypot(event.x - downX, event.y - downY) > slop) {
                    setPressedPlace(null)
                }
            MotionEvent.ACTION_CANCEL,
            MotionEvent.ACTION_UP,
            MotionEvent.ACTION_POINTER_DOWN -> setPressedPlace(null)
        }
    }

    private fun setPressedPlace(next: Place?) {
        if (pressedPlace === next) return
        pressedPlace = next
        val json = pressHaloGeoJson(next)
        if (json != lastUploadedPressJson) {
            pushSource(PIN_FEEDBACK, json)?.let { lastUploadedPressJson = it }
        }
    }

    private fun syncStyleImages(forceSwapNight: Boolean) {
        val loaded = style ?: return
        val pins = set.pins
        if (pins.isEmpty()) return
        val batch = HashMap<String, Bitmap>()
        for (pin in pins) {
            val wantsNight = dark && pin.nightKey != null
            val needsUpdate = pin.key !in installedInStyle || (forceSwapNight && pin.nightKey != null)
            if (!needsUpdate || pin.key in batch) continue
            val bmp = (if (wantsNight) atlas[pin.nightKey] else null) ?: atlas[pin.key] ?: continue
            batch[pin.key] = bmp
        }
        if (batch.isNotEmpty()) {
            loaded.addImages(batch)
            installedInStyle.addAll(batch.keys)
        }
    }

    private fun pushSourceIfChanged(sourceId: String, json: String) {
        if (sourceId == COMMUNITY_PINS && json == lastUploadedGeoJson) return
        pushSource(sourceId, json)?.let {
            if (sourceId == COMMUNITY_PINS) lastUploadedGeoJson = it
        }
    }

    private fun pushSource(sourceId: String, json: String): String? {
        val source = style?.getSourceAs<GeoJsonSource>(sourceId) ?: return null
        source.setGeoJson(json)
        return json
    }

    /** Low memory: drops sprites the current pins don't use. */
    fun onLowMemory() {
        val used = HashSet<String>()
        for (pin in set.pins) {
            used.add(pin.key)
            pin.nightKey?.let(used::add)
        }
        atlas.keys.retainAll(used)
    }

    /** Detach: stops loading and forgets pins, sprites and the style. */
    fun release() {
        load?.cancel()
        setPressedPlace(null)
        load = null
        manualProject = null
        style = null
        installedInStyle.clear()
        lastStamp = null
        set = emptySet()
        setGeneration++
        placement.place(0, set.pixels, set.labelW, set.labelH, zoom, tilt, 0f, viewportW, viewportH, dp)
        atlas.clear()
        lastUploadedGeoJson = EMPTY_FEATURES
        lastUploadedPressJson = EMPTY_FEATURES
    }

    private fun emptySet() = PinSet(emptyArray(), DoubleArray(0), FloatArray(0), FloatArray(0), EMPTY_FEATURES)

    internal companion object {
        private const val NIGHT = "|night"

        internal fun pressHaloGeoJson(place: Place?): String {
            if (place == null || !place.pos.usable()) return EMPTY_FEATURES
            return """{"type":"FeatureCollection","features":[{"type":"Feature","properties":{},"geometry":{"type":"Point","coordinates":[${place.pos.lon},${place.pos.lat}]}}]}"""
        }
    }
}
