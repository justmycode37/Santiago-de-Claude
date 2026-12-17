package app.omniroute.santiago.search

import app.omniroute.santiago.places.localizedPlaceTitle
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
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
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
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
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.draw.scale
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.Locate
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.isStation
import app.omniroute.santiago.community.CommunityLaunch
import app.omniroute.santiago.community.searchCommunity
import app.omniroute.santiago.map.VehicleLineResults
import app.omniroute.santiago.places.OpenState
import app.omniroute.santiago.places.swissNow
import app.omniroute.santiago.sharing.shareFrom
import app.omniroute.santiago.sharing.shareTo
import app.omniroute.santiago.storage.Recent
import app.omniroute.santiago.storage.SavedPlace
import app.omniroute.santiago.storage.SavedTrip
import app.omniroute.santiago.ui.SantiagoMotion
import app.omniroute.santiago.ui.currentTranslationSnapshot
import app.omniroute.santiago.ui.displayName
import app.omniroute.santiago.ui.formatted
import app.omniroute.santiago.ui.isReducedMotion
import app.omniroute.santiago.ui.tr
import java.util.Locale
import kante.v1.Place
import kante.v1.PlaceKind
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.withContext

private const val COLLAPSED_RESULTS = 5
private val SHORT_DAYS = listOf("Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun")
private val NEWCOMER_KEYS = setOf(
    "Town halls & migration offices",
    "Language courses",
    "Supermarkets",
    "Pharmacies",
    "Doctors",
    "Post offices",
)

/** Retain the list while a place covers it and freeze its last results for the exit animation. */
internal data class CategoryPage(val category: Category, val list: LazyListState, val results: SearchResults?)

@Composable
internal fun rememberCategoryPage(model: Planner): CategoryPage? {
    val category = model.category ?: return null
    val list = remember(category, model.searchArea, model.searchAttempt) { LazyListState() }
    return CategoryPage(category, list, model.searchReply)
}

@Composable
internal fun SearchScreen(model: Planner, search: Panel.Search, modifier: Modifier = Modifier,
                          category: Category? = model.category, page: CategoryPage? = null) {
    val context = LocalContext.current
    val appContext = remember(context) { context.applicationContext }
    val keyboard = LocalSoftwareKeyboardController.current
    val focus = remember { FocusRequester() }
    val list = page?.list ?: rememberLazyListState()
    val dark = MaterialTheme.colorScheme.surface.luminance() < 0.5f
    val palette = remember(dark) { searchPalette(dark) }
    val reducedMotion = isReducedMotion

    val cat = category
    val query = model.query
    var text by remember(cat, search) { mutableStateOf(TextFieldValue(query, TextRange(query.length))) }
    LaunchedEffect(query) {
        if (query != text.text) {
            text = TextFieldValue(query, TextRange(query.length))
        }
    }

    val empty = query.isBlank() && cat == null
    val results = if (page == null) model.searchReply else page.results
    val library = model.library
    val prefs = model.settings.prefs
    val addons = model.settings.addons
    val language = currentTranslationSnapshot().language
    val endpoint = search.start || search.role != null

    var allCategories by remember { mutableStateOf(false) }
    var allSavedTrips by remember { mutableStateOf(false) }
    var resultsExpanded by remember(query, model.searchArea) { mutableStateOf(false) }

    // Matched on the device only: a saved place's private label never leaves the device.
    val saved = remember(library.places, query, cat) {
        if (cat == null && query.isNotBlank()) savedMatches(library.places, query) else emptyList()
    }
    val shownResults = remember(results, saved) { withoutSaved(results?.items.orEmpty(), saved) }

    val typedHistory = remember(library.recents, query, shownResults, saved, prefs.searchHistory, cat, search.role) {
        if (!prefs.searchHistory || cat != null || search.role != null || query.isBlank()) emptyList()
        else recentMatches(library.recents, query, shownResults, saved, System.currentTimeMillis())
    }

    val matchedTypedCategory = remember(model.categories, query, cat) {
        if (cat != null || query.length < 2) null else matchCategory(model.categories, query)
    }

    val suggested = remember(model.categories, query, cat, results?.category, endpoint) {
        if (cat != null || endpoint || results?.category != null || query.length < 3) emptyList()
        else suggestCategories(model.categories, query)
    }

    val addonTyped = remember(addons, query, cat, endpoint) {
        if (cat != null || endpoint || query.length < 3) null else addonForText(addons, query)
    }

    // Compute categories only when the empty search home is actually visible, never when opening a category sheet.
    val hour = remember(empty) { if (empty) swissHour(System.currentTimeMillis()) else 12 }
    val forYou = remember(empty, model.categories, addons, prefs.newcomer, hour, endpoint) {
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
    val skipCommunity = cat != null || results?.category != null || matchedTypedCategory != null ||
        trimmedQuery.length < 3 || parseCoordinate(trimmedQuery) != null
    val wantEvents = addons["events"] == true
    val wantPlaces = addons["places"] == true && !offlineResults
    val nearby by produceState<List<Place>>(
        emptyList(), trimmedQuery, skipCommunity, wantEvents, wantPlaces, model.searchNear, model.searchArea,
    ) {
        value = emptyList()
        if (!skipCommunity && (wantEvents || wantPlaces)) {
            delay(260)
            val area = model.searchArea
            val near = model.searchNear ?: model.center
            value = withContext(Dispatchers.Default) {
                searchCommunity(appContext, trimmedQuery, near, 8)
                    .filter { p ->
                        val isEvent = p.id.startsWith("ev:")
                        (if (isEvent) wantEvents else wantPlaces) && (area == null || area.holds(p))
                    }
                    .also { prewarmPlaceFacts(it, swissNow()) }
            }
        }
    }

    // Swisstopo fallback while the engine is out: strictly opt-in for the typed query alone.
    var swisstopoAsked by remember(query, model.searchArea, model.searchAttempt, language, cat) { mutableIntStateOf(0) }
    val swisstopo by produceState<SwisstopoState>(
        SwisstopoState.Idle, swisstopoAsked, query, model.searchArea, language,
    ) {
        if (swisstopoAsked == 0) {
            value = SwisstopoState.Idle
            return@produceState
        }
        value = SwisstopoState.Busy
        value = try {
            val items = withContext(Dispatchers.IO) {
                searchSwisstopo(query, language, model.searchArea)
            }
            SwisstopoState.Done(items)
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            SwisstopoState.Failed
        }
    }

    val fromSwisstopo = remember(swisstopo, shownResults, saved) {
        val raw = (swisstopo as? SwisstopoState.Done)?.items.orEmpty()
        if (raw.isEmpty()) emptyList()
        else raw.filter { p ->
            shownResults.none { sameSearchPlace(it, p) } && saved.none { sameSearchPlace(it.place, p) }
        }
    }
    val dedupedNearby = remember(nearby, shownResults, saved, fromSwisstopo) {
        if (nearby.isEmpty()) emptyList()
        else distinctPlaces(nearby).filter { p ->
            shownResults.none { sameSearchPlace(it, p) } &&
                saved.none { sameSearchPlace(it.place, p) } &&
                fromSwisstopo.none { sameSearchPlace(it, p) }
        }
    }

    // Minute-quantized ticker for opening-hours badges: only active while at least one displayed place has hours.
    val visibleSource = remember(shownResults, cat, resultsExpanded) {
        if (cat != null || resultsExpanded || shownResults.size <= COLLAPSED_RESULTS) shownResults
        else shownResults.take(COLLAPSED_RESULTS)
    }
    val hasOpeningHours = remember(visibleSource, fromSwisstopo, dedupedNearby) {
        visibleSource.any { it.hasInfo() && it.info.openingHours.isNotBlank() } ||
            fromSwisstopo.any { it.hasInfo() && it.info.openingHours.isNotBlank() } ||
            dedupedNearby.any { it.hasInfo() && it.info.openingHours.isNotBlank() }
    }
    var minuteTick by remember { mutableLongStateOf(System.currentTimeMillis() / 60_000L) }
    LaunchedEffect(hasOpeningHours) {
        if (!hasOpeningHours) return@LaunchedEffect
        minuteTick = System.currentTimeMillis() / 60_000L
        while (isActive) {
            delay(30_000L)
            minuteTick = System.currentTimeMillis() / 60_000L
        }
    }

    // Off-main-thread preparation of visible place rows (localized titles/kinds, opening hours, distances, badges, saved state).
    val preparedResults = rememberPreparedRows("res", visibleSource, library.places, language, palette, minuteTick)
    val preparedSwisstopo = rememberPreparedRows("sw", fromSwisstopo, library.places, language, palette, minuteTick)
    val preparedNearby = rememberPreparedRows("nb", dedupedNearby, library.places, language, palette, minuteTick)
    val placeDestCount = remember(shownResults) { shownResults.count(::isPlaceDestination) }

    val (recentEmpty, frequentEmpty) = remember(empty, prefs.searchHistory, library.recents, library.places, search.start) {
        if (!empty || !prefs.searchHistory || library.recents.isEmpty()) {
            emptyList<Recent>() to emptyList<Recent>()
        } else {
            val nowMs = System.currentTimeMillis()
            val unsaved = library.recents.filter { rec ->
                if (search.start && rec.origin != null) return@filter false
                val onlyDest = rec.destination?.takeIf { rec.origin == null }
                onlyDest == null || library.places.none { sameSearchPlace(it.place, onlyDest) }
            }
            val recent = unsaved.take(4)
            val frequent = unsaved.drop(4)
                .filter { it.score >= 1.5 }
                .sortedByDescending { it.weight(nowMs) }
                .take(3)
            recent to frequent
        }
    }
    val (newcomerItems, nearbyItems) = remember(forYou, allCategories, prefs.newcomer, endpoint) {
        val shownExplore = if (allCategories) forYou.all else forYou.first
        val newcomer = if (prefs.newcomer && !endpoint) {
            shownExplore.filter { it.label in NEWCOMER_KEYS }
        } else emptyList()
        val nearbyCats = if (newcomer.isEmpty()) shownExplore
        else shownExplore.filterNot { it.label in NEWCOMER_KEYS }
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

    fun fill(place: Place, fillTitle: String = place.name) {
        val address = place.kind == PlaceKind.PLACE_KIND_ADDRESS
        val next = fillText(fillTitle, address, query)
        val where = placeOf(address, place.detail)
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
            !model.searchBusy && top != null && (shownResults.size == 1 || nameFit(top.name, query) == 0) -> choose(top)
            !model.searchBusy && typedHistory.isNotEmpty() -> model.startFromHistory(typedHistory.first())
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
    LaunchedEffect(cat == null, search) {
        if (cat == null) {
            withFrameNanos {}
            runCatching { focus.requestFocus() }
        } else {
            keyboard?.hide()
        }
    }

    LaunchedEffect(query, cat, model.searchArea, model.searchAttempt) {
        if (page == null && list.firstVisibleItemIndex != 0) list.scrollToItem(0)
    }

    DisposableEffect(Unit) { onDispose { SearchFill.clear() } }
    LaunchedEffect(list.isScrollInProgress) { if (list.isScrollInProgress) keyboard?.hide() }

    // Debounced polite live-region result announcement (matches web ANNOUNCE_MS = 900).
    var announcement by remember { mutableStateOf("") }
    val countAnnounced = shownResults.size + saved.size + fromSwisstopo.size + dedupedNearby.size
    val noResultsLabel = tr("No results")
    val resultsTemplate = tr(if (countAnnounced == 1) "{1} place" else "{1} places")
    LaunchedEffect(empty, cat, model.searchBusy, results, countAnnounced, noResultsLabel, resultsTemplate) {
        if (empty || model.searchBusy || results == null) {
            announcement = ""
        } else {
            delay(900)
            announcement = if (countAnnounced == 0) noResultsLabel else resultsTemplate.replace("{1}", countAnnounced.toString())
        }
    }

    if (cat != null) {
        CategoryPlaceSheet(
            category = cat,
            results = results,
            rows = preparedResults,
            busy = model.searchBusy,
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

    val placeholderKey = when (search.role) {
        "home" -> "Search for your home"
        "work" -> "Search for your work"
        null -> when {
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
                    val normalized = if (next.text.length <= 200) next else {
                        val clipped = next.text.take(200)
                        next.copy(
                            text = clipped,
                            selection = TextRange(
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
                busy = model.searchBusy,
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
            )

            Surface(
                modifier = Modifier.fillMaxWidth().weight(1f, fill = false).padding(bottom = 12.dp),
                shape = RoundedCornerShape(18.dp),
                color = palette.barBg,
                shadowElevation = 5.dp,
                border = BorderStroke(0.5.dp, palette.hair),
            ) {
                LazyColumn(
                    state = list,
                    modifier = Modifier.fillMaxWidth(),
                    contentPadding = PaddingValues(vertical = 4.dp),
                ) {
                    if (empty) {
                        if (search.role != null) {
                            item(key = "role-head") {
                                RoleSettingHeader(
                                    role = search.role,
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
                                    onChooseOnMap = {
                                        keyboard?.hide()
                                        model.chooseOnMap(search)
                                    },
                                    onOpenSaved = {
                                        keyboard?.hide()
                                        model.push(Panel.Saved)
                                    },
                                )
                            }

                            if (!search.start && library.trips.isNotEmpty()) {
                                val shownTrips = if (allSavedTrips) library.trips else library.trips.take(3)
                                item(key = "trips-head") {
                                    SearchSectionHeader(
                                        title = tr("Saved journeys"),
                                        palette = palette,
                                        actionLabel = if (library.trips.size > 3) {
                                            tr(if (allSavedTrips) "Show fewer" else "Show all")
                                        } else null,
                                        onAction = { allSavedTrips = !allSavedTrips },
                                    )
                                }
                                itemsIndexed(shownTrips, key = { _, t -> "trip:${t.id}" }) { idx, trip ->
                                    SavedTripRow(
                                        trip = trip,
                                        palette = palette,
                                        reducedMotion = reducedMotion,
                                        showTopHairline = idx > 0,
                                        onOpen = {
                                            keyboard?.hide()
                                            model.openShared(trip.share)
                                        },
                                        onRemove = { library.removeTrip(trip.id) },
                                    )
                                }
                            }

                            if (recentEmpty.isNotEmpty()) {
                                item(key = "recent-head") {
                                    RecentSectionHeader(
                                        palette = palette,
                                        onClearAll = { library.clear() },
                                    )
                                }
                                itemsIndexed(recentEmpty, key = { _, r -> "rec:${r.id}" }) { idx, rec ->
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
                                itemsIndexed(frequentEmpty, key = { _, r -> "freq:${r.id}" }) { idx, rec ->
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

                            if (forYou.all.isNotEmpty() || !endpoint) {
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

                                if (nearbyItems.isNotEmpty() || !endpoint) {
                                    item(key = "nearby-head") {
                                        SearchSectionHeader(
                                            title = tr("Nearby"),
                                            palette = palette,
                                            actionLabel = if (forYou.rest.isNotEmpty()) {
                                                tr(if (allCategories) "Show less" else "Show all")
                                            } else null,
                                            onAction = { allCategories = !allCategories },
                                        )
                                    }
                                    item(key = "nearby-chips") {
                                        CategoryChipGrid(
                                            items = nearbyItems,
                                            includeDepartures = !endpoint,
                                            palette = palette,
                                            reducedMotion = reducedMotion,
                                            onDepartures = {
                                                keyboard?.hide()
                                                model.back()
                                                model.launchDepartures()
                                            },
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

                        if (results?.offline == true) {
                            item(key = "outage-banner") {
                                OutageBanner(
                                    message = tr("Search is unavailable. Showing only stops and map places saved on this device."),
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
                            itemsIndexed(suggested, key = { _, c -> "sug:${c.id}" }) { idx, c ->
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
                            itemsIndexed(saved, key = { _, p -> "saved:${p.id}" }) { idx, p ->
                                val placeTitle = localizedPlaceTitle(p.place, language)
                                val detail = localizedPlaceSubtitle(p.place, placeTitle, language)
                                val sub = buildList {
                                    if (p.role == "home") add(tr("Home"))
                                    else if (p.role == "work") add(tr("Work"))
                                    if (p.label != placeTitle && placeTitle.isNotBlank()) add(placeTitle)
                                    if (detail.isNotBlank() && detail != p.label) add(detail)
                                }.joinToString(" · ")
                                SearchActionRow(
                                    badge = savedRoleBadge(p.role, palette),
                                    title = p.label,
                                    subtitle = sub,
                                    palette = palette,
                                    reducedMotion = reducedMotion,
                                    showTopHairline = idx > 0 || addonTyped != null || suggested.isNotEmpty(),
                                    onClick = { choose(p.place) },
                                    trailing = if (p.place.isStation) {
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
                            itemsIndexed(typedHistory, key = { _, r -> "thist:${r.id}" }) { idx, rec ->
                                val to = rec.destination
                                TypedHistoryRow(
                                    rec = rec,
                                    language = language,
                                    palette = palette,
                                    reducedMotion = reducedMotion,
                                    showTopHairline = idx > 0 || addonTyped != null || suggested.isNotEmpty() || saved.isNotEmpty(),
                                    onOpen = {
                                        keyboard?.hide()
                                        model.startFromHistory(rec)
                                    },
                                    onRemove = { library.forget(rec.id) },
                                    onFill = if (to != null) ({ fill(to, localizedPlaceTitle(to, language)) }) else null,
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
                                    showTopHairline = addonTyped != null || suggested.isNotEmpty() || saved.isNotEmpty() || typedHistory.isNotEmpty(),
                                    onClick = ::openPlacesOnMap,
                                )
                            }
                        }

                        if (preparedSwisstopo.isNotEmpty()) {
                            item(key = "swisstopo-head") {
                                SearchSectionHeader(title = tr("From swisstopo"), palette = palette)
                            }
                            itemsIndexed(
                                preparedSwisstopo,
                                key = { _, r -> r.key },
                                contentType = { _, _ -> "place-row" },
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

                        val hasPrecedingRows = addonTyped != null || suggested.isNotEmpty() || saved.isNotEmpty() ||
                            typedHistory.isNotEmpty() || seeOnMapAbove || preparedSwisstopo.isNotEmpty()

                        itemsIndexed(
                            visibleResults,
                            key = { _, r -> r.key },
                            contentType = { _, _ -> "place-row" },
                        ) { idx, row ->
                            TypedPlaceResultRow(
                                row = row,
                                palette = palette,
                                reducedMotion = reducedMotion,
                                showStar = search.role == null,
                                showTopHairline = idx > 0 || hasPrecedingRows,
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
                            itemsIndexed(
                                preparedNearby,
                                key = { _, r -> r.key },
                                contentType = { _, _ -> "place-row" },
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

                        val nothingShown = visibleResults.isEmpty() && preparedNearby.isEmpty() &&
                            preparedSwisstopo.isEmpty() && saved.isEmpty() && typedHistory.isEmpty() &&
                            suggested.isEmpty() && addonTyped == null

                        if (model.searchBusy && nothingShown) {
                            item(key = "searching-status") {
                                SearchingStatusRow(palette = palette)
                            }
                        } else if (!model.searchBusy && results != null && nothingShown && !results.offline) {
                            item(key = "no-results") {
                                EmptySearchRow(
                                    palette = palette,
                                    onChooseOnMap = {
                                        keyboard?.hide()
                                        model.chooseOnMap(search)
                                    },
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
}

/**
 * Synchronous Frame-0 row binding backed by [prewarmPlaceFacts] (which runs off-main-thread on
 * [Dispatchers.Default] inside [lookup] and [searchCommunity]): results appear on the exact frame
 * `searchReply` arrives with zero opening-hours parsing overhead on the UI thread.
 */
@Composable
private fun rememberPreparedRows(
    prefix: String,
    places: List<Place>,
    savedAll: List<SavedPlace>,
    language: String,
    palette: SearchPalette,
    minuteTick: Long,
): List<PreparedPlaceRow> = remember(prefix, places, savedAll, language, palette, minuteTick) {
    if (places.isEmpty()) emptyList()
    else preparePlaceRows(prefix, places, savedAll, language, palette, swissNow())
}

// ============================================================================================
// Floating Mobile Search Bar (.trip)
// ============================================================================================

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
) {
    Surface(
        modifier = Modifier.fillMaxWidth().padding(top = 10.dp, bottom = 8.dp),
        shape = RoundedCornerShape(23.dp),
        color = palette.barBg,
        shadowElevation = 6.dp,
        border = BorderStroke(0.5.dp, palette.hair),
    ) {
        Box(Modifier.fillMaxWidth()) {
            Row(
                modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp).padding(horizontal = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                SearchIconButton(
                    contentDescription = tr("Back"),
                    reducedMotion = reducedMotion,
                    onClick = onBack,
                ) {
                    StrokedGlyph(
                        path = SearchGlyphs.BACK,
                        tint = palette.barText,
                        modifier = Modifier.size(20.dp),
                        strokeWidth = 2.3f,
                    )
                }

                if (search.role == null) {
                    PinTokenButton(
                        start = search.start,
                        palette = palette,
                        reducedMotion = reducedMotion,
                        onClick = onPinTap,
                    )
                } else {
                    SearchDiscBadge(
                        spec = savedRoleBadge(search.role, palette),
                        discSize = 30.dp,
                        glyphSize = 15.dp,
                        modifier = Modifier.padding(horizontal = 2.dp),
                    )
                }

                BasicTextField(
                    value = text,
                    onValueChange = onTextChange,
                    modifier = Modifier.weight(1f).padding(horizontal = 8.dp).focusRequester(focusRequester),
                    singleLine = true,
                    textStyle = TextStyle(
                        fontSize = 17.sp,
                        lineHeight = 22.sp,
                        color = palette.barText,
                        fontWeight = FontWeight.Normal,
                    ),
                    cursorBrush = SolidColor(palette.accentInk),
                    keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                    keyboardActions = KeyboardActions(onSearch = { onEnter() }),
                    decorationBox = { innerTextField ->
                        Box(contentAlignment = Alignment.CenterStart) {
                            if (text.text.isEmpty()) {
                                Text(
                                    text = placeholder,
                                    fontSize = 17.sp,
                                    lineHeight = 22.sp,
                                    color = palette.barSecondary,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                            innerTextField()
                        }
                    },
                )

                val clearEnter = if (reducedMotion) fadeIn(tween(0)) else {
                    fadeIn(tween(140)) + scaleIn(tween(180, easing = SantiagoMotion.BounceEasing), initialScale = 0.65f)
                }
                val clearExit = if (reducedMotion) fadeOut(tween(0)) else {
                    fadeOut(tween(110)) + scaleOut(tween(130), targetScale = 0.65f)
                }
                AnimatedVisibility(visible = text.text.isNotEmpty(), enter = clearEnter, exit = clearExit) {
                    SearchIconButton(
                        contentDescription = tr("Clear"),
                        reducedMotion = reducedMotion,
                        onClick = onClear,
                    ) {
                        Box(
                            modifier = Modifier.size(19.dp).clip(CircleShape).background(palette.clearBg),
                            contentAlignment = Alignment.Center,
                        ) {
                            StrokedGlyph(
                                path = SearchGlyphs.CLOSE,
                                tint = palette.barBg,
                                modifier = Modifier.size(9.dp),
                                strokeWidth = 2.8f,
                            )
                        }
                    }
                }

                if (search.role == null) {
                    val isPlanStart = !search.start && !hasDestination
                    val tripDesc = when {
                        isPlanStart -> tr("Choose where the trip starts")
                        search.start && !(hasOrigin && hasDestination) -> tr("Where to?")
                        else -> tr("Swap start and destination")
                    }
                    val tripGlyph = if (isPlanStart) SearchGlyphs.PLAN_TURN else SearchGlyphs.SWAP
                    val tripTint = if (search.start) palette.accentInk else palette.barSecondary
                    SearchIconButton(
                        contentDescription = tripDesc,
                        reducedMotion = reducedMotion,
                        onClick = onTripAction,
                    ) {
                        StrokedGlyph(
                            path = tripGlyph,
                            tint = tripTint,
                            modifier = Modifier.size(19.dp),
                            strokeWidth = 2.1f,
                        )
                    }
                }
            }

            if (busy) {
                SearchBarProgressLine(
                    color = palette.accentInk,
                    reducedMotion = reducedMotion,
                    modifier = Modifier.align(Alignment.BottomCenter).fillMaxWidth().height(2.dp),
                )
            }
        }
    }
}

@Composable
private fun PinTokenButton(
    start: Boolean,
    palette: SearchPalette,
    reducedMotion: Boolean,
    onClick: () -> Unit,
) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by animateFloatAsState(
        targetValue = if (pressed) 0.92f else 1f,
        animationSpec = SantiagoMotion.springTween(170, reducedMotion),
        label = "pinTokenScale",
    )
    val desc = tr("Choose on map")
    Box(
        modifier = Modifier
            .size(width = 38.dp, height = 44.dp)
            .scale(scale)
            .clickable(
                interactionSource = interaction,
                indication = null,
                role = Role.Button,
                onClick = onClick,
            )
            .semantics { contentDescription = desc },
        contentAlignment = Alignment.Center,
    ) {
        Box(
            modifier = Modifier.size(32.dp).clip(CircleShape).background(palette.pressed),
            contentAlignment = Alignment.Center,
        ) {
            TripPinGlyph(start = start, dark = palette.dark)
        }
    }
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
    val phase by transition.animateFloat(
        initialValue = -0.35f,
        targetValue = 1.15f,
        animationSpec = infiniteRepeatable(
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
                brush = Brush.horizontalGradient(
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

// ============================================================================================
// Empty Search Home: Saved Chips, Saved Journeys, Recent / Frequent, Category Chips
// ============================================================================================

@Composable
private fun RoleSettingHeader(
    role: String,
    palette: SearchPalette,
    onCancel: () -> Unit,
) {
    val label = when (role) {
        "home" -> tr("Set your home")
        "work" -> tr("Set your work")
        else -> tr("Add a place")
    }.uppercase(Locale.forLanguageTag(currentTranslationSnapshot().language))
    Row(
        modifier = Modifier.fillMaxWidth().padding(start = 14.dp, end = 10.dp, top = 8.dp, bottom = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            text = label,
            modifier = Modifier.weight(1f).semantics { heading() },
            fontSize = 12.sp,
            fontWeight = FontWeight.SemiBold,
            letterSpacing = 0.5.sp,
            color = palette.barSecondary,
        )
        HeaderActionLink(label = tr("Cancel"), color = palette.accentInk, onClick = onCancel)
    }
}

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
    onChooseOnMap: () -> Unit,
    onOpenSaved: () -> Unit,
) {
    val scroll = rememberScrollState()
    val home = places.firstOrNull { it.role == "home" }
    val work = places.firstOrNull { it.role == "work" }
    val favs = remember(places) { places.filter { it.role == "fav" }.take(8) }

    Row(
        modifier = Modifier
            .fillMaxWidth()
            .graphicsLayer { compositingStrategy = CompositingStrategy.Offscreen }
            .drawWithContent {
                drawContent()
                val fadePx = 22.dp.toPx()
                if (scroll.canScrollBackward && size.width > fadePx * 2) {
                    drawRect(
                        brush = Brush.horizontalGradient(
                            colors = listOf(Color.Transparent, Color.Black),
                            startX = 0f,
                            endX = fadePx,
                        ),
                        size = Size(fadePx, size.height),
                        blendMode = BlendMode.DstIn,
                    )
                }
                if (scroll.canScrollForward && size.width > fadePx * 2) {
                    drawRect(
                        brush = Brush.horizontalGradient(
                            colors = listOf(Color.Black, Color.Transparent),
                            startX = size.width - fadePx,
                            endX = size.width,
                        ),
                        topLeft = Offset(size.width - fadePx, 0f),
                        size = Size(fadePx, size.height),
                        blendMode = BlendMode.DstIn,
                    )
                }
            }
            .horizontalScroll(scroll)
            .padding(horizontal = 12.dp, vertical = 6.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (start) {
            SavedCapsuleChip(
                label = tr("Your location"),
                badge = SearchBadgeSpec(palette.you, 0xFFFFFFFFL, SearchGlyphs.LOCATE),
                ghost = false,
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

        for (fav in favs) {
            SavedCapsuleChip(
                label = fav.label,
                badge = SearchBadgeSpec(palette.sun, palette.onSun, SearchGlyphs.STAR),
                ghost = false,
                palette = palette,
                reducedMotion = reducedMotion,
                onClick = { onFavoriteTap(fav) },
            )
        }

        SavedCapsuleChip(
            label = tr("Choose on map"),
            badge = SearchBadgeSpec(palette.tang, 0xFFFFFFFFL, SearchGlyphs.PIN),
            ghost = false,
            palette = palette,
            reducedMotion = reducedMotion,
            onClick = onChooseOnMap,
        )

        SavedCapsuleChip(
            label = tr("Saved"),
            badge = SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.STAR),
            ghost = true,
            palette = palette,
            reducedMotion = reducedMotion,
            onClick = onOpenSaved,
        )
    }
}

@Composable
private fun SavedCapsuleChip(
    label: String,
    badge: SearchBadgeSpec,
    ghost: Boolean,
    palette: SearchPalette,
    reducedMotion: Boolean,
    onClick: () -> Unit,
) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by animateFloatAsState(
        targetValue = if (pressed) 0.96f else 1f,
        animationSpec = SantiagoMotion.springTween(160, reducedMotion),
        label = "savedChipScale",
    )
    val shape = RoundedCornerShape(999.dp)
    Row(
        modifier = Modifier
            .heightIn(min = 44.dp)
            .widthIn(max = 220.dp)
            .scale(scale)
            .clip(shape)
            .then(
                if (ghost) Modifier.border(1.dp, palette.hair, shape)
                else Modifier.background(palette.pressed),
            )
            .clickable(
                interactionSource = interaction,
                indication = null,
                role = Role.Button,
                onClick = onClick,
            )
            .padding(start = if (ghost) 10.dp else 6.dp, end = 12.dp, top = 5.dp, bottom = 5.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(7.dp),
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
                discSize = 24.dp,
                glyphSize = 13.dp,
                strokeWidth = 2.2f,
            )
        }
        Text(
            text = label,
            fontSize = 13.5.sp,
            fontWeight = if (ghost) FontWeight.Medium else FontWeight.SemiBold,
            color = if (ghost) palette.barSecondary else palette.barText,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

@Composable
private fun SearchSectionHeader(
    title: String,
    palette: SearchPalette,
    actionLabel: String? = null,
    actionColor: Color = palette.accentInk,
    onAction: (() -> Unit)? = null,
) {
    Row(
        modifier = Modifier.fillMaxWidth().padding(start = 14.dp, end = 10.dp, top = 12.dp, bottom = 4.dp),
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
            HeaderActionLink(label = actionLabel, color = actionColor, onClick = onAction)
        }
    }
}

/** Two-tap armed "Clear" -> "Clear recent searches?" header matching web search-history-ui.ts. */
@Composable
private fun RecentSectionHeader(
    palette: SearchPalette,
    onClearAll: () -> Unit,
) {
    var armed by remember { mutableStateOf(false) }
    LaunchedEffect(armed) {
        if (armed) {
            delay(4_000L)
            armed = false
        }
    }
    SearchSectionHeader(
        title = tr("Recent"),
        palette = palette,
        actionLabel = tr(if (armed) "Clear recent searches?" else "Clear"),
        actionColor = if (armed) palette.alert else palette.barSecondary,
        onAction = {
            if (armed) {
                armed = false
                onClearAll()
            } else {
                armed = true
            }
        },
    )
}

@Composable
private fun HeaderActionLink(
    label: String,
    color: Color,
    onClick: () -> Unit,
) {
    Box(
        modifier = Modifier
            .heightIn(min = 44.dp)
            .clip(RoundedCornerShape(10.dp))
            .clickable(role = Role.Button, onClick = onClick)
            .padding(horizontal = 8.dp, vertical = 6.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text = label,
            fontSize = 12.5.sp,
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
        modifier = Modifier.fillMaxWidth().padding(start = 12.dp, end = 12.dp, top = 4.dp, bottom = 10.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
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
    val scale by animateFloatAsState(
        targetValue = if (pressed) 0.96f else 1f,
        animationSpec = SantiagoMotion.springTween(170, reducedMotion),
        label = "catChipScale",
    )
    Row(
        modifier = Modifier
            .heightIn(min = 44.dp)
            .scale(scale)
            .clip(RoundedCornerShape(22.dp))
            .background(palette.pressed)
            .clickable(
                interactionSource = interaction,
                indication = null,
                role = Role.Button,
                onClick = onClick,
            )
            .padding(start = 7.dp, end = 14.dp, top = 7.dp, bottom = 7.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        SearchDiscBadge(spec = badge, discSize = 30.dp, glyphSize = 16.dp)
        Text(
            text = label,
            fontSize = 14.sp,
            lineHeight = 18.sp,
            fontWeight = FontWeight.SemiBold,
            color = palette.barText,
            softWrap = true,
            maxLines = 3,
            overflow = TextOverflow.Ellipsis,
        )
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
    val badge = when {
        from != null -> SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.TRIP_ROUTE)
        to != null -> placeBadge(to, palette)
        else -> categoryBadge(rec.label, palette)
    }
    val toTitle = to?.let { displayTitleFor(it, localizedPlaceTitle(it, language)) }.orEmpty()
    val fromTitle = from?.let { displayTitleFor(it, localizedPlaceTitle(it, language)) }.orEmpty()
    val title = when {
        from != null -> "$fromTitle → $toTitle"
        to != null -> toTitle
        else -> tr(rec.label)
    }
    val subtitle = when {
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

    Column(Modifier.fillMaxWidth()) {
        if (showTopHairline) RowHairline(palette.hair)
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(end = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Row(
                modifier = Modifier
                    .weight(1f)
                    .background(if (pressed) palette.pressed else Color.Transparent)
                    .clickable(
                        interactionSource = interaction,
                        indication = null,
                        role = Role.Button,
                        onClick = onOpen,
                    )
                    .heightIn(min = 56.dp)
                    .padding(start = 14.dp, end = 4.dp, top = 8.dp, bottom = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Box(
                    modifier = Modifier.size(36.dp).clip(CircleShape).background(palette.pressed),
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
                        modifier = Modifier.size(16.dp),
                        strokeWidth = 2.0f,
                    )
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
) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by animateFloatAsState(
        targetValue = if (pressed) 0.99f else 1f,
        animationSpec = SantiagoMotion.springTween(150, reducedMotion),
        label = "actionRowScale",
    )
    Column(Modifier.fillMaxWidth()) {
        if (showTopHairline) RowHairline(palette.hair)
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(end = if (trailing != null) 4.dp else 0.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Row(
                modifier = Modifier
                    .weight(1f)
                    .scale(scale)
                    .background(if (pressed) palette.pressed else Color.Transparent)
                    .clickable(
                        interactionSource = interaction,
                        indication = null,
                        role = Role.Button,
                        onClick = onClick,
                    )
                    .heightIn(min = 56.dp)
                    .padding(start = 14.dp, end = if (trailing != null) 4.dp else 14.dp, top = 8.dp, bottom = 8.dp),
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

    Column(Modifier.fillMaxWidth()) {
        if (showTopHairline) RowHairline(palette.hair)
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(end = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Row(
                modifier = Modifier
                    .weight(1f)
                    .background(if (pressed) palette.pressed else Color.Transparent)
                    .clickable(
                        interactionSource = interaction,
                        indication = null,
                        role = Role.Button,
                        onClick = onSelect,
                    )
                    .heightIn(min = if (row.isStation) 48.dp else 58.dp)
                    .padding(
                        start = 14.dp,
                        end = 4.dp,
                        top = 8.dp,
                        bottom = if (row.isStation) 2.dp else 8.dp,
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
                        val prefix = remember(row.subtitleText, row.distanceText) {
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
                                maxLines = 1,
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

            if (showStar) {
                val starDesc = when (row.savedRole) {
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
                        else -> StrokedGlyph(SearchGlyphs.STAR, palette.barSecondary, Modifier.size(17.dp), strokeWidth = 1.85f)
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
                        modifier = Modifier.size(16.dp),
                        strokeWidth = 2.0f,
                    )
                }
            }
        }

        if (row.isStation) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(start = 62.dp, end = 12.dp, bottom = 2.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                InlineDeparturesChip(palette = palette, onClick = onDepartures)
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
        modifier = Modifier
            .heightIn(min = 44.dp)
            .clip(RoundedCornerShape(8.dp))
            .clickable(role = Role.Button, onClick = onClick)
            .padding(vertical = 8.dp, horizontal = 4.dp),
        contentAlignment = Alignment.CenterStart,
    ) {
        Text(
            text = label,
            fontSize = 13.sp,
            lineHeight = 17.sp,
            fontWeight = FontWeight.SemiBold,
            color = palette.accentInk,
            maxLines = 1,
        )
    }
}

@Composable
private fun buildDropdownSubtitle(row: PreparedPlaceRow, palette: SearchPalette): AnnotatedString {
    val open = row.openState
    val parts = row.subtitleText
    if (open == null) return remember(parts) { AnnotatedString(parts) }
    val openWord = tr(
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
    onClick: () -> Unit,
) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by animateFloatAsState(
        targetValue = if (pressed) 0.99f else 1f,
        animationSpec = SantiagoMotion.springTween(150, reducedMotion),
        label = "showMoreScale",
    )
    Column(Modifier.fillMaxWidth()) {
        RowHairline(palette.hair)
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .scale(scale)
                .background(if (pressed) palette.pressed else Color.Transparent)
                .clickable(
                    interactionSource = interaction,
                    indication = null,
                    role = Role.Button,
                    onClick = onClick,
                )
                .heightIn(min = 46.dp)
                .padding(start = 62.dp, end = 16.dp),
            contentAlignment = Alignment.CenterStart,
        ) {
            Text(
                text = tr("Show more…"),
                fontSize = 14.sp,
                fontWeight = FontWeight.SemiBold,
                color = palette.accentInk,
            )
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

    val subtitleText = when {
        busy && rows.isEmpty() -> {
            if (!isSyntheticQuery) {
                tr("Finding the best {1} here…").replace("{1}", headingText.lowercase(Locale.forLanguageTag(currentTranslationSnapshot().language)))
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
            }.joinToString(" · ")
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
            modifier = Modifier
                .fillMaxWidth()
                .padding(start = 16.dp, end = 10.dp, top = 4.dp, bottom = 10.dp),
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
                    Box(
                        modifier = Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 32.dp),
                        contentAlignment = Alignment.Center,
                    ) {
                        Text(
                            text = tr(if (results.openNow) "Nothing open found here right now." else "Nothing found here."),
                            fontSize = 14.sp,
                            color = palette.sheetInk3,
                            textAlign = TextAlign.Center,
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
    val scale by animateFloatAsState(
        targetValue = if (pressed) 0.95f else 1f,
        animationSpec = SantiagoMotion.springTween(170, reducedMotion),
        label = "areaPillScale",
    )
    Box(
        modifier = modifier
            .heightIn(min = 44.dp)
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
            modifier = Modifier
                .heightIn(min = 36.dp)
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
    val brush = if (reducedMotion) {
        SolidColor(palette.sheetTonal)
    } else {
        val transition = rememberInfiniteTransition(label = "psSkeleton")
        val offset by transition.animateFloat(
            initialValue = -300f,
            targetValue = 900f,
            animationSpec = infiniteRepeatable(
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
            modifier = Modifier
                .fillMaxWidth()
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
                        modifier = Modifier
                            .size(18.dp)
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
    val tail = remember(row.distanceText, row.addressText) {
        listOf(row.distanceText, row.addressText).filter { it.isNotBlank() }.joinToString(" · ")
    }
    if (open == null) return remember(tail) { AnnotatedString(tail) }

    val headWord = tr(
        when {
            open.always -> "Open 24 hours"
            open.open -> "Open"
            else -> "Closed"
        },
    )
    val headColor = if (open.open) palette.openGreen else palette.alert
    val detailText = if (open.always || open.verb == null) "" else {
        val verbWord = tr(open.verb)
        val dayPrefix = when (open.day) {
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
    val scale by animateFloatAsState(
        targetValue = if (pressed) 0.90f else 1f,
        animationSpec = SantiagoMotion.springTween(160, reducedMotion),
        label = "searchIconScale",
    )
    Box(
        modifier = Modifier
            .size(44.dp)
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
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 12.dp, vertical = 6.dp)
            .clip(RoundedCornerShape(12.dp))
            .background(palette.pressed)
            .padding(horizontal = 12.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Text(
            text = message,
            modifier = Modifier.weight(1f),
            fontSize = 13.sp,
            lineHeight = 17.sp,
            color = palette.barSecondary,
        )
        HeaderActionLink(label = tr("Retry"), color = palette.accentInk, onClick = onRetry)
    }
}

@Composable
private fun SearchingStatusRow(palette: SearchPalette) {
    Row(
        modifier = Modifier.fillMaxWidth().padding(horizontal = 18.dp, vertical = 18.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        CircularProgressIndicator(
            modifier = Modifier.size(18.dp),
            strokeWidth = 2.dp,
            color = palette.accentInk,
        )
        Text(
            text = tr("Searching…"),
            fontSize = 14.sp,
            color = palette.barSecondary,
        )
    }
}

@Composable
private fun EmptySearchRow(
    palette: SearchPalette,
    onChooseOnMap: () -> Unit,
) {
    Column(
        modifier = Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 20.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Text(
            text = tr("No results"),
            fontSize = 14.sp,
            color = palette.barSecondary,
            textAlign = TextAlign.Center,
        )
        HeaderActionLink(
            label = tr("Choose on map"),
            color = palette.accentInk,
            onClick = onChooseOnMap,
        )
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
            SwisstopoState.Busy -> CircularProgressIndicator(
                modifier = Modifier.size(20.dp),
                strokeWidth = 2.dp,
                color = palette.accentInk,
            )
            is SwisstopoState.Done -> if (state.items.isEmpty()) {
                Text(
                    text = tr("swisstopo found nothing for this text."),
                    fontSize = 13.sp,
                    color = palette.barSecondary,
                    textAlign = TextAlign.Center,
                )
            }
            else -> {
                Row(
                    modifier = Modifier
                        .heightIn(min = 44.dp)
                        .clip(RoundedCornerShape(999.dp))
                        .border(1.dp, palette.hair, RoundedCornerShape(999.dp))
                        .clickable(role = Role.Button, onClick = ask)
                        .padding(horizontal = 14.dp, vertical = 8.dp),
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
                        text = tr(if (state == SwisstopoState.Failed) "Try swisstopo again" else "Search with swisstopo"),
                        fontSize = 13.5.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = palette.accentInk,
                    )
                }
            }
        }
        if (state !is SwisstopoState.Done) {
            Text(
                text = tr(
                    if (state == SwisstopoState.Failed) "swisstopo did not answer."
                    else "Only the text you typed is sent to swisstopo (geo.admin.ch). Not your location, saved places or history.",
                ),
                fontSize = 12.sp,
                lineHeight = 16.sp,
                color = palette.barSecondary,
                textAlign = TextAlign.Center,
            )
        }
    }
}
