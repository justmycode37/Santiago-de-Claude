package app.omniroute.santiago.community

import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.ContentTransform
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.slideOutVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.ui.SantiagoMotion
import app.omniroute.santiago.ui.isReducedMotion
import app.omniroute.santiago.ui.santiagoColors
import app.omniroute.santiago.ui.tr
import kante.v1.BBox
import kante.v1.Coord
import kante.v1.Place
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext

private const val FIRST_ROWS = 30

/**
 * The community sheet of the native map: the community events (events = true) or the map's places and amenities (events
 * = false), in a bottom sheet that scrolls inside its own height.
 *
 * Everything is read from the app's own files; nothing the person types or taps leaves the device (the organiser's page
 * and a phone number open only when the person taps them).
 *
 * For a single pin the person tapped on the map, [CommunityPinCard] is the light way: a card over the map, with the
 * pins and the list left alone. This sheet is the way to the lists, the filters and the switches (and an event's full
 * page).
 *
 * @param center where the map is centred: lists are nearest first from here
 * @param bounds what the map shows (null: about a kilometre around [center]); the pins follow it
 * @param onPlaces the pins the map should show while the sheet is open (called again as the map, the filters or the
 *   switches change; ids start with "ev:" for events and "pl:" for places, see [communityPins]). The first set goes out
 *   as soon as it is made (later changes wait 200 ms for the map to settle), and none while the events are still being
 *   read, so the map is not blanked in between
 * @param onDirections "Directions" of an event or a place
 * @param selected a pin the person tapped on the map ("ev:…" or "pl:…"): the sheet opens on its page, in its first
 *   frame
 * @param newcomer Settings › "New to Switzerland" (null: the sheet keeps its own saved switch); a change from outside
 *   is taken over by the sheet's "Events for you"
 * @param onNewcomer the sheet's own "New to Switzerland" switch was changed: for the app's settings
 * @param seedPins the pins the map shows now (the parent's own): handed to [onPlaces] in the first frame, so the map
 *   keeps its pins until the sheet has made its own, instead of showing none for a moment
 */
@Composable
fun CommunitySheet(
    events: Boolean,
    center: Coord,
    bounds: BBox?,
    onPlaces: (List<Place>) -> Unit,
    onDirections: (Place) -> Unit,
    onClose: () -> Unit,
    modifier: Modifier = Modifier,
    selected: Place? = null,
    newcomer: Boolean? = null,
    onNewcomer: (Boolean) -> Unit = {},
    seedPins: List<Place>? = null,
) {
    val context = LocalContext.current
    val engine = remember(context) { CommunityEngine.of(context) }
    val uriHandler = LocalUriHandler.current
    val openUrl = { url: String ->
        runCatching { uriHandler.openUri(url) }
        Unit
    }

    // A sheet opened on a pin shows the pin's page in its first frame: the state starts from the pin, not from an
    // effect
    // that would run after a first frame of the list.
    val start = remember { sheetStartOf(selected) }
    var openEventId by rememberSaveable { mutableStateOf(start.eventId) }
    var openPlace by remember { mutableStateOf(start.place?.let { Pins.PlaceResult(it) }) }

    val layers = rememberCommunityLayers(context)
    val filters by engine.settings.filtersFlow.collectAsState(Dispatchers.Main.immediate)
    val settingsRead by
        (if (events) engine.settings.filtersReadyFlow else engine.settings.layersReadyFlow).collectAsState(
            Dispatchers.Main.immediate,
        )

    var query by rememberSaveable { mutableStateOf("") }
    var visible by rememberSaveable { mutableStateOf(FIRST_ROWS) }
    // the search's "Language courses" category: every language course, for as long as this sheet is open (not saved)
    var languageCategory by rememberSaveable { mutableStateOf(events && CommunityLaunch.takeLanguageCourses()) }

    // The events are read only when something here is about events: the events sheet, or an event's page. A sheet of
    // places (a toilet, a pharmacy) never reads, filters or sorts them. What is in memory is there in the first frame.
    val needEvents = events || openEventId != null
    val allEvents by
        produceState(engine.cachedEvents(), engine, needEvents) {
            if (value == null && needEvents) value = withContext(Dispatchers.IO) { engine.allEvents() }
        }

    val detailOpen0 = openEventId != null || openPlace != null
    val credits by
        produceState("© OpenStreetMap contributors (ODbL 1.0)", engine, detailOpen0) {
            // only the list prints the credits: a page of one place does not wait for them
            if (!detailOpen0)
                value = withContext(Dispatchers.IO) { engine.places.index()?.let { creditsText(it.sources) } ?: value }
        }

    // a pin tapped on the map opens its page (also one that comes while the sheet is open)
    LaunchedEffect(selected?.id) {
        val pin = selected ?: return@LaunchedEffect
        val eventId = eventIdOf(pin.id)
        if (eventId != null) {
            openEventId = eventId
            openPlace = null
        } else if (parsePlaceId(pin.id) != null) {
            openPlace = Pins.PlaceResult(pin)
            openEventId = null
        }
    }

    // what the parent shows on the map now stays until this sheet has its own pins
    LaunchedEffect(Unit) { seedPins?.let(onPlaces) }

    val centerLat = center.lat
    val centerLon = center.lon
    val box = remember(bounds) { bounds?.asBox() }

    val eventWords = if (events) app.omniroute.santiago.ui.currentTranslationSnapshot().words else emptyMap()
    val translated by
        produceState<Map<String, String>>(emptyMap(), events, allEvents, eventWords) {
            value =
                if (!events) emptyMap()
                else
                    withContext(Dispatchers.Default) {
                        EventRules.translatedIndex(allEvents.orEmpty(), eventWords)
                    }
        }

    // the events for you, searched and nearest first: worked out off the main thread (a thousand events), and the last
    // list stays up until the next is ready. Not at all for places.
    var rows by remember { mutableStateOf<List<EventRow>>(emptyList()) }
    var rowsReady by remember { mutableStateOf(false) }
    LaunchedEffect(
        events,
        allEvents,
        settingsRead,
        filters,
        languageCategory,
        query,
        centerLat,
        centerLon,
        translated,
    ) {
        val all = allEvents
        if (!events || all == null || !settingsRead) return@LaunchedEffect
        rows =
            withContext(Dispatchers.Default) {
                val effective = effectiveFilters(filters, languageCategory, query)
                EventRules.search(EventRules.visible(all, effective, engine.now()), query, translated)
                    .map { EventRow(it, metersBetween(centerLat, centerLon, it.lat, it.lon)) }
                    .sortedBy { it.meters }
            }
        rowsReady = true
    }

    // places found by the search box (offline, near the middle of the map)
    val placeResults by
        produceState<List<Pins.PlaceResult>?>(null, events, query, centerLat, centerLon) {
            value =
                if (events || query.isBlank()) null
                else {
                    delay(200)
                    withContext(Dispatchers.Default) {
                        Pins.searchPlaceRows(engine.places, query, centerLat, centerLon)
                    }
                }
        }
    var pinCount by remember { mutableIntStateOf(0) }
    val tooWide = !events && box != null && box.width > MAX_PLACE_VIEW_DEG

    // What the map shows while the sheet is open. The first set goes out at once (the 200 ms is only to let a moving
    // map
    // settle); layer toggles refresh immediately, and events wait for their rows so the map is never blanked in
    // between.
    var settledViewport by remember { mutableStateOf<Triple<Double, Double, GeoBox?>?>(null) }
    LaunchedEffect(
        events,
        centerLat,
        centerLon,
        box,
        if (events) rows else null,
        layers,
        if (events) eventWords else null,
        settingsRead,
        rowsReady,
    ) {
        if (!settingsRead || (events && !rowsReady)) return@LaunchedEffect
        val viewport = Triple(centerLat, centerLon, box)
        if (settledViewport != null && settledViewport != viewport) delay(200)
        val pins =
            withContext(Dispatchers.Default) {
                if (events) Pins.events(rows.map { it.event }, centerLat, centerLon, box, words = eventWords)
                else Pins.places(engine.places, layers.placeGroups, centerLat, centerLon, box)
            }
        pinCount = pins.size
        settledViewport = viewport
        onPlaces(pins)
    }

    fun saveFilters(next: EventFilters) {
        val current = engine.settings.filtersFlow.value
        val (save, stays) = changeWhileCategory(current, next, languageCategory)
        val newcomerChanged = save.newcomer != current.newcomer
        languageCategory = stays
        visible = FIRST_ROWS
        engine.settings.setFilters(save)
        if (newcomerChanged) onNewcomer(save.newcomer)
    }
    // "New to Switzerland" changed in the app's settings while the sheet is open (or before it took its filters)
    LaunchedEffect(newcomer, settingsRead) {
        if (settingsRead && newcomer != null && newcomer != filters.newcomer) {
            visible = FIRST_ROWS
            engine.settings.updateFilters { it.copy(newcomer = newcomer) }
        }
    }

    val openEvent = openEventId?.let { id -> allEvents?.firstOrNull { it.id == id } }
    val detailOpen = openEvent != null || openPlace != null
    BackHandler(enabled = detailOpen) {
        openEventId = null
        openPlace = null
    }

    val colors = santiagoColors
    val reduced = isReducedMotion
    val rtl = LocalLayoutDirection.current == LayoutDirection.Rtl
    val areaWord = tr("area")
    // Keep list scroll position when opening a detail card and navigating Back (as web place-sheet.ts does).
    val listState = rememberSaveable(events, saver = LazyListState.Saver) { LazyListState() }

    val view =
        when {
            openEvent != null -> CommunitySheetView.EventView(openEvent)
            openPlace != null -> CommunitySheetView.PlaceView(openPlace!!)
            allEvents == null && (events || openEventId != null) -> CommunitySheetView.Loading
            else -> CommunitySheetView.ListView
        }

    Column(
        modifier = modifier.fillMaxWidth().background(colors.sheetBg).testTag("community-sheet-root"),
    ) {
        Row(
            modifier =
                Modifier.fillMaxWidth()
                    .padding(start = 18.dp, end = 6.dp, top = 2.dp, bottom = 4.dp)
                    .testTag("community-header"),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            Text(
                text = if (events) tr("Community events") else tr("Places on the map"),
                style = MaterialTheme.typography.titleLarge,
                fontWeight = FontWeight.Bold,
                color = colors.barText,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f).semantics { heading() },
            )
            CommunityCircleButton(
                glyphPath = CommunityGlyphs.Close,
                contentDescriptionText = tr("Close"),
                onClick = onClose,
                circleSize = 36.dp,
                iconSize = 16.dp,
                stroke = 2.6f,
                modifier = Modifier.testTag("community-sheet-close"),
            )
        }
        if (view !is CommunitySheetView.EventView) {
            HorizontalDivider(thickness = 0.5.dp, color = colors.hair)
        }

        AnimatedContent(
            targetState = view,
            modifier = Modifier.weight(1f, fill = false),
            contentKey = { it.contentKey },
            transitionSpec = {
                val dir = if (rtl) -1 else 1
                when (communityTransitionKind(initialState, targetState, reduced)) {
                    CommunityTransitionKind.NONE -> ContentTransform(EnterTransition.None, ExitTransition.None)
                    CommunityTransitionKind.EVENT_OPEN ->
                        (slideInVertically(SantiagoMotion.springTween<IntOffset>(320, false)) { it / 3 } +
                            fadeIn(SantiagoMotion.easeTween<Float>(200, false))) togetherWith
                            fadeOut(SantiagoMotion.easeTween<Float>(160, false))
                    CommunityTransitionKind.EVENT_BACK ->
                        (fadeIn(SantiagoMotion.easeTween<Float>(180, false)) togetherWith
                                (slideOutVertically(SantiagoMotion.springTween<IntOffset>(260, false)) { it / 3 } +
                                    fadeOut(SantiagoMotion.easeTween<Float>(180, false))))
                            .apply { targetContentZIndex = -1f }
                    CommunityTransitionKind.EVENT_SWITCH ->
                        fadeIn(SantiagoMotion.easeTween<Float>(180, false)) togetherWith
                            fadeOut(SantiagoMotion.easeTween<Float>(140, false))
                    CommunityTransitionKind.PLACE_OPEN ->
                        (slideInHorizontally(SantiagoMotion.springTween<IntOffset>(280, false)) { dir * it / 4 } +
                            fadeIn(SantiagoMotion.easeTween<Float>(180, false))) togetherWith
                            (slideOutHorizontally(SantiagoMotion.easeTween<IntOffset>(220, false)) { -dir * it / 8 } +
                                fadeOut(SantiagoMotion.easeTween<Float>(140, false)))
                    CommunityTransitionKind.PLACE_BACK ->
                        ((slideInHorizontally(SantiagoMotion.springTween<IntOffset>(260, false)) { -dir * it / 8 } +
                                fadeIn(SantiagoMotion.easeTween<Float>(180, false))) togetherWith
                                (slideOutHorizontally(SantiagoMotion.springTween<IntOffset>(260, false)) {
                                    dir * it / 4
                                } + fadeOut(SantiagoMotion.easeTween<Float>(160, false))))
                            .apply { targetContentZIndex = -1f }
                    CommunityTransitionKind.CROSSFADE ->
                        fadeIn(SantiagoMotion.easeTween<Float>(160, false)) togetherWith
                            fadeOut(SantiagoMotion.easeTween<Float>(120, false))
                }
            },
            label = "CommunitySheetView",
        ) { currentView ->
            when (currentView) {
                is CommunitySheetView.EventView -> {
                    val event = currentView.event
                    EventDetail(
                        event = event,
                        atPin =
                            remember(event, allEvents) {
                                EventRules.atPin(
                                    allEvents.orEmpty().filter {
                                        EventRules.matches(it, emptyList(), engine.now()) || it.id == event.id
                                    },
                                    event,
                                )
                            },
                        onSelect = { openEventId = it.id },
                        onBack = { openEventId = null },
                        onDirections = {
                            val place = eventPlace(event, eventWords)
                            onDirections(
                                if (event.areaOnly)
                                    place.toBuilder().setName("${place.name} (${event.city} $areaWord)").build()
                                else place,
                            )
                        },
                        onOpenUrl = openUrl,
                    )
                }

                is CommunitySheetView.PlaceView -> {
                    val pin = currentView.result.pin
                    val source = currentView.result.source
                    val card =
                        if (source != null) {
                            // Keep the selected record, even if the search refreshes behind its card.
                            remember(source) { placeCard(source, engine.places.sourceOf(source.row)) }
                        } else {
                            val first = remember(pin) { placeCardFor(engine, pin, load = false) }
                            produceState(first.first, pin) {
                                    if (!first.second)
                                        value =
                                            withContext(Dispatchers.IO) { placeCardFor(engine, pin, load = true).first }
                                }
                                .value
                        }
                    Box(Modifier.fillMaxWidth().verticalScroll(rememberScrollState())) {
                        PlaceDetail(
                            card,
                            onBack = { openPlace = null },
                            onDirections = { onDirections(pin) },
                            onOpenUrl = openUrl,
                        )
                    }
                }

                CommunitySheetView.Loading ->
                    Box(
                        Modifier.fillMaxWidth().padding(32.dp),
                        contentAlignment = Alignment.Center,
                    ) {
                        CircularProgressIndicator(Modifier.size(32.dp), color = colors.userBlue, strokeWidth = 2.5.dp)
                    }

                CommunitySheetView.ListView ->
                    if (events) {
                        LazyColumn(
                            state = listState,
                            modifier = Modifier.fillMaxWidth().testTag("community-events-list"),
                        ) {
                            eventsContent(
                                rows = rows,
                                total = rows.size,
                                loaded = allEvents != null && rowsReady,
                                gallery =
                                    rows.asSequence().map { it.event }.filter { it.image != null }.take(12).toList(),
                                query = query,
                                onQuery = {
                                    query = it
                                    visible = FIRST_ROWS
                                },
                                filters = effectiveFilters(filters, languageCategory, ""),
                                onFilters = ::saveFilters,
                                layerOn = layers.events,
                                onLayer = {
                                    engine.settings.updateLayers { cur ->
                                        cur.with(EVENTS_GROUP, EVENTS_GROUP !in cur.on)
                                    }
                                },
                                visibleCount = visible,
                                onMore = { visible += FIRST_ROWS },
                                onOpen = { openEventId = it.id },
                            )
                        }
                    } else {
                        LazyColumn(
                            state = listState,
                            modifier = Modifier.fillMaxWidth().testTag("community-places-list"),
                        ) {
                            placesContent(
                                layers = layers,
                                onLayer = { key, _ ->
                                    engine.settings.updateLayers { cur -> cur.with(key, key !in cur.on) }
                                },
                                query = query,
                                onQuery = { query = it },
                                results = placeResults,
                                searching = query.isNotBlank() && placeResults == null,
                                pinCount = pinCount,
                                tooWide = tooWide,
                                credits = credits,
                                onOpen = { openPlace = it },
                                onAllOff = {
                                    engine.settings.updateLayers { cur ->
                                        CommunityLayers(cur.on.filter { it == EVENTS_GROUP }.toSet())
                                    }
                                },
                                onDefaults = {
                                    engine.settings.updateLayers { cur ->
                                        CommunityLayers(cur.on + setOf("toilets", "water"))
                                    }
                                },
                            )
                        }
                    }
            }
        }
    }
}
