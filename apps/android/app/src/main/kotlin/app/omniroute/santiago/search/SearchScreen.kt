package app.omniroute.santiago.search

import androidx.compose.animation.animateContentSize
import androidx.compose.animation.core.VisibilityThreshold
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyItemScope
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.layout.findRootCoordinates
import androidx.compose.ui.layout.layout
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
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
import app.omniroute.santiago.map.VehicleLineResults
import app.omniroute.santiago.places.localizedPlaceTitle
import app.omniroute.santiago.places.swissNow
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
import app.omniroute.santiago.ui.SearchShellState
import app.omniroute.santiago.ui.coverPaneGlass
import app.omniroute.santiago.ui.currentTranslationSnapshot
import app.omniroute.santiago.ui.displayName
import app.omniroute.santiago.ui.glass.LocalGlassExitGroup
import app.omniroute.santiago.ui.isReducedMotion
import app.omniroute.santiago.ui.searchPaneSurface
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
 * The results pane gets real glass while it is a small, resting card (the keyboard is up and nothing is typed). While
 * answers come and go it resizes with every keystroke, and a tall one would blur most of the screen: both keep the
 * matching frosted look instead.
 */
internal fun searchPaneLiveBackdrop(headerLive: Boolean, resting: Boolean, compact: Boolean): Boolean =
    headerLive && resting && compact

/** Whether the pane is small enough for live glass, with a margin so that a size near the limit does not flicker. */
internal fun searchPaneCompact(before: Boolean, paneArea: Float, windowArea: Float): Boolean =
    windowArea > 0f && paneArea > 0f && paneArea / windowArea <= if (before) 0.52f else 0.45f

/** How much of the frosted body stays over the live glass under results: they are read, not glanced at. */
private const val PANE_BODY = 0.62f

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

    fun LazyListScope.historyRows(prefix: String, entries: List<Recent>) {
        settlingItems(reducedMotion, entries, key = { _, r -> "$prefix:${r.id}" }) { idx, rec ->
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

    fun LazyListScope.placeRows(
        rows: List<PreparedPlaceRow>,
        separateFirst: Boolean = false,
        allowFill: Boolean = true,
        onSelect: (PreparedPlaceRow) -> Unit,
    ) {
        settlingItems(
            reducedMotion,
            rows,
            key = { _, r -> r.key },
            contentType = { _, _ -> "place-row" },
            fades = rowsJoin,
        ) { idx, row ->
            TypedPlaceResultRow(
                row = row,
                palette = palette,
                reducedMotion = reducedMotion,
                showStar = search.role == null,
                showTopHairline = idx > 0 || separateFirst,
                onSelect = { onSelect(row) },
                onDepartures = {
                    keyboard?.hide()
                    model.show(row.place)
                },
                onToggleStar = { model.toggleFavorite(row.place) },
                onFill = if (allowFill) ({ fill(row.place, row.titleText) }) else null,
            )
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
                                        // Leave room for at least one recent search above the keyboard on narrow
                                        // screens.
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
                                                    model.openShared(trip.trip)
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
                                        historyRows("rec", recentEmpty)
                                    }

                                    if (frequentEmpty.isNotEmpty()) {
                                        item(key = "frequent-head") {
                                            SearchSectionHeader(title = tr("Frequent"), palette = palette)
                                        }
                                        historyRows("freq", frequentEmpty)
                                    }

                                    if (forYou.all.isNotEmpty()) {
                                        if (newcomerItems.isNotEmpty()) {
                                            item(key = "newcomer-head") {
                                                SearchSectionHeader(title = tr("New to Switzerland"), palette = palette)
                                            }
                                            item(key = "newcomer-chips") {
                                                CategoryChipGrid(
                                                    items = newcomerItems,
                                                    palette = palette,
                                                    reducedMotion = reducedMotion,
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
                                                    palette = palette,
                                                    reducedMotion = reducedMotion,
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
                                        SavedPlaceRow(
                                            saved = p,
                                            language = language,
                                            palette = palette,
                                            reducedMotion = reducedMotion,
                                            showTopHairline = idx > 0 || addonTyped != null || suggested.isNotEmpty(),
                                            onClick = { choose(p.place) },
                                            onDepartures = {
                                                keyboard?.hide()
                                                model.show(p.place)
                                            },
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

                                val hasSuggestions =
                                    addonTyped != null ||
                                        suggested.isNotEmpty() ||
                                        saved.isNotEmpty() ||
                                        typedHistory.isNotEmpty()
                                if (seeOnMapAbove) {
                                    item(key = "see-map-top") {
                                        SeePlacesOnMapRow(
                                            count = placeDestCount,
                                            verb = "See",
                                            palette = palette,
                                            reducedMotion = reducedMotion,
                                            showTopHairline = hasSuggestions,
                                            onClick = ::openPlacesOnMap,
                                        )
                                    }
                                }

                                if (preparedSwisstopo.isNotEmpty()) {
                                    item(key = "swisstopo-head") {
                                        SearchSectionHeader(title = tr("From swisstopo"), palette = palette)
                                    }
                                    placeRows(preparedSwisstopo) { choose(it.place) }
                                }

                                val hasPrecedingRows = hasSuggestions || seeOnMapAbove || preparedSwisstopo.isNotEmpty()

                                if (visibleResults.isNotEmpty() && hasSuggestions) {
                                    item(key = "results-head") {
                                        SearchSectionHeader(title = tr("Results"), palette = palette)
                                    }
                                }

                                placeRows(
                                    visibleResults,
                                    separateFirst = hasPrecedingRows && !hasSuggestions,
                                    onSelect = ::selectResult,
                                )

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
                                    placeRows(preparedNearby, allowFill = false) { row ->
                                        keyboard?.hide()
                                        if (endpoint) choose(row.place) else model.placeTapped(row.place)
                                    }
                                }

                                val nothingShown =
                                    visibleResults.isEmpty() &&
                                        preparedNearby.isEmpty() &&
                                        preparedSwisstopo.isEmpty() &&
                                        !hasSuggestions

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
            routeLabel = "${trip.trip.from.displayName()} → ${trip.trip.to.displayName()}",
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
