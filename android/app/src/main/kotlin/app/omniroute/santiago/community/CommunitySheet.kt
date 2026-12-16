package app.omniroute.santiago.community

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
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
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.ui.tr
import kante.v1.BBox
import kante.v1.Coord
import kante.v1.Place
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext

private const val FIRST_ROWS = 30

/**
 * The community sheet of the native map: the community events (events = true) or the map's places and amenities
 * (events = false), in a bottom sheet that scrolls inside its own height.
 *
 * Everything is read from the app's own files; nothing the person types or taps leaves the device (the organiser's page and
 * a phone number open only when the person taps them).
 *
 * @param center where the map is centred: lists are nearest first from here
 * @param bounds what the map shows (null: about a kilometre around [center]); the pins follow it
 * @param onPlaces the pins the map should show while the sheet is open (called again as the map, the filters or the
 *   switches change; ids start with "ev:" for events and "pl:" for places, see [communityPins])
 * @param onDirections "Directions" of an event or a place
 * @param onWeb the web version of the screen (for what is not native yet)
 * @param selected a pin the person tapped on the map ("ev:…" or "pl:…"): the sheet opens on it
 * @param newcomer Settings › "New to Switzerland" (null: the sheet keeps its own saved switch); a change from outside
 *   is taken over by the sheet's "Events for you"
 * @param onNewcomer the sheet's own "New to Switzerland" switch was changed: for the app's settings
 */
@Composable
fun CommunitySheet(
    events: Boolean,
    center: Coord,
    bounds: BBox?,
    onPlaces: (List<Place>) -> Unit,
    onDirections: (Place) -> Unit,
    onClose: () -> Unit,
    onWeb: (eventId: String?, place: Place?) -> Unit,
    modifier: Modifier = Modifier,
    selected: Place? = null,
    newcomer: Boolean? = null,
    onNewcomer: (Boolean) -> Unit = {},
) {
    val context = LocalContext.current
    val engine = remember(context) { CommunityEngine.of(context) }
    val uriHandler = LocalUriHandler.current
    val openUrl = { url: String -> runCatching { uriHandler.openUri(url) }; Unit }

    var filters by remember { mutableStateOf(engine.settings.filters()) }
    var layers by remember { mutableStateOf(engine.settings.layers()) }
    var query by rememberSaveable { mutableStateOf("") }
    var visible by rememberSaveable { mutableStateOf(FIRST_ROWS) }
    var openEventId by rememberSaveable { mutableStateOf<String?>(null) }
    var openPlace by remember { mutableStateOf<Place?>(null) }
    // the search's "Language courses" category: every language course, for as long as this sheet is open (not saved)
    var languageCategory by rememberSaveable { mutableStateOf(events && CommunityLaunch.takeLanguageCourses()) }

    val allEvents by produceState<List<CommunityEvent>?>(null, engine) { value = withContext(Dispatchers.IO) { engine.allEvents() } }
    val credits by produceState("© OpenStreetMap contributors (ODbL 1.0)", engine) {
        value = withContext(Dispatchers.IO) { engine.places.index()?.let { creditsText(it.sources) } ?: value }
    }

    // a pin tapped on the map opens its page
    LaunchedEffect(selected?.id) {
        val pin = selected ?: return@LaunchedEffect
        val eventId = eventIdOf(pin.id)
        if (eventId != null) { openEventId = eventId; openPlace = null }
        else if (parsePlaceId(pin.id) != null) { openPlace = pin; openEventId = null }
    }

    val centerLat = center.lat
    val centerLon = center.lon
    val box = remember(bounds) { bounds?.asBox() }

    val eventWords = app.omniroute.santiago.ui.currentTranslationSnapshot().words
    val translated by produceState<Map<String, String>>(emptyMap(), events, allEvents, eventWords) {
        value = if (!events) emptyMap() else withContext(Dispatchers.Default) {
            EventRules.translatedIndex(allEvents.orEmpty(), eventWords)
        }
    }

    // the events for you, searched and nearest first
    val rows: List<EventRow> = remember(allEvents, filters, languageCategory, query, centerLat, centerLon, translated) {
        val all = allEvents ?: return@remember emptyList()
        val effective = effectiveFilters(filters, languageCategory, query)
        EventRules.search(EventRules.visible(all, effective, engine.now()), query, translated)
            .map { EventRow(it, metersBetween(centerLat, centerLon, it.lat, it.lon)) }
            .sortedBy { it.meters }
    }

    // places found by the search box (offline, near the middle of the map)
    val placeResults by produceState<List<Place>?>(null, events, query, centerLat, centerLon) {
        value = if (events || query.isBlank()) null else {
            delay(200)
            withContext(Dispatchers.Default) { Pins.searchPlaces(engine.places, query, centerLat, centerLon) }
        }
    }
    var pinCount by remember { mutableIntStateOf(0) }
    val tooWide = !events && box != null && box.width > MAX_PLACE_VIEW_DEG

    // what the map shows while the sheet is open
    LaunchedEffect(events, centerLat, centerLon, box, rows, layers, eventWords) {
        delay(200)
        val pins = withContext(Dispatchers.Default) {
            if (events) Pins.events(rows.map { it.event }, centerLat, centerLon, box, words = eventWords)
            else Pins.places(engine.places, layers.placeGroups, centerLat, centerLon, box)
        }
        pinCount = pins.size
        onPlaces(pins)
    }

    fun saveFilters(next: EventFilters) {
        val (save, stays) = changeWhileCategory(filters, next, languageCategory)
        val newcomerChanged = save.newcomer != filters.newcomer
        languageCategory = stays
        filters = save; visible = FIRST_ROWS; engine.settings.setFilters(save)
        if (newcomerChanged) onNewcomer(save.newcomer)
    }
    // "New to Switzerland" changed in the app's settings while the sheet is open (or before it took its filters)
    LaunchedEffect(newcomer) {
        if (newcomer != null && newcomer != filters.newcomer) {
            filters = filters.copy(newcomer = newcomer); visible = FIRST_ROWS; engine.settings.setFilters(filters)
        }
    }
    fun saveLayers(next: CommunityLayers) { layers = next; engine.settings.setLayers(next) }

    val openEvent = openEventId?.let { id -> allEvents?.firstOrNull { it.id == id } }
    val detailOpen = openEvent != null || openPlace != null
    BackHandler(enabled = detailOpen) { openEventId = null; openPlace = null }

    val areaWord = tr("area")

    Surface(
        modifier = modifier.fillMaxWidth().heightIn(max = 640.dp),
        shape = RoundedCornerShape(topStart = 28.dp, topEnd = 28.dp),
        color = MaterialTheme.colorScheme.surface,
        tonalElevation = 3.dp,
        shadowElevation = 8.dp,
    ) {
        Column {
            Box(Modifier.fillMaxWidth().padding(top = 8.dp), contentAlignment = Alignment.Center) {
                Box(Modifier.width(36.dp).height(4.dp).background(MaterialTheme.colorScheme.outlineVariant, CircleShape))
            }
            Row(Modifier.fillMaxWidth().padding(start = 20.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(
                    if (events) tr("Community events") else tr("Places on the map"),
                    style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold, modifier = Modifier.weight(1f),
                )
                TextButton({ onWeb(openEvent?.id, openPlace) }) { Text(tr("Web version")) }
                IconButton(onClose) { Icon(Icons.Rounded.Close, tr("Close")) }
            }

            when {
                openEvent != null -> Box(Modifier.weight(1f, fill = false).verticalScroll(rememberScrollState())) {
                    EventDetail(
                        event = openEvent,
                        atPin = remember(openEvent, allEvents) { EventRules.atPin(allEvents.orEmpty().filter { EventRules.matches(it, emptyList(), engine.now()) || it.id == openEvent.id }, openEvent) },
                        onSelect = { openEventId = it.id },
                        onBack = { openEventId = null },
                        onDirections = {
                            val place = eventPlace(openEvent, eventWords)
                            onDirections(if (openEvent.areaOnly) place.toBuilder().setName("${place.name} (${openEvent.city} $areaWord)").build() else place)
                        },
                        onOpenUrl = openUrl,
                    )
                }

                openPlace != null -> {
                    val pin = openPlace!!
                    val card by produceState<PlaceCard?>(null, pin.id) {
                        value = withContext(Dispatchers.IO) {
                            val ref = parsePlaceId(pin.id)
                            val found = ref?.let { engine.places.placeAt(it.lon, it.lat) }
                            if (found != null) placeCard(found, engine.places.sourceOf(found.row)) else fallbackCard(pin)
                        }
                    }
                    Box(Modifier.weight(1f, fill = false).verticalScroll(rememberScrollState())) {
                        PlaceDetail(card ?: fallbackCard(pin), onBack = { openPlace = null }, onDirections = { onDirections(pin) }, onOpenUrl = openUrl)
                    }
                }

                allEvents == null && events -> Box(Modifier.fillMaxWidth().padding(32.dp), contentAlignment = Alignment.Center) {
                    CircularProgressIndicator(Modifier.size(32.dp))
                }

                events -> LazyColumn(Modifier.weight(1f, fill = false)) {
                    eventsContent(
                        rows = rows, total = rows.size, loaded = allEvents != null,
                        gallery = rows.asSequence().map { it.event }.filter { it.image != null }.take(12).toList(),
                        query = query, onQuery = { query = it; visible = FIRST_ROWS },
                        filters = effectiveFilters(filters, languageCategory, ""), onFilters = ::saveFilters,
                        layerOn = layers.events, onLayer = { saveLayers(layers.with(EVENTS_GROUP, it)) },
                        visibleCount = visible, onMore = { visible += FIRST_ROWS }, onOpen = { openEventId = it.id },
                    )
                }

                else -> LazyColumn(Modifier.weight(1f, fill = false)) {
                    placesContent(
                        layers = layers, onLayer = { key, on -> saveLayers(layers.with(key, on)) },
                        query = query, onQuery = { query = it },
                        results = placeResults, searching = query.isNotBlank() && placeResults == null,
                        pinCount = pinCount, tooWide = tooWide, credits = credits,
                        onOpen = { openPlace = it },
                        onAllOff = { saveLayers(CommunityLayers(layers.on.filter { it == EVENTS_GROUP }.toSet())) },
                        onDefaults = { saveLayers(CommunityLayers(layers.on + setOf("toilets", "water"))) },
                    )
                }
            }
        }
    }
}
