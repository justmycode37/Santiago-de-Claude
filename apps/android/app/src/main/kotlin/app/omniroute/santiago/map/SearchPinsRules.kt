package app.omniroute.santiago.map

import app.omniroute.santiago.i18n.TranslationAssets
import app.omniroute.santiago.isStation
import app.omniroute.santiago.places.kindAndAddress
import app.omniroute.santiago.places.localizedPlaceKind
import app.omniroute.santiago.places.localizedPlaceTitle
import app.omniroute.santiago.search.SearchBadgeSpec
import app.omniroute.santiago.search.placeBadge
import app.omniroute.santiago.search.searchPalette
import java.util.Locale
import kante.v1.Place
import kante.v1.PlaceKind
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.tan

/**
 * Pure metrics, theme tokens, title localization, bounded cache, spring motion and collision/hit placement for
 * [SearchPinsView], matching web `.place-pin` (`index.html`, `apps/web/src/app/search-pins.ts`).
 *
 * Kept free of Android framework and I/O dependencies so rules tests run directly on the JVM.
 */
internal object SearchPinsMetrics {
    /** Web `.place-pin .icon`: 28×28dp border-box disc (2dp border ring + 24dp inner fill). */
    const val DISC_DP = 28f
    const val DISC_RADIUS_DP = 14f
    const val BORDER_DP = 2f

    /** Web `.place-pin .icon svg`: 15×15dp stroked 24×24 glyph, stroke-width 2.4. */
    const val GLYPH_DP = 15f
    const val GLYPH_STROKE = 2.4f

    /** Symmetric sprite margin around the 28dp disc for its drop shadow (`0 1px 5px rgba(0,0,0,.35)`). */
    const val SPRITE_PAD_DP = 6f
    const val SPRITE_BOX_DP = DISC_DP + SPRITE_PAD_DP * 2f
    const val SPRITE_HALF_DP = SPRITE_BOX_DP * 0.5f

    /** Web `.place-pin.sel .icon` and `.place-pin:active .icon` transforms. */
    const val SELECTED_SCALE = 1.25f
    const val PRESSED_SCALE = 0.9f
    const val SELECTED_HALO_DP = 24f

    /** Web `.place-pin span`: 11.5dp semi-bold single-line title, 120dp max-width, 2dp top margin. */
    const val TITLE_SIZE_DP = 11.5f
    const val TITLE_MAX_WIDTH_DP = 120f
    const val TITLE_MARGIN_TOP_DP = 2f
    const val TITLE_HALO_WIDTH_DP = 1.75f
    const val MAX_TITLE_CHARS = 96

    /**
     * Circular icon collision radii: suppresses stacked duplicates (< 22dp unselected, < 25dp against selected) while
     * keeping nearby distinct search results across a street or square tappable.
     */
    const val ICON_COLLISION_HALF_DP = 11f
    const val SELECTED_COLLISION_HALF_DP = 14f
    const val LABEL_PAD_DP = 2f

    /** Labels must sit this far inside the visible map rect so they are never split by an edge or sheet. */
    const val LABEL_EDGE_DP = 4f

    /** A named label may slide sideways to stay whole, but its disc must stay this far inside the label span. */
    const val LABEL_ANCHOR_DP = 8f

    /**
     * Lower-start attribution chip (`SantiagoMap.MapAttribution`: 10dp start margin + single-line `© swisstopo · ©
     * OpenStreetMap` pill inside a `40dp` min-height clickable box, or two lines with hiking credit). Pin labels avoid
     * this corner while discs remain visible and tappable.
     */
    const val CREDITS_WIDTH_DP = 216f
    const val CREDITS_HEIGHT_DP = 40f
    const val CREDITS_HEIGHT_2LINE_DP = 44f

    /**
     * A generic caption ("Toilettes") repeats what an identical icon already says, so it is only drawn while at most
     * this many pins share that icon in view (sparse or high-zoom maps).
     */
    const val GENERIC_LABEL_MAX_SAME_ICON = 2

    const val VIEWPORT_MARGIN_PX = 100f
    const val MAX_PINS = 120
    const val MAX_SPRITES = 128

    const val POP_DURATION_MS = 240L
    const val SETTLE_DURATION_MS = 150L
    const val PRESS_DURATION_MS = 100L

    /** MapLibre's perspective ratio for viewport-aligned symbols on a pitched map. */
    fun perspective(y: Float, focusY: Float, height: Int, tiltDeg: Double): Float {
        if (tiltDeg <= 0.01 || height <= 0) return 1f
        val distance = 1.0 + (y - focusY) * tan(Math.toRadians(tiltDeg)) / (1.5 * height)
        if (distance <= 0.0) return 0f
        return (0.5 + 0.5 * distance).coerceAtMost(4.0).toFloat()
    }
}

internal data class SearchPinsThemeColors(
    val discBorderArgb: Int,
    val labelInkArgb: Int,
    val labelHaloArgb: Int,
    val selectedHaloSolidArgb: Int,
    val selectedHaloEdgeArgb: Int,
)

/**
 * Exact `.place-pin` theme colours from `index.html`:
 * - Light: white disc border, `#1c1c1e` title with white halo.
 * - Dark: `#1c1c1e` disc border, white title with black halo.
 * - Satellite: white (light) or `#1c1c1e` (dark) disc border, white title with black halo.
 */
internal fun searchPinsThemeColors(dark: Boolean, satellite: Boolean): SearchPinsThemeColors {
    val lightOnDarkText = dark || satellite
    return SearchPinsThemeColors(
        discBorderArgb = if (dark) 0xFF1C1C1E.toInt() else 0xFFFFFFFF.toInt(),
        labelInkArgb = if (lightOnDarkText) 0xFFFFFFFF.toInt() else 0xFF1C1C1E.toInt(),
        labelHaloArgb = if (lightOnDarkText) 0xFF000000.toInt() else 0xFFFFFFFF.toInt(),
        selectedHaloSolidArgb = if (lightOnDarkText) 0x42F2F3F5 else 0x3314161A,
        selectedHaloEdgeArgb = if (lightOnDarkText) 0x00F2F3F5 else 0x0014161A,
    )
}

internal fun sameSearchPinPlace(a: Place, b: Place): Boolean {
    if (a === b) return true
    if (a.id.isNotBlank() && b.id.isNotBlank()) return a.id == b.id
    return a.name == b.name && a.pos == b.pos
}

internal fun sameNullableSearchPinPlace(a: Place?, b: Place?): Boolean =
    when {
        a === b -> true
        a == null || b == null -> false
        else -> sameSearchPinPlace(a, b)
    }

internal fun sameSearchPinList(a: List<Place>, b: List<Place>): Boolean {
    if (a === b) return true
    if (a.size != b.size) return false
    for (i in a.indices) if (a[i] != b[i]) return false
    return true
}

internal data class SearchPinEntry(
    val listIndex: Int,
    val place: Place,
    val selected: Boolean,
)

/**
 * Filters to usable coordinates up to [maxPins], always preserving [selected] even when [selected] appears past
 * [maxPins] or is an unlisted card selection.
 */
internal fun resolveSearchPinEntries(
    places: List<Place>,
    selected: Place?,
    maxPins: Int = SearchPinsMetrics.MAX_PINS,
): List<SearchPinEntry> {
    if (maxPins <= 0) return emptyList()
    val usableSelected = selected?.takeIf { it.hasPos() && it.pos.usable() }
    val chosenListIndex =
        if (usableSelected == null) -1
        else
            places.indexOfFirst {
                it.hasPos() && it.pos.usable() && sameSearchPinPlace(it, usableSelected)
            }
    val out = ArrayList<SearchPinEntry>(min(maxPins, places.size + 1))
    var selectedAdded = false
    val reserveSlot = usableSelected != null
    for ((index, place) in places.withIndex()) {
        if (!place.hasPos() || !place.pos.usable()) continue
        val isChosen = index == chosenListIndex
        if (!isChosen && out.size >= (if (reserveSlot && !selectedAdded) maxPins - 1 else maxPins)) continue
        out.add(SearchPinEntry(index, place, isChosen))
        if (isChosen) selectedAdded = true
        if (out.size >= maxPins && (!reserveSlot || selectedAdded)) break
    }
    if (usableSelected != null && !selectedAdded && out.size < maxPins) {
        val place = places.getOrNull(chosenListIndex) ?: usableSelected
        out.add(SearchPinEntry(chosenListIndex, place, true))
    }
    return out
}

/** Category disc badge matching native search rows (`SearchVisuals.placeBadge`) and web `KIND`. */
internal fun searchPinBadge(place: Place, dark: Boolean): SearchBadgeSpec = placeBadge(place, searchPalette(dark))

/** Reusable cache key per `(fill, ink, svgPath, dark)` — independent of venue names or coordinates. */
internal fun searchPinSpriteKey(spec: SearchBadgeSpec, dark: Boolean): String =
    "sp:${spec.fill.toString(16)}:${spec.ink.toString(16)}:${spec.path.hashCode()}:${if (dark) 1 else 0}"

private val COORD_PLACEHOLDERS =
    setOf(
        "Your location",
        "Dropped pin",
        "Map centre",
        "Start of hike",
        "End of hike",
    )

private fun inferredKindHint(icon: String, tag: String): String {
    val key =
        icon.trim().lowercase(Locale.ROOT).ifEmpty {
            tag.substringAfter(':', "").trim().lowercase(Locale.ROOT)
        }
    return when (key) {
        "toilet",
        "toilets",
        "wc" -> "Toilets"
        "drinking_water",
        "water_point",
        "drink",
        "drop" -> "Drinking water"
        "pharmacy",
        "cross" -> "Pharmacy"
        "chemist" -> "Chemist"
        "atm",
        "cash" -> "Cash machine"
        "bank",
        "money" -> "Bank"
        "hospital" -> "Hospital"
        "dentist",
        "tooth" -> "Dentist"
        "doctor",
        "doctors",
        "clinic",
        "health" -> "Doctor"
        "restaurant",
        "food",
        "fork" -> "Restaurant"
        "fast_food" -> "Fast food"
        "cafe",
        "cup" -> "Café"
        "bakery" -> "Bakery"
        "ice_cream",
        "icecream" -> "Ice cream"
        "bar",
        "glass" -> "Bar"
        "pub" -> "Pub"
        "supermarket",
        "grocery",
        "cart" -> "Supermarket"
        "shop",
        "mall",
        "bag" -> "Shop"
        "hairdresser" -> "Hairdresser"
        "hotel",
        "bed" -> "Hotel"
        "hostel" -> "Hostel"
        "camping",
        "camp_site" -> "Campsite"
        "hut",
        "alpine_hut" -> "Mountain hut"
        "museum" -> "Museum"
        "theatre" -> "Theatre"
        "cinema" -> "Cinema"
        "library",
        "book" -> "Library"
        "school" -> "School"
        "university" -> "University"
        "worship",
        "place_of_worship" -> "Place of worship"
        "police",
        "shield" -> "Police"
        "post",
        "post_office" -> "Post office"
        "post_box",
        "mail" -> "Post box"
        "parking" -> "Parking"
        "charging_station",
        "plug" -> "Charging station"
        "fuel" -> "Petrol station"
        "bicycle_parking" -> "Bike parking"
        "bicycle_rental",
        "bike" -> "Bike rental"
        "park",
        "nature" -> "Park"
        "playground" -> "Playground"
        "swimming_pool",
        "swim" -> "Swimming pool"
        "sports_centre",
        "sport" -> "Sports centre"
        "bench" -> "Bench"
        "shelter" -> "Shelter"
        else -> ""
    }
}

/**
 * Localised single-line display title for a search pin:
 * - Unnamed kind-fallback POIs ("Toilets", "Toilets (Stadt Bern)", "Cash machine (UBS)", blank name) localize into
 *   [language] without mutating [Place] or altering proper venue names ("Park" restaurant).
 * - Collapses newlines/tabs/multiple spaces to a single line and bounds character length.
 */
internal fun searchPinTitle(place: Place, language: String): String {
    val raw =
        when {
            place.kind == PlaceKind.PLACE_KIND_COORD && place.id.isBlank() -> {
                val trimmed = place.name.trim()
                val lang = language.lowercase(Locale.ROOT).substringBefore('-').substringBefore('_')
                if (trimmed in COORD_PLACEHOLDERS && (lang == "de" || lang == "fr" || lang == "it")) {
                    TranslationAssets.immediateOfflineDictionary(lang)[trimmed] ?: trimmed
                } else {
                    trimmed
                }
            }
            place.isStation || place.kind == PlaceKind.PLACE_KIND_ADDRESS || place.kind == PlaceKind.PLACE_KIND_COORD ->
                place.name
            else -> {
                val split = kindAndAddress(place.name, place.category, place.detail)
                val hint =
                    if (place.category.isBlank() && split.kind.isBlank()) {
                        inferredKindHint(place.icon, place.tag)
                    } else {
                        split.kind
                    }
                localizedPlaceTitle(place, language, hint)
            }
        }
    val single = collapseSingleLine(raw)
    return truncatePinTitle(single)
}

internal object SearchPinLabelTier {
    /** Proper venue, station, address or coordinate name — highest unselected label priority. */
    const val REAL: Byte = 0
    /** Generated `Category (Operator)` caption — shows operator, yields to real names. */
    const val OPERATOR: Byte = 1
    /** Category-only fallback ("Toilets" / "Toilettes") — hidden on crowded identical-icon maps. */
    const val GENERIC: Byte = 2
}

/**
 * Concise single-line map caption for a search pin:
 * - For generated localized `Category (Operator)` labels only (e.g. "Toilets (Ristorante Santa Lucia)", "Toilets (Stadt
 *   Bern)", "Cash machine (UBS)"), uses the operator so the pin's category disc icon is not repeated and the
 *   distinguishing name is not buried or truncated away.
 * - Preserves actual proper venue names (including names containing parentheses), stations, addresses, coordinates,
 *   exact known parenthesized kinds ("Defibrillator (AED)"), and generic category fallbacks.
 * - Never mutates [Place].
 */
internal fun searchPinCaption(place: Place, language: String): String {
    val operator = searchPinGeneratedOperator(place)
    if (operator != null) return truncatePinTitle(operator)
    return searchPinTitle(place, language)
}

/**
 * Extracts the operator from an engine-generated `Category (Operator)` POI label (in English or a localized kind form),
 * or null for actual proper names, non-POIs, exact known parenthesized kinds, and bare category labels.
 */
internal fun searchPinGeneratedOperator(place: Place): String? {
    if (place.isStation || place.kind == PlaceKind.PLACE_KIND_ADDRESS || place.kind == PlaceKind.PLACE_KIND_COORD) {
        return null
    }
    val raw = collapseSingleLine(place.name)
    if (raw.isEmpty() || !raw.endsWith(")")) return null
    if (isKnownLocalizedKind(raw)) return null
    val category = place.category.trim()
    if (category.isNotEmpty()) {
        extractGeneratedOperator(raw, category)?.let {
            return it
        }
    }
    val split = kindAndAddress(place.name, place.category, place.detail)
    val splitKind = split.kind.trim()
    if (splitKind.isNotEmpty() && !splitKind.equals(category, ignoreCase = true) && isKnownLocalizedKind(splitKind)) {
        extractGeneratedOperator(raw, splitKind)?.let {
            return it
        }
    }
    val inferred = inferredKindHint(place.icon, place.tag)
    if (inferred.isNotEmpty() && !inferred.equals(category, ignoreCase = true)) {
        extractGeneratedOperator(raw, inferred)?.let {
            return it
        }
    }
    return null
}

internal fun searchPinLabelTier(place: Place): Byte =
    when {
        searchPinTitleIsGeneric(place) -> SearchPinLabelTier.GENERIC
        searchPinGeneratedOperator(place) != null -> SearchPinLabelTier.OPERATOR
        else -> SearchPinLabelTier.REAL
    }

private fun truncatePinTitle(single: String): String {
    if (single.length <= SearchPinsMetrics.MAX_TITLE_CHARS) return single
    return single.take(SearchPinsMetrics.MAX_TITLE_CHARS).trimEnd { it.isWhitespace() || it.isHighSurrogate() } + "…"
}

private val GENERIC_TITLE_LANGS = arrayOf("de", "fr", "it")

private fun isKnownLocalizedKind(text: String): Boolean {
    val trimmed = text.trim()
    if (trimmed.isEmpty()) return false
    for (lang in GENERIC_TITLE_LANGS) {
        if (localizedPlaceKind(trimmed, lang) != trimmed) return true
    }
    return false
}

private fun extractGeneratedOperator(raw: String, kind: String): String? {
    val trimmedKind = kind.trim()
    if (trimmedKind.isEmpty()) return null
    extractAfterKindPrefix(raw, trimmedKind)?.let {
        return it
    }
    for (lang in GENERIC_TITLE_LANGS) {
        val local = localizedPlaceKind(trimmedKind, lang)
        if (!local.equals(trimmedKind, ignoreCase = true)) {
            extractAfterKindPrefix(raw, local)?.let {
                return it
            }
        }
    }
    return null
}

private fun extractAfterKindPrefix(raw: String, kindForm: String): String? {
    val openIdx = kindForm.length + 1
    if (raw.length < openIdx + 3) return null
    if (!raw.regionMatches(0, kindForm, 0, kindForm.length, ignoreCase = true)) return null
    if (raw[kindForm.length] != ' ' || raw[openIdx] != '(') return null
    // Require one balanced parenthesized group reaching the end so "Toilets (A) (B)" is never split.
    var depth = 0
    for (i in openIdx until raw.length) {
        when (raw[i]) {
            '(' -> depth++
            ')' -> {
                depth--
                if (depth == 0 && i != raw.lastIndex) return null
                if (depth < 0) return null
            }
        }
    }
    if (depth != 0) return null
    val inner = raw.substring(openIdx + 1, raw.lastIndex).trim()
    return inner.takeIf { it.isNotEmpty() }
}

/**
 * True when the pin's caption only restates its category ("Toilets", "Toilettes", blank name with a kind fallback).
 * Such captions add nothing next to an identical icon, so placement hides them on crowded maps. Proper names and
 * operator forms ("Toilets (Stadt Bern)", "Park") are never generic.
 */
internal fun searchPinTitleIsGeneric(place: Place): Boolean {
    if (place.isStation || place.kind == PlaceKind.PLACE_KIND_ADDRESS || place.kind == PlaceKind.PLACE_KIND_COORD) {
        return false
    }
    val name = collapseSingleLine(place.name)
    if (name.isEmpty()) return true
    val split = kindAndAddress(place.name, place.category, place.detail)
    return restatesKind(name, place.category) ||
        restatesKind(name, split.kind) ||
        restatesKind(name, inferredKindHint(place.icon, place.tag))
}

private fun restatesKind(name: String, rawKind: String): Boolean {
    val kind = rawKind.trim()
    if (kind.isEmpty()) return false
    if (name.equals(kind, ignoreCase = true)) return true
    for (lang in GENERIC_TITLE_LANGS) {
        if (name.equals(localizedPlaceKind(kind, lang), ignoreCase = true)) return true
    }
    return false
}

internal fun collapseSingleLine(text: String): String {
    if (text.isEmpty()) return ""
    var needsClean = false
    var prevSpace = true
    for (i in text.indices) {
        val ch = text[i]
        if (ch.isWhitespace()) {
            if (ch != ' ' || prevSpace || i == text.lastIndex) {
                needsClean = true
                break
            }
            prevSpace = true
        } else {
            prevSpace = false
        }
    }
    if (!needsClean) return text
    val sb = StringBuilder(text.length)
    var inSpace = true
    for (i in text.indices) {
        val ch = text[i]
        if (ch.isWhitespace()) {
            if (!inSpace) {
                sb.append(' ')
                inSpace = true
            }
        } else {
            sb.append(ch)
            inSpace = false
        }
    }
    if (sb.isNotEmpty() && sb[sb.length - 1] == ' ') sb.setLength(sb.length - 1)
    return sb.toString()
}

/** Thread-safe bounded LRU sprite cache with zero per-lookup allocations. */
internal class BoundedSpriteCache<V>(
    private val maxEntries: Int = SearchPinsMetrics.MAX_SPRITES,
) {
    private val map =
        object : LinkedHashMap<String, V>(32, 0.75f, true) {
            override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, V>?): Boolean =
                size > maxEntries.coerceAtLeast(1)
        }

    val size: Int
        @Synchronized get() = map.size

    @Synchronized operator fun get(key: String): V? = map[key]

    @Synchronized
    fun put(key: String, value: V) {
        map[key] = value
    }

    @Synchronized fun keysSnapshot(): Set<String> = if (map.isEmpty()) emptySet() else HashSet(map.keys)

    @Synchronized
    fun retainAll(used: Set<String>) {
        map.keys.retainAll(used)
    }

    @Synchronized
    fun clear() {
        map.clear()
    }
}

/**
 * Allocation-free spring pop (`1.0 -> ~1.28 -> 1.25`) and press (`0.9x`) scale tracker. Snaps immediately with zero
 * animation frames when [reducedMotion] is enabled.
 */
internal class SearchPinSpring {
    var selectedPin: Int = -1
        private set

    private var previousPin: Int = -1
    private var selectStartMs: Long = 0L
    private var deselectStartMs: Long = 0L

    var pressedPin: Int = -1
        private set

    private var releasePin: Int = -1
    private var pressStartMs: Long = 0L
    private var releaseStartMs: Long = 0L

    fun reset() {
        selectedPin = -1
        previousPin = -1
        selectStartMs = 0L
        deselectStartMs = 0L
        pressedPin = -1
        releasePin = -1
        pressStartMs = 0L
        releaseStartMs = 0L
    }

    fun onSelectionChanged(nextSelected: Int, nowMs: Long, reducedMotion: Boolean) {
        if (nextSelected == selectedPin) return
        if (reducedMotion) {
            selectedPin = nextSelected
            previousPin = -1
            selectStartMs = 0L
            deselectStartMs = 0L
            return
        }
        if (selectedPin >= 0) {
            previousPin = selectedPin
            deselectStartMs = nowMs
        }
        selectedPin = nextSelected
        if (nextSelected >= 0) {
            if (previousPin == nextSelected) previousPin = -1
            selectStartMs = nowMs
        } else {
            selectStartMs = 0L
        }
    }

    fun onPressChanged(nextPressed: Int, nowMs: Long, reducedMotion: Boolean) {
        if (nextPressed == pressedPin) return
        if (reducedMotion) {
            pressedPin = nextPressed
            releasePin = -1
            pressStartMs = 0L
            releaseStartMs = 0L
            return
        }
        if (pressedPin >= 0 && nextPressed < 0) {
            releasePin = pressedPin
            releaseStartMs = nowMs
        }
        pressedPin = nextPressed
        if (nextPressed >= 0) {
            if (releasePin == nextPressed) releasePin = -1
            pressStartMs = nowMs
        } else {
            pressStartMs = 0L
        }
    }

    fun discScale(pinIndex: Int, nowMs: Long, reducedMotion: Boolean): Float {
        if (pinIndex < 0) return 1f
        val selScale =
            when {
                pinIndex == selectedPin -> {
                    if (reducedMotion || selectStartMs <= 0L) {
                        SearchPinsMetrics.SELECTED_SCALE
                    } else {
                        val elapsed = (nowMs - selectStartMs).coerceAtLeast(0L)
                        if (elapsed >= SearchPinsMetrics.POP_DURATION_MS) {
                            SearchPinsMetrics.SELECTED_SCALE
                        } else {
                            val t = elapsed.toFloat() / SearchPinsMetrics.POP_DURATION_MS.toFloat()
                            1f + (SearchPinsMetrics.SELECTED_SCALE - 1f) * springPopCurve(t)
                        }
                    }
                }
                !reducedMotion && pinIndex == previousPin && deselectStartMs > 0L -> {
                    val elapsed = (nowMs - deselectStartMs).coerceAtLeast(0L)
                    if (elapsed >= SearchPinsMetrics.SETTLE_DURATION_MS) {
                        previousPin = -1
                        1f
                    } else {
                        val t = elapsed.toFloat() / SearchPinsMetrics.SETTLE_DURATION_MS.toFloat()
                        SearchPinsMetrics.SELECTED_SCALE - (SearchPinsMetrics.SELECTED_SCALE - 1f) * smoothStep(t)
                    }
                }
                else -> 1f
            }
        val pressFactor =
            when {
                pinIndex == pressedPin -> {
                    if (reducedMotion || pressStartMs <= 0L) {
                        SearchPinsMetrics.PRESSED_SCALE
                    } else {
                        val elapsed = (nowMs - pressStartMs).coerceAtLeast(0L)
                        if (elapsed >= SearchPinsMetrics.PRESS_DURATION_MS) {
                            SearchPinsMetrics.PRESSED_SCALE
                        } else {
                            val t = elapsed.toFloat() / SearchPinsMetrics.PRESS_DURATION_MS.toFloat()
                            1f - (1f - SearchPinsMetrics.PRESSED_SCALE) * smoothStep(t)
                        }
                    }
                }
                !reducedMotion && pinIndex == releasePin && releaseStartMs > 0L -> {
                    val elapsed = (nowMs - releaseStartMs).coerceAtLeast(0L)
                    if (elapsed >= SearchPinsMetrics.PRESS_DURATION_MS) {
                        releasePin = -1
                        1f
                    } else {
                        val t = elapsed.toFloat() / SearchPinsMetrics.PRESS_DURATION_MS.toFloat()
                        SearchPinsMetrics.PRESSED_SCALE + (1f - SearchPinsMetrics.PRESSED_SCALE) * smoothStep(t)
                    }
                }
                else -> 1f
            }
        return selScale * pressFactor
    }

    fun isAnimating(nowMs: Long, reducedMotion: Boolean): Boolean {
        if (reducedMotion) return false
        val popActive =
            selectedPin >= 0 && selectStartMs > 0L && (nowMs - selectStartMs) < SearchPinsMetrics.POP_DURATION_MS
        val settleActive =
            previousPin >= 0 && deselectStartMs > 0L && (nowMs - deselectStartMs) < SearchPinsMetrics.SETTLE_DURATION_MS
        val pressActive =
            pressedPin >= 0 && pressStartMs > 0L && (nowMs - pressStartMs) < SearchPinsMetrics.PRESS_DURATION_MS
        val releaseActive =
            releasePin >= 0 && releaseStartMs > 0L && (nowMs - releaseStartMs) < SearchPinsMetrics.PRESS_DURATION_MS
        if (!settleActive) previousPin = -1
        if (!releaseActive) releasePin = -1
        return popActive || settleActive || pressActive || releaseActive
    }

    private fun smoothStep(t: Float): Float {
        val c = t.coerceIn(0f, 1f)
        return c * c * (3f - 2f * c)
    }

    /** Underdamped spring curve: 0 at t=0, slight ~1.12 overshoot (~1.28x scale) near t=0.52, exact 1 at t=1. */
    private fun springPopCurve(t: Float): Float {
        val c = t.coerceIn(0f, 1f)
        val raw = 1.0 - exp(-4.8 * c) * cos(5.6 * c)
        val endTail = exp(-4.8) * cos(5.6)
        return (raw + c * endTail).toFloat()
    }
}

/**
 * Two-pass priority symbol placement and 3-tier pixel hit-testing with zero per-frame allocations:
 * 1. Icons pass (`selected` first, then `0, 1, 2, …`): suppresses stacked overlapping discs while preventing wide
 *    labels from hiding nearby search results' discs.
 * 2. Labels pass (`selected` first, then real proper names, then generated operator captions, then generic captions,
 *    each in list order): `selected` keeps its label on top and prefers a side clear of edges, credits and neighbour
 *    discs; unselected labels drop when they would collide with any placed disc, earlier label, or the lower-start
 *    credits chip. Generic captions ("Toilettes") that only repeat an identical icon are skipped once more than
 *    [SearchPinsMetrics.GENERIC_LABEL_MAX_SAME_ICON] such pins are in view. Every label must fit whole inside the
 *    visible rect (viewport minus sheet insets) and stay clear of the lower-start credits chip: it flips above the disc
 *    at a bottom edge/sheet/credits chip, non-generic labels slide sideways at a side edge, and the rest are dropped
 *    (discs stay tappable).
 * 3. Back-to-front draw order (`drawOrder`): later items first, earlier items above them, `selected` last.
 */
internal class SearchPinsPlacement {
    var count: Int = 0
        private set

    var selectedIndex: Int = -1
        private set

    var x = FloatArray(0)
        private set

    var y = FloatArray(0)
        private set

    var perspective = FloatArray(0)
        private set

    var visualDiscRadius = FloatArray(0)
        private set

    var labelTop = FloatArray(0)
        private set

    /** Horizontal shift of a shown label from its disc centre, keeping it whole inside the visible rect. */
    var labelDx = FloatArray(0)
        private set

    var placed = BooleanArray(0)
        private set

    var visible = BooleanArray(0)
        private set

    var labeled = BooleanArray(0)
        private set

    /** Visible pin indices ordered back-to-front for [onDraw]; `selectedIndex` is always last when visible. */
    var drawOrder = IntArray(0)
        private set

    var drawCount: Int = 0
        private set

    private var priorityOrder = IntArray(0)
    private var placedIcons = IntArray(0)
    private var placedIconCount: Int = 0
    private var collisionRadii = FloatArray(0)
    private var labelW = FloatArray(0)
    private var labelH = FloatArray(0)
    private var labelBoxes = FloatArray(0)
    private var labelBoxCount: Int = 0
    private var allowLabel = BooleanArray(0)
    private var generic: BooleanArray? = null
    private var labelTier: ByteArray? = null

    // Visible map rect labels must fit inside (viewport minus sheet/padding insets and edge margin).
    private var safeL = Float.NEGATIVE_INFINITY
    private var safeT = Float.NEGATIVE_INFINITY
    private var safeR = Float.POSITIVE_INFINITY
    private var safeB = Float.POSITIVE_INFINITY

    // Lower-start attribution/credits exclusion box inside the visible map rect (allocation-free).
    private var hasExcl = false
    private var exclL = 0f
    private var exclT = 0f
    private var exclR = 0f
    private var exclB = 0f

    fun ensure(n: Int) {
        if (x.size >= n) return
        x = FloatArray(n)
        y = FloatArray(n)
        perspective = FloatArray(n)
        visualDiscRadius = FloatArray(n)
        labelTop = FloatArray(n)
        labelDx = FloatArray(n)
        allowLabel = BooleanArray(n)
        placed = BooleanArray(n)
        visible = BooleanArray(n)
        labeled = BooleanArray(n)
        drawOrder = IntArray(n)
        priorityOrder = IntArray(n)
        placedIcons = IntArray(n)
        collisionRadii = FloatArray(n)
        labelBoxes = FloatArray(n * 4)
    }

    fun clear() {
        for (i in 0 until count) {
            placed[i] = false
            visible[i] = false
            labeled[i] = false
        }
        count = 0
        selectedIndex = -1
        placedIconCount = 0
        labelBoxCount = 0
        drawCount = 0
    }

    fun place(
        n: Int,
        px: DoubleArray,
        labelW: FloatArray,
        labelH: FloatArray,
        selectedIndex: Int,
        tilt: Double,
        focusY: Float,
        width: Int,
        height: Int,
        density: Float,
        groups: IntArray? = null,
        generic: BooleanArray? = null,
        insetLeft: Float = 0f,
        insetTop: Float = 0f,
        insetRight: Float = 0f,
        insetBottom: Float = 0f,
        labelTier: ByteArray? = null,
        avoidCredits: Boolean = true,
        twoLineCredits: Boolean = false,
        rtl: Boolean = false,
        creditWidthPx: Int = 0,
        creditHeightPx: Int = 0,
    ) {
        ensure(n)
        count = n
        val sel = if (selectedIndex in 0 until n) selectedIndex else -1
        this.selectedIndex = sel
        this.labelW = labelW
        this.labelH = labelH
        this.generic = generic
        this.labelTier = labelTier
        placedIconCount = 0
        labelBoxCount = 0
        drawCount = 0
        if (n <= 0) return

        var priorityCount = 0
        if (sel >= 0) priorityOrder[priorityCount++] = sel
        for (i in 0 until n) {
            if (i != sel) priorityOrder[priorityCount++] = i
        }

        val baseRadiusPx = SearchPinsMetrics.DISC_RADIUS_DP * density
        val selRadiusPx = baseRadiusPx * SearchPinsMetrics.SELECTED_SCALE
        val baseCollPx = SearchPinsMetrics.ICON_COLLISION_HALF_DP * density
        val selCollPx = SearchPinsMetrics.SELECTED_COLLISION_HALF_DP * density
        val marginTopPx = SearchPinsMetrics.TITLE_MARGIN_TOP_DP * density
        val margin = SearchPinsMetrics.VIEWPORT_MARGIN_PX
        val hasViewport = width > 0 && height > 0
        val centerFocusY = if (focusY.isFinite()) focusY else height * 0.5f
        if (hasViewport) {
            val edge = SearchPinsMetrics.LABEL_EDGE_DP * density
            val rawL = clampInset(insetLeft, width)
            val rawR = clampInset(insetRight, width)
            val rawT = clampInset(insetTop, height)
            val rawB = clampInset(insetBottom, height)
            safeL = rawL + edge
            safeR = width - rawR - edge
            safeT = rawT + edge
            safeB = height - rawB - edge
            if (avoidCredits && safeR > safeL && safeB > safeT) {
                // The measured chip begins 10dp inside the safe edge. Allow a
                // small extra gap for the white halo around a place name.
                val creditsW =
                    if (creditWidthPx > 0) creditWidthPx + 14f * density
                    else min((safeR - safeL) * 0.72f, SearchPinsMetrics.CREDITS_WIDTH_DP * density)
                val creditsH =
                    if (creditHeightPx > 0) creditHeightPx + 4f * density
                    else
                        (if (twoLineCredits) {
                            SearchPinsMetrics.CREDITS_HEIGHT_2LINE_DP
                        } else {
                            SearchPinsMetrics.CREDITS_HEIGHT_DP
                        }) * density
                exclB = height - rawB
                exclT = exclB - creditsH
                if (rtl) {
                    exclR = width - rawR
                    exclL = exclR - creditsW
                } else {
                    exclL = rawL
                    exclR = rawL + creditsW
                }
                hasExcl = creditsW > 0f && creditsH > 0f
            } else {
                hasExcl = false
            }
        } else {
            safeL = Float.NEGATIVE_INFINITY
            safeT = Float.NEGATIVE_INFINITY
            safeR = Float.POSITIVE_INFINITY
            safeB = Float.POSITIVE_INFINITY
            hasExcl = false
        }

        // Pass 1: Place icons in priority order (selected first, then earlier items).
        for (p in 0 until priorityCount) {
            val i = priorityOrder[p]
            placed[i] = false
            visible[i] = false
            labeled[i] = false
            labelDx[i] = 0f
            allowLabel[i] = true
            val sx = px[i * 2].toFloat()
            val sy = px[i * 2 + 1].toFloat()
            x[i] = sx
            y[i] = sy
            if (!sx.isFinite() || !sy.isFinite()) continue
            if (hasViewport && (sx < -margin || sy < -margin || sx > width + margin || sy > height + margin)) continue
            val k = SearchPinsMetrics.perspective(sy, centerFocusY, height, tilt)
            if (k <= 0f) continue
            perspective[i] = k
            val isSel = i == sel
            val vr = (if (isSel) selRadiusPx else baseRadiusPx) * k
            visualDiscRadius[i] = vr
            labelTop[i] = sy + vr + marginTopPx * k
            val cr = (if (isSel) selCollPx else baseCollPx) * k
            collisionRadii[i] = cr
            if (collidesWithPlacedIcons(sx, sy, cr)) continue
            placed[i] = true
            placedIcons[placedIconCount++] = i
        }

        // Generic captions repeat an identical icon: only keep them while that icon is sparse in view.
        val gen = generic
        val tiers = labelTier
        if (groups != null && groups.size >= n && (tiers != null || gen != null)) {
            for (p in 0 until placedIconCount) {
                val i = placedIcons[p]
                if (i == sel || tierOf(i, tiers, gen) != SearchPinLabelTier.GENERIC) continue
                var sameIcon = 0
                for (q in 0 until placedIconCount) {
                    val j = placedIcons[q]
                    if (groups[j] == groups[i] && discInViewport(j, width, height, hasViewport)) sameIcon++
                }
                allowLabel[i] = sameIcon <= SearchPinsMetrics.GENERIC_LABEL_MAX_SAME_ICON
            }
        }

        // Pass 2: Place single-line titles among placed icons. Priority: selected, then real proper names,
        // then generated operator captions, then generic captions that survived the sparse-icon rule.
        for (sweep in 0..3) {
            for (p in 0 until placedIconCount) {
                val i = placedIcons[p]
                val isSel = i == sel
                val tier = tierOf(i, tiers, gen)
                when (sweep) {
                    0 -> if (!isSel) continue
                    1 -> if (isSel || tier != SearchPinLabelTier.REAL) continue
                    2 -> if (isSel || tier != SearchPinLabelTier.OPERATOR) continue
                    else -> if (isSel || tier != SearchPinLabelTier.GENERIC) continue
                }
                if (!isSel && tier == SearchPinLabelTier.GENERIC && !allowLabel[i]) continue
                val k = perspective[i]
                val w = labelW[i] * k
                val h = labelH[i] * k
                if (w <= 0f || h <= 0f) continue
                placeLabel(
                    i,
                    isSel,
                    mayShift = tier != SearchPinLabelTier.GENERIC,
                    w = w,
                    h = h,
                    k = k,
                    density = density,
                )
            }
        }

        // Pass 3: Viewport visibility and back-to-front drawOrder (selected drawn last/on top).
        if (!hasViewport) return
        for (p in 0 until placedIconCount) {
            val i = placedIcons[p]
            val sx = x[i]
            val discInView = discInViewport(i, width, height, true)
            val labelInView =
                if (labeled[i]) {
                    val k = perspective[i]
                    val hw = labelW[i] * k * 0.5f
                    val lx = sx + labelDx[i]
                    val top = labelTop[i]
                    val h = labelH[i] * k
                    lx + hw > 0f && lx - hw < width && top < height && top + h > 0f
                } else {
                    false
                }
            visible[i] = discInView || labelInView
        }
        for (p in placedIconCount - 1 downTo 0) {
            val i = placedIcons[p]
            if (visible[i]) drawOrder[drawCount++] = i
        }
    }

    private fun clampInset(value: Float, extent: Int): Float =
        if (!value.isFinite() || value <= 0f) 0f else min(value, extent.toFloat())

    private fun tierOf(i: Int, tiers: ByteArray?, gen: BooleanArray?): Byte =
        when {
            tiers != null && i < tiers.size -> tiers[i]
            gen != null && i < gen.size && gen[i] -> SearchPinLabelTier.GENERIC
            else -> SearchPinLabelTier.REAL
        }

    private fun overlapsExclusion(tl: Float, tt: Float, tr: Float, tb: Float): Boolean =
        hasExcl && tl < exclR && tr > exclL && tt < exclB && tb > exclT

    private fun discInViewport(i: Int, width: Int, height: Int, hasViewport: Boolean): Boolean {
        if (!hasViewport) return true
        val vr = visualDiscRadius[i]
        return x[i] + vr > 0f && y[i] + vr > 0f && x[i] - vr < width && y[i] - vr < height
    }

    /**
     * Places pin [i]'s label whole inside the safe rect and clear of the lower-start credits chip:
     * - Below the disc when that fits clear of edges and credits; above it when the bottom edge, sheet or credits chip
     *   is in the way.
     * - Non-generic labels ([mayShift]) may slide sideways while the disc stays under the label; generic captions and
     *   any label that would detach from its disc are dropped instead.
     * - The selected label is never dropped: it prefers a side clear of edges, credits and neighbour discs, and falls
     *   back smoothly when tight.
     */
    private fun placeLabel(i: Int, isSel: Boolean, mayShift: Boolean, w: Float, h: Float, k: Float, density: Float) {
        val sx = x[i]
        val sy = y[i]
        val vr = visualDiscRadius[i]
        val half = w * 0.5f
        val pad = SearchPinsMetrics.LABEL_PAD_DP * density * k
        val gap = SearchPinsMetrics.TITLE_MARGIN_TOP_DP * density * k

        var dx = 0f
        if (safeR <= safeL) {
            if (!isSel) return
        } else {
            val left = sx - half
            val right = sx + half
            if (left < safeL) dx = safeL - left else if (right > safeR) dx = safeR - right
            if (dx != 0f) {
                if (safeR - safeL < w) {
                    if (!isSel) return
                    dx = ((safeL + safeR) * 0.5f - sx).coerceIn(-(half + vr), half + vr)
                } else if (isSel) {
                    dx = dx.coerceIn(-(half + vr), half + vr)
                } else if (!mayShift || abs(dx) > half - SearchPinsMetrics.LABEL_ANCHOR_DP * density * k) {
                    return
                }
            }
        }

        val cx = sx + dx
        val tl = cx - half - pad
        val tr = cx + half + pad
        val belowTop = sy + vr + gap
        val aboveTop = sy - vr - gap - h
        val belowFits = belowTop >= safeT && belowTop + h <= safeB
        val aboveFits = aboveTop >= safeT && aboveTop + h <= safeB
        val belowClear = belowFits && !overlapsExclusion(tl, belowTop - pad, tr, belowTop + h + pad)
        val aboveClear = aboveFits && !overlapsExclusion(tl, aboveTop - pad, tr, aboveTop + h + pad)

        val top =
            if (isSel) {
                when {
                    belowClear && !labelCollidesWithOtherDiscs(i, tl, belowTop - pad, tr, belowTop + h + pad) ->
                        belowTop
                    aboveClear && !labelCollidesWithOtherDiscs(i, tl, aboveTop - pad, tr, aboveTop + h + pad) ->
                        aboveTop
                    belowClear -> belowTop
                    aboveClear -> aboveTop
                    belowFits -> belowTop
                    aboveFits -> aboveTop
                    else -> belowTop
                }
            } else {
                when {
                    belowClear -> belowTop
                    aboveClear -> aboveTop
                    else -> return
                }
            }

        val tt = top - pad
        val tb = top + h + pad
        if (!isSel && (labelCollidesWithOtherDiscs(i, tl, tt, tr, tb) || collidesWithPlacedLabels(tl, tt, tr, tb)))
            return
        labeled[i] = true
        labelDx[i] = dx
        labelTop[i] = top
        insertLabelBox(tl, tt, tr, tb)
    }

    private fun collidesWithPlacedIcons(sx: Float, sy: Float, cr: Float): Boolean {
        for (p in 0 until placedIconCount) {
            val j = placedIcons[p]
            val dx = sx - x[j]
            val dy = sy - y[j]
            val minDist = cr + collisionRadii[j]
            if (dx * dx + dy * dy < minDist * minDist) return true
        }
        return false
    }

    private fun labelCollidesWithOtherDiscs(owner: Int, tl: Float, tt: Float, tr: Float, tb: Float): Boolean {
        for (p in 0 until placedIconCount) {
            val j = placedIcons[p]
            if (j == owner) continue
            val vr = visualDiscRadius[j]
            val cx = x[j]
            val cy = y[j]
            if (tl < cx + vr && tr > cx - vr && tt < cy + vr && tb > cy - vr) return true
        }
        return false
    }

    private fun collidesWithPlacedLabels(tl: Float, tt: Float, tr: Float, tb: Float): Boolean {
        var idx = 0
        val end = labelBoxCount * 4
        while (idx < end) {
            if (
                tl < labelBoxes[idx + 2] && tr > labelBoxes[idx] && tt < labelBoxes[idx + 3] && tb > labelBoxes[idx + 1]
            ) {
                return true
            }
            idx += 4
        }
        return false
    }

    private fun insertLabelBox(tl: Float, tt: Float, tr: Float, tb: Float) {
        val idx = labelBoxCount * 4
        if (idx + 4 > labelBoxes.size) labelBoxes = labelBoxes.copyOf(max(8, labelBoxes.size * 2))
        labelBoxes[idx] = tl
        labelBoxes[idx + 1] = tt
        labelBoxes[idx + 2] = tr
        labelBoxes[idx + 3] = tb
        labelBoxCount++
    }

    /**
     * Resolves the visible pin at `(qx, qy)` in pixels with [padding] px touch margin:
     * - Tier 0: direct round disc hit (`selected` wins if its top-drawn disc is hit; otherwise nearest disc centre,
     *   tie-breaking to earlier list items).
     * - Tier 1: direct shown-label hit (`selected` first, then nearest centre / earlier item).
     * - Tier 2: padded margin hit (`<= padding` outside disc or shown label), nearest edge distance, tie-breaking to
     *   `selected` then earlier list items.
     */
    fun hit(qx: Float, qy: Float, padding: Float): Int {
        if (!qx.isFinite() || !qy.isFinite() || drawCount == 0) return -1
        val pad = max(0f, padding)
        var bestPin = -1
        var bestTier = Int.MAX_VALUE
        var bestMetric = Float.MAX_VALUE

        for (p in 0 until placedIconCount) {
            val i = placedIcons[p]
            if (!visible[i]) continue
            val sx = x[i]
            val sy = y[i]
            val vr = visualDiscRadius[i]
            val centerDist = hypot(qx - sx, qy - sy)
            val isSel = i == selectedIndex

            if (centerDist <= vr) {
                val metric = if (isSel) -1f else centerDist
                if (0 < bestTier || metric < bestMetric - TIE_EPS_PX) {
                    bestTier = 0
                    bestMetric = metric
                    bestPin = i
                }
                continue
            }

            var labelEdgeDist = Float.MAX_VALUE
            if (labeled[i]) {
                val k = perspective[i]
                val hw = labelW[i] * k * 0.5f
                val lx = sx + labelDx[i]
                val top = labelTop[i]
                val bottom = top + labelH[i] * k
                val dx = max(0f, abs(qx - lx) - hw)
                val dy =
                    when {
                        qy < top -> top - qy
                        qy > bottom -> qy - bottom
                        else -> 0f
                    }
                if (dx == 0f && dy == 0f) {
                    if (bestTier > 0) {
                        val metric = if (isSel) -1f else hypot(qx - lx, qy - (top + bottom) * 0.5f)
                        if (1 < bestTier || metric < bestMetric - TIE_EPS_PX) {
                            bestTier = 1
                            bestMetric = metric
                            bestPin = i
                        }
                    }
                    continue
                }
                labelEdgeDist = hypot(dx, dy)
            }

            if (pad > 0f && bestTier >= 2) {
                val discEdgeDist = centerDist - vr
                val edgeDist = min(discEdgeDist, labelEdgeDist)
                if (edgeDist <= pad && (2 < bestTier || edgeDist < bestMetric - TIE_EPS_PX)) {
                    bestTier = 2
                    bestMetric = edgeDist
                    bestPin = i
                }
            }
        }
        return bestPin
    }

    private companion object {
        const val TIE_EPS_PX = 0.5f
    }
}
