package app.omniroute.santiago.search

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.Crossfade
import androidx.compose.animation.animateContentSize
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.VisibilityThreshold
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyItemScope
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.State
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.draw.scale
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.layout.findRootCoordinates
import androidx.compose.ui.layout.layout
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTag
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import app.omniroute.santiago.Locate
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.community.CommunityLaunch
import app.omniroute.santiago.community.searchCommunity
import app.omniroute.santiago.isStation
import app.omniroute.santiago.map.VehicleLineResults
import app.omniroute.santiago.places.OpenState
import app.omniroute.santiago.places.localizedPlaceTitle
import app.omniroute.santiago.places.swissNow
import app.omniroute.santiago.rendering.glass.GlassKind
import app.omniroute.santiago.sharing.shareFrom
import app.omniroute.santiago.sharing.shareTo
import app.omniroute.santiago.storage.Recent
import app.omniroute.santiago.storage.SavedPlace
import app.omniroute.santiago.storage.SavedTrip
import app.omniroute.santiago.ui.ClearHistoryDialog
import app.omniroute.santiago.ui.HistoryUndoBar
import app.omniroute.santiago.ui.HistoryUndoExpiry
import app.omniroute.santiago.ui.LocalGlassLight
import app.omniroute.santiago.ui.LocalLiquidGlassEnabled
import app.omniroute.santiago.ui.RemoveJourneyDialog
import app.omniroute.santiago.ui.SEARCH_PANE_RADIUS
import app.omniroute.santiago.ui.SantiagoMotion
import app.omniroute.santiago.ui.SearchShellState
import app.omniroute.santiago.ui.coverPaneGlass
import app.omniroute.santiago.ui.currentTranslationSnapshot
import app.omniroute.santiago.ui.displayName
import app.omniroute.santiago.ui.formatted
import app.omniroute.santiago.ui.glass.LiquidGlassTokens
import app.omniroute.santiago.ui.glass.LocalGlassExitGroup
import app.omniroute.santiago.ui.glass.liquidGlassSurface
import app.omniroute.santiago.ui.isReducedMotion
import app.omniroute.santiago.ui.searchPaneSurface
import app.omniroute.santiago.ui.searchShellHeader
import app.omniroute.santiago.ui.searchShellPane
import app.omniroute.santiago.ui.tr
import java.util.Locale
import kante.v1.Place
import kante.v1.PlaceKind
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.isActive
import kotlinx.coroutines.withContext

private const val COLLAPSED_RESULTS = 5

/** An answer that takes longer than this no longer keeps the card at the height it had before. */
private const val PANE_HOLD_MS = 2_000L
internal const val SEARCH_HEADER_SURFACE_TAG = "search-header-surface"
internal const val SEARCH_HEADER_WORD_TAG = "search-header-word"
internal const val SEARCH_RESULTS_SURFACE_TAG = "search-results-surface"

/**
 * Search claims live glass from the map only while opt-in Liquid Glass is on, this Search panel is the active
 * top-of-map page (not replaced by a category sheet or 3D terrain), and its surface has [settled] in its place.
 */
internal fun searchHeaderLiveBackdrop(
    glassEnabled: Boolean,
    activeSearchPanel: Boolean,
    terrainOpen: Boolean,
    settled: Boolean,
): Boolean = glassEnabled && activeSearchPanel && !terrainOpen && settled

/**
 * Whether the pin and trip actions stand on a row of their own. Decided by the width, the text size and the kind of
 * search, never by what is typed: room for the Clear button is always set aside, so no keystroke moves a row.
 */
internal fun searchHeaderStacked(availableWidthDp: Float, fontScale: Float, role: String?): Boolean {
    if (role != null) return false
    val field = availableWidthDp - 4f * 48f - 2f * HEADER_ROW_INSET_DP
    return field < 136f * fontScale.coerceAtLeast(1f)
}

/**
 * The results pane gets real glass while it is a small, resting card (the keyboard is up and nothing is typed). While
 * answers come and go it resizes with every keystroke, and a tall one would blur most of the screen: both keep the
 * matching frosted look instead.
 */
internal fun searchPaneLiveBackdrop(headerLive: Boolean, resting: Boolean, compact: Boolean): Boolean =
    headerLive && resting && compact

/** Whether the pane is small enough for live glass, with a margin so that a size near the limit does not flicker. */
internal fun searchPaneCompact(before: Boolean, paneArea: Float, windowArea: Float): Boolean =
    windowArea > 0f && paneArea > 0f && paneArea / windowArea <= if (before) 0.52f else 0.45f

/**
 * The size of a compact action's word that is [widthDp] wide at [wantedDp]: it grows with the text size until it fills
 * the chip. Null where only a word too small to read would fit.
 */
internal fun compactWordSize(wantedDp: Float, widthDp: Float): Float? {
    val fitted = if (widthDp > COMPACT_WORD_ROOM_DP) wantedDp * COMPACT_WORD_ROOM_DP / widthDp else wantedDp
    return fitted.takeIf { it >= COMPACT_WORD_MIN_DP }
}

/** The room for the word in a chip 42 dp wide. */
internal const val COMPACT_WORD_ROOM_DP = 36f
internal const val COMPACT_WORD_MIN_DP = 11f

/** The most that still leaves the glyph its place above, in a row that stays 48 dp. */
internal const val COMPACT_WORD_MAX_DP = 14f

private const val HEADER_ROW_INSET_DP = 2f

/** Where the planner's field text starts, from the edge of its bar (`TripRow`). */
private const val PLANNER_FIELD_START_DP = 46f

/** How much of the frosted body stays over the live glass under results: they are read, not glanced at. */
private const val PANE_BODY = 0.62f
private const val STACKED_HEADER_BODY = 0.34f

/**
 * Pairs the pinned `Saved` chip onto the same line as the horizontally scrolling starred favorites whenever width
 * comfortably accommodates both without squeezing 48dp touch targets. At large font scales on compact widths, falls
 * back to placing `Saved` in the primary wrapping row so both `Saved` and favorites keep full width.
 */
internal fun shouldPairSavedWithFavorites(
    hasFavorites: Boolean,
    availableWidthDp: Float,
    fontScale: Float,
): Boolean {
    if (!hasFavorites) return false
    val scale = fontScale.coerceAtLeast(1f)
    return availableWidthDp >= 260f * scale
}

private val SHORT_DAYS = listOf("Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun")
private val NEWCOMER_KEYS =
    setOf(
        "Town halls & migration offices",
        "Language courses",
        "Supermarkets",
        "Pharmacies",
        "Doctors",
        "Post offices",
    )

/** Lives beside the pages, so that it also knows of a network that came back while a place covered the search. */
@Composable
internal fun RetrySearchWhenBackOnline(model: Planner, inSight: Boolean) {
    val again = inSight && model.searchWaitsForNetwork
    LaunchedEffect(again) { if (again) model.searchAgain++ }
}

/** Retain the list while a place covers it and freeze its last results for the exit animation. */
internal data class CategoryPage(val category: Category, val list: LazyListState, val results: SearchResults?)

@Composable
internal fun rememberCategoryPage(model: Planner): CategoryPage? {
    val category = model.category ?: return null
    val list = remember(category, model.searchArea, model.searchAttempt) { LazyListState() }
    return CategoryPage(category, list, model.searchReply)
}

/**
 * Search over the map, or the list of a category in a sheet. [shell] moves the page in and out together with the
 * planner's bar; [plated] says that the map's workspace draws the header's surface for it. [pageAbove]: a page is still
 * on its way off Search, so the keyboard does not come up by itself yet.
 */
@Composable
internal fun SearchScreen(
    model: Planner,
    search: Panel.Search,
    modifier: Modifier = Modifier,
    category: Category? = model.category,
    page: CategoryPage? = null,
    shell: SearchShellState? = null,
    plated: Boolean = false,
    pageAbove: Boolean = false,
) {
    val context = LocalContext.current
    val appContext = remember(context) { context.applicationContext }
    val keyboard = LocalSoftwareKeyboardController.current
    val focus = remember { FocusRequester() }
    val list = page?.list ?: rememberLazyListState()
    val dark = MaterialTheme.colorScheme.surface.luminance() < 0.5f
    val glass = LocalLiquidGlassEnabled.current
    val glassLight = LocalGlassLight.current
    // Sheets and dialogs are the app's own surfaces; only what floats over the map takes the tone of the glass.
    val themePalette = remember(dark) { searchPalette(dark) }
    val palette =
        remember(themePalette, glass, glassLight, category == null) {
            if (glass && category == null)
                liquidGlassSearchPalette(searchPalette(dark = !glassLight), light = glassLight)
            else themePalette
        }
    val reducedMotion = isReducedMotion

    val headerLiveBackdrop =
        searchHeaderLiveBackdrop(
            glassEnabled = glass,
            activeSearchPanel = model.panel == search && model.category == null,
            terrainOpen = model.terrainOpen,
            settled = shell == null || shell.settledOpen,
        )

    val cat = category
    val query = model.query
    var text by remember(cat, search) { mutableStateOf(TextFieldValue(query, TextRange(query.length))) }
    LaunchedEffect(query) {
        if (query != text.text) {
            text = TextFieldValue(query, TextRange(query.length))
        }
    }

    val empty = query.isBlank() && cat == null
    // Both follow the text in the frame that shows it, which is before its request has started.
    val waiting = model.searchWaiting
    val results =
        if (page == null) {
            remember(model, model.searchReply, query, model.searchArea, model.category, waiting) {
                model.replyInSight()
            }
        } else page.results
    val library = model.library
    val prefs = model.settings.prefs
    val addons = model.settings.addons
    val language = currentTranslationSnapshot().language
    val endpoint = search.start || search.role != null

    var allCategories by remember(search) { mutableStateOf(false) }
    var allSavedTrips by remember(search) { mutableStateOf(false) }
    var resultsExpanded by remember(query, model.searchArea) { mutableStateOf(false) }
    var confirmClearHistory by remember { mutableStateOf(false) }
    var removeTrip by remember { mutableStateOf<SavedTrip?>(null) }

    HistoryUndoExpiry(library)
    val visibleRecents = library.recents

    val shownResults = results?.items.orEmpty()

    val matchedTypedCategory =
        remember(model.categories, query, cat) {
            if (cat != null || query.length < 2) null else matchCategory(model.categories, query)
        }

    val (saved, typedHistory) =
        remember(
            library.places,
            visibleRecents,
            query,
            shownResults,
            prefs.searchHistory,
            cat,
            search.role,
            matchedTypedCategory,
            endpoint,
        ) {
            val history =
                if (!prefs.searchHistory || search.role != null || cat != null) emptyList()
                else
                    visibleRecents.filterNot {
                        it.category != null && (endpoint || it.category == matchedTypedCategory?.id)
                    }
            suggestions(
                query,
                shownResults,
                if (cat == null) library.places else emptyList(),
                history,
                System.currentTimeMillis(),
            )
        }

    val suggested =
        remember(model.categories, query, cat, results?.category, endpoint) {
            if (cat != null || endpoint || results?.category != null || query.length < 3) emptyList()
            else suggestCategories(model.categories, query)
        }

    val addonTyped =
        remember(addons, query, cat, endpoint) {
            if (cat != null || endpoint || query.length < 3) null else addonForText(addons, query)
        }

    // Compute categories only when the empty search home is actually visible, never when opening a category sheet.
    val hour = remember(empty) { if (empty) swissHour(System.currentTimeMillis()) else 12 }
    val forYou =
        remember(empty, model.categories, addons, prefs.newcomer, hour, endpoint) {
            if (!empty) ForYou(emptyList(), emptyList())
            else {
                val all = categoriesForYou(model.categories, addons, prefs.newcomer, hour)
                if (!endpoint) all else ForYou(all.first.filterIsInstance<ExploreItem.Places>(), all.rest)
            }
        }

    // Community map places & events while typing: skipped for category/coordinate queries so we never
    // trigger a redundant 16-tile map-places + events.json scan alongside Kante's lookup.
    // When offline, lookup() already included bundled map places so only events need querying.
    val trimmedQuery = query.trim()
    val offlineResults = results?.offline == true
    // The notice comes in above what is there already: a list at its top stays there and shows it.
    DisposableEffect(offlineResults) {
        if (offlineResults && list.firstVisibleItemIndex == 0 && list.firstVisibleItemScrollOffset == 0)
            list.requestScrollToItem(0)
        onDispose {}
    }
    val skipCommunity =
        cat != null ||
            results?.category != null ||
            matchedTypedCategory != null ||
            trimmedQuery.length < 3 ||
            parseCoordinate(trimmedQuery) != null
    val wantEvents = addons["events"] == true
    val wantPlaces = addons["places"] == true && !offlineResults
    val nearbyFound by
        produceState<Pair<String, List<Place>>?>(
            null,
            trimmedQuery,
            skipCommunity,
            wantEvents,
            wantPlaces,
            model.searchNear,
            model.searchArea,
        ) {
            value = null
            if (!skipCommunity && (wantEvents || wantPlaces)) {
                delay(260)
                val area = model.searchArea
                val near = model.searchNear ?: model.center
                value =
                    trimmedQuery to
                        withContext(Dispatchers.Default) {
                            searchCommunity(appContext, trimmedQuery, near, 8)
                                .filter { p ->
                                    val isEvent = p.id.startsWith("ev:")
                                    (if (isEvent) wantEvents else wantPlaces) && (area == null || area.holds(p))
                                }
                                .also { prewarmPlaceFacts(it, swissNow()) }
                        }
            }
        }
    // Places found for an older text go with that text, not one frame later.
    val nearby = nearbyFound?.takeIf { it.first == trimmedQuery }?.second.orEmpty()

    // Swisstopo fallback while the engine is out: strictly opt-in for the typed query alone.
    var swisstopoAsked by remember(query, model.searchArea, model.searchAttempt, language, cat) { mutableIntStateOf(0) }
    val swisstopoState by
        produceState<SwisstopoState>(
            SwisstopoState.Idle,
            swisstopoAsked,
            query,
            model.searchArea,
            language,
        ) {
            if (swisstopoAsked == 0) {
                value = SwisstopoState.Idle
                return@produceState
            }
            value = SwisstopoState.Busy
            value =
                try {
                    val items =
                        withContext(Dispatchers.IO) {
                            searchSwisstopo(query, language, model.searchArea)
                        }
                    SwisstopoState.Done(items)
                } catch (e: CancellationException) {
                    throw e
                } catch (_: Exception) {
                    SwisstopoState.Failed
                }
        }
    val swisstopo = if (swisstopoAsked == 0) SwisstopoState.Idle else swisstopoState

    val fromSwisstopo =
        remember(swisstopo, shownResults, saved) {
            val raw = (swisstopo as? SwisstopoState.Done)?.items.orEmpty()
            if (raw.isEmpty()) emptyList()
            else
                raw.filter { p ->
                    shownResults.none { sameSearchPlace(it, p) } && saved.none { sameSearchPlace(it.place, p) }
                }
        }
    val dedupedNearby =
        remember(nearby, shownResults, saved, fromSwisstopo) {
            if (nearby.isEmpty()) emptyList()
            else
                distinctPlaces(nearby).filter { p ->
                    shownResults.none { sameSearchPlace(it, p) } &&
                        saved.none { sameSearchPlace(it.place, p) } &&
                        fromSwisstopo.none { sameSearchPlace(it, p) }
                }
        }

    // Minute-quantized ticker for opening-hours badges: only active while at least one displayed place has hours.
    val visibleSource =
        remember(shownResults, cat, resultsExpanded) {
            if (cat != null || resultsExpanded || shownResults.size <= COLLAPSED_RESULTS) shownResults
            else shownResults.take(COLLAPSED_RESULTS)
        }
    val hasOpeningHours =
        remember(visibleSource, fromSwisstopo, dedupedNearby) {
            visibleSource.any { it.hasInfo() && it.info.openingHours.isNotBlank() } ||
                fromSwisstopo.any { it.hasInfo() && it.info.openingHours.isNotBlank() } ||
                dedupedNearby.any { it.hasInfo() && it.info.openingHours.isNotBlank() }
        }
    val minuteTick by rememberOpeningHoursMinuteTick(active = hasOpeningHours)

    // Off-main-thread preparation of visible place rows (localized titles/kinds, opening hours, distances, badges,
    // saved state).
    val preparedResults = rememberPreparedRows("res", visibleSource, library.places, language, palette, minuteTick)
    val preparedSwisstopo = rememberPreparedRows("sw", fromSwisstopo, library.places, language, palette, minuteTick)
    val preparedNearby = rememberPreparedRows("nb", dedupedNearby, library.places, language, palette, minuteTick)
    val placeDestCount = remember(shownResults) { shownResults.count(::isPlaceDestination) }

    val pane = remember { ResultsPane() }
    val typedRows =
        remember(suggested, saved, typedHistory, preparedSwisstopo, preparedResults, preparedNearby) {
            buildSet<Any> {
                suggested.mapTo(this) { "sug:${it.id}" }
                saved.mapTo(this) { "saved:${it.id}" }
                typedHistory.mapTo(this) { "thist:${it.id}" }
                for (rows in listOf(preparedSwisstopo, preparedResults, preparedNearby)) rows.mapTo(this) { it.key }
            }
        }
    val rowsJoin = pane.joins(typedRows)
    // The card waits for its answer at the height it has. That ends with the answer, or when none comes for long.
    val searching = waiting && !empty
    var holding by remember(query, searching) { mutableStateOf(searching) }
    LaunchedEffect(query, searching) {
        if (searching) {
            delay(PANE_HOLD_MS)
            holding = false
        }
    }

    val (recentEmpty, frequentEmpty) =
        remember(empty, prefs.searchHistory, visibleRecents, library.places, search.start) {
            if (!empty || !prefs.searchHistory || visibleRecents.isEmpty()) {
                emptyList<Recent>() to emptyList<Recent>()
            } else {
                val nowMs = System.currentTimeMillis()
                val unsaved = visibleRecents.filter { rec ->
                    if (search.start && rec.origin != null) return@filter false
                    val onlyDest = rec.destination?.takeIf { rec.origin == null }
                    onlyDest == null || library.places.none { sameSearchPlace(it.place, onlyDest) }
                }
                val recent = unsaved.take(4)
                val frequent =
                    unsaved.drop(4).filter { it.score >= 1.5 }.sortedByDescending { it.weight(nowMs) }.take(3)
                recent to frequent
            }
        }
    val (newcomerItems, nearbyItems) =
        remember(forYou, allCategories, prefs.newcomer, endpoint) {
            val shownExplore = if (allCategories) forYou.all else forYou.first
            val newcomer =
                if (prefs.newcomer && !endpoint) {
                    shownExplore.filter { it.label in NEWCOMER_KEYS }
                } else emptyList()
            val nearbyCats =
                if (newcomer.isEmpty()) shownExplore else shownExplore.filterNot { it.label in NEWCOMER_KEYS }
            newcomer to nearbyCats
        }

    fun openAddon(item: ExploreItem.Addon) {
        keyboard?.hide()
        SearchFill.clear()
        if (item == LANGUAGE_COURSES) CommunityLaunch.openLanguageCourses() else CommunityLaunch.clear()
        model.back()
        model.push(Panel.Addon(item.addon))
    }

    fun explore(item: ExploreItem) {
        keyboard?.hide()
        SearchFill.clear()
        when (item) {
            is ExploreItem.Places -> model.showCategory(item.category)
            is ExploreItem.Addon -> openAddon(item)
        }
    }

    fun choose(place: Place) {
        keyboard?.hide()
        SearchFill.clear()
        model.choose(place, search.start, search.role)
    }

    fun selectResult(row: PreparedPlaceRow) {
        keyboard?.hide()
        if (!search.start && search.role == null && row.isPlaceDest) {
            model.show(row.place)
        } else {
            choose(row.place)
        }
    }

    fun setText(value: String) {
        val clipped = value.take(200)
        text = TextFieldValue(clipped, TextRange(clipped.length))
        if (model.query != clipped) {
            model.query = clipped
            model.searchArea = null
        }
    }

    fun fill(place: Place, fillTitle: String = place.name, kept: Boolean = false) {
        val address = place.kind == PlaceKind.PLACE_KIND_ADDRESS
        val next = fillText(fillTitle, address, query)
        val where = if (kept) null else placeOf(address, place.detail)
        if (address && where != null && next.trim() != place.name.trim()) {
            SearchFill.street = next.trim()
            SearchFill.place = where
        } else {
            SearchFill.clear()
        }
        setText(next)
        runCatching { focus.requestFocus() }
    }

    fun enter() {
        keyboard?.hide()
        if (cat != null) return
        val top = shownResults.firstOrNull()
        when {
            saved.isNotEmpty() -> choose(saved.first().place)
            addonTyped != null && addonTyped.namedBy(query) -> openAddon(addonTyped)
            !waiting && top != null && (shownResults.size == 1 || nameFit(top.name, query) == 0) -> choose(top)
            !waiting && typedHistory.isNotEmpty() -> model.startFromHistory(typedHistory.first())
            matchedTypedCategory != null && !endpoint -> {
                SearchFill.clear()
                model.showCategory(matchedTypedCategory)
            }
        }
    }

    fun dismiss() {
        keyboard?.hide()
        SearchFill.clear()
        if (cat == null) {
            model.back()
        } else {
            model.closeCategory()
        }
    }

    fun searchThisArea() {
        model.searchNear = model.center
        model.searchArea = model.bounds
        model.searchAttempt++
    }

    fun openPlacesOnMap() {
        keyboard?.hide()
        SearchFill.clear()
        val matched = results?.category ?: matchedTypedCategory
        if (matched != null) {
            model.showCategory(matched)
        } else {
            val trimmed = query.trim()
            if (trimmed.isNotEmpty()) {
                val destPlaces = shownResults.filter(::isPlaceDestination)
                val synthetic = Category("“$trimmed”", listOf(trimmed), emptyList())
                model.showNamedPlaces(synthetic, destPlaces)
            }
        }
    }

    // Defer focus by one rendered frame on cold open so the search card paints smoothly before IME slides up.
    val covered = rememberUpdatedState(pageAbove)
    LaunchedEffect(cat == null, search) {
        if (cat == null) {
            withFrameNanos {}
            snapshotFlow { covered.value }.first { !it }
            runCatching { focus.requestFocus() }
        } else {
            keyboard?.hide()
        }
    }

    LaunchedEffect(query, cat, search, model.searchArea, model.searchAttempt) {
        if (page == null && (list.firstVisibleItemIndex != 0 || list.firstVisibleItemScrollOffset != 0))
            list.scrollToItem(0)
    }

    DisposableEffect(Unit) { onDispose { SearchFill.clear() } }
    LaunchedEffect(list.isScrollInProgress) { if (list.isScrollInProgress) keyboard?.hide() }

    // Debounced polite live-region result announcement (matches web ANNOUNCE_MS = 900).
    var announcement by remember { mutableStateOf("") }
    val countAnnounced = shownResults.size + saved.size + fromSwisstopo.size + dedupedNearby.size
    val noResultsLabel = tr("No results")
    val resultsTemplate = tr(if (countAnnounced == 1) "{1} place" else "{1} places")
    LaunchedEffect(empty, cat, waiting, results, countAnnounced, noResultsLabel, resultsTemplate) {
        if (empty || waiting || results == null) {
            announcement = ""
        } else {
            delay(900)
            announcement =
                if (countAnnounced == 0) noResultsLabel else resultsTemplate.replace("{1}", countAnnounced.toString())
        }
    }

    if (cat != null) {
        CategoryPlaceSheet(
            category = cat,
            results = results,
            rows = preparedResults,
            busy = waiting,
            list = list,
            palette = palette,
            reducedMotion = reducedMotion,
            pickingRole = search.role != null,
            announcement = announcement,
            onSearchArea = ::searchThisArea,
            onRetry = { model.searchAttempt++ },
            onClose = ::dismiss,
            onSelectPlace = { row ->
                if (endpoint) choose(row.place) else model.show(row.place)
            },
            modifier = modifier,
        )
        return
    }

    val placeholderKey =
        when (search.role) {
            "home" -> "Search for your home"
            "work" -> "Search for your work"
            null ->
                when {
                    search.start -> if (model.origin != null) "Starting point" else "Your location"
                    model.origin != null || model.onboard != null -> "Where to?"
                    else -> "Search places"
                }
            else -> "Add a place"
        }

    Column(
        modifier = modifier.fillMaxSize(),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        if (announcement.isNotEmpty()) {
            Box(
                Modifier.size(0.dp).semantics {
                    liveRegion = LiveRegionMode.Polite
                    contentDescription = announcement
                },
            )
        }

        Column(
            modifier = Modifier.widthIn(max = 560.dp).fillMaxSize().padding(horizontal = 12.dp),
        ) {
            SearchHeaderBar(
                text = text,
                onTextChange = { next ->
                    val normalized =
                        if (next.text.length <= 200) next
                        else {
                            val clipped = next.text.take(200)
                            next.copy(
                                text = clipped,
                                selection =
                                    TextRange(
                                        next.selection.start.coerceAtMost(clipped.length),
                                        next.selection.end.coerceAtMost(clipped.length),
                                    ),
                            )
                        }
                    val changed = normalized.text != model.query
                    text = normalized
                    if (changed) {
                        model.query = normalized.text
                        model.searchArea = null
                    }
                },
                placeholder = tr(placeholderKey),
                search = search,
                hasOrigin = model.origin != null,
                hasDestination = model.destination != null,
                busy = waiting,
                palette = palette,
                reducedMotion = reducedMotion,
                focusRequester = focus,
                onBack = ::dismiss,
                onPinTap = {
                    keyboard?.hide()
                    SearchFill.clear()
                    model.chooseOnMap(search)
                },
                onClear = {
                    SearchFill.clear()
                    setText("")
                    runCatching { focus.requestFocus() }
                },
                onTripAction = {
                    SearchFill.clear()
                    when {
                        !search.start && model.destination == null -> model.search(start = true)
                        search.start && model.destination != null && model.origin != null -> {
                            keyboard?.hide()
                            model.back()
                            model.swap()
                        }
                        !search.start && model.destination != null -> {
                            keyboard?.hide()
                            model.back()
                            model.swap()
                        }
                        else -> model.search(start = false)
                    }
                },
                onEnter = ::enter,
                liveBackdrop = headerLiveBackdrop,
                shell = shell,
                plated = plated,
            )

            var paneCompact by remember { mutableStateOf(false) }
            val paneLive = searchPaneLiveBackdrop(headerLiveBackdrop, resting = empty, compact = paneCompact)
            CompositionLocalProvider(LocalGlassExitGroup provides shell?.paneGlass) {
                Surface(
                    modifier =
                        Modifier.fillMaxWidth()
                            .weight(1f, fill = false)
                            .padding(bottom = 8.dp)
                            .then(if (shell != null) Modifier.searchShellPane(shell) else Modifier)
                            .onGloballyPositioned { at ->
                                val window = at.findRootCoordinates().size
                                paneCompact =
                                    searchPaneCompact(
                                        before = paneCompact,
                                        paneArea = at.size.width.toFloat() * at.size.height,
                                        windowArea = window.width.toFloat() * window.height,
                                    )
                            }
                            .then(if (shell != null) Modifier.coverPaneGlass(shell, live = paneLive) else Modifier)
                            // Typed rows are read against the names on the map: they stand on the nearly opaque look.
                            .searchPaneSurface(shell, live = paneLive, minBody = PANE_BODY, dense = !empty)
                            .testTag(SEARCH_RESULTS_SURFACE_TAG),
                    shape = RoundedCornerShape(SEARCH_PANE_RADIUS),
                    color = if (glass) Color.Transparent else palette.barBg,
                    shadowElevation = if (glass) 0.dp else 5.dp,
                    tonalElevation = 0.dp,
                    border = if (glass) null else BorderStroke(0.5.dp, palette.hair),
                ) {
                    PaneInk(palette, glass) {
                        LazyColumn(
                            state = list,
                            // Inside the surface: the pane follows its rows, and its shadow is not clipped away.
                            modifier =
                                Modifier.fillMaxWidth()
                                    .then(
                                        if (reducedMotion) Modifier
                                        else
                                            Modifier.animateContentSize(
                                                spring(
                                                    dampingRatio = 1f,
                                                    stiffness = 700f,
                                                    visibilityThreshold = IntSize.VisibilityThreshold,
                                                ),
                                            ),
                                    )
                                    .keepHeight(pane, holding),
                            contentPadding = PaddingValues(vertical = 2.dp),
                        ) {
                            if (empty) {
                                if (search.role != null) {
                                    item(key = "role-head") {
                                        RoleSettingHeader(
                                            role = search.role,
                                            currentLabel =
                                                if (search.role == "fav") null
                                                else library.places.firstOrNull { it.role == search.role }?.place?.name,
                                            palette = palette,
                                            onCancel = ::dismiss,
                                        )
                                    }
                                    item(key = "role-pick-map") {
                                        SearchActionRow(
                                            badge = SearchBadgeSpec(palette.tang, 0xFFFFFFFFL, SearchGlyphs.PIN),
                                            title = tr("Pick a spot on the map"),
                                            subtitle = "",
                                            palette = palette,
                                            reducedMotion = reducedMotion,
                                            showTopHairline = true,
                                            onClick = {
                                                keyboard?.hide()
                                                model.chooseOnMap(search)
                                            },
                                        )
                                    }
                                } else {
                                    item(key = "saved-chips") {
                                        SavedChipsStrip(
                                            start = search.start,
                                            places = library.places,
                                            palette = palette,
                                            reducedMotion = reducedMotion,
                                            onLocateStart = {
                                                keyboard?.hide()
                                                model.locate(Locate.Start)
                                            },
                                            onOnboard = {
                                                keyboard?.hide()
                                                model.back()
                                                model.push(Panel.Onboard)
                                            },
                                            onRoleTap = { role, existing ->
                                                if (existing == null) model.search(search.start, role = role)
                                                else choose(existing.place)
                                            },
                                            onFavoriteTap = { fav -> choose(fav.place) },
                                            onOpenSaved = {
                                                keyboard?.hide()
                                                model.push(Panel.Saved)
                                            },
                                            onDepartures =
                                                if (!search.start) {
                                                    {
                                                        keyboard?.hide()
                                                        model.back()
                                                        model.launchDepartures()
                                                    }
                                                } else null,
                                            tripsCount = library.trips.size,
                                        )
                                    }

                                    if (!search.start && library.trips.isNotEmpty()) {
                                        // Show one saved journey alongside recents while collapsed so both Saved
                                        // journeys
                                        // and at least one Recent stay visible above the keyboard on 360dp screens.
                                        val collapsedTripLimit = if (recentEmpty.isNotEmpty()) 1 else 3
                                        val shownTrips =
                                            if (allSavedTrips) library.trips else library.trips.take(collapsedTripLimit)
                                        item(key = "trips-head") {
                                            SearchSectionHeader(
                                                title = tr("Saved journeys"),
                                                palette = palette,
                                                actionLabel =
                                                    if (library.trips.size > collapsedTripLimit) {
                                                        tr(if (allSavedTrips) "Show fewer" else "Show all")
                                                    } else null,
                                                onAction = { allSavedTrips = !allSavedTrips },
                                            )
                                        }
                                        settlingItems(reducedMotion, shownTrips, key = { _, t -> "trip:${t.id}" }) {
                                            idx,
                                            trip ->
                                            SavedTripRow(
                                                trip = trip,
                                                palette = palette,
                                                reducedMotion = reducedMotion,
                                                showTopHairline = idx > 0,
                                                onOpen = {
                                                    keyboard?.hide()
                                                    model.openShared(trip.share)
                                                },
                                                onRemove = { removeTrip = trip },
                                            )
                                        }
                                    }

                                    if (recentEmpty.isNotEmpty()) {
                                        item(key = "recent-head") {
                                            RecentSectionHeader(
                                                palette = palette,
                                                onClearAll = { confirmClearHistory = true },
                                            )
                                        }
                                        settlingItems(reducedMotion, recentEmpty, key = { _, r -> "rec:${r.id}" }) {
                                            idx,
                                            rec ->
                                            HistoryRow(
                                                rec = rec,
                                                language = language,
                                                palette = palette,
                                                reducedMotion = reducedMotion,
                                                showTopHairline = idx > 0,
                                                onOpen = {
                                                    keyboard?.hide()
                                                    model.startFromHistory(rec)
                                                },
                                                onRemove = { library.forget(rec.id) },
                                            )
                                        }
                                    }

                                    if (frequentEmpty.isNotEmpty()) {
                                        item(key = "frequent-head") {
                                            SearchSectionHeader(title = tr("Frequent"), palette = palette)
                                        }
                                        settlingItems(reducedMotion, frequentEmpty, key = { _, r -> "freq:${r.id}" }) {
                                            idx,
                                            rec ->
                                            HistoryRow(
                                                rec = rec,
                                                language = language,
                                                palette = palette,
                                                reducedMotion = reducedMotion,
                                                showTopHairline = idx > 0,
                                                onOpen = {
                                                    keyboard?.hide()
                                                    model.startFromHistory(rec)
                                                },
                                                onRemove = { library.forget(rec.id) },
                                            )
                                        }
                                    }

                                    if (forYou.all.isNotEmpty()) {
                                        if (newcomerItems.isNotEmpty()) {
                                            item(key = "newcomer-head") {
                                                SearchSectionHeader(title = tr("New to Switzerland"), palette = palette)
                                            }
                                            item(key = "newcomer-chips") {
                                                CategoryChipGrid(
                                                    items = newcomerItems,
                                                    includeDepartures = false,
                                                    palette = palette,
                                                    reducedMotion = reducedMotion,
                                                    onDepartures = {},
                                                    onExplore = ::explore,
                                                )
                                            }
                                        }

                                        if (nearbyItems.isNotEmpty()) {
                                            item(key = "nearby-head") {
                                                SearchSectionHeader(
                                                    title = tr("Nearby"),
                                                    palette = palette,
                                                    actionLabel =
                                                        if (forYou.rest.isNotEmpty()) {
                                                            tr(if (allCategories) "Show less" else "Show all")
                                                        } else null,
                                                    onAction = { allCategories = !allCategories },
                                                )
                                            }
                                            item(key = "nearby-chips") {
                                                CategoryChipGrid(
                                                    items = nearbyItems,
                                                    includeDepartures = false,
                                                    palette = palette,
                                                    reducedMotion = reducedMotion,
                                                    onDepartures = {},
                                                    onExplore = ::explore,
                                                )
                                            }
                                        }
                                    }
                                }
                            } else {
                                val visibleResults = preparedResults
                                val hiddenCount = (shownResults.size - visibleResults.size).coerceAtLeast(0)
                                val showSeeOnMap = !endpoint && placeDestCount >= 2
                                val seeOnMapAbove = showSeeOnMap && results?.category != null
                                val seeOnMapBelow = showSeeOnMap && results?.category == null

                                if (model.searchArea != null || results?.openNow == true) {
                                    item(key = "active-scope") {
                                        ActiveSearchScopeRow(
                                            areaScoped = model.searchArea != null,
                                            openNow = results?.openNow == true,
                                            palette = palette,
                                            reducedMotion = reducedMotion,
                                            onClearArea = {
                                                model.searchArea = null
                                                model.searchAttempt++
                                            },
                                        )
                                    }
                                }

                                if (results?.offline == true) {
                                    item(key = "outage-banner") {
                                        OutageBanner(
                                            message =
                                                tr(
                                                    "Search is unavailable. Showing only stops and map places saved on this device.",
                                                ),
                                            palette = palette,
                                            onRetry = { model.searchAttempt++ },
                                        )
                                    }
                                    if (results.swisstopo) {
                                        item(key = "swisstopo-offer") {
                                            SwisstopoOffer(swisstopo, palette) { swisstopoAsked++ }
                                        }
                                    }
                                }

                                if (addonTyped != null) {
                                    item(key = "addon:${addonTyped.key}") {
                                        SearchActionRow(
                                            badge = addonBadge(addonTyped.id, addonTyped.addon, palette),
                                            title = tr(addonTyped.label),
                                            subtitle = tr(addonTyped.subtitle),
                                            palette = palette,
                                            reducedMotion = reducedMotion,
                                            showTopHairline = false,
                                            onClick = { openAddon(addonTyped) },
                                        )
                                    }
                                }

                                if (suggested.isNotEmpty()) {
                                    settlingItems(
                                        reducedMotion,
                                        suggested,
                                        key = { _, c -> "sug:${c.id}" },
                                        fades = rowsJoin,
                                    ) { idx, c ->
                                        SearchActionRow(
                                            badge = categoryBadge(c.label, palette),
                                            title = tr(c.label),
                                            subtitle = tr("The best ones in this area"),
                                            palette = palette,
                                            reducedMotion = reducedMotion,
                                            showTopHairline = idx > 0 || addonTyped != null,
                                            onClick = {
                                                keyboard?.hide()
                                                SearchFill.clear()
                                                model.showCategory(c)
                                            },
                                        )
                                    }
                                }

                                if (saved.isNotEmpty()) {
                                    settlingItems(
                                        reducedMotion,
                                        saved,
                                        key = { _, p -> "saved:${p.id}" },
                                        fades = rowsJoin,
                                    ) { idx, p ->
                                        val placeTitle = localizedPlaceTitle(p.place, language)
                                        val detail = localizedPlaceSubtitle(p.place, placeTitle, language)
                                        val sub = buildList {
                                            if (p.role == "home") add(tr("Home"))
                                            else if (p.role == "work") add(tr("Work"))
                                            if (p.label != placeTitle && placeTitle.isNotBlank()) add(placeTitle)
                                            if (detail.isNotBlank() && detail != p.label) add(detail)
                                        }
                                            .joinToString(" · ")
                                        val stackSavedDepartures =
                                            p.place.isStation && LocalDensity.current.fontScale >= 1.5f
                                        SearchActionRow(
                                            badge = savedRoleBadge(p.role, palette),
                                            title = p.label,
                                            subtitle = sub,
                                            palette = palette,
                                            reducedMotion = reducedMotion,
                                            showTopHairline = idx > 0 || addonTyped != null || suggested.isNotEmpty(),
                                            onClick = { choose(p.place) },
                                            trailing =
                                                if (p.place.isStation && !stackSavedDepartures) {
                                                    {
                                                        InlineDeparturesChip(palette) {
                                                            keyboard?.hide()
                                                            model.show(p.place)
                                                        }
                                                    }
                                                } else null,
                                            bottomAction =
                                                if (stackSavedDepartures) {
                                                    {
                                                        InlineDeparturesChip(palette) {
                                                            keyboard?.hide()
                                                            model.show(p.place)
                                                        }
                                                    }
                                                } else null,
                                        )
                                    }
                                }

                                if (typedHistory.isNotEmpty()) {
                                    settlingItems(
                                        reducedMotion,
                                        typedHistory,
                                        key = { _, r -> "thist:${r.id}" },
                                        fades = rowsJoin,
                                    ) { idx, rec ->
                                        val to = rec.destination
                                        TypedHistoryRow(
                                            rec = rec,
                                            language = language,
                                            palette = palette,
                                            reducedMotion = reducedMotion,
                                            showTopHairline =
                                                idx > 0 ||
                                                    addonTyped != null ||
                                                    suggested.isNotEmpty() ||
                                                    saved.isNotEmpty(),
                                            onOpen = {
                                                keyboard?.hide()
                                                model.startFromHistory(rec)
                                            },
                                            onRemove = { library.forget(rec.id) },
                                            onFill =
                                                if (to != null)
                                                    ({ fill(to, localizedPlaceTitle(to, language), kept = true) })
                                                else null,
                                        )
                                    }
                                }

                                if (!endpoint && model.active == null && saved.isEmpty()) {
                                    item(key = "live-lines") {
                                        VehicleLineResults(
                                            query = query,
                                            client = model.client,
                                            center = model.center,
                                            bounds = model.bounds,
                                            onExplore = { line, vehicles, box, time ->
                                                keyboard?.hide()
                                                model.back()
                                                model.gesture()
                                                model.explorer.explore(line, vehicles, box, time)
                                            },
                                            userLocation = model.fix?.takeIf { it.current }?.point,
                                        )
                                    }
                                }

                                if (seeOnMapAbove) {
                                    item(key = "see-map-top") {
                                        SeePlacesOnMapRow(
                                            count = placeDestCount,
                                            verb = "See",
                                            palette = palette,
                                            reducedMotion = reducedMotion,
                                            showTopHairline =
                                                addonTyped != null ||
                                                    suggested.isNotEmpty() ||
                                                    saved.isNotEmpty() ||
                                                    typedHistory.isNotEmpty(),
                                            onClick = ::openPlacesOnMap,
                                        )
                                    }
                                }

                                if (preparedSwisstopo.isNotEmpty()) {
                                    item(key = "swisstopo-head") {
                                        SearchSectionHeader(title = tr("From swisstopo"), palette = palette)
                                    }
                                    settlingItems(
                                        reducedMotion,
                                        preparedSwisstopo,
                                        key = { _, r -> r.key },
                                        contentType = { _, _ -> "place-row" },
                                        fades = rowsJoin,
                                    ) { idx, row ->
                                        TypedPlaceResultRow(
                                            row = row,
                                            palette = palette,
                                            reducedMotion = reducedMotion,
                                            showStar = search.role == null,
                                            showTopHairline = idx > 0,
                                            onSelect = { choose(row.place) },
                                            onDepartures = {
                                                keyboard?.hide()
                                                model.show(row.place)
                                            },
                                            onToggleStar = { model.toggleFavorite(row.place) },
                                            onFill = { fill(row.place, row.titleText) },
                                        )
                                    }
                                }

                                val hasPrecedingRows =
                                    addonTyped != null ||
                                        suggested.isNotEmpty() ||
                                        saved.isNotEmpty() ||
                                        typedHistory.isNotEmpty() ||
                                        seeOnMapAbove ||
                                        preparedSwisstopo.isNotEmpty()

                                if (
                                    visibleResults.isNotEmpty() &&
                                        (saved.isNotEmpty() ||
                                            suggested.isNotEmpty() ||
                                            typedHistory.isNotEmpty() ||
                                            addonTyped != null)
                                ) {
                                    item(key = "results-head") {
                                        SearchSectionHeader(title = tr("Results"), palette = palette)
                                    }
                                }

                                settlingItems(
                                    reducedMotion,
                                    visibleResults,
                                    key = { _, r -> r.key },
                                    contentType = { _, _ -> "place-row" },
                                    fades = rowsJoin,
                                ) { idx, row ->
                                    TypedPlaceResultRow(
                                        row = row,
                                        palette = palette,
                                        reducedMotion = reducedMotion,
                                        showStar = search.role == null,
                                        showTopHairline =
                                            idx > 0 ||
                                                (hasPrecedingRows &&
                                                    !(saved.isNotEmpty() ||
                                                        suggested.isNotEmpty() ||
                                                        typedHistory.isNotEmpty() ||
                                                        addonTyped != null)),
                                        onSelect = { selectResult(row) },
                                        onDepartures = {
                                            keyboard?.hide()
                                            model.show(row.place)
                                        },
                                        onToggleStar = { model.toggleFavorite(row.place) },
                                        onFill = { fill(row.place, row.titleText) },
                                    )
                                }

                                if (hiddenCount > 0) {
                                    item(key = "show-more") {
                                        ShowMoreRow(
                                            palette = palette,
                                            reducedMotion = reducedMotion,
                                            hiddenCount = hiddenCount,
                                            onClick = { resultsExpanded = true },
                                        )
                                    }
                                }

                                if (seeOnMapBelow) {
                                    item(key = "see-map-bottom") {
                                        SeePlacesOnMapRow(
                                            count = placeDestCount,
                                            verb = "Show",
                                            palette = palette,
                                            reducedMotion = reducedMotion,
                                            showTopHairline = visibleResults.isNotEmpty() || hasPrecedingRows,
                                            onClick = ::openPlacesOnMap,
                                        )
                                    }
                                }

                                if (preparedNearby.isNotEmpty()) {
                                    item(key = "community-head") {
                                        SearchSectionHeader(title = tr("On the map"), palette = palette)
                                    }
                                    settlingItems(
                                        reducedMotion,
                                        preparedNearby,
                                        key = { _, r -> r.key },
                                        contentType = { _, _ -> "place-row" },
                                        fades = rowsJoin,
                                    ) { idx, row ->
                                        TypedPlaceResultRow(
                                            row = row,
                                            palette = palette,
                                            reducedMotion = reducedMotion,
                                            showStar = search.role == null,
                                            showTopHairline = idx > 0,
                                            onSelect = {
                                                keyboard?.hide()
                                                if (endpoint) choose(row.place) else model.placeTapped(row.place)
                                            },
                                            onDepartures = {
                                                keyboard?.hide()
                                                model.show(row.place)
                                            },
                                            onToggleStar = { model.toggleFavorite(row.place) },
                                            onFill = null,
                                        )
                                    }
                                }

                                val nothingShown =
                                    visibleResults.isEmpty() &&
                                        preparedNearby.isEmpty() &&
                                        preparedSwisstopo.isEmpty() &&
                                        saved.isEmpty() &&
                                        typedHistory.isEmpty() &&
                                        suggested.isEmpty() &&
                                        addonTyped == null

                                if (waiting && nothingShown) {
                                    item(key = "searching-status") {
                                        SearchingStatusRow(
                                            palette = palette,
                                            reducedMotion = reducedMotion,
                                            room = pane.rest,
                                        )
                                    }
                                } else if (!waiting && results != null && nothingShown && !results.offline) {
                                    item(key = "no-results") {
                                        EmptySearchRow(
                                            palette = palette,
                                            onChooseOnMap = {
                                                keyboard?.hide()
                                                model.chooseOnMap(search)
                                            },
                                            onDepartures =
                                                if (!endpoint) {
                                                    {
                                                        keyboard?.hide()
                                                        model.back()
                                                        model.launchDepartures()
                                                    }
                                                } else null,
                                        )
                                    }
                                }

                                if (placeDestCount > 0) {
                                    item(key = "osm-credit") {
                                        OsmCreditFooter(color = palette.barSecondary)
                                    }
                                }
                            }
                        }
                    }
                }
            }

            HistoryUndoBar(
                pending = library.removedRecent?.entry,
                onUndo = { library.undoForget() },
                onDismiss = { library.dismissForget() },
                modifier = Modifier.padding(bottom = 12.dp),
                containerColor = palette.barBg,
                textColor = palette.barText,
                secondaryColor = palette.barSecondary,
                accentColor = palette.accentInk,
                borderColor = palette.hair,
                reducedMotion = reducedMotion,
            )
        }
    }

    if (confirmClearHistory) {
        ClearHistoryDialog(
            onConfirm = {
                library.clear()
                confirmClearHistory = false
            },
            onDismiss = { confirmClearHistory = false },
            accentColor = themePalette.accentInk,
            alertColor = themePalette.alert,
        )
    }

    removeTrip?.let { trip ->
        RemoveJourneyDialog(
            routeLabel = "${shareFrom(trip.share).displayName()} → ${shareTo(trip.share).displayName()}",
            onConfirm = {
                library.removeTrip(trip.id)
                removeTrip = null
            },
            onDismiss = { removeTrip = null },
            accentColor = themePalette.accentInk,
            alertColor = themePalette.alert,
        )
    }
}

/** What the results' card had before its present content. Plain memory for the layout and for the rows' motion. */
private class ResultsPane {
    /** Height of the card, in pixels, when it last did not wait for an answer. */
    var rest = 0
    private var shown: Set<Any> = emptySet()
    private var joined = false

    /** Whether one of [rows] was there before the others came. The same rows get the same answer again. */
    fun joins(rows: Set<Any>): Boolean {
        if (rows != shown) {
            joined = rows.any(shown::contains)
            shown = rows
        }
        return joined
    }
}

/**
 * While [holding], the card is at least as tall as [pane] knows it, if there is room: a shorter skeleton must not make
 * it shrink just before the results need it taller again.
 */
@Composable
private fun Modifier.keepHeight(pane: ResultsPane, holding: Boolean): Modifier =
    then(
        remember(pane, holding) {
            Modifier.layout { measurable, constraints ->
                val least = if (holding) pane.rest else 0
                val card =
                    measurable.measure(
                        constraints.copy(minHeight = least.coerceIn(constraints.minHeight, constraints.maxHeight)),
                    )
                if (!holding) pane.rest = card.height
                layout(card.width, card.height) { card.place(0, 0) }
            }
        },
    )

/**
 * Rows keyed by what they show: one that stays slides to its new place and a new one fades in. One that a newer answer
 * dropped is gone at once, so nothing outdated can be read or tapped. Without [fades] new rows are there at once, too:
 * when none stays, the card would be blank until they have faded in.
 */
private fun <T> LazyListScope.settlingItems(
    reducedMotion: Boolean,
    items: List<T>,
    key: (index: Int, item: T) -> Any,
    contentType: (index: Int, item: T) -> Any? = { _, _ -> null },
    fades: Boolean = true,
    row: @Composable (index: Int, item: T) -> Unit,
) = itemsIndexed(items, key, contentType) { index, item -> Box(settling(reducedMotion, fades)) { row(index, item) } }

private fun LazyItemScope.settling(reducedMotion: Boolean, fades: Boolean) =
    if (reducedMotion) Modifier
    else
        Modifier.animateItem(
            fadeInSpec = if (fades) tween(120) else null,
            placementSpec =
                spring(dampingRatio = 1f, stiffness = 700f, visibilityThreshold = IntOffset.VisibilityThreshold),
            fadeOutSpec = null,
        )

/** The fill of a pressed row; on dark glass it is outlined too ([NightGlassPressEdge]). */
private fun Modifier.pressWash(pressed: Boolean, palette: SearchPalette): Modifier {
    val washed = background(if (pressed) palette.pressed else Color.Transparent)
    return if (pressed && palette.nightGlass) washed.border(1.dp, NightGlassPressEdge) else washed
}

/** The fill of a chip or a badge in [shape]: quieter than a press by day, outlined on dark glass ([chipEdge]). */
private fun Modifier.chipWash(palette: SearchPalette, shape: Shape, pressed: Boolean = false): Modifier {
    val washed = background(if (pressed) palette.pressed else palette.chip)
    val edge = palette.chipEdge ?: return washed
    return washed.border(1.dp, if (pressed) NightGlassPressEdge else edge, shape)
}

/** Rows that take their ink from the Material theme (live lines) stay readable on glass of the other tone. */
@Composable
private fun PaneInk(palette: SearchPalette, glass: Boolean, content: @Composable () -> Unit) {
    if (!glass) {
        content()
        return
    }
    val scheme = MaterialTheme.colorScheme
    MaterialTheme(
        colorScheme =
            scheme.copy(
                surface = palette.barBg,
                onSurface = palette.barText,
                onSurfaceVariant = palette.barSecondary,
                primary = palette.accentInk,
            ),
    ) {
        CompositionLocalProvider(LocalContentColor provides palette.barText, content = content)
    }
}

/**
 * Synchronous Frame-0 row binding backed by [prewarmPlaceFacts] (which runs off-main-thread on [Dispatchers.Default]
 * inside [lookup] and [searchCommunity]): results appear on the exact frame `searchReply` arrives with zero
 * opening-hours parsing overhead on the UI thread.
 */
@Composable
private fun rememberPreparedRows(
    prefix: String,
    places: List<Place>,
    savedAll: List<SavedPlace>,
    language: String,
    palette: SearchPalette,
    minuteTick: Long,
): List<PreparedPlaceRow> =
    remember(prefix, places, savedAll, language, palette, minuteTick) {
        if (places.isEmpty()) emptyList() else preparePlaceRows(prefix, places, savedAll, language, palette, swissNow())
    }

// ============================================================================================
// Floating Mobile Search Bar (.trip)
// ============================================================================================

/**
 * Search's field with its actions. On its own it is a floating bar with its own surface; [plated] it stands on the
 * [shell]'s plate, which already has the planner's place and becomes this one's.
 */
@Composable
internal fun SearchHeaderBar(
    text: TextFieldValue,
    onTextChange: (TextFieldValue) -> Unit,
    placeholder: String,
    search: Panel.Search,
    hasOrigin: Boolean,
    hasDestination: Boolean,
    busy: Boolean,
    palette: SearchPalette,
    reducedMotion: Boolean,
    focusRequester: FocusRequester,
    onBack: () -> Unit,
    onPinTap: () -> Unit,
    onClear: () -> Unit,
    onTripAction: () -> Unit,
    onEnter: () -> Unit,
    liveBackdrop: Boolean = true,
    opaqueBackdrop: Boolean = false,
    shell: SearchShellState? = null,
    plated: Boolean = false,
) {
    var focused by remember { mutableStateOf(false) }
    val glass = LocalLiquidGlassEnabled.current
    val glassLight = LocalGlassLight.current
    val headerPalette =
        remember(palette, glass, glassLight) {
            if (glass) liquidGlassSearchPalette(palette, light = glassLight) else palette
        }
    val rtl = LocalLayoutDirection.current == LayoutDirection.Rtl
    val density = LocalDensity.current
    val borderColor = if (focused) headerPalette.accentInk.copy(alpha = 0.45f) else headerPalette.hair
    val borderWidth = if (focused) 1.25.dp else 0.5.dp
    val isPlanStart = !search.start && !hasDestination
    val tripDesc =
        when {
            isPlanStart -> tr("Choose where the trip starts")
            search.start && !(hasOrigin && hasDestination) -> tr("Where to?")
            else -> tr("Swap start and destination")
        }
    val tripActionLabel =
        when {
            isPlanStart -> tr("Starting point")
            search.start && !(hasOrigin && hasDestination) -> tr("Where to?")
            else -> tr("Swap start and destination")
        }
    // The word under the compact action. Swapping has none: its two arrows say it, and
    // "Tauschen" or "Inverser" would not fit.
    val tripWord =
        when {
            isPlanStart -> tr("From")
            search.start && !(hasOrigin && hasDestination) -> tr("To")
            else -> null
        }
    // Two arrows only where a tap swaps; the other two actions go to one end of the trip.
    val tripTurns = tripWord != null
    val tripGlyph = if (tripTurns) SearchGlyphs.PLAN_TURN else SearchGlyphs.SWAP
    val tripTint = if (search.start) headerPalette.accentInk else headerPalette.barSecondary
    val pinDesc = tr("Choose on map")
    val actionChipBg = if (glass && !glassLight) LiquidGlassTokens.Selected else headerPalette.pressed
    val tripWordColor = if (search.start && !glass) headerPalette.accentInk else headerPalette.barText
    val headerRadius = 23.dp

    if (shell != null) DisposableEffect(shell) { onDispose { shell.focused = false } }

    BoxWithConstraints(Modifier.fillMaxWidth()) {
        val stacked = searchHeaderStacked(maxWidth.value, density.fontScale, search.role)
        if (shell != null) {
            // The field's text starts after the Back button, and after the pin or the badge if they are in its row.
            val fieldStart =
                HEADER_ROW_INSET_DP +
                    48f +
                    when {
                        search.role != null -> 44f
                        stacked -> 0f
                        else -> 48f
                    }
            SideEffect {
                shell.headerTall = stacked
                shell.forStart = search.start
                shell.rtl = rtl
                shell.fieldShift = with(density) { (fieldStart - PLANNER_FIELD_START_DP).dp.toPx() }
            }
        }

        val content: @Composable () -> Unit = {
            Box(Modifier.fillMaxWidth()) {
                Column(Modifier.fillMaxWidth()) {
                    Row(
                        modifier =
                            Modifier.fillMaxWidth().heightIn(min = 48.dp).padding(horizontal = HEADER_ROW_INSET_DP.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        SearchIconButton(
                            contentDescription = tr("Back"),
                            reducedMotion = reducedMotion,
                            onClick = onBack,
                        ) {
                            StrokedGlyph(
                                path = SearchGlyphs.BACK,
                                tint = headerPalette.barText,
                                modifier = Modifier.size(20.dp).graphicsLayer { if (rtl) scaleX = -1f },
                                strokeWidth = 2.3f,
                            )
                        }

                        if (search.role == null && !stacked) {
                            SearchBarCompactAction(
                                word = tr("Map"),
                                contentDescription = pinDesc,
                                wordColor = headerPalette.barText,
                                chipBg = actionChipBg,
                                reducedMotion = reducedMotion,
                                onClick = onPinTap,
                                // Away from the text it stands before.
                                chipAlignment = Alignment.CenterStart,
                            ) {
                                TripPinGlyph(
                                    start = search.start,
                                    dark = headerPalette.dark,
                                    modifier = Modifier.size(14.dp, 18.dp),
                                )
                            }
                        } else if (search.role != null) {
                            Box(
                                modifier = Modifier.size(width = 44.dp, height = 48.dp),
                                contentAlignment = Alignment.Center,
                            ) {
                                SearchDiscBadge(
                                    spec = savedRoleBadge(search.role, headerPalette),
                                    discSize = 30.dp,
                                    glyphSize = 15.dp,
                                )
                            }
                        }

                        BasicTextField(
                            value = text,
                            onValueChange = onTextChange,
                            modifier =
                                Modifier.weight(1f)
                                    .heightIn(min = 48.dp)
                                    .padding(end = 6.dp)
                                    .focusRequester(focusRequester)
                                    .onFocusChanged {
                                        focused = it.isFocused
                                        shell?.focused = it.isFocused
                                    },
                            singleLine = true,
                            textStyle =
                                TextStyle(
                                    fontSize = 17.sp,
                                    lineHeight = 22.sp,
                                    color = headerPalette.barText,
                                    fontWeight = FontWeight.Normal,
                                ),
                            cursorBrush = SolidColor(headerPalette.accentInk),
                            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                            keyboardActions = KeyboardActions(onSearch = { onEnter() }),
                            decorationBox = { innerTextField ->
                                Box(
                                    modifier = Modifier.heightIn(min = 48.dp),
                                    contentAlignment = Alignment.CenterStart,
                                ) {
                                    if (text.text.isEmpty()) {
                                        // Going from the start to the destination changes the words, not the field.
                                        Crossfade(
                                            targetState = placeholder,
                                            animationSpec = tween(if (reducedMotion) 0 else 140),
                                            label = "searchPlaceholder",
                                        ) { words ->
                                            Text(
                                                text = words,
                                                fontSize = 17.sp,
                                                lineHeight = 22.sp,
                                                color = headerPalette.barSecondary,
                                                maxLines = 1,
                                                overflow = TextOverflow.Ellipsis,
                                            )
                                        }
                                    }
                                    innerTextField()
                                }
                            },
                        )

                        val clearEnter =
                            if (reducedMotion) fadeIn(tween(0))
                            else {
                                fadeIn(tween(140)) +
                                    scaleIn(tween(180, easing = SantiagoMotion.BounceEasing), initialScale = 0.65f)
                            }
                        val clearExit =
                            if (reducedMotion) fadeOut(tween(0))
                            else {
                                fadeOut(tween(110)) + scaleOut(tween(130), targetScale = 0.65f)
                            }
                        AnimatedVisibility(visible = text.text.isNotEmpty(), enter = clearEnter, exit = clearExit) {
                            SearchIconButton(
                                contentDescription = tr("Clear"),
                                reducedMotion = reducedMotion,
                                onClick = onClear,
                            ) {
                                Box(
                                    modifier = Modifier.size(20.dp).clip(CircleShape).background(headerPalette.clearBg),
                                    contentAlignment = Alignment.Center,
                                ) {
                                    StrokedGlyph(
                                        path = SearchGlyphs.CLOSE,
                                        tint = headerPalette.barBg,
                                        modifier = Modifier.size(9.dp),
                                        strokeWidth = 2.8f,
                                    )
                                }
                            }
                        }

                        if (search.role == null && !stacked) {
                            SearchBarCompactAction(
                                word = tripWord,
                                contentDescription = tripDesc,
                                wordColor = tripWordColor,
                                chipBg = actionChipBg,
                                reducedMotion = reducedMotion,
                                onClick = onTripAction,
                            ) {
                                StrokedGlyph(
                                    path = tripGlyph,
                                    tint = if (search.start) headerPalette.accentInk else headerPalette.barText,
                                    // Set towards where it points: the turn arrow's stem and corner weigh on the other
                                    // side.
                                    modifier =
                                        Modifier.offset(x = if (tripTurns) 1.5.dp else 0.dp)
                                            .size(if (tripTurns) 18.dp else 20.dp)
                                            .graphicsLayer { if (rtl && tripTurns) scaleX = -1f },
                                    strokeWidth = 2.1f,
                                )
                            }
                        }
                    }

                    AnimatedVisibility(
                        visible = stacked,
                        enter =
                            if (reducedMotion) fadeIn(tween(0))
                            else
                                expandVertically(tween(200, easing = SantiagoMotion.SpringEasing)) + fadeIn(tween(160)),
                        exit =
                            if (reducedMotion) fadeOut(tween(0))
                            else
                                shrinkVertically(tween(180, easing = SantiagoMotion.SpringEasing)) +
                                    fadeOut(tween(120)),
                    ) {
                        Column(Modifier.fillMaxWidth()) {
                            HorizontalDivider(
                                modifier = Modifier.padding(horizontal = 12.dp),
                                color = headerPalette.hair,
                                thickness = 0.5.dp,
                            )
                            Row(
                                modifier = Modifier.fillMaxWidth().padding(horizontal = 8.dp),
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                SearchBarSecondaryAction(
                                    label = pinDesc,
                                    contentDescription = pinDesc,
                                    palette = headerPalette,
                                    reducedMotion = reducedMotion,
                                    onClick = onPinTap,
                                    modifier = Modifier.weight(1f),
                                    chipBg = actionChipBg,
                                ) {
                                    TripPinGlyph(
                                        start = search.start,
                                        dark = headerPalette.dark,
                                        modifier = Modifier.size(12.dp, 15.dp),
                                    )
                                }
                                SearchBarSecondaryAction(
                                    label = tripActionLabel,
                                    contentDescription = tripDesc,
                                    palette = headerPalette,
                                    reducedMotion = reducedMotion,
                                    labelColor = tripWordColor,
                                    onClick = onTripAction,
                                    modifier = Modifier.weight(1f),
                                    chipBg = actionChipBg,
                                ) {
                                    StrokedGlyph(
                                        path = tripGlyph,
                                        tint = tripTint,
                                        modifier =
                                            Modifier.size(16.dp).graphicsLayer { if (rtl && tripTurns) scaleX = -1f },
                                        strokeWidth = 2.1f,
                                    )
                                }
                            }
                        }
                    }
                }

                // A quick answer shows no line at all; a slow one gets it without a blink at either end.
                AnimatedVisibility(
                    visible = busy,
                    modifier = Modifier.align(Alignment.BottomCenter),
                    enter = if (reducedMotion) fadeIn(tween(0)) else fadeIn(tween(180, delayMillis = 90)),
                    exit = if (reducedMotion) fadeOut(tween(0)) else fadeOut(tween(200)),
                ) {
                    SearchBarProgressLine(
                        color = headerPalette.accentInk,
                        reducedMotion = reducedMotion,
                        modifier = Modifier.fillMaxWidth().height(2.5.dp),
                    )
                }
            }
        }

        // The same place as the planner's bar, so the shared plate hardly has to move.
        val place = Modifier.fillMaxWidth().padding(top = 12.dp, bottom = 6.dp)
        if (shell != null && plated) {
            Box(place.searchShellHeader(shell).testTag(SEARCH_HEADER_SURFACE_TAG)) { content() }
        } else {
            Surface(
                modifier =
                    place
                        .then(
                            if (glass) {
                                Modifier.liquidGlassSurface(
                                    // One kind for every height: another one would cost the bar its glass for a few
                                    // frames.
                                    kind = GlassKind.PILL,
                                    radius = headerRadius,
                                    liveBackdrop = liveBackdrop,
                                    opaqueBackdrop = opaqueBackdrop,
                                    minBody = if (stacked) STACKED_HEADER_BODY else 0f,
                                )
                            } else {
                                Modifier
                            },
                        )
                        .testTag(SEARCH_HEADER_SURFACE_TAG),
                shape = RoundedCornerShape(headerRadius),
                color = if (glass) Color.Transparent else headerPalette.barBg,
                shadowElevation = if (glass) 0.dp else if (focused) 8.dp else 6.dp,
                tonalElevation = 0.dp,
                border = if (glass) null else BorderStroke(borderWidth, borderColor),
            ) {
                if (shell == null) content() else Box(Modifier.searchShellHeader(shell)) { content() }
            }
        }
    }
}

@Composable
private fun SearchBarSecondaryAction(
    label: String,
    contentDescription: String,
    palette: SearchPalette,
    reducedMotion: Boolean,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    labelColor: Color = palette.barText,
    chipBg: Color = palette.pressed,
    icon: @Composable () -> Unit,
) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by
        animateFloatAsState(
            targetValue = if (pressed) 0.97f else 1f,
            animationSpec = SantiagoMotion.springTween(160, reducedMotion),
            label = "searchBarActionScale",
        )
    Box(
        modifier =
            modifier
                .heightIn(min = 48.dp)
                .widthIn(min = 48.dp)
                .scale(scale)
                .clickable(
                    interactionSource = interaction,
                    indication = null,
                    role = Role.Button,
                    onClick = onClick,
                )
                .semantics { this.contentDescription = contentDescription }
                .padding(vertical = 6.dp),
        contentAlignment = Alignment.Center,
    ) {
        Row(
            modifier =
                Modifier.fillMaxWidth()
                    .heightIn(min = 34.dp)
                    .clip(RoundedCornerShape(14.dp))
                    .background(chipBg)
                    .padding(horizontal = 10.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterHorizontally),
        ) {
            icon()
            Text(
                text = label,
                modifier = Modifier.weight(1f, fill = false).clearAndSetSemantics {},
                fontSize = 12.5.sp,
                lineHeight = 15.5.sp,
                fontWeight = FontWeight.Medium,
                color = labelColor,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

/**
 * An action in the field's own row: the second row's chip stood upright, its glyph over one short [word]. Target and
 * chip have one size whatever the word, so neither typing nor another language moves the field.
 */
@Composable
private fun SearchBarCompactAction(
    word: String?,
    contentDescription: String,
    wordColor: Color,
    chipBg: Color,
    reducedMotion: Boolean,
    onClick: () -> Unit,
    chipAlignment: Alignment = Alignment.Center,
    icon: @Composable () -> Unit,
) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by
        animateFloatAsState(
            targetValue = if (pressed) 0.92f else 1f,
            animationSpec = SantiagoMotion.springTween(170, reducedMotion),
            label = "searchBarCompactActionScale",
        )
    Box(
        modifier =
            Modifier.size(48.dp)
                .scale(scale)
                .clickable(
                    interactionSource = interaction,
                    indication = null,
                    role = Role.Button,
                    onClick = onClick,
                )
                .semantics { this.contentDescription = contentDescription },
        contentAlignment = chipAlignment,
    ) {
        Column(
            modifier = Modifier.size(width = 42.dp, height = 40.dp).clip(RoundedCornerShape(17.dp)).background(chipBg),
            verticalArrangement = Arrangement.spacedBy(1.dp, Alignment.CenterVertically),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            icon()
            if (word != null) {
                // "From" becomes "To" along with the field's placeholder.
                Crossfade(
                    targetState = word,
                    animationSpec = tween(if (reducedMotion) 0 else 140),
                    label = "searchBarCompactWord",
                ) {
                    SearchBarCompactWord(it, wordColor)
                }
            }
        }
    }
}

/** The word of a [SearchBarCompactAction]. It is never cut: one too long for the chip leaves the glyph alone. */
@Composable
private fun SearchBarCompactWord(word: String, color: Color) {
    val density = LocalDensity.current
    val measurer = rememberTextMeasurer()
    val base = MaterialTheme.typography.labelSmall
    val style =
        remember(word, base, density, measurer) {
            with(density) {
                val sized = { size: Float ->
                    base.copy(
                        fontSize = size.dp.toSp(),
                        lineHeight = (size * 1.2f).dp.toSp(),
                        fontWeight = FontWeight.Medium,
                        letterSpacing = 0.sp,
                    )
                }
                val wanted = COMPACT_WORD_MIN_DP.sp.toDp().value.coerceIn(COMPACT_WORD_MIN_DP, COMPACT_WORD_MAX_DP)
                val width =
                    measurer.measure(text = word, style = sized(wanted), softWrap = false, maxLines = 1).size.width
                compactWordSize(wanted, width.toDp().value)?.let { sized(it) }
            }
        } ?: return
    Text(
        text = word,
        modifier = Modifier.clearAndSetSemantics { testTag = SEARCH_HEADER_WORD_TAG },
        style = style,
        color = color,
        softWrap = false,
        maxLines = 1,
    )
}

@Composable
private fun SearchBarProgressLine(
    color: Color,
    reducedMotion: Boolean,
    modifier: Modifier = Modifier,
) {
    if (reducedMotion) {
        Box(modifier.background(color.copy(alpha = 0.45f)))
        return
    }
    val transition = rememberInfiniteTransition(label = "searchProgress")
    val phase by
        transition.animateFloat(
            initialValue = -0.35f,
            targetValue = 1.15f,
            animationSpec =
                infiniteRepeatable(
                    animation = tween(durationMillis = 1050, easing = LinearEasing),
                    repeatMode = RepeatMode.Restart,
                ),
            label = "searchProgressPhase",
        )
    Box(
        modifier.drawWithContent {
            val segW = size.width * 0.35f
            val x = phase * size.width
            drawRect(
                brush =
                    Brush.horizontalGradient(
                        colors = listOf(Color.Transparent, color.copy(alpha = 0.85f), Color.Transparent),
                        startX = x,
                        endX = x + segW,
                    ),
                topLeft = Offset(x.coerceAtLeast(0f), 0f),
                size = Size((x + segW).coerceAtMost(size.width) - x.coerceAtLeast(0f), size.height),
            )
        },
    )
}

/** Milliseconds until the next wall-clock minute boundary (always in `1..60_000`). */
internal fun msUntilNextMinute(nowMs: Long): Long = 60_000L - Math.floorMod(nowMs, 60_000L)

/**
 * Minute-quantized wall-clock ticker for opening-hours badges: sleeps to the next minute boundary and pauses completely
 * while the lifecycle is below [Lifecycle.State.STARTED].
 */
@Composable
internal fun rememberOpeningHoursMinuteTick(
    active: Boolean,
    nowMs: () -> Long = System::currentTimeMillis,
): State<Long> {
    val lifecycleOwner = LocalLifecycleOwner.current
    val latestNow by rememberUpdatedState(nowMs)
    val tick = remember { mutableLongStateOf(latestNow() / 60_000L) }
    LaunchedEffect(active, lifecycleOwner) {
        if (!active) return@LaunchedEffect
        lifecycleOwner.repeatOnLifecycle(Lifecycle.State.STARTED) {
            while (isActive) {
                val now = latestNow()
                tick.longValue = now / 60_000L
                delay(msUntilNextMinute(now))
            }
        }
    }
    return tick
}

// ============================================================================================
// Empty Search Home: Saved Chips, Saved Journeys, Recent / Frequent, Category Chips
// ============================================================================================

@Composable
private fun RoleSettingHeader(
    role: String,
    currentLabel: String? = null,
    palette: SearchPalette,
    onCancel: () -> Unit,
) {
    val label =
        when (role) {
            "home" -> tr("Set your home")
            "work" -> tr("Set your work")
            else -> tr("Add a place")
        }.uppercase(Locale.forLanguageTag(currentTranslationSnapshot().language))
    Row(
        modifier = Modifier.fillMaxWidth().padding(start = 14.dp, end = 6.dp, top = 6.dp, bottom = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f).padding(end = 6.dp)) {
            Text(
                text = label,
                modifier = Modifier.semantics { heading() },
                fontSize = 12.sp,
                fontWeight = FontWeight.SemiBold,
                letterSpacing = 0.5.sp,
                color = palette.barSecondary,
            )
            if (!currentLabel.isNullOrBlank()) {
                Text(
                    text = currentLabel,
                    fontSize = 13.sp,
                    lineHeight = 17.sp,
                    color = palette.barText,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.padding(top = 2.dp),
                )
            }
        }
        HeaderActionLink(label = tr("Cancel"), color = palette.accentInk, onClick = onCancel)
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun SavedChipsStrip(
    start: Boolean,
    places: List<SavedPlace>,
    palette: SearchPalette,
    reducedMotion: Boolean,
    onLocateStart: () -> Unit,
    onOnboard: () -> Unit,
    onRoleTap: (String, SavedPlace?) -> Unit,
    onFavoriteTap: (SavedPlace) -> Unit,
    onOpenSaved: () -> Unit,
    onDepartures: (() -> Unit)? = null,
    tripsCount: Int = 0,
) {
    val home = places.firstOrNull { it.role == "home" }
    val work = places.firstOrNull { it.role == "work" }
    val favs = remember(places) { places.filter { it.role == "fav" } }
    val savedTotal = places.size + tripsCount
    val fontScale = LocalDensity.current.fontScale.coerceAtLeast(1f)

    BoxWithConstraints(
        modifier = Modifier.fillMaxWidth().padding(top = 2.dp, bottom = 2.dp),
    ) {
        val pairSavedWithFavs =
            shouldPairSavedWithFavorites(
                hasFavorites = favs.isNotEmpty(),
                availableWidthDp = maxWidth.value,
                fontScale = fontScale,
            )

        Column(Modifier.fillMaxWidth()) {
            // Everyday actions wrap cleanly at 360dp with 36dp visual capsules inside 48dp touch targets
            // so rows stay compact (well under 200dp even with favorites) and leave room for Saved journeys + Recents.
            FlowRow(
                modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalArrangement = Arrangement.spacedBy(0.dp),
                itemVerticalAlignment = Alignment.CenterVertically,
            ) {
                if (start) {
                    SavedCapsuleChip(
                        label = tr("Your location"),
                        badge = SearchBadgeSpec(palette.you, 0xFFFFFFFFL, SearchGlyphs.LOCATE),
                        ghost = false,
                        accented = true,
                        palette = palette,
                        reducedMotion = reducedMotion,
                        onClick = onLocateStart,
                    )
                    SavedCapsuleChip(
                        label = tr("Already on board?"),
                        badge = SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.TRAIN),
                        ghost = false,
                        palette = palette,
                        reducedMotion = reducedMotion,
                        onClick = onOnboard,
                    )
                } else if (onDepartures != null) {
                    SavedCapsuleChip(
                        label = tr("Departures"),
                        badge = SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.DEPARTURES_BOARD),
                        ghost = false,
                        accented = true,
                        palette = palette,
                        reducedMotion = reducedMotion,
                        onClick = onDepartures,
                    )
                }

                SavedCapsuleChip(
                    label = tr(if (home != null) "Home" else "Set home"),
                    badge = SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.HOME),
                    ghost = home == null,
                    palette = palette,
                    reducedMotion = reducedMotion,
                    onClick = { onRoleTap("home", home) },
                )

                SavedCapsuleChip(
                    label = tr(if (work != null) "Work" else "Set work"),
                    badge = SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.WORK),
                    ghost = work == null,
                    palette = palette,
                    reducedMotion = reducedMotion,
                    onClick = { onRoleTap("work", work) },
                )

                if (!pairSavedWithFavs) {
                    SavedCapsuleChip(
                        label = tr("Saved"),
                        badge = SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.BOOKMARK),
                        ghost = savedTotal == 0,
                        count = savedTotal.takeIf { it > 0 },
                        palette = palette,
                        reducedMotion = reducedMotion,
                        onClick = onOpenSaved,
                    )
                }
            }

            if (favs.isNotEmpty()) {
                if (pairSavedWithFavs) {
                    // Pack Saved (pinned at the start edge for one-tap access without horizontal hunting)
                    // onto the same line as the horizontally scrolling starred favorites (mirrored in RTL).
                    val savedMaxWidth = (this@BoxWithConstraints.maxWidth * 0.48f).coerceAtLeast(120.dp)
                    Row(
                        modifier = Modifier.fillMaxWidth().padding(start = 12.dp),
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        SavedCapsuleChip(
                            label = tr("Saved"),
                            badge = SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.BOOKMARK),
                            ghost = savedTotal == 0,
                            count = savedTotal.takeIf { it > 0 },
                            palette = palette,
                            reducedMotion = reducedMotion,
                            maxWidth = savedMaxWidth,
                            onClick = onOpenSaved,
                        )
                        Row(
                            modifier = Modifier.weight(1f).horizontalScroll(rememberScrollState()).padding(end = 12.dp),
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            for (fav in favs) {
                                SavedCapsuleChip(
                                    label = fav.label,
                                    badge = SearchBadgeSpec(palette.sun, palette.onSun, SearchGlyphs.STAR),
                                    ghost = false,
                                    palette = palette,
                                    reducedMotion = reducedMotion,
                                    singleLine = true,
                                    onClick = { onFavoriteTap(fav) },
                                )
                            }
                        }
                    }
                } else {
                    // Large font on narrow width: give both Saved (in FlowRow above) and favourites full width.
                    Row(
                        modifier =
                            Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp),
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        for (fav in favs) {
                            SavedCapsuleChip(
                                label = fav.label,
                                badge = SearchBadgeSpec(palette.sun, palette.onSun, SearchGlyphs.STAR),
                                ghost = false,
                                palette = palette,
                                reducedMotion = reducedMotion,
                                singleLine = true,
                                onClick = { onFavoriteTap(fav) },
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun SavedCapsuleChip(
    label: String,
    badge: SearchBadgeSpec,
    ghost: Boolean,
    palette: SearchPalette,
    reducedMotion: Boolean,
    accented: Boolean = false,
    count: Int? = null,
    singleLine: Boolean = false,
    maxWidth: Dp = if (singleLine) 240.dp else Dp.Unspecified,
    onClick: () -> Unit,
) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by
        animateFloatAsState(
            targetValue = if (pressed) 0.96f else 1f,
            animationSpec = SantiagoMotion.springTween(160, reducedMotion),
            label = "savedChipScale",
        )
    val shape = RoundedCornerShape(18.dp)
    val bgColor =
        when {
            ghost -> Color.Transparent
            accented -> Color(badge.fill).copy(alpha = if (palette.dark) 0.24f else 0.11f)
            else -> null
        }
    val borderStroke =
        when {
            ghost -> BorderStroke(1.dp, palette.hair)
            accented -> BorderStroke(1.dp, Color(badge.fill).copy(alpha = if (palette.dark) 0.45f else 0.24f))
            else -> null
        }
    Box(
        modifier =
            Modifier.heightIn(min = 48.dp)
                .widthIn(min = 48.dp, max = maxWidth)
                .scale(scale)
                .clickable(
                    interactionSource = interaction,
                    indication = null,
                    role = Role.Button,
                    onClick = onClick,
                )
                .padding(vertical = 5.dp),
        contentAlignment = Alignment.Center,
    ) {
        Row(
            modifier =
                Modifier.heightIn(min = 36.dp)
                    .clip(shape)
                    .then(
                        if (bgColor != null) Modifier.background(bgColor)
                        else Modifier.chipWash(palette, shape, pressed),
                    )
                    .then(if (borderStroke != null) Modifier.border(borderStroke, shape) else Modifier)
                    .padding(start = if (ghost) 10.dp else 7.dp, end = 11.dp, top = 5.dp, bottom = 5.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            if (ghost) {
                StrokedGlyph(
                    path = badge.path,
                    tint = palette.barSecondary,
                    modifier = Modifier.size(15.dp),
                    strokeWidth = 2.0f,
                )
            } else {
                SearchDiscBadge(
                    spec = badge,
                    discSize = 22.dp,
                    glyphSize = 12.5.dp,
                    strokeWidth = 2.2f,
                )
            }
            Text(
                text = label,
                modifier = Modifier.weight(1f, fill = false),
                fontSize = 13.5.sp,
                lineHeight = 17.sp,
                fontWeight = if (ghost) FontWeight.Medium else FontWeight.SemiBold,
                color = if (ghost) palette.barSecondary else palette.barText,
                softWrap = !singleLine,
                maxLines = if (singleLine) 1 else 3,
                overflow = TextOverflow.Ellipsis,
            )
            if (count != null && count > 0) {
                Box(
                    modifier =
                        Modifier.clip(RoundedCornerShape(999.dp))
                            .background(palette.barBg.copy(alpha = if (palette.dark) 0.65f else 0.9f))
                            .padding(horizontal = 6.dp, vertical = 1.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    Text(
                        text = count.toString(),
                        fontSize = 11.sp,
                        fontWeight = FontWeight.Bold,
                        color = palette.barSecondary,
                        maxLines = 1,
                    )
                }
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun ActiveSearchScopeRow(
    areaScoped: Boolean,
    openNow: Boolean,
    palette: SearchPalette,
    reducedMotion: Boolean,
    onClearArea: () -> Unit,
) {
    FlowRow(
        modifier = Modifier.fillMaxWidth().padding(start = 12.dp, end = 8.dp, top = 6.dp, bottom = 2.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        if (areaScoped) {
            Row(
                modifier =
                    Modifier.heightIn(min = 48.dp)
                        .clip(RoundedCornerShape(999.dp))
                        .chipWash(palette, RoundedCornerShape(999.dp))
                        .padding(start = 12.dp, end = 2.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                StrokedGlyph(
                    path = SearchGlyphs.FOLDED_MAP,
                    tint = palette.accentInk,
                    modifier = Modifier.size(15.dp),
                    strokeWidth = 2.1f,
                )
                Text(
                    text = tr("Search this area"),
                    fontSize = 13.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = palette.accentInk,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f, fill = false),
                )
                SearchIconButton(
                    contentDescription = tr("Clear"),
                    reducedMotion = reducedMotion,
                    onClick = onClearArea,
                ) {
                    StrokedGlyph(
                        path = SearchGlyphs.CLOSE,
                        tint = palette.barSecondary,
                        modifier = Modifier.size(14.dp),
                        strokeWidth = 2.2f,
                    )
                }
            }
        }
        if (openNow) {
            Box(
                modifier =
                    Modifier.heightIn(min = 32.dp)
                        .clip(RoundedCornerShape(999.dp))
                        .background(palette.openWash)
                        .padding(horizontal = 10.dp, vertical = 5.dp),
                contentAlignment = Alignment.Center,
            ) {
                Text(
                    text = tr("Open"),
                    fontSize = 12.5.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = palette.openGreen,
                    maxLines = 1,
                )
            }
        }
    }
}

@Composable
private fun SearchSectionHeader(
    title: String,
    palette: SearchPalette,
    actionLabel: String? = null,
    actionColor: Color = palette.accentInk,
    onAction: (() -> Unit)? = null,
    // Screen readers hear which list "Show all" or "Clear" acts on.
    actionDescription: String? = actionLabel?.let { "$title, $it" },
) {
    val hasAction = actionLabel != null && onAction != null
    Row(
        modifier =
            Modifier.fillMaxWidth()
                .padding(
                    start = 14.dp,
                    end = if (hasAction) 6.dp else 14.dp,
                    top = if (hasAction) 0.dp else 10.dp,
                    bottom = if (hasAction) 0.dp else 4.dp,
                ),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            text = title.uppercase(Locale.forLanguageTag(currentTranslationSnapshot().language)),
            modifier = Modifier.weight(1f).semantics { heading() },
            fontSize = 12.sp,
            lineHeight = 16.sp,
            fontWeight = FontWeight.SemiBold,
            letterSpacing = 0.5.sp,
            color = palette.barSecondary,
        )
        if (actionLabel != null && onAction != null) {
            HeaderActionLink(
                label = actionLabel,
                color = actionColor,
                onClick = onAction,
                contentDescription = actionDescription,
            )
        }
    }
}

/** Opens the shared ClearHistoryDialog so bulk clearing is always explicit and matches Settings/Saved. */
@Composable
private fun RecentSectionHeader(
    palette: SearchPalette,
    onClearAll: () -> Unit,
) {
    SearchSectionHeader(
        title = tr("Recent"),
        palette = palette,
        actionLabel = tr("Clear"),
        actionColor = palette.accentInk,
        onAction = onClearAll,
        actionDescription = tr("Clear search history"),
    )
}

@Composable
private fun HeaderActionLink(
    label: String,
    color: Color,
    onClick: () -> Unit,
    contentDescription: String? = null,
) {
    Box(
        modifier =
            Modifier.widthIn(min = 48.dp)
                .heightIn(min = 48.dp)
                .clip(RoundedCornerShape(10.dp))
                .clickable(role = Role.Button, onClick = onClick)
                .then(
                    if (contentDescription != null) Modifier.semantics { this.contentDescription = contentDescription }
                    else Modifier,
                )
                .padding(horizontal = 10.dp, vertical = 6.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text = label,
            fontSize = 13.sp,
            lineHeight = 16.sp,
            fontWeight = FontWeight.SemiBold,
            color = color,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun CategoryChipGrid(
    items: List<ExploreItem>,
    includeDepartures: Boolean,
    palette: SearchPalette,
    reducedMotion: Boolean,
    onDepartures: () -> Unit,
    onExplore: (ExploreItem) -> Unit,
) {
    FlowRow(
        modifier = Modifier.fillMaxWidth().padding(start = 12.dp, end = 12.dp, top = 2.dp, bottom = 8.dp),
        horizontalArrangement = Arrangement.spacedBy(6.dp),
        verticalArrangement = Arrangement.spacedBy(0.dp),
        itemVerticalAlignment = Alignment.CenterVertically,
    ) {
        if (includeDepartures) {
            CategoryCapsuleChip(
                label = tr("Departures"),
                badge = SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.DEPARTURES_BOARD),
                palette = palette,
                reducedMotion = reducedMotion,
                onClick = onDepartures,
            )
        }
        for (item in items) {
            CategoryCapsuleChip(
                label = tr(item.label),
                badge = exploreBadge(item, palette),
                palette = palette,
                reducedMotion = reducedMotion,
                onClick = { onExplore(item) },
            )
        }
    }
}

@Composable
internal fun CategoryCapsuleChip(
    label: String,
    badge: SearchBadgeSpec,
    palette: SearchPalette,
    reducedMotion: Boolean,
    onClick: () -> Unit,
) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by
        animateFloatAsState(
            targetValue = if (pressed) 0.96f else 1f,
            animationSpec = SantiagoMotion.springTween(170, reducedMotion),
            label = "catChipScale",
        )
    Box(
        modifier =
            Modifier.heightIn(min = 48.dp)
                .widthIn(min = 48.dp)
                .scale(scale)
                .clickable(
                    interactionSource = interaction,
                    indication = null,
                    role = Role.Button,
                    onClick = onClick,
                )
                .padding(vertical = 5.dp),
        contentAlignment = Alignment.Center,
    ) {
        Row(
            modifier =
                Modifier.heightIn(min = 36.dp)
                    .clip(RoundedCornerShape(18.dp))
                    .chipWash(palette, RoundedCornerShape(18.dp), pressed)
                    .padding(start = 7.dp, end = 12.dp, top = 5.dp, bottom = 5.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            SearchDiscBadge(spec = badge, discSize = 22.dp, glyphSize = 12.5.dp, strokeWidth = 2.2f)
            Text(
                text = label,
                fontSize = 13.5.sp,
                lineHeight = 17.sp,
                fontWeight = FontWeight.SemiBold,
                color = palette.barText,
                softWrap = true,
                maxLines = 3,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

// ============================================================================================
// Dropdown List Rows (.results li): Suggestions, Saved, History, Engine Results, Map Actions
// ============================================================================================

@Composable
private fun SavedTripRow(
    trip: SavedTrip,
    palette: SearchPalette,
    reducedMotion: Boolean,
    showTopHairline: Boolean,
    onOpen: () -> Unit,
    onRemove: () -> Unit,
) {
    val title = "${shareFrom(trip.share).displayName()} → ${shareTo(trip.share).displayName()}"
    val sub = "${formatted(trip.dep, "EEE d MMM · HH:mm")} – ${formatted(trip.arr, "HH:mm")}"
    SearchActionRow(
        badge = SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.BOOKMARK),
        title = title,
        subtitle = sub,
        palette = palette,
        reducedMotion = reducedMotion,
        showTopHairline = showTopHairline,
        onClick = onOpen,
        trailing = {
            SearchIconButton(
                contentDescription = tr("Remove from saved journeys"),
                reducedMotion = reducedMotion,
                onClick = onRemove,
            ) {
                StrokedGlyph(
                    path = SearchGlyphs.CLOSE,
                    tint = palette.barSecondary,
                    modifier = Modifier.size(15.dp),
                    strokeWidth = 2.0f,
                )
            }
        },
    )
}

@Composable
private fun displayTitleFor(place: Place, fallback: String): String =
    if (place.kind == PlaceKind.PLACE_KIND_COORD && place.id.isBlank()) place.displayName() else fallback

@Composable
private fun HistoryRow(
    rec: Recent,
    language: String,
    palette: SearchPalette,
    reducedMotion: Boolean,
    showTopHairline: Boolean,
    onOpen: () -> Unit,
    onRemove: () -> Unit,
) {
    val to = rec.destination
    val from = rec.origin
    val badge =
        when {
            from != null -> SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.TRIP_ROUTE)
            to != null -> placeBadge(to, palette)
            else -> categoryBadge(rec.label, palette)
        }
    val toTitle = to?.let { displayTitleFor(it, localizedPlaceTitle(it, language)) }.orEmpty()
    val fromTitle = from?.let { displayTitleFor(it, localizedPlaceTitle(it, language)) }.orEmpty()
    val title =
        when {
            from != null -> "$fromTitle → $toTitle"
            to != null -> toTitle
            else -> tr(rec.label)
        }
    val subtitle =
        when {
            from != null -> tr("Trip")
            to != null -> localizedPlaceSubtitle(to, toTitle, language)
            else -> tr("Category")
        }
    SearchActionRow(
        badge = badge,
        title = title,
        subtitle = subtitle,
        palette = palette,
        reducedMotion = reducedMotion,
        showTopHairline = showTopHairline,
        onClick = onOpen,
        trailing = {
            SearchIconButton(
                contentDescription = tr("Remove from history"),
                reducedMotion = reducedMotion,
                onClick = onRemove,
            ) {
                StrokedGlyph(
                    path = SearchGlyphs.CLOSE,
                    tint = palette.barSecondary,
                    modifier = Modifier.size(15.dp),
                    strokeWidth = 2.0f,
                )
            }
        },
    )
}

@Composable
internal fun TypedHistoryRow(
    rec: Recent,
    language: String,
    palette: SearchPalette,
    reducedMotion: Boolean,
    showTopHairline: Boolean,
    onOpen: () -> Unit,
    onRemove: () -> Unit,
    onFill: (() -> Unit)?,
) {
    val to = rec.destination
    val title = if (to != null) displayTitleFor(to, localizedPlaceTitle(to, language)) else tr(rec.label)
    val subtitle = if (to != null) localizedPlaceSubtitle(to, title, language) else tr("Category")
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val rtl = LocalLayoutDirection.current == LayoutDirection.Rtl
    val fontScale = LocalDensity.current.fontScale.coerceAtLeast(1f)
    val trailingCount = 1 + if (onFill != null) 1 else 0

    BoxWithConstraints(Modifier.fillMaxWidth()) {
        val inlineTextWidth = maxWidth - 62.dp - (trailingCount * 48).dp - 8.dp
        val stackActions = inlineTextWidth < 130.dp || (inlineTextWidth < 150.dp && fontScale >= 1.7f)

        Column(Modifier.fillMaxWidth()) {
            if (showTopHairline) RowHairline(palette.hair)
            Row(
                modifier = Modifier.fillMaxWidth().padding(end = if (stackActions) 0.dp else 4.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Row(
                    modifier =
                        Modifier.weight(1f)
                            .pressWash(pressed, palette)
                            .clickable(
                                interactionSource = interaction,
                                indication = null,
                                role = Role.Button,
                                onClick = onOpen,
                            )
                            .heightIn(min = 56.dp)
                            .padding(
                                start = 14.dp,
                                end = if (stackActions) 14.dp else 4.dp,
                                top = 8.dp,
                                bottom = if (stackActions) 2.dp else 8.dp,
                            ),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Box(
                        modifier = Modifier.size(36.dp).clip(CircleShape).chipWash(palette, CircleShape),
                        contentAlignment = Alignment.Center,
                    ) {
                        StrokedGlyph(
                            path = SearchGlyphs.CLOCK,
                            tint = palette.barSecondary,
                            modifier = Modifier.size(18.dp),
                            strokeWidth = 2.1f,
                        )
                    }
                    Spacer(Modifier.width(12.dp))
                    Column(Modifier.weight(1f)) {
                        Text(
                            text = title,
                            fontSize = 16.5.sp,
                            lineHeight = 21.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = palette.barText,
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis,
                        )
                        if (subtitle.isNotBlank()) {
                            Text(
                                text = subtitle,
                                fontSize = 13.sp,
                                lineHeight = 17.sp,
                                color = palette.barSecondary,
                                maxLines = 2,
                                overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.padding(top = 1.dp),
                            )
                        }
                    }
                }
                if (!stackActions) {
                    SearchIconButton(
                        contentDescription = tr("Remove from history"),
                        reducedMotion = reducedMotion,
                        onClick = onRemove,
                    ) {
                        StrokedGlyph(
                            path = SearchGlyphs.CLOSE,
                            tint = palette.barSecondary,
                            modifier = Modifier.size(15.dp),
                            strokeWidth = 2.0f,
                        )
                    }
                    if (onFill != null) {
                        SearchIconButton(
                            contentDescription = tr("Fill in the search box"),
                            reducedMotion = reducedMotion,
                            onClick = onFill,
                        ) {
                            StrokedGlyph(
                                path = SearchGlyphs.FILL_ARROW,
                                tint = palette.barSecondary,
                                modifier = Modifier.size(16.dp).graphicsLayer { if (rtl) scaleX = -1f },
                                strokeWidth = 2.0f,
                            )
                        }
                    }
                }
            }
            if (stackActions) {
                Row(
                    modifier = Modifier.fillMaxWidth().padding(start = 62.dp, end = 4.dp, bottom = 2.dp),
                    horizontalArrangement = Arrangement.End,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    SearchIconButton(
                        contentDescription = tr("Remove from history"),
                        reducedMotion = reducedMotion,
                        onClick = onRemove,
                    ) {
                        StrokedGlyph(
                            path = SearchGlyphs.CLOSE,
                            tint = palette.barSecondary,
                            modifier = Modifier.size(15.dp),
                            strokeWidth = 2.0f,
                        )
                    }
                    if (onFill != null) {
                        SearchIconButton(
                            contentDescription = tr("Fill in the search box"),
                            reducedMotion = reducedMotion,
                            onClick = onFill,
                        ) {
                            StrokedGlyph(
                                path = SearchGlyphs.FILL_ARROW,
                                tint = palette.barSecondary,
                                modifier = Modifier.size(16.dp).graphicsLayer { if (rtl) scaleX = -1f },
                                strokeWidth = 2.0f,
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
internal fun SearchActionRow(
    badge: SearchBadgeSpec,
    title: String,
    subtitle: String,
    palette: SearchPalette,
    reducedMotion: Boolean,
    showTopHairline: Boolean,
    titleColor: Color = palette.barText,
    onClick: () -> Unit,
    trailing: (@Composable () -> Unit)? = null,
    bottomAction: (@Composable () -> Unit)? = null,
) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by
        animateFloatAsState(
            targetValue = if (pressed) 0.99f else 1f,
            animationSpec = SantiagoMotion.springTween(150, reducedMotion),
            label = "actionRowScale",
        )
    Column(Modifier.fillMaxWidth()) {
        if (showTopHairline) RowHairline(palette.hair)
        Row(
            modifier = Modifier.fillMaxWidth().padding(end = if (trailing != null) 4.dp else 0.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Row(
                modifier =
                    Modifier.weight(1f)
                        .scale(scale)
                        .pressWash(pressed, palette)
                        .clickable(
                            interactionSource = interaction,
                            indication = null,
                            role = Role.Button,
                            onClick = onClick,
                        )
                        .heightIn(min = if (bottomAction != null) 48.dp else 56.dp)
                        .padding(
                            start = 14.dp,
                            end = if (trailing != null) 4.dp else 14.dp,
                            top = 8.dp,
                            bottom = if (bottomAction != null) 2.dp else 8.dp,
                        ),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                SearchDiscBadge(spec = badge, discSize = 36.dp, glyphSize = 18.dp)
                Spacer(Modifier.width(12.dp))
                Column(Modifier.weight(1f)) {
                    Text(
                        text = title,
                        fontSize = 16.sp,
                        lineHeight = 21.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = titleColor,
                        maxLines = 3,
                        overflow = TextOverflow.Ellipsis,
                    )
                    if (subtitle.isNotBlank()) {
                        Text(
                            text = subtitle,
                            fontSize = 13.sp,
                            lineHeight = 17.sp,
                            color = palette.barSecondary,
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.padding(top = 1.dp),
                        )
                    }
                }
            }
            if (trailing != null) trailing()
        }
        if (bottomAction != null) {
            Row(
                modifier = Modifier.fillMaxWidth().padding(start = 62.dp, end = 12.dp, bottom = 2.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                bottomAction()
            }
        }
    }
}

@Composable
private fun SeePlacesOnMapRow(
    count: Int,
    verb: String,
    palette: SearchPalette,
    reducedMotion: Boolean,
    showTopHairline: Boolean,
    onClick: () -> Unit,
) {
    val template = tr(if (verb == "See") "See {1} places on the map" else "Show {1} places on the map")
    SearchActionRow(
        badge = SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.FOLDED_MAP),
        title = template.replace("{1}", count.toString()),
        subtitle = "",
        palette = palette,
        reducedMotion = reducedMotion,
        showTopHairline = showTopHairline,
        titleColor = palette.accentInk,
        onClick = onClick,
    )
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun TypedPlaceResultRow(
    row: PreparedPlaceRow,
    palette: SearchPalette,
    reducedMotion: Boolean,
    showStar: Boolean,
    showTopHairline: Boolean,
    onSelect: () -> Unit,
    onDepartures: () -> Unit,
    onToggleStar: () -> Unit,
    onFill: (() -> Unit)?,
) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val title = displayTitleFor(row.place, row.titleText)
    val rtl = LocalLayoutDirection.current == LayoutDirection.Rtl
    val fontScale = LocalDensity.current.fontScale.coerceAtLeast(1f)
    val trailingCount = (if (showStar) 1 else 0) + (if (onFill != null) 1 else 0)

    @Composable
    fun TrailingActions() {
        if (showStar) {
            val starDesc =
                when (row.savedRole) {
                    "home" -> tr("Home")
                    "work" -> tr("Work")
                    "fav" -> tr("Remove from saved places")
                    else -> tr("Save this place")
                }
            SearchIconButton(
                contentDescription = starDesc,
                reducedMotion = reducedMotion,
                onClick = onToggleStar,
            ) {
                when (row.savedRole) {
                    "home" -> StrokedGlyph(SearchGlyphs.HOME, palette.accentInk, Modifier.size(17.dp))
                    "work" -> StrokedGlyph(SearchGlyphs.WORK, palette.accentInk, Modifier.size(17.dp))
                    "fav" -> StrokedGlyph(SearchGlyphs.STAR, Color(palette.sun), Modifier.size(18.dp), filled = true)
                    else ->
                        StrokedGlyph(SearchGlyphs.STAR, palette.barSecondary, Modifier.size(17.dp), strokeWidth = 1.85f)
                }
            }
        }
        if (onFill != null) {
            SearchIconButton(
                contentDescription = tr("Fill in the search box"),
                reducedMotion = reducedMotion,
                onClick = onFill,
            ) {
                StrokedGlyph(
                    path = SearchGlyphs.FILL_ARROW,
                    tint = palette.barSecondary,
                    modifier = Modifier.size(16.dp).graphicsLayer { if (rtl) scaleX = -1f },
                    strokeWidth = 2.0f,
                )
            }
        }
    }

    BoxWithConstraints(Modifier.fillMaxWidth()) {
        val inlineTrailingWidth = if (trailingCount > 0) (trailingCount * 48).dp + 4.dp else 0.dp
        val inlineTextWidth = maxWidth - 62.dp - inlineTrailingWidth - 4.dp
        // Stations already have a second row for Departures, so pairing Star/Fill there on compact or
        // large-font widths frees the station title without adding height. POIs/addresses keep icon-only
        // actions inline unless the text column would genuinely be crushed, avoiding orphan rows.
        val moveTrailingToSecondRow =
            trailingCount > 0 &&
                if (row.isStation) {
                    maxWidth < 360.dp || fontScale >= 1.25f
                } else {
                    inlineTextWidth < 130.dp || (inlineTextWidth < 150.dp && fontScale >= 1.7f)
                }
        val secondRowNeeded =
            (if (row.isStation) (92f * fontScale).dp else 0.dp) +
                (if (moveTrailingToSecondRow) (trailingCount * 48).dp else 0.dp) +
                8.dp
        val secondRowStart = if ((maxWidth - 62.dp - 4.dp) >= secondRowNeeded) 62.dp else 14.dp

        Column(Modifier.fillMaxWidth()) {
            if (showTopHairline) RowHairline(palette.hair)
            Row(
                modifier = Modifier.fillMaxWidth().padding(end = if (moveTrailingToSecondRow) 0.dp else 4.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Row(
                    modifier =
                        Modifier.weight(1f)
                            .pressWash(pressed, palette)
                            .clickable(
                                interactionSource = interaction,
                                indication = null,
                                role = Role.Button,
                                onClick = onSelect,
                            )
                            .heightIn(min = if (row.isStation || moveTrailingToSecondRow) 48.dp else 58.dp)
                            .padding(
                                start = 14.dp,
                                end = if (moveTrailingToSecondRow) 14.dp else 4.dp,
                                top = 8.dp,
                                bottom = if (row.isStation || moveTrailingToSecondRow) 2.dp else 8.dp,
                            ),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    SearchDiscBadge(spec = row.badge, discSize = 36.dp, glyphSize = 18.dp)
                    Spacer(Modifier.width(12.dp))

                    Column(Modifier.weight(1f)) {
                        Text(
                            text = title,
                            fontSize = 16.5.sp,
                            lineHeight = 21.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = palette.barText,
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis,
                        )

                        if (row.isStation) {
                            val prefix =
                                remember(row.subtitleText, row.distanceText) {
                                    listOf(row.subtitleText, row.distanceText)
                                        .filter { it.isNotBlank() }
                                        .joinToString(" · ")
                                }
                            if (prefix.isNotBlank()) {
                                Text(
                                    text = prefix,
                                    fontSize = 13.sp,
                                    lineHeight = 17.sp,
                                    color = palette.barSecondary,
                                    maxLines = 2,
                                    overflow = TextOverflow.Ellipsis,
                                    modifier = Modifier.padding(top = 1.dp),
                                )
                            }
                        } else {
                            val sub = buildDropdownSubtitle(row, palette)
                            if (sub.isNotEmpty()) {
                                Text(
                                    text = sub,
                                    fontSize = 13.sp,
                                    lineHeight = 17.sp,
                                    color = palette.barSecondary,
                                    maxLines = 2,
                                    overflow = TextOverflow.Ellipsis,
                                    modifier = Modifier.padding(top = 1.dp),
                                )
                            }
                        }
                    }
                }

                if (!moveTrailingToSecondRow) {
                    TrailingActions()
                }
            }

            if (row.isStation || moveTrailingToSecondRow) {
                FlowRow(
                    modifier = Modifier.fillMaxWidth().padding(start = secondRowStart, end = 4.dp, bottom = 2.dp),
                    horizontalArrangement =
                        when {
                            row.isStation && moveTrailingToSecondRow -> Arrangement.SpaceBetween
                            !row.isStation && moveTrailingToSecondRow -> Arrangement.End
                            else -> Arrangement.Start
                        },
                    verticalArrangement = Arrangement.spacedBy(0.dp),
                    itemVerticalAlignment = Alignment.CenterVertically,
                ) {
                    if (row.isStation) {
                        InlineDeparturesChip(palette = palette, onClick = onDepartures)
                    }
                    if (moveTrailingToSecondRow) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            TrailingActions()
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun InlineDeparturesChip(
    palette: SearchPalette,
    onClick: () -> Unit,
) {
    val label = tr("Departures")
    Box(
        modifier =
            Modifier.heightIn(min = 48.dp)
                .widthIn(min = 48.dp)
                .clickable(role = Role.Button, onClick = onClick)
                .padding(top = 5.dp, end = 6.dp, bottom = 5.dp),
        contentAlignment = Alignment.CenterStart,
    ) {
        Row(
            modifier =
                Modifier.heightIn(min = 34.dp)
                    .clip(RoundedCornerShape(999.dp))
                    .chipWash(palette, RoundedCornerShape(999.dp))
                    .padding(horizontal = 10.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(5.dp),
        ) {
            StrokedGlyph(
                path = SearchGlyphs.DEPARTURES_BOARD,
                tint = palette.accentInk,
                modifier = Modifier.size(14.dp),
                strokeWidth = 2.1f,
            )
            Text(
                text = label,
                fontSize = 13.sp,
                lineHeight = 16.sp,
                fontWeight = FontWeight.SemiBold,
                color = palette.accentInk,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

@Composable
private fun buildDropdownSubtitle(row: PreparedPlaceRow, palette: SearchPalette): AnnotatedString {
    val open = row.openState
    val parts = row.subtitleText
    if (open == null) return remember(parts) { AnnotatedString(parts) }
    val openWord =
        tr(
            when {
                open.always -> "Open 24 hours"
                open.open -> "Open"
                else -> "Closed"
            },
        )
    val openColor = if (open.open) palette.openGreen else palette.alert
    return remember(openWord, openColor, parts) {
        buildAnnotatedString {
            withStyle(SpanStyle(color = openColor, fontWeight = FontWeight.SemiBold)) {
                append(openWord)
            }
            if (parts.isNotBlank()) {
                append(" · ")
                append(parts)
            }
        }
    }
}

@Composable
private fun ShowMoreRow(
    palette: SearchPalette,
    reducedMotion: Boolean,
    hiddenCount: Int = 0,
    onClick: () -> Unit,
) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by
        animateFloatAsState(
            targetValue = if (pressed) 0.99f else 1f,
            animationSpec = SantiagoMotion.springTween(150, reducedMotion),
            label = "showMoreScale",
        )
    Column(Modifier.fillMaxWidth()) {
        RowHairline(palette.hair)
        Row(
            modifier =
                Modifier.fillMaxWidth()
                    .scale(scale)
                    .pressWash(pressed, palette)
                    .clickable(
                        interactionSource = interaction,
                        indication = null,
                        role = Role.Button,
                        onClick = onClick,
                    )
                    .heightIn(min = 48.dp)
                    .padding(start = 62.dp, end = 16.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(
                text = tr("Show more…"),
                modifier = Modifier.weight(1f),
                fontSize = 14.sp,
                fontWeight = FontWeight.SemiBold,
                color = palette.accentInk,
            )
            if (hiddenCount > 0) {
                Box(
                    modifier =
                        Modifier.clip(RoundedCornerShape(999.dp))
                            .chipWash(palette, RoundedCornerShape(999.dp))
                            .padding(horizontal = 8.dp, vertical = 2.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    Text(
                        text = "+$hiddenCount",
                        fontSize = 12.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = palette.barSecondary,
                    )
                }
            }
        }
    }
}

// ============================================================================================
// Category / Place List Bottom Sheet (.kj.psheet — when model.category != null)
// ============================================================================================

@Composable
internal fun CategoryPlaceSheet(
    category: Category,
    results: SearchResults?,
    rows: List<PreparedPlaceRow>,
    busy: Boolean,
    list: LazyListState,
    palette: SearchPalette,
    reducedMotion: Boolean,
    pickingRole: Boolean,
    announcement: String,
    onSearchArea: () -> Unit,
    onRetry: () -> Unit,
    onClose: () -> Unit,
    onSelectPlace: (PreparedPlaceRow) -> Unit,
    modifier: Modifier = Modifier,
) {
    // Never pass synthetic raw user queries ("“Migros”") to tr(); only static category labels.
    val isSyntheticQuery = category.tags.isEmpty()
    val headingText = if (isSyntheticQuery) category.label else tr(category.label)

    val subtitleText =
        when {
            busy && rows.isEmpty() -> {
                if (!isSyntheticQuery) {
                    tr("Finding the best {1} here…")
                        .replace(
                            "{1}",
                            headingText.lowercase(Locale.forLanguageTag(currentTranslationSnapshot().language)),
                        )
                } else {
                    tr("Searching…")
                }
            }
            results != null -> {
                val count = rows.size
                val countLabel = tr(if (count == 1) "{1} place" else "{1} places").replace("{1}", count.toString())
                val around = results.around
                buildList {
                        if (around != null) add("${tr("Near")} ${around.name}")
                        add(countLabel)
                        if (results.openNow) add(tr("Open"))
                    }
                    .joinToString(" · ")
            }
            else -> ""
        }

    Column(
        modifier = modifier.fillMaxWidth().background(palette.sheetSurface),
    ) {
        if (announcement.isNotEmpty()) {
            Box(
                Modifier.size(0.dp).semantics {
                    liveRegion = LiveRegionMode.Polite
                    contentDescription = announcement
                },
            )
        }

        // .ps-head — keep title full-width beside Close, and place "Search this area" on its own responsive row
        Column(
            modifier = Modifier.fillMaxWidth().padding(start = 16.dp, end = 10.dp, top = 4.dp, bottom = 10.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.Top,
            ) {
                Column(Modifier.weight(1f).padding(top = 6.dp, end = 8.dp)) {
                    Text(
                        text = headingText,
                        modifier = Modifier.semantics { heading() },
                        fontSize = 18.sp,
                        lineHeight = 23.sp,
                        fontWeight = FontWeight.Bold,
                        letterSpacing = (-0.2).sp,
                        color = palette.sheetInk,
                        maxLines = 3,
                        overflow = TextOverflow.Ellipsis,
                    )
                    if (subtitleText.isNotBlank()) {
                        Text(
                            text = subtitleText,
                            fontSize = 13.sp,
                            lineHeight = 17.sp,
                            color = palette.sheetInk3,
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.padding(top = 2.dp),
                        )
                    }
                }

                val closeDesc = tr("Close")
                SearchIconButton(
                    contentDescription = closeDesc,
                    reducedMotion = reducedMotion,
                    onClick = onClose,
                ) {
                    Box(
                        modifier = Modifier.size(36.dp).clip(CircleShape).background(palette.sheetTonal),
                        contentAlignment = Alignment.Center,
                    ) {
                        StrokedGlyph(
                            path = SearchGlyphs.CLOSE,
                            tint = palette.sheetInk2,
                            modifier = Modifier.size(16.dp),
                            strokeWidth = 2.2f,
                        )
                    }
                }
            }

            SearchAreaPill(
                palette = palette,
                reducedMotion = reducedMotion,
                onClick = onSearchArea,
                modifier = Modifier.padding(top = 4.dp, end = 6.dp),
            )
        }

        HorizontalDivider(color = palette.sheetLine, thickness = 0.5.dp)

        // .ps-body
        LazyColumn(
            state = list,
            modifier = Modifier.fillMaxWidth().weight(1f, fill = false),
            contentPadding = PaddingValues(bottom = 20.dp),
        ) {
            if (results?.offline == true) {
                item(key = "sheet-outage") {
                    OutageBanner(
                        message = tr("Search is unavailable. Showing only places of this kind saved on this device."),
                        palette = palette,
                        onRetry = onRetry,
                    )
                }
            }

            if (busy && rows.isEmpty()) {
                items(4, key = { "skel:$it" }) {
                    CategorySkeletonCard(palette = palette, reducedMotion = reducedMotion)
                }
            } else if (!busy && results != null && rows.isEmpty() && !results.offline) {
                item(key = "sheet-empty") {
                    Column(
                        modifier = Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 28.dp),
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        Box(
                            modifier = Modifier.size(44.dp).clip(CircleShape).background(palette.sheetTonal),
                            contentAlignment = Alignment.Center,
                        ) {
                            StrokedGlyph(
                                path = SearchGlyphs.SEARCH,
                                tint = palette.sheetInk3,
                                modifier = Modifier.size(20.dp),
                                strokeWidth = 2.0f,
                            )
                        }
                        Text(
                            text =
                                tr(
                                    if (results.openNow) "Nothing open found here right now."
                                    else "Nothing found here.",
                                ),
                            fontSize = 14.5.sp,
                            color = palette.sheetInk2,
                            textAlign = TextAlign.Center,
                        )
                        HeaderActionLink(
                            label = tr("Retry"),
                            color = palette.accentInk,
                            onClick = onRetry,
                        )
                    }
                }
            } else {
                itemsIndexed(
                    rows,
                    key = { _, r -> r.key },
                    contentType = { _, _ -> "cat-place" },
                ) { idx, row ->
                    CategoryPlaceRow(
                        row = row,
                        palette = palette,
                        showTopHairline = idx > 0,
                        pickingRole = pickingRole,
                        onClick = { onSelectPlace(row) },
                    )
                }
                if (rows.isNotEmpty()) {
                    item(key = "sheet-osm-credit") {
                        OsmCreditFooter(color = palette.sheetInk3)
                    }
                }
            }
        }
    }
}

@Composable
private fun SearchAreaPill(
    palette: SearchPalette,
    reducedMotion: Boolean,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by
        animateFloatAsState(
            targetValue = if (pressed) 0.95f else 1f,
            animationSpec = SantiagoMotion.springTween(170, reducedMotion),
            label = "areaPillScale",
        )
    Box(
        modifier =
            modifier
                .heightIn(min = 48.dp)
                .scale(scale)
                .clickable(
                    interactionSource = interaction,
                    indication = null,
                    role = Role.Button,
                    onClick = onClick,
                ),
        contentAlignment = Alignment.CenterStart,
    ) {
        Row(
            modifier =
                Modifier.heightIn(min = 36.dp)
                    .clip(RoundedCornerShape(18.dp))
                    .background(if (pressed) palette.sheetTonal2 else palette.sheetTonal)
                    .padding(horizontal = 12.dp, vertical = 7.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            StrokedGlyph(
                path = SearchGlyphs.SEARCH,
                tint = palette.accentInk,
                modifier = Modifier.size(14.dp),
                strokeWidth = 2.2f,
            )
            Text(
                text = tr("Search this area"),
                fontSize = 13.sp,
                lineHeight = 17.sp,
                fontWeight = FontWeight.SemiBold,
                color = palette.accentInk,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

@Composable
private fun CategorySkeletonCard(
    palette: SearchPalette,
    reducedMotion: Boolean,
) {
    val brush =
        if (reducedMotion) {
            SolidColor(palette.sheetTonal)
        } else {
            val transition = rememberInfiniteTransition(label = "psSkeleton")
            val offset by
                transition.animateFloat(
                    initialValue = -300f,
                    targetValue = 900f,
                    animationSpec =
                        infiniteRepeatable(
                            animation = tween(durationMillis = 1250, easing = LinearEasing),
                            repeatMode = RepeatMode.Restart,
                        ),
                    label = "psSkeletonOffset",
                )
            Brush.linearGradient(
                colors = listOf(palette.sheetTonal, palette.sheetTonal2, palette.sheetTonal),
                start = Offset(offset, 0f),
                end = Offset(offset + 280f, 0f),
            )
        }

    Row(
        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f).padding(end = 16.dp), verticalArrangement = Arrangement.spacedBy(7.dp)) {
            Box(Modifier.fillMaxWidth(0.58f).height(15.dp).clip(RoundedCornerShape(6.dp)).background(brush))
            Box(Modifier.fillMaxWidth(0.36f).height(12.dp).clip(RoundedCornerShape(5.dp)).background(brush))
            Box(Modifier.fillMaxWidth(0.72f).height(12.dp).clip(RoundedCornerShape(5.dp)).background(brush))
        }
        Box(Modifier.size(44.dp).clip(CircleShape).background(brush))
    }
}

@Composable
internal fun CategoryPlaceRow(
    row: PreparedPlaceRow,
    palette: SearchPalette,
    showTopHairline: Boolean,
    pickingRole: Boolean,
    onClick: () -> Unit,
) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val title = displayTitleFor(row.place, row.titleText)
    val metaLine = buildCategoryMetaLine(row, palette)
    val showKind = row.kindLine.isNotBlank() && !row.kindLine.equals(title, ignoreCase = true)

    Column(Modifier.fillMaxWidth()) {
        if (showTopHairline) {
            HorizontalDivider(
                modifier = Modifier.padding(horizontal = 16.dp),
                color = palette.sheetLine,
                thickness = 0.5.dp,
            )
        }
        Row(
            modifier =
                Modifier.fillMaxWidth()
                    .background(if (pressed) palette.sheetTonal.copy(alpha = 0.65f) else Color.Transparent)
                    .clickable(
                        interactionSource = interaction,
                        indication = null,
                        role = Role.Button,
                        onClick = onClick,
                    )
                    .heightIn(min = 70.dp)
                    .padding(horizontal = 16.dp, vertical = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Column(Modifier.weight(1f).padding(end = 14.dp)) {
                Text(
                    text = title,
                    fontSize = 16.sp,
                    lineHeight = 21.sp,
                    fontWeight = FontWeight.Bold,
                    color = palette.sheetInk,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
                if (showKind) {
                    Text(
                        text = row.kindLine,
                        fontSize = 13.5.sp,
                        lineHeight = 18.sp,
                        color = palette.sheetInk2,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.padding(top = 1.dp),
                    )
                }
                if (metaLine.isNotEmpty()) {
                    Text(
                        text = metaLine,
                        fontSize = 13.5.sp,
                        lineHeight = 18.sp,
                        color = palette.sheetInk3,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.padding(top = 2.dp),
                    )
                }
            }

            Box(contentAlignment = Alignment.BottomEnd) {
                SearchDiscBadge(
                    spec = row.badge,
                    discSize = 44.dp,
                    glyphSize = 22.dp,
                )
                if (!pickingRole && row.savedRole != null) {
                    Box(
                        modifier =
                            Modifier.size(18.dp)
                                .clip(CircleShape)
                                .background(Color(palette.sun))
                                .border(1.5.dp, palette.sheetSurface, CircleShape),
                        contentAlignment = Alignment.Center,
                    ) {
                        StrokedGlyph(
                            path = SearchGlyphs.STAR,
                            tint = Color(palette.onSun),
                            modifier = Modifier.size(10.dp),
                            strokeWidth = 2.2f,
                            filled = true,
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun buildCategoryMetaLine(row: PreparedPlaceRow, palette: SearchPalette): AnnotatedString {
    val open = row.openState
    val tail =
        remember(row.distanceText, row.addressText) {
            listOf(row.distanceText, row.addressText).filter { it.isNotBlank() }.joinToString(" · ")
        }
    if (open == null) return remember(tail) { AnnotatedString(tail) }

    val headWord =
        tr(
            when {
                open.always -> "Open 24 hours"
                open.open -> "Open"
                else -> "Closed"
            },
        )
    val headColor = if (open.open) palette.openGreen else palette.alert
    val detailText =
        if (open.always || open.verb == null) ""
        else {
            val verbWord = tr(open.verb)
            val dayPrefix =
                when (open.day) {
                    null -> ""
                    OpenState.TOMORROW -> tr("tomorrow") + " "
                    else -> SHORT_DAYS.getOrNull(open.day)?.let { tr(it) + " " }.orEmpty()
                }
            " · $verbWord $dayPrefix${open.time.orEmpty()}"
        }

    return remember(headWord, headColor, detailText, tail) {
        buildAnnotatedString {
            withStyle(SpanStyle(color = headColor, fontWeight = FontWeight.SemiBold)) {
                append(headWord)
            }
            if (detailText.isNotEmpty()) append(detailText)
            if (tail.isNotBlank()) {
                append(" · ")
                append(tail)
            }
        }
    }
}

// ============================================================================================
// Shared Helpers: Outage, Swisstopo Opt-In, Status, Attribution & 44dp Touch Icon Button
// ============================================================================================

@Composable
private fun RowHairline(color: Color, startIndent: Dp = 62.dp) {
    HorizontalDivider(
        modifier = Modifier.padding(start = startIndent, end = 14.dp),
        color = color,
        thickness = 0.5.dp,
    )
}

@Composable
private fun SearchIconButton(
    contentDescription: String,
    reducedMotion: Boolean,
    onClick: () -> Unit,
    content: @Composable () -> Unit,
) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by
        animateFloatAsState(
            targetValue = if (pressed) 0.90f else 1f,
            animationSpec = SantiagoMotion.springTween(160, reducedMotion),
            label = "searchIconScale",
        )
    Box(
        modifier =
            Modifier.size(48.dp)
                .scale(scale)
                .clip(CircleShape)
                .clickable(
                    interactionSource = interaction,
                    indication = null,
                    role = Role.Button,
                    onClick = onClick,
                )
                .semantics { this.contentDescription = contentDescription },
        contentAlignment = Alignment.Center,
    ) {
        content()
    }
}

@Composable
private fun OutageBanner(
    message: String,
    palette: SearchPalette,
    onRetry: () -> Unit,
) {
    Row(
        modifier =
            Modifier.fillMaxWidth()
                .padding(horizontal = 12.dp, vertical = 6.dp)
                .clip(RoundedCornerShape(14.dp))
                .background(palette.alertWash)
                .border(
                    0.75.dp,
                    palette.alert.copy(alpha = if (palette.dark) 0.42f else 0.25f),
                    RoundedCornerShape(14.dp),
                )
                .padding(start = 12.dp, end = 6.dp, top = 8.dp, bottom = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Box(
            modifier = Modifier.size(30.dp).clip(CircleShape).background(palette.alertDiscWash),
            contentAlignment = Alignment.Center,
        ) {
            StrokedGlyph(
                path = SearchGlyphs.SHIELD,
                tint = palette.alert,
                modifier = Modifier.size(16.dp),
                strokeWidth = 2.1f,
            )
        }
        Text(
            text = message,
            modifier = Modifier.weight(1f),
            fontSize = 13.sp,
            lineHeight = 17.sp,
            color = palette.barText,
        )
        HeaderActionLink(label = tr("Retry"), color = palette.accentInk, onClick = onRetry)
    }
}

/** Stands in for the answer in all of the [room], in pixels, that the card had before. */
@Composable
private fun SearchingStatusRow(palette: SearchPalette, reducedMotion: Boolean, room: Int) {
    val density = LocalDensity.current
    val rows = remember { with(density) { ((room.toDp() - 4.dp) / 58.5.dp).toInt().coerceIn(3, 10) } }
    // Only read while drawing, so however many rows shimmer, a frame of it composes nothing.
    val offset =
        if (reducedMotion) null
        else {
            val transition = rememberInfiniteTransition(label = "searchRowSkeleton")
            transition.animateFloat(
                initialValue = -300f,
                targetValue = 900f,
                animationSpec =
                    infiniteRepeatable(
                        animation = tween(durationMillis = 1200, easing = LinearEasing),
                        repeatMode = RepeatMode.Restart,
                    ),
                label = "searchRowSkeletonOffset",
            )
        }
    val fill =
        remember(palette, offset) {
            val colors = listOf(palette.skeleton, palette.skeletonGlint, palette.skeleton)
            Modifier.drawBehind {
                if (offset == null) {
                    drawRect(palette.skeleton)
                } else {
                    val start = offset.value
                    drawRect(Brush.linearGradient(colors, start = Offset(start, 0f), end = Offset(start + 260f, 0f)))
                }
            }
        }
    val searchingLabel = tr("Searching…")
    Column(Modifier.fillMaxWidth().semantics { contentDescription = searchingLabel }) {
        repeat(rows) { idx ->
            if (idx > 0) RowHairline(palette.hair)
            Row(
                modifier = Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 11.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Box(Modifier.size(36.dp).clip(CircleShape).then(fill))
                Spacer(Modifier.width(12.dp))
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Box(
                        Modifier.fillMaxWidth(if (idx % 3 == 1) 0.48f else 0.62f)
                            .height(14.dp)
                            .clip(RoundedCornerShape(6.dp))
                            .then(fill),
                    )
                    Box(
                        Modifier.fillMaxWidth(if (idx % 3 == 2) 0.36f else 0.44f)
                            .height(11.dp)
                            .clip(RoundedCornerShape(5.dp))
                            .then(fill),
                    )
                }
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun EmptySearchRow(
    palette: SearchPalette,
    onChooseOnMap: () -> Unit,
    onDepartures: (() -> Unit)? = null,
) {
    Column(
        modifier = Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 22.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Box(
            modifier = Modifier.size(44.dp).clip(CircleShape).chipWash(palette, CircleShape),
            contentAlignment = Alignment.Center,
        ) {
            StrokedGlyph(
                path = SearchGlyphs.SEARCH,
                tint = palette.barSecondary,
                modifier = Modifier.size(20.dp),
                strokeWidth = 2.0f,
            )
        }
        Text(
            text = tr("No results"),
            fontSize = 15.sp,
            fontWeight = FontWeight.SemiBold,
            color = palette.barText,
            textAlign = TextAlign.Center,
        )
        FlowRow(
            horizontalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterHorizontally),
            verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            HeaderActionLink(
                label = tr("Choose on map"),
                color = palette.accentInk,
                onClick = onChooseOnMap,
            )
            if (onDepartures != null) {
                HeaderActionLink(
                    label = tr("Departures"),
                    color = palette.accentInk,
                    onClick = onDepartures,
                )
            }
        }
    }
}

@Composable
private fun OsmCreditFooter(color: Color) {
    Text(
        text = tr("Places © OpenStreetMap contributors"),
        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp),
        fontSize = 11.sp,
        lineHeight = 15.sp,
        color = color,
        textAlign = TextAlign.Center,
    )
}

internal sealed interface SwisstopoState {
    data object Idle : SwisstopoState

    data object Busy : SwisstopoState

    data object Failed : SwisstopoState

    data class Done(val items: List<Place>) : SwisstopoState
}

/** "Search with swisstopo": privacy notice stated upfront before anything leaves the device. */
@Composable
private fun SwisstopoOffer(
    state: SwisstopoState,
    palette: SearchPalette,
    ask: () -> Unit,
) {
    Column(
        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        when (state) {
            SwisstopoState.Busy ->
                CircularProgressIndicator(
                    modifier = Modifier.size(20.dp),
                    strokeWidth = 2.dp,
                    color = palette.accentInk,
                )
            is SwisstopoState.Done ->
                if (state.items.isEmpty()) {
                    Text(
                        text = tr("swisstopo found nothing for this text."),
                        fontSize = 13.sp,
                        color = palette.barSecondary,
                        textAlign = TextAlign.Center,
                    )
                }
            else -> {
                Row(
                    modifier =
                        Modifier.heightIn(min = 48.dp)
                            .clip(RoundedCornerShape(999.dp))
                            .border(1.dp, palette.hair, RoundedCornerShape(999.dp))
                            .clickable(role = Role.Button, onClick = ask)
                            .padding(horizontal = 16.dp, vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    StrokedGlyph(
                        path = SearchGlyphs.SEARCH,
                        tint = palette.accentInk,
                        modifier = Modifier.size(16.dp),
                        strokeWidth = 2.2f,
                    )
                    Text(
                        text =
                            tr(if (state == SwisstopoState.Failed) "Try swisstopo again" else "Search with swisstopo"),
                        fontSize = 13.5.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = palette.accentInk,
                    )
                }
            }
        }
        if (state !is SwisstopoState.Done) {
            Text(
                text =
                    tr(
                        if (state == SwisstopoState.Failed) "swisstopo did not answer."
                        else
                            "Only the text you typed is sent to swisstopo (geo.admin.ch). Not your location, saved places or history.",
                    ),
                fontSize = 12.sp,
                lineHeight = 16.sp,
                color = palette.barSecondary,
                textAlign = TextAlign.Center,
            )
        }
    }
}
