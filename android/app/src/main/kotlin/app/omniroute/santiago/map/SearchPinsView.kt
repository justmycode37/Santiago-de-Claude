package app.omniroute.santiago.map

import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RadialGradient
import android.graphics.RectF
import android.graphics.Shader
import android.graphics.Typeface
import android.os.Build
import android.os.SystemClock
import android.provider.Settings
import android.text.Layout
import android.text.StaticLayout
import android.text.TextDirectionHeuristics
import android.text.TextPaint
import android.text.TextUtils
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import androidx.compose.ui.graphics.asAndroidPath
import androidx.compose.ui.graphics.vector.PathParser
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.search.SearchBadgeSpec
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
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * Standalone native canvas layer for category and "See on map" search result pins, mirroring web
 * `.place-pin` (`src/app/search-pins.ts`, `index.html`):
 * - 28dp category disc with matching 15dp stroked SVG glyph (`SearchVisuals.placeBadge`), 2dp border
 *   ring (`#fff` light/satellite, `#1c1c1e` dark), drop shadow, and soft radial selection halo.
 * - 11.5dp localised single-line semi-bold title (`120dp` max width with ellipsis) with crisp contrast
 *   halo across light, dark and satellite map modes.
 * - Two-pass priority de-cluttering (`selected` first, then earlier items) that suppresses overlapping
 *   icons/labels while keeping nearby pins visible and tappable via pure Kotlin [hit] (zero GL queries).
 * - Off-main bounded LRU sprite cache, one batched `toScreenLocations` projection per camera move,
 *   zero per-frame allocations, immediate stale-hit clearing on new queries, and reduced-motion support.
 */
internal class SearchPinsView(
    context: Context,
    private val scope: CoroutineScope,
    private val work: CoroutineDispatcher = Dispatchers.Default,
    private val clockMs: () -> Long = SystemClock::uptimeMillis,
) : View(context) {

    private class Pin(
        val place: Place,
        val lightKey: String,
        val darkKey: String,
        val title: String,
        val label: StaticLayout?,
        val labelWidth: Float,
        val labelTier: Byte,
    )

    private class PinSet(
        val pins: Array<Pin>,
        val coords: DoubleArray,
        val labelW: FloatArray,
        val labelH: FloatArray,
        val paint: TextPaint,
        var selectedIndex: Int,
        /** Identical-icon group id per pin (same sprite key), used to mute repeated generic captions. */
        val groups: IntArray = IntArray(0),
        val labelTier: ByteArray = ByteArray(0),
    ) {
        val pixels = DoubleArray(coords.size)
    }

    private val dp = resources.displayMetrics.density.coerceAtLeast(0.5f)
    private val spritePx = ceil(SearchPinsMetrics.SPRITE_BOX_DP * SearchPinsMetrics.SELECTED_SCALE * dp)
        .toInt().coerceIn(32, 256)
    private val titleSizePx = SearchPinsMetrics.TITLE_SIZE_DP * dp
    private val titleMaxWidthPx = (SearchPinsMetrics.TITLE_MAX_WIDTH_DP * dp).roundToInt().coerceAtLeast(16)
    private val titleTypeface: Typeface = if (Build.VERSION.SDK_INT >= 28) {
        Typeface.create(Typeface.DEFAULT, 600, false)
    } else {
        Typeface.create("sans-serif-medium", Typeface.NORMAL)
    }
    private val touchSlop = ViewConfiguration.get(context).scaledTouchSlop.toFloat()

    private val atlas = BoundedSpriteCache<Bitmap>(SearchPinsMetrics.MAX_SPRITES)
    private var currentSet = emptyPinSet()
    private val placement = SearchPinsPlacement()
    private val spring = SearchPinSpring()

    private val bitmapPaint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
    private val haloPaint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val dst = RectF()
    private var haloRadiusPx = SearchPinsMetrics.SELECTED_HALO_DP * dp
    private var themeColors = searchPinsThemeColors(dark = false, satellite = false)

    private var load: Job? = null
    private var generation: Long = 0L
    private var queryPlaces: List<Place> = emptyList()
    private var queryLanguage: String = "en"
    private var querySelected: Place? = null
    private var queryUnlisted: Place? = null
    private var queryReady: Boolean = true

    private var zoom = 0.0
    private var tilt = 0.0
    private var focusY = Float.NaN
    private var boundMap: MapLibreMap? = null
    private var hasHostInsets = false
    private var showCredits = true
    private var twoLineCredits = false
    private var creditWidthPx = 0
    private var creditHeightPx = 0
    private var insetL = 0f
    private var insetT = 0f
    private var insetR = 0f
    private var insetB = 0f
    private val mapProjector: (DoubleArray, DoubleArray) -> Unit = { coords, out ->
        boundMap?.projection?.toScreenLocations(coords, out)
    }
    private var project: ((DoubleArray, DoubleArray) -> Unit)? = null

    private var pressDownX = 0f
    private var pressDownY = 0f
    private var systemReducedMotion = false

    var dark: Boolean = false
        set(value) {
            if (field == value) return
            field = value
            applyTheme()
            invalidate()
        }

    var satellite: Boolean = false
        set(value) {
            if (field == value) return
            field = value
            applyTheme()
            invalidate()
        }

    /** Explicit reduced-motion flag (e.g. Compose `LocalReducedMotion`); combined with system settings. */
    var reducedMotion: Boolean = false
        set(value) {
            if (field == value) return
            field = value
            if (value) invalidate()
        }

    val pinCount: Int
        get() = currentSet.pins.size

    val visibleCount: Int
        get() = placement.drawCount

    val spriteCount: Int
        get() = atlas.size

    init {
        isClickable = false
        isFocusable = false
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        setWillNotDraw(false)
        refreshSystemReducedMotion()
        applyTheme()
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        refreshSystemReducedMotion()
    }

    private fun refreshSystemReducedMotion() {
        systemReducedMotion = !ValueAnimator.areAnimatorsEnabled() || runCatching {
            Settings.Global.getFloat(
                context.contentResolver,
                Settings.Global.ANIMATOR_DURATION_SCALE,
                1f,
            ) <= 0f
        }.getOrDefault(false)
    }

    private fun isMotionReduced(): Boolean =
        reducedMotion || systemReducedMotion || !ValueAnimator.areAnimatorsEnabled()

    private fun applyTheme() {
        themeColors = searchPinsThemeColors(dark, satellite)
        val radius = (SearchPinsMetrics.SELECTED_HALO_DP * dp).coerceAtLeast(1f)
        haloRadiusPx = radius
        haloPaint.shader = RadialGradient(
            0f,
            0f,
            radius,
            intArrayOf(
                themeColors.selectedHaloSolidArgb,
                themeColors.selectedHaloSolidArgb,
                themeColors.selectedHaloEdgeArgb,
            ),
            floatArrayOf(0f, 0.58f, 1f),
            Shader.TileMode.CLAMP,
        )
    }

    /**
     * Updates the search pins, active selection, display language and map appearance.
     *
     * - Changing to a new query immediately clears the previous pins and hit targets so stale results
     *   can never be tapped while the new sprites/layouts build off the main thread.
     * - Changing only [selected], [dark] or [satellite] on an already-built query updates synchronously
     *   in 0 ms without reallocating sprites or `StaticLayout`s.
     */
    fun setPlaces(
        places: List<Place>,
        selected: Place? = null,
        language: String = "en",
        dark: Boolean = this.dark,
        satellite: Boolean = this.satellite,
    ) {
        refreshSystemReducedMotion()
        var themeChanged = false
        if (this.dark != dark) {
            this.dark = dark
            themeChanged = true
        }
        if (this.satellite != satellite) {
            this.satellite = satellite
            themeChanged = true
        }

        val usableSelected = selected?.takeIf { it.hasPos() && it.pos.usable() }
        val chosenInPlaces = if (usableSelected == null) -1 else places.indexOfFirst {
            it.hasPos() && it.pos.usable() && sameSearchPinPlace(it, usableSelected)
        }
        val nextUnlisted = if (usableSelected != null && chosenInPlaces < 0) usableSelected else null
        val sameBaseQuery = queryLanguage == language &&
            sameSearchPinList(queryPlaces, places) &&
            sameNullableSearchPinPlace(queryUnlisted, nextUnlisted)

        if (sameBaseQuery && queryReady) {
            val nextSelectedIdx = if (usableSelected == null) -1 else currentSet.pins.indexOfFirst {
                sameSearchPinPlace(it.place, usableSelected)
            }
            val missingCappedSelection = usableSelected != null && nextSelectedIdx < 0
            if (!missingCappedSelection) {
                querySelected = selected
                if (nextSelectedIdx != currentSet.selectedIndex) {
                    currentSet.selectedIndex = nextSelectedIdx
                    clearPressState()
                    spring.onSelectionChanged(nextSelectedIdx, clockMs(), isMotionReduced())
                    replace()
                } else if (themeChanged) {
                    invalidate()
                }
                return
            }
        } else if (sameBaseQuery && !queryReady) {
            val prevSelIdx = if (querySelected == null) -1 else places.indexOfFirst {
                it.hasPos() && it.pos.usable() && sameSearchPinPlace(it, querySelected!!)
            }
            val exceedsCapChange = places.size > SearchPinsMetrics.MAX_PINS &&
                (chosenInPlaces >= SearchPinsMetrics.MAX_PINS || prevSelIdx >= SearchPinsMetrics.MAX_PINS) &&
                chosenInPlaces != prevSelIdx
            if (!exceedsCapChange) {
                querySelected = selected
                if (themeChanged) invalidate()
                return
            }
        }

        // New query (or cleared query): drop previous hit targets immediately to prevent stale hits.
        generation++
        load?.cancel()
        load = null
        queryPlaces = if (places.isEmpty()) emptyList() else ArrayList(places)
        queryLanguage = language
        querySelected = selected
        queryUnlisted = nextUnlisted
        spring.reset()
        clearPressState()
        currentSet = emptyPinSet()
        placement.clear()

        if (queryPlaces.isEmpty() && nextUnlisted == null) {
            queryReady = true
            invalidate()
            return
        }

        queryReady = false
        invalidate()
        val gen = generation
        val snapshot = queryPlaces
        val initialSelection = usableSelected
        val haveKeys = atlas.keysSnapshot()
        load = scope.launch {
            val built = withContext(work) {
                buildPinSet(snapshot, initialSelection, language, haveKeys)
            }
            if (gen != generation) return@launch
            for ((key, bitmap) in built.second) {
                val forDark = key.endsWith(":1")
                if (forDark != this@SearchPinsView.dark) atlas.put(key, bitmap)
            }
            for ((key, bitmap) in built.second) {
                val forDark = key.endsWith(":1")
                if (forDark == this@SearchPinsView.dark) atlas.put(key, bitmap)
            }
            val latestSelected = querySelected?.takeIf { it.hasPos() && it.pos.usable() }
            val selIdx = if (latestSelected == null) -1 else built.first.pins.indexOfFirst {
                sameSearchPinPlace(it.place, latestSelected)
            }
            built.first.selectedIndex = selIdx
            currentSet = built.first
            queryReady = true
            load = null
            if (selIdx >= 0) {
                spring.onSelectionChanged(selIdx, clockMs(), isMotionReduced())
            }
            replace()
        }
    }

    private fun buildPinSet(
        places: List<Place>,
        selected: Place?,
        language: String,
        haveSprites: Set<String>,
    ): Pair<PinSet, Map<String, Bitmap>> {
        val entries = resolveSearchPinEntries(places, selected, SearchPinsMetrics.MAX_PINS)
        val paint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
            textSize = titleSizePx
            typeface = titleTypeface
            strokeJoin = Paint.Join.ROUND
            strokeCap = Paint.Cap.ROUND
            strokeWidth = SearchPinsMetrics.TITLE_HALO_WIDTH_DP * 2f * dp
        }
        if (entries.isEmpty()) {
            return PinSet(emptyArray(), DoubleArray(0), FloatArray(0), FloatArray(0), paint, -1) to emptyMap()
        }

        val createdSprites = HashMap<String, Bitmap>()
        val iconGroups = HashMap<String, Int>()
        val pins = ArrayList<Pin>(entries.size)
        var selectedIdx = -1

        for (entry in entries) {
            val place = entry.place
            val lightSpec = searchPinBadge(place, dark = false)
            val darkSpec = searchPinBadge(place, dark = true)
            val lightKey = searchPinSpriteKey(lightSpec, dark = false)
            val darkKey = searchPinSpriteKey(darkSpec, dark = true)

            if (lightKey !in haveSprites && lightKey !in createdSprites) {
                renderDiscSprite(lightSpec, dark = false, spritePx)?.let { createdSprites[lightKey] = it }
            }
            if (darkKey !in haveSprites && darkKey !in createdSprites) {
                renderDiscSprite(darkSpec, dark = true, spritePx)?.let { createdSprites[darkKey] = it }
            }

            val title = searchPinCaption(place, language)
            val layout = if (title.isBlank()) null else {
                StaticLayout.Builder.obtain(title, 0, title.length, paint, titleMaxWidthPx)
                    .setAlignment(Layout.Alignment.ALIGN_CENTER)
                    .setTextDirection(TextDirectionHeuristics.FIRSTSTRONG_LTR)
                    .setMaxLines(1)
                    .setEllipsize(TextUtils.TruncateAt.END)
                    .setEllipsizedWidth(titleMaxWidthPx)
                    .setIncludePad(false)
                    .build()
            }
            val lineW = if (layout != null && layout.lineCount > 0) {
                min(titleMaxWidthPx.toFloat(), ceil(layout.getLineWidth(0)))
            } else {
                0f
            }
            if (entry.selected) selectedIdx = pins.size
            pins.add(Pin(place, lightKey, darkKey, title, layout, lineW, searchPinLabelTier(place)))
        }

        val coords = DoubleArray(pins.size * 2)
        val labelW = FloatArray(pins.size)
        val labelH = FloatArray(pins.size)
        val groups = IntArray(pins.size)
        val labelTier = ByteArray(pins.size)
        for (i in pins.indices) {
            val pin = pins[i]
            coords[i * 2] = pin.place.pos.lat
            coords[i * 2 + 1] = pin.place.pos.lon
            labelW[i] = pin.labelWidth
            labelH[i] = pin.label?.height?.toFloat() ?: 0f
            groups[i] = iconGroups.getOrPut(pin.lightKey) { iconGroups.size }
            labelTier[i] = pin.labelTier
        }
        return PinSet(pins.toTypedArray(), coords, labelW, labelH, paint, selectedIdx, groups, labelTier) to createdSprites
    }

    /**
     * Supplies live UI safe insets in pixels (e.g. `SantiagoMap` `topInset`/`bottomInset` plus
     * attribution visibility/hiking state) so pin labels avoid sheets, top bars and the lower-start
     * credits chip even when `MapLibreMap.cameraPosition.padding` is unset or stale.
     */
    fun setSafeInsets(
        left: Float = 0f,
        top: Float = 0f,
        right: Float = 0f,
        bottom: Float = 0f,
        showCredits: Boolean = true,
        twoLineCredits: Boolean = false,
        creditWidthPx: Int = 0,
        creditHeightPx: Int = 0,
    ) {
        val l = if (left.isFinite() && left > 0f) left else 0f
        val t = if (top.isFinite() && top > 0f) top else 0f
        val r = if (right.isFinite() && right > 0f) right else 0f
        val b = if (bottom.isFinite() && bottom > 0f) bottom else 0f
        if (hasHostInsets && insetL == l && insetT == t && insetR == r && insetB == b &&
            this.showCredits == showCredits && this.twoLineCredits == twoLineCredits &&
            this.creditWidthPx == creditWidthPx && this.creditHeightPx == creditHeightPx
        ) {
            return
        }
        hasHostInsets = true
        insetL = l
        insetT = t
        insetR = r
        insetB = b
        this.showCredits = showCredits
        this.twoLineCredits = twoLineCredits
        this.creditWidthPx = creditWidthPx
        this.creditHeightPx = creditHeightPx
        if (project != null) replace()
    }

    /** Camera moved: one batched `toScreenLocations` call and allocation-free placement. */
    fun onCamera(map: MapLibreMap) {
        boundMap = map
        val camera = map.cameraPosition
        val top: Float
        val bottom: Float
        if (hasHostInsets) {
            top = insetT
            bottom = insetB
        } else {
            val padding = camera.padding
            if (padding != null && padding.size >= 4) {
                insetL = padding[0].toFloat()
                top = padding[1].toFloat()
                insetR = padding[2].toFloat()
                bottom = padding[3].toFloat()
            } else {
                insetL = 0f
                top = 0f
                insetR = 0f
                bottom = 0f
            }
            insetT = top
            insetB = bottom
        }
        onCamera(camera.zoom, camera.tilt, top + (height - top - bottom) * 0.5f, mapProjector)
    }

    /** Testable batched projector overload: `[lat, lon, …]` to `[x, y, …]` in view pixels. */
    fun onCamera(
        zoom: Double,
        tilt: Double = 0.0,
        focusY: Float = Float.NaN,
        project: (DoubleArray, DoubleArray) -> Unit,
    ) {
        if (project !== mapProjector) {
            boundMap = null
            if (!hasHostInsets) {
                insetL = 0f
                insetT = 0f
                insetR = 0f
                insetB = 0f
            }
        }
        this.zoom = zoom
        this.tilt = tilt
        this.focusY = focusY
        this.project = project
        replace()
    }

    private fun replace() {
        val projector = project ?: return
        val active = currentSet
        val n = active.pins.size
        if (n > 0) projector(active.coords, active.pixels)
        val center = if (focusY.isFinite()) focusY else height * 0.5f
        placement.place(
            n = n,
            px = active.pixels,
            labelW = active.labelW,
            labelH = active.labelH,
            selectedIndex = active.selectedIndex,
            tilt = tilt,
            focusY = center,
            width = width,
            height = height,
            density = dp,
            groups = active.groups,
            insetLeft = insetL,
            insetTop = insetT,
            insetRight = insetR,
            insetBottom = insetB,
            labelTier = active.labelTier,
            avoidCredits = showCredits,
            twoLineCredits = twoLineCredits,
            rtl = layoutDirection == LAYOUT_DIRECTION_RTL,
            creditWidthPx = creditWidthPx,
            creditHeightPx = creditHeightPx,
        )
        invalidate()
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        if (project != null) replace()
    }

    /**
     * Returns the visible [Place] under `(x, y)` in view pixels expanded by [padding] pixels, or null.
     * Favors the selected item, then earlier items, while keeping nearby pins individually tappable.
     */
    fun hit(x: Float, y: Float, padding: Float = 0f): Place? {
        if (!queryReady) return null
        val idx = placement.hit(x, y, padding)
        return if (idx < 0) null else currentSet.pins.getOrNull(idx)?.place
    }

    /** Optional tap-target wrapper matching [PlaceMarkers.nearby] for [MapSurface] ambiguity checks. */
    fun nearby(x: Float, y: Float, padding: Float): MapTapTarget<Place>? {
        if (!queryReady) return null
        val idx = placement.hit(x, y, padding)
        val place = currentSet.pins.getOrNull(idx)?.place ?: return null
        return MapTapTarget(place, placement.x[idx], placement.y[idx], x, y)
    }

    /** Optional selection callback supplying the exact projected disc centre `(cx, cy)`. */
    fun select(x: Float, y: Float, padding: Float, show: (Place, Float, Float) -> Unit): Boolean {
        if (!queryReady) return false
        val idx = placement.hit(x, y, padding)
        val pin = currentSet.pins.getOrNull(idx) ?: return false
        show(pin.place, placement.x[idx], placement.y[idx])
        return true
    }

    /**
     * Optional non-consuming touch observer (`MapSurface.dispatchTouchEvent`) for `.place-pin:active`
     * `0.9x` press feedback without intercepting pan/pinch/double-tap gestures from `MapView`.
     */
    fun onTouchFeedback(event: MotionEvent, padding: Float = 8f * dp) {
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                if (!queryReady || placement.drawCount == 0) return
                refreshSystemReducedMotion()
                val idx = placement.hit(event.x, event.y, padding)
                if (idx >= 0) {
                    pressDownX = event.x
                    pressDownY = event.y
                    spring.onPressChanged(idx, clockMs(), isMotionReduced())
                    invalidate()
                }
            }
            MotionEvent.ACTION_MOVE -> {
                if (spring.pressedPin >= 0 &&
                    hypot(event.x - pressDownX, event.y - pressDownY) > touchSlop
                ) {
                    clearPressState()
                    invalidate()
                }
            }
            MotionEvent.ACTION_UP,
            MotionEvent.ACTION_CANCEL,
            MotionEvent.ACTION_POINTER_DOWN -> {
                if (spring.pressedPin >= 0) {
                    spring.onPressChanged(-1, clockMs(), isMotionReduced())
                    invalidate()
                }
            }
        }
    }

    private fun clearPressState() {
        if (spring.pressedPin >= 0) {
            spring.onPressChanged(-1, clockMs(), reducedMotion = true)
        }
    }

    /** Title currently laid out for [place] (testing/inspection helper; null if not in active set). */
    internal fun renderedTitleOf(place: Place): String? =
        currentSet.pins.firstOrNull { sameSearchPinPlace(it.place, place) }?.title

    /** Whether [place] currently has a visible laid-out caption (testing/inspection helper). */
    internal fun isLabeled(place: Place): Boolean {
        val idx = currentSet.pins.indexOfFirst { sameSearchPinPlace(it.place, place) }
        return idx >= 0 && idx < placement.labeled.size && placement.labeled[idx]
    }

    /** Top y-coordinate of [place]'s shown caption, or `NaN` if not labeled (testing helper). */
    internal fun labelTopOf(place: Place): Float {
        val idx = currentSet.pins.indexOfFirst { sameSearchPinPlace(it.place, place) }
        return if (idx >= 0 && idx < placement.labelTop.size && placement.labeled[idx]) placement.labelTop[idx] else Float.NaN
    }

    override fun onDraw(canvas: Canvas) {
        val active = currentSet
        val pins = active.pins
        val drawN = placement.drawCount
        if (drawN == 0 || pins.isEmpty()) return

        val now = clockMs()
        val reduced = isMotionReduced()
        val colors = themeColors

        val sel = placement.selectedIndex
        if (sel in pins.indices && placement.visible[sel]) {
            val k = placement.perspective[sel]
            val curScale = spring.discScale(sel, now, reduced)
            val haloScale = k * (curScale / SearchPinsMetrics.SELECTED_SCALE)
            canvas.save()
            canvas.translate(placement.x[sel], placement.y[sel])
            canvas.scale(haloScale, haloScale)
            canvas.drawCircle(0f, 0f, haloRadiusPx, haloPaint)
            canvas.restore()
        }

        val spriteHalfBase = SearchPinsMetrics.SPRITE_HALF_DP * dp
        val order = placement.drawOrder
        val paint = active.paint

        for (d in 0 until drawN) {
            val i = order[d]
            if (i !in pins.indices) continue
            val pin = pins[i]
            val primaryKey = if (dark) pin.darkKey else pin.lightKey
            val fallbackKey = if (dark) pin.lightKey else pin.darkKey
            val sprite = atlas[primaryKey] ?: atlas[fallbackKey] ?: continue

            val k = placement.perspective[i]
            val animScale = spring.discScale(i, now, reduced)
            val cx = placement.x[i]
            val cy = placement.y[i]
            val halfExtent = spriteHalfBase * k * animScale
            dst.set(cx - halfExtent, cy - halfExtent, cx + halfExtent, cy + halfExtent)
            canvas.drawBitmap(sprite, null, dst, bitmapPaint)

            val label = pin.label
            if (placement.labeled[i] && label != null) {
                canvas.save()
                canvas.translate(cx + placement.labelDx[i], placement.labelTop[i])
                canvas.scale(k, k)
                canvas.translate(-label.width * 0.5f, 0f)
                paint.style = Paint.Style.STROKE
                paint.color = colors.labelHaloArgb
                label.draw(canvas)
                paint.style = Paint.Style.FILL
                paint.color = colors.labelInkArgb
                label.draw(canvas)
                canvas.restore()
            }
        }

        if (spring.isAnimating(now, reduced)) {
            postInvalidateOnAnimation()
        }
    }

    /** Trims cached sprites not needed by the currently active pins. */
    fun onLowMemory() {
        val pins = currentSet.pins
        if (pins.isEmpty()) {
            atlas.clear()
            return
        }
        val used = HashSet<String>(pins.size * 2)
        for (pin in pins) {
            used.add(pin.lightKey)
            used.add(pin.darkKey)
        }
        atlas.retainAll(used)
    }

    /** Cancels background work and releases all pins, cached sprites and map references. */
    fun release() {
        generation++
        load?.cancel()
        load = null
        boundMap = null
        project = null
        hasHostInsets = false
        showCredits = true
        twoLineCredits = false
        creditWidthPx = 0
        creditHeightPx = 0
        insetL = 0f
        insetT = 0f
        insetR = 0f
        insetB = 0f
        queryPlaces = emptyList()
        querySelected = null
        queryUnlisted = null
        queryReady = true
        spring.reset()
        currentSet = emptyPinSet()
        placement.clear()
        atlas.clear()
        invalidate()
    }

    private fun emptyPinSet() = PinSet(
        pins = emptyArray(),
        coords = DoubleArray(0),
        labelW = FloatArray(0),
        labelH = FloatArray(0),
        paint = TextPaint(),
        selectedIndex = -1,
    )
}

/**
 * Off-main rasterizer for a 28dp `.place-pin .icon` disc with symmetric shadow padding (`40dp` box),
 * 2dp light/dark border ring, category fill and centered 15dp stroked 24×24 SVG glyph.
 */
internal fun renderDiscSprite(spec: SearchBadgeSpec, dark: Boolean, sizePx: Int): Bitmap? = runCatching {
    val px = sizePx.coerceAtLeast(16)
    val bitmap = Bitmap.createBitmap(px, px, Bitmap.Config.ARGB_8888)
    val canvas = Canvas(bitmap)
    val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    val pxPerDp = px / SearchPinsMetrics.SPRITE_BOX_DP
    val center = px * 0.5f
    val outerRadius = SearchPinsMetrics.DISC_RADIUS_DP * pxPerDp
    val innerRadius = (SearchPinsMetrics.DISC_RADIUS_DP - SearchPinsMetrics.BORDER_DP) * pxPerDp
    val shadowOffsetY = 1.1f * pxPerDp
    val shadowRadius = (SearchPinsMetrics.DISC_RADIUS_DP + 5.2f) * pxPerDp

    val peakShadow = if (dark) 0x70000000 else 0x59000000
    val edgeShadow = if (dark) 0x48000000 else 0x3A000000
    val midShadow = if (dark) 0x1A000000 else 0x14000000
    paint.style = Paint.Style.FILL
    paint.shader = RadialGradient(
        center,
        center + shadowOffsetY,
        shadowRadius,
        intArrayOf(peakShadow, edgeShadow, midShadow, 0x00000000),
        floatArrayOf(0f, outerRadius / shadowRadius, (outerRadius + 2.4f * pxPerDp) / shadowRadius, 1f),
        Shader.TileMode.CLAMP,
    )
    canvas.drawCircle(center, center + shadowOffsetY, shadowRadius, paint)
    paint.shader = null

    paint.color = if (dark) 0xFF1C1C1E.toInt() else 0xFFFFFFFF.toInt()
    canvas.drawCircle(center, center, outerRadius, paint)

    paint.color = spec.fill.toInt()
    canvas.drawCircle(center, center, innerRadius, paint)

    val glyphPath = runCatching {
        PathParser().parsePathString(spec.path).toPath().asAndroidPath()
    }.getOrNull()
    if (glyphPath != null) {
        val glyphPx = SearchPinsMetrics.GLYPH_DP * pxPerDp
        val scale = glyphPx / 24f
        canvas.save()
        canvas.translate(center - glyphPx * 0.5f, center - glyphPx * 0.5f)
        canvas.scale(scale, scale)
        paint.style = Paint.Style.STROKE
        paint.color = spec.ink.toInt()
        paint.strokeWidth = SearchPinsMetrics.GLYPH_STROKE
        paint.strokeCap = Paint.Cap.ROUND
        paint.strokeJoin = Paint.Join.ROUND
        canvas.drawPath(glyphPath, paint)
        canvas.restore()
    }
    bitmap
}.getOrNull()
