package app.omniroute.santiago.map

import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RadialGradient
import android.graphics.Shader
import android.graphics.Typeface
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import android.text.Layout
import android.text.StaticLayout
import android.text.TextDirectionHeuristics
import android.text.TextPaint
import android.text.TextUtils
import android.view.MotionEvent
import android.view.ViewConfiguration
import androidx.compose.ui.graphics.asAndroidPath
import androidx.compose.ui.graphics.vector.PathParser
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.search.SearchBadgeSpec
import kante.v1.Place
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.maplibre.android.maps.MapLibreMap
import org.maplibre.android.maps.Style
import org.maplibre.android.style.sources.GeoJsonSource

/**
 * MapLibre-backed controller for category and "See on map" search result pins, mirroring web `.place-pin`
 * (`apps/web/src/app/search-pins.ts`, `index.html`):
 * - 28dp category disc with matching 15dp stroked SVG glyph (`SearchVisuals.placeBadge`), 2dp border ring (`#fff`
 *   light/satellite, `#1c1c1e` dark), drop shadow, and soft radial selection halo.
 * - 11.5dp localised single-line semi-bold title (`120dp` max width with ellipsis) with crisp contrast halo across
 *   light, dark and satellite map modes, rendered in MapLibre's frame via `SEARCH_PINS`.
 * - Two-pass priority de-cluttering (`selected` first, then earlier items; real > operator > generic; safe insets &
 *   map-credits avoidance) runs only on data/selection/inset change and camera idle (zero per-frame work during pans),
 *   while Kotlin [hit] projects at most once at touch/tap time.
 */
internal class SearchPinsLayer(
    private val context: Context,
    private val scope: CoroutineScope,
    private val work: CoroutineDispatcher = Dispatchers.Default,
    private val clockMs: () -> Long = SystemClock::uptimeMillis,
) {
    private class Pin(
        val place: Place,
        val lightKey: String,
        val darkKey: String,
        val title: String,
        val displayTitle: String,
        val labelWidth: Float,
        val labelHeight: Float,
        val labelTier: Byte,
    )

    private class PinSet(
        val pins: Array<Pin>,
        val coords: DoubleArray,
        val labelW: FloatArray,
        val labelH: FloatArray,
        var selectedIndex: Int,
        /** Identical-icon group id per pin (same sprite key), used to mute repeated generic captions. */
        val groups: IntArray = IntArray(0),
        val labelTier: ByteArray = ByteArray(0),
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
        val insetL: Float,
        val insetT: Float,
        val insetR: Float,
        val insetB: Float,
        val showCredits: Boolean,
        val twoLineCredits: Boolean,
        val creditW: Int,
        val creditH: Int,
        val rtl: Boolean,
        val selectedIndex: Int,
        val gen: Long,
    )

    // Main-thread reusable buffer for GeoJSON serialization; never shared across threads.
    private val geoJsonBuffer = StringBuilder(4096)

    private val dp = context.resources.displayMetrics.density.coerceAtLeast(0.5f)
    private val spritePx =
        ceil(SearchPinsMetrics.SPRITE_BOX_DP * SearchPinsMetrics.SELECTED_SCALE * dp).toInt().coerceIn(32, 256)
    private val titleSizePx = SearchPinsMetrics.TITLE_SIZE_DP * dp
    private val titleMaxWidthPx = (SearchPinsMetrics.TITLE_MAX_WIDTH_DP * dp).roundToInt().coerceAtLeast(16)
    private val titleTypeface: Typeface =
        if (Build.VERSION.SDK_INT >= 28) {
            Typeface.create(Typeface.DEFAULT, 600, false)
        } else {
            Typeface.create("sans-serif-medium", Typeface.NORMAL)
        }
    private val touchSlop = ViewConfiguration.get(context).scaledTouchSlop.toFloat()
    private val mainHandler = Handler(Looper.getMainLooper())

    private val atlas = BoundedSpriteCache<Bitmap>(SearchPinsMetrics.MAX_SPRITES)
    private val installedInStyle = HashSet<String>()
    private var style: Style? = null
    private var currentSet = emptyPinSet()
    private val placement = SearchPinsPlacement()
    private val spring = SearchPinSpring()
    private var hasPlacement = false

    private var load: Job? = null
    private var generation: Long = 0L
    private var queryPlaces: List<Place> = emptyList()
    private var queryLanguage: String = "en"
    private var querySelected: Place? = null
    private var queryUnlisted: Place? = null
    private var queryReady: Boolean = true

    private var viewportW = 0
    private var viewportH = 0
    private var rtl = false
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
    private var manualProject: ((DoubleArray, DoubleArray) -> Unit)? = null
    private var lastStamp: CameraStamp? = null
    private var lastUploadedGeoJson = EMPTY_FEATURES
    private var springTickScheduled = false
    private var released = false

    private var pressDownX = 0f
    private var pressDownY = 0f
    private var systemReducedMotion = false

    var dark: Boolean = false
        set(value) {
            if (field == value) return
            field = value
            syncGeoJson(clockMs())
        }

    var satellite: Boolean = false
        set(value) {
            if (field == value) return
            field = value
            syncGeoJson(clockMs())
        }

    /** Explicit reduced-motion flag (e.g. Compose `LocalReducedMotion`); combined with system settings. */
    var reducedMotion: Boolean = false
        set(value) {
            if (field == value) return
            field = value
            if (value) {
                cancelSpringTick()
                syncGeoJson(clockMs())
            }
        }

    val pinCount: Int
        get() = currentSet.pins.size

    val visibleCount: Int
        get() = placement.drawCount

    val spriteCount: Int
        get() = atlas.size

    internal val currentGeoJson: String
        get() = lastUploadedGeoJson

    private val springTick = Runnable {
        springTickScheduled = false
        if (released) return@Runnable
        val now = clockMs()
        syncGeoJson(now)
        if (spring.isAnimating(now, isMotionReduced())) {
            scheduleSpringTick()
        }
    }

    init {
        refreshSystemReducedMotion()
    }

    private fun refreshSystemReducedMotion() {
        systemReducedMotion =
            !ValueAnimator.areAnimatorsEnabled() ||
                runCatching {
                        Settings.Global.getFloat(
                            context.contentResolver,
                            Settings.Global.ANIMATOR_DURATION_SCALE,
                            1f,
                        ) <= 0f
                    }
                    .getOrDefault(false)
    }

    private fun isMotionReduced(): Boolean =
        reducedMotion || systemReducedMotion || !ValueAnimator.areAnimatorsEnabled()

    fun setViewportSize(width: Int, height: Int, isRtl: Boolean = rtl) {
        if (viewportW == width && viewportH == height && rtl == isRtl) return
        viewportW = width
        viewportH = height
        rtl = isRtl
        lastStamp = null
        if (manualProject != null) {
            replaceManual()
        } else if (boundMap != null && queryReady && currentSet.pins.isNotEmpty()) {
            onCameraIdle(boundMap!!)
        }
    }

    /** Re-register disc sprites and re-upload `SEARCH_PINS` GeoJSON after a style reload. */
    fun attachStyle(loaded: Style?, isDark: Boolean, isSatellite: Boolean) {
        style = null
        installedInStyle.clear()
        lastUploadedGeoJson = ""
        dark = isDark
        satellite = isSatellite
        style = loaded
        if (loaded == null) return
        syncStyleImages()
        val json = buildGeoJson(clockMs())
        pushSource(json)
    }

    /**
     * Updates the search pins, active selection, display language and map appearance.
     *
     * - Changing to a new query immediately clears the previous pins and hit targets so stale results can never be
     *   tapped while the new sprites/layouts build off the main thread.
     * - Changing only [selected], [dark] or [satellite] on an already-built query updates synchronously in 0 ms without
     *   reallocating sprites or `StaticLayout`s.
     */
    fun setPlaces(
        places: List<Place>,
        selected: Place? = null,
        language: String = "en",
        dark: Boolean = this.dark,
        satellite: Boolean = this.satellite,
    ) {
        if (released) return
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
        val chosenInPlaces =
            if (usableSelected == null) -1
            else
                places.indexOfFirst {
                    it.hasPos() && it.pos.usable() && sameSearchPinPlace(it, usableSelected)
                }
        val nextUnlisted = if (usableSelected != null && chosenInPlaces < 0) usableSelected else null
        val sameBaseQuery =
            queryLanguage == language &&
                sameSearchPinList(queryPlaces, places) &&
                sameNullableSearchPinPlace(queryUnlisted, nextUnlisted)

        if (sameBaseQuery && queryReady) {
            val nextSelectedIdx =
                if (usableSelected == null) -1
                else
                    currentSet.pins.indexOfFirst {
                        sameSearchPinPlace(it.place, usableSelected)
                    }
            val missingCappedSelection = usableSelected != null && nextSelectedIdx < 0
            if (!missingCappedSelection) {
                querySelected = selected
                if (nextSelectedIdx != currentSet.selectedIndex) {
                    currentSet.selectedIndex = nextSelectedIdx
                    clearPressState()
                    val now = clockMs()
                    spring.onSelectionChanged(nextSelectedIdx, now, isMotionReduced())
                    lastStamp = null
                    refreshPlacementAndPush(now)
                } else if (themeChanged) {
                    syncGeoJson(clockMs())
                }
                return
            }
        } else if (sameBaseQuery && !queryReady) {
            val prevSelIdx =
                if (querySelected == null) -1
                else
                    places.indexOfFirst {
                        it.hasPos() && it.pos.usable() && sameSearchPinPlace(it, querySelected!!)
                    }
            val exceedsCapChange =
                places.size > SearchPinsMetrics.MAX_PINS &&
                    (chosenInPlaces >= SearchPinsMetrics.MAX_PINS || prevSelIdx >= SearchPinsMetrics.MAX_PINS) &&
                    chosenInPlaces != prevSelIdx
            if (!exceedsCapChange) {
                querySelected = selected
                if (themeChanged) syncGeoJson(clockMs())
                return
            }
        }

        // New query (or cleared query): drop previous hit targets immediately to prevent stale hits.
        generation++
        load?.cancel()
        load = null
        cancelSpringTick()
        queryPlaces = if (places.isEmpty()) emptyList() else ArrayList(places)
        queryLanguage = language
        querySelected = selected
        queryUnlisted = nextUnlisted
        spring.reset()
        clearPressState()
        currentSet = emptyPinSet()
        placement.clear()
        hasPlacement = false
        lastStamp = null

        if (queryPlaces.isEmpty() && nextUnlisted == null) {
            queryReady = true
            pushSource(EMPTY_FEATURES)
            return
        }

        queryReady = false
        pushSource(EMPTY_FEATURES)
        val gen = generation
        val snapshot = queryPlaces
        val initialSelection = usableSelected
        val haveKeys = atlas.keysSnapshot()
        load = scope.launch {
            val built =
                withContext(work) {
                    buildPinSet(snapshot, initialSelection, language, haveKeys)
                }
            if (gen != generation || released) return@launch
            for ((key, bitmap) in built.second) {
                val forDark = key.endsWith(":1")
                if (forDark != this@SearchPinsLayer.dark) atlas.put(key, bitmap)
            }
            for ((key, bitmap) in built.second) {
                val forDark = key.endsWith(":1")
                if (forDark == this@SearchPinsLayer.dark) atlas.put(key, bitmap)
            }
            val latestSelected = querySelected?.takeIf { it.hasPos() && it.pos.usable() }
            val selIdx =
                if (latestSelected == null) -1
                else
                    built.first.pins.indexOfFirst {
                        sameSearchPinPlace(it.place, latestSelected)
                    }
            built.first.selectedIndex = selIdx
            currentSet = built.first
            queryReady = true
            load = null
            val now = clockMs()
            if (selIdx >= 0) {
                spring.onSelectionChanged(selIdx, now, isMotionReduced())
            }
            syncStyleImages()
            lastStamp = null
            refreshPlacementAndPush(now)
        }
    }

    private fun buildPinSet(
        places: List<Place>,
        selected: Place?,
        language: String,
        haveSprites: Set<String>,
    ): Pair<PinSet, Map<String, Bitmap>> {
        val entries = resolveSearchPinEntries(places, selected, SearchPinsMetrics.MAX_PINS)
        val paint =
            TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
                textSize = titleSizePx
                typeface = titleTypeface
                strokeJoin = Paint.Join.ROUND
                strokeCap = Paint.Cap.ROUND
                strokeWidth = SearchPinsMetrics.TITLE_HALO_WIDTH_DP * 2f * dp
            }
        if (entries.isEmpty()) {
            return PinSet(emptyArray(), DoubleArray(0), FloatArray(0), FloatArray(0), -1) to emptyMap()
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
            val layout =
                if (title.isBlank()) null
                else {
                    StaticLayout.Builder.obtain(title, 0, title.length, paint, titleMaxWidthPx)
                        .setAlignment(Layout.Alignment.ALIGN_CENTER)
                        .setTextDirection(TextDirectionHeuristics.FIRSTSTRONG_LTR)
                        .setMaxLines(1)
                        .setEllipsize(TextUtils.TruncateAt.END)
                        .setEllipsizedWidth(titleMaxWidthPx)
                        .setIncludePad(false)
                        .build()
                }
            val displayTitle =
                if (layout != null && layout.lineCount > 0 && layout.getEllipsisCount(0) > 0) {
                    val cut = layout.getEllipsisStart(0).coerceIn(0, title.length)
                    title.substring(0, cut).trimEnd { it.isWhitespace() || it.isHighSurrogate() } + "…"
                } else {
                    title
                }
            val lineW =
                if (layout != null && layout.lineCount > 0) {
                    min(titleMaxWidthPx.toFloat(), ceil(layout.getLineWidth(0)))
                } else {
                    0f
                }
            val lineH = layout?.height?.toFloat() ?: 0f
            if (entry.selected) selectedIdx = pins.size
            pins.add(Pin(place, lightKey, darkKey, title, displayTitle, lineW, lineH, searchPinLabelTier(place)))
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
            labelH[i] = pin.labelHeight
            groups[i] = iconGroups.getOrPut(pin.lightKey) { iconGroups.size }
            labelTier[i] = pin.labelTier
        }
        return PinSet(pins.toTypedArray(), coords, labelW, labelH, selectedIdx, groups, labelTier) to createdSprites
    }

    /**
     * Supplies live UI safe insets in pixels (e.g. `SantiagoMap` `topInset`/`bottomInset` plus attribution
     * visibility/hiking state) so pin labels avoid sheets, top bars and the lower-start credits chip even when
     * `MapLibreMap.cameraPosition.padding` is unset or stale.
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
        if (
            hasHostInsets &&
                insetL == l &&
                insetT == t &&
                insetR == r &&
                insetB == b &&
                this.showCredits == showCredits &&
                this.twoLineCredits == twoLineCredits &&
                this.creditWidthPx == creditWidthPx &&
                this.creditHeightPx == creditHeightPx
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
        lastStamp = null
        refreshPlacementAndPush(clockMs())
    }

    /** Camera became idle: recompute label placement around sheets/credits once and update MapLibre. */
    fun onCameraIdle(map: MapLibreMap) {
        boundMap = map
        if (!queryReady || currentSet.pins.isEmpty()) return
        if (ensurePlacement(map)) {
            syncGeoJson(clockMs())
        }
    }

    /** Alias kept for explicit camera sync at initial map bind (never called on per-frame pan moves). */
    fun onCamera(map: MapLibreMap) = onCameraIdle(map)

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
        this.manualProject = project
        replaceManual()
    }

    private fun refreshPlacementAndPush(nowMs: Long) {
        if (manualProject != null) {
            replaceManual(nowMs)
        } else {
            val map = boundMap
            if (map != null) ensurePlacement(map)
            syncGeoJson(nowMs)
        }
    }

    private fun replaceManual(nowMs: Long = clockMs()) {
        val projector = manualProject ?: return
        val active = currentSet
        val n = active.pins.size
        if (n > 0) projector(active.coords, active.pixels)
        val center = if (focusY.isFinite()) focusY else viewportH * 0.5f
        placement.place(
            n = n,
            px = active.pixels,
            labelW = active.labelW,
            labelH = active.labelH,
            selectedIndex = active.selectedIndex,
            tilt = tilt,
            focusY = center,
            width = viewportW,
            height = viewportH,
            density = dp,
            groups = active.groups,
            insetLeft = insetL,
            insetTop = insetT,
            insetRight = insetR,
            insetBottom = insetB,
            labelTier = active.labelTier,
            avoidCredits = showCredits,
            twoLineCredits = twoLineCredits,
            rtl = rtl,
            creditWidthPx = creditWidthPx,
            creditHeightPx = creditHeightPx,
        )
        hasPlacement = n > 0
        syncGeoJson(nowMs)
    }

    private fun ensurePlacement(map: MapLibreMap?): Boolean {
        if (map == null || !queryReady) return false
        boundMap = map
        val active = currentSet
        val n = active.pins.size
        if (n == 0) {
            placement.clear()
            hasPlacement = false
            return false
        }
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
                insetL = insetL,
                insetT = insetT,
                insetR = insetR,
                insetB = insetB,
                showCredits = showCredits,
                twoLineCredits = twoLineCredits,
                creditW = creditWidthPx,
                creditH = creditHeightPx,
                rtl = rtl,
                selectedIndex = active.selectedIndex,
                gen = generation,
            )
        if (stamp == lastStamp && hasPlacement) return false
        lastStamp = stamp
        this.zoom = camera.zoom
        this.tilt = camera.tilt
        this.focusY = top + (viewportH - top - bottom) * 0.5f
        map.projection.toScreenLocations(active.coords, active.pixels)
        placement.place(
            n = n,
            px = active.pixels,
            labelW = active.labelW,
            labelH = active.labelH,
            selectedIndex = active.selectedIndex,
            tilt = tilt,
            focusY = focusY,
            width = viewportW,
            height = viewportH,
            density = dp,
            groups = active.groups,
            insetLeft = insetL,
            insetTop = insetT,
            insetRight = insetR,
            insetBottom = insetB,
            labelTier = active.labelTier,
            avoidCredits = showCredits,
            twoLineCredits = twoLineCredits,
            rtl = rtl,
            creditWidthPx = creditWidthPx,
            creditHeightPx = creditHeightPx,
        )
        hasPlacement = true
        return true
    }

    /**
     * Returns the visible [Place] under `(x, y)` in view pixels expanded by [padding] pixels, or null. Favors the
     * selected item, then earlier items, while keeping nearby pins individually tappable.
     */
    fun hit(x: Float, y: Float, padding: Float = 0f, map: MapLibreMap? = null): Place? {
        if (!queryReady) return null
        if (map != null) ensurePlacement(map)
        val idx = placement.hit(x, y, padding)
        return if (idx < 0) null else currentSet.pins.getOrNull(idx)?.place
    }

    /** Optional tap-target wrapper matching [PlaceMarkers.nearby] for [MapSurface] ambiguity checks. */
    fun nearby(x: Float, y: Float, padding: Float, map: MapLibreMap? = null): MapTapTarget<Place>? {
        if (!queryReady) return null
        if (map != null) ensurePlacement(map)
        val idx = placement.hit(x, y, padding)
        val place = currentSet.pins.getOrNull(idx)?.place ?: return null
        return MapTapTarget(place, placement.x[idx], placement.y[idx], x, y)
    }

    /** Optional selection callback supplying the exact projected disc centre `(cx, cy)`. */
    fun select(
        x: Float,
        y: Float,
        padding: Float,
        show: (Place, Float, Float) -> Unit,
        map: MapLibreMap? = null,
    ): Boolean {
        if (!queryReady) return false
        if (map != null) ensurePlacement(map)
        val idx = placement.hit(x, y, padding)
        val pin = currentSet.pins.getOrNull(idx) ?: return false
        show(pin.place, placement.x[idx], placement.y[idx])
        return true
    }

    /**
     * Non-consuming touch observer (`MapSurface.dispatchTouchEvent`) for `.place-pin:active` `0.9x` press feedback
     * without intercepting pan/pinch/double-tap gestures from `MapView`.
     */
    fun onTouchFeedback(event: MotionEvent, map: MapLibreMap? = null, padding: Float = 8f * dp) {
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                if (!queryReady) return
                if (map != null) ensurePlacement(map)
                if (placement.drawCount == 0) return
                refreshSystemReducedMotion()
                val idx = placement.hit(event.x, event.y, padding)
                if (idx >= 0) {
                    pressDownX = event.x
                    pressDownY = event.y
                    val now = clockMs()
                    spring.onPressChanged(idx, now, isMotionReduced())
                    syncGeoJson(now)
                }
            }
            MotionEvent.ACTION_MOVE -> {
                if (spring.pressedPin >= 0 && hypot(event.x - pressDownX, event.y - pressDownY) > touchSlop) {
                    clearPressState()
                    syncGeoJson(clockMs())
                }
            }
            MotionEvent.ACTION_UP,
            MotionEvent.ACTION_CANCEL,
            MotionEvent.ACTION_POINTER_DOWN -> {
                if (spring.pressedPin >= 0) {
                    val now = clockMs()
                    spring.onPressChanged(-1, now, isMotionReduced())
                    syncGeoJson(now)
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
        return if (idx >= 0 && idx < placement.labelTop.size && placement.labeled[idx]) placement.labelTop[idx]
        else Float.NaN
    }

    private fun syncStyleImages() {
        val loaded = style ?: return
        val pins = currentSet.pins
        if (pins.isEmpty()) return
        val batch = HashMap<String, Bitmap>()
        for (pin in pins) {
            val key = if (dark) pin.darkKey else pin.lightKey
            if (key in installedInStyle || key in batch) continue
            val bmp = atlas[key] ?: atlas[if (dark) pin.lightKey else pin.darkKey] ?: continue
            batch[key] = bmp
        }
        if (batch.isNotEmpty()) {
            loaded.addImages(batch)
            installedInStyle.addAll(batch.keys)
        }
    }

    private fun syncGeoJson(nowMs: Long) {
        if (released) return
        syncStyleImages()
        val json = buildGeoJson(nowMs)
        pushSource(json)
        val reduced = isMotionReduced()
        if (spring.isAnimating(nowMs, reduced)) {
            scheduleSpringTick()
        } else {
            cancelSpringTick()
        }
    }

    private fun scheduleSpringTick() {
        if (springTickScheduled || released) return
        springTickScheduled = true
        mainHandler.postDelayed(springTick, 33L)
    }

    private fun cancelSpringTick() {
        if (springTickScheduled) {
            mainHandler.removeCallbacks(springTick)
            springTickScheduled = false
        }
    }

    private fun pushSource(json: String) {
        if (json == lastUploadedGeoJson) return
        lastUploadedGeoJson = json
        style?.getSourceAs<GeoJsonSource>(SEARCH_PINS)?.setGeoJson(json)
    }

    internal fun buildGeoJson(nowMs: Long): String {
        val active = currentSet
        val pins = active.pins
        val n = pins.size
        if (!queryReady || n == 0) return EMPTY_FEATURES

        val reduced = isMotionReduced()
        val sel = active.selectedIndex
        val hasViewport = viewportW > 0 && viewportH > 0
        val margin = SearchPinsMetrics.VIEWPORT_MARGIN_PX
        val usePlacement = hasPlacement && placement.count == n

        val sb = geoJsonBuffer
        sb.setLength(0)
        sb.ensureCapacity(max(128, n * 190))
        sb.append("""{"type":"FeatureCollection","features":[""")
        var first = true
        for (i in 0 until n) {
            val pin = pins[i]
            val isSel = i == sel
            if (usePlacement && !placement.placed[i]) {
                // Keep off-screen search pins in MapLibre's source so panning reveals them
                // immediately without pop-in; suppress only pins that lost collision in view.
                val sx = placement.x[i]
                val sy = placement.y[i]
                val offScreen =
                    hasViewport &&
                        (!sx.isFinite() ||
                            !sy.isFinite() ||
                            sx < -margin ||
                            sy < -margin ||
                            sx > viewportW + margin ||
                            sy > viewportH + margin)
                if (!offScreen) continue
            }

            val iconKey = if (dark) pin.darkKey else pin.lightKey
            val animScale =
                if (usePlacement) {
                    spring.discScale(i, nowMs, reduced)
                } else if (isSel) {
                    SearchPinsMetrics.SELECTED_SCALE
                } else {
                    1f
                }
            val haloRadius =
                if (isSel) {
                    SearchPinsMetrics.SELECTED_HALO_DP * (animScale / SearchPinsMetrics.SELECTED_SCALE)
                } else {
                    0f
                }
            // Larger symbol-sort-key draws on top in MapLibre when allow-overlap is true.
            val sort = if (isSel) 10_000 else (n - i)

            var labelText = ""
            var anchor = "\"top\""
            var dxEm = 0f
            var dyEm =
                (SearchPinsMetrics.DISC_RADIUS_DP + SearchPinsMetrics.TITLE_MARGIN_TOP_DP) /
                    SearchPinsMetrics.TITLE_SIZE_DP
            if (usePlacement && placement.placed[i] && placement.labeled[i] && pin.displayTitle.isNotEmpty()) {
                labelText = pin.displayTitle
                val k = placement.perspective[i].coerceAtLeast(0.01f)
                val emPx = SearchPinsMetrics.TITLE_SIZE_DP * dp * k
                dxEm = placement.labelDx[i] / emPx
                val discDp = SearchPinsMetrics.DISC_RADIUS_DP * (if (isSel) SearchPinsMetrics.SELECTED_SCALE else 1f)
                val gapEm = (discDp + SearchPinsMetrics.TITLE_MARGIN_TOP_DP) / SearchPinsMetrics.TITLE_SIZE_DP
                val above = placement.labelTop[i] < placement.y[i]
                if (above) {
                    anchor = "\"bottom\""
                    dyEm = -gapEm
                } else {
                    anchor = "\"top\""
                    dyEm = gapEm
                }
            }

            if (!first) sb.append(',')
            first = false
            sb.append("""{"type":"Feature","properties":{"kind":"pin","icon":""")
            appendJsonString(sb, iconKey)
            sb.append(""","scale":""")
            appendFixed3(sb, animScale)
            sb.append(""","selected":""").append(isSel)
            sb.append(""","haloRadius":""")
            appendFixed3(sb, haloRadius)
            sb.append(""","sort":""").append(sort)
            sb.append(""","label":""")
            appendJsonString(sb, labelText)
            sb.append(""","anchor":""").append(anchor)
            sb.append(""","offset":[""")
            appendFixed3(sb, dxEm)
            sb.append(',')
            appendFixed3(sb, dyEm)
            sb.append("""]},"geometry":{"type":"Point","coordinates":[""")
                .append(pin.place.pos.lon)
                .append(',')
                .append(pin.place.pos.lat)
                .append("]}}")
        }
        sb.append("]}")
        return sb.toString()
    }

    /** Trims cached sprites not needed by the currently active pins. */
    fun onLowMemory() {
        geoJsonBuffer.setLength(0)
        geoJsonBuffer.trimToSize()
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

    /** Pause background spring ticks while the map is off-screen. */
    fun pause() {
        cancelSpringTick()
    }

    /** Cancels background work and releases all pins, cached sprites and map references. */
    fun release() {
        released = true
        generation++
        load?.cancel()
        load = null
        cancelSpringTick()
        boundMap = null
        manualProject = null
        style = null
        installedInStyle.clear()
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
        hasPlacement = false
        lastStamp = null
        geoJsonBuffer.setLength(0)
        geoJsonBuffer.trimToSize()
        spring.reset()
        currentSet = emptyPinSet()
        placement.clear()
        atlas.clear()
        lastUploadedGeoJson = EMPTY_FEATURES
    }

    private fun emptyPinSet() =
        PinSet(
            pins = emptyArray(),
            coords = DoubleArray(0),
            labelW = FloatArray(0),
            labelH = FloatArray(0),
            selectedIndex = -1,
        )

    private fun appendFixed3(sb: StringBuilder, v: Float) {
        if (!v.isFinite() || abs(v) > 1e12f) {
            sb.append('0')
            return
        }
        val scaled = Math.round(v.toDouble() * 1000.0)
        if (scaled == 0L) {
            sb.append("0.000")
            return
        }
        val absScaled =
            if (scaled < 0L) {
                sb.append('-')
                -scaled
            } else {
                scaled
            }
        sb.append(absScaled / 1000L).append('.')
        val frac = (absScaled % 1000L).toInt()
        if (frac < 100) sb.append('0')
        if (frac < 10) sb.append('0')
        sb.append(frac)
    }

    private fun appendJsonString(sb: StringBuilder, s: String) {
        sb.append('"')
        for (i in 0 until s.length) {
            when (val c = s[i]) {
                '"',
                '\\' -> sb.append('\\').append(c)
                '/' -> {
                    if (i > 0 && s[i - 1] == '<') sb.append('\\')
                    sb.append('/')
                }
                '\b' -> sb.append("\\b")
                '\u000C' -> sb.append("\\f")
                '\n' -> sb.append("\\n")
                '\r' -> sb.append("\\r")
                '\t' -> sb.append("\\t")
                else ->
                    if (c.code <= 0x1f) {
                        sb.append("\\u00")
                        sb.append(HEX_DIGITS[(c.code ushr 4) and 0xf])
                        sb.append(HEX_DIGITS[c.code and 0xf])
                    } else {
                        sb.append(c)
                    }
            }
        }
        sb.append('"')
    }

    private companion object {
        val HEX_DIGITS = charArrayOf('0', '1', '2', '3', '4', '5', '6', '7', '8', '9', 'a', 'b', 'c', 'd', 'e', 'f')
    }
}

/**
 * Off-main rasterizer for a 28dp `.place-pin .icon` disc with symmetric shadow padding (`40dp` box), 2dp light/dark
 * border ring, category fill and centered 15dp stroked 24×24 SVG glyph. Density is set so MapLibre lays out the sprite
 * at exact [SearchPinsMetrics.SPRITE_BOX_DP] dp at scale 1.
 */
internal fun renderDiscSprite(spec: SearchBadgeSpec, dark: Boolean, sizePx: Int): Bitmap? = runCatching {
    val px = sizePx.coerceAtLeast(16)
    val bitmap = Bitmap.createBitmap(px, px, Bitmap.Config.ARGB_8888)
    bitmap.density = (160f * px / SearchPinsMetrics.SPRITE_BOX_DP).roundToInt().coerceAtLeast(160)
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
    paint.shader =
        RadialGradient(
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
    }
        .getOrNull()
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
}
    .getOrNull()
