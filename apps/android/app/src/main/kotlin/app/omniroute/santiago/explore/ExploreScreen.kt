package app.omniroute.santiago.explore

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.snapping.rememberSnapFlingBehavior
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.DirectionsBike
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.community.CommunityEngine
import app.omniroute.santiago.community.distanceText
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.places.swissNow
import app.omniroute.santiago.sports.LngLat
import app.omniroute.santiago.sports.SportsTripRequest
import app.omniroute.santiago.ui.tr
import java.time.LocalDate
import kante.v1.Coord
import kante.v1.Place
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext

/** One per visit, kept with the panel when another screen goes on top. No writes to settings or history. */
internal class ExploreState {
    var centre: Coord? = null
    var topic by mutableStateOf<Topic?>(null)
    var query by mutableStateOf("")
    var selection by mutableStateOf<Idea?>(null)
    var credits by mutableStateOf(false)
    val home = LazyListState()
    val cover = LazyListState()
    var results by mutableStateOf(LazyListState())

    fun clearTopic() {
        topic = null
        query = ""
        results = LazyListState()
    }

    fun back(): Boolean {
        when {
            credits -> credits = false
            selection != null -> selection = null
            topic != null -> clearTopic()
            else -> return false
        }
        return true
    }
}

@Composable
internal fun ExploreScreen(
    model: Planner,
    state: ExploreState,
    modifier: Modifier = Modifier,
    onDirections: (Place, Int?, Boolean) -> Unit,
) {
    val context = LocalContext.current.applicationContext
    val owner = LocalLifecycleOwner.current
    val engine = remember(context) { CommunityEngine.of(context) }
    val addons = model.settings.addons
    val free = model.settings.prefs.needsStepFree
    val filters by engine.settings.filtersFlow.collectAsState()
    var now by remember { mutableStateOf(swissNow()) }
    LaunchedEffect(owner, addons) {
        if (addons["events"] == true) model.settings.ensureCommunityApplied(context)
        owner.lifecycle.repeatOnLifecycle(Lifecycle.State.RESUMED) {
            while (true) {
                now = swissNow()
                delay(60_000L - System.currentTimeMillis() % 60_000L)
            }
        }
    }
    val today = now.toLocalDate()
    // Keep the reference point through a visit to a pin, which moves the map to the destination.
    val centre = remember(state) { state.centre ?: model.center.also { state.centre = it } }
    val fix = remember(state, now) { model.fix?.takeIf { it.current && it.accuracy < 500f }?.point }
    val point = fix ?: centre
    val data by
        key(addons, free, filters, point, today) {
            produceState<Catalogue?>(null) {
                value =
                    withContext(Dispatchers.IO) {
                        fun read(path: String) =
                            context.assets.open("public/explore/$path").bufferedReader().use { it.readText() }
                        val saved = if (addons["events"] == true) engine.settings.filters() else filters
                        val active = if (addons["events"] == true) engine.visibleEvents(saved) else emptyList()
                        var incomplete = false
                        val rows =
                            destinations(::read, point.lat, point.lon, addons, active, saved) { incomplete = true }
                        Catalogue(
                            rows,
                            Photos(runCatching { read("photos.json") }.getOrDefault("{}")),
                            free,
                            incomplete,
                        )
                    }
            }
        }
    val catalogue = data
    val topic = state.topic?.takeIf { catalogue == null || catalogue.available(it) }
    val ideas by
        key(catalogue, topic) {
            produceState<Result<List<Idea>>?>(null, now) {
                if (catalogue != null && topic == null)
                    value = withContext(Dispatchers.Default) { runCatching { checkNotNull(catalogue.ideas(now)) } }
            }
        }
    val ready = catalogue != null && (topic != null || ideas != null)
    val offers = if (topic == null) ideas?.getOrNull().orEmpty() else null
    val selected = state.selection?.let { catalogue?.current(it, today, offers) }
    LaunchedEffect(ready, selected, topic, state.topic) {
        if (ready && selected == null) state.selection = null
        if (ready && topic == null && state.topic != null) state.clearTopic()
    }
    fun back() {
        if (!state.back()) model.back()
    }
    BackHandler(enabled = state.credits || state.selection != null || state.topic != null) { state.back() }
    Column(modifier) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            IconButton(onClick = ::back) { Icon(Icons.AutoMirrored.Filled.ArrowBack, tr("Back")) }
            val title = if (state.credits) "Photo credits" else topic?.label ?: "Explore"
            Text(tr(title), Modifier.weight(1f).semantics { heading() }, style = MaterialTheme.typography.titleLarge)
            if (fix == null && selected == null && !state.credits) {
                Text(tr("Map centre"), Modifier.padding(end = 16.dp), style = MaterialTheme.typography.labelMedium)
            }
        }
        when {
            catalogue == null -> CircularProgressIndicator(Modifier.align(Alignment.CenterHorizontally))
            state.credits -> Credits(catalogue.photos)
            !ready -> LinearProgressIndicator(Modifier.fillMaxWidth())
            selected != null ->
                IdeaDetail(
                    selected,
                    today,
                    catalogue.photos,
                    {
                        val (time, arrive) = selected.directions(System.currentTimeMillis() / 1000)
                        onDirections(selected.destination.place(), time, arrive)
                    },
                ) {
                    model.openDestination(selected.destination)
                }
            topic != null -> Browse(topic, catalogue, state, today)
            else ->
                Suggestions(
                    catalogue,
                    today,
                    checkNotNull(ideas),
                    state,
                    addons["events"] == true,
                    openEvents = { model.push(Panel.Addon("events")) },
                    openAddons = { model.push(Panel.Addons) },
                )
        }
    }
}

private fun Planner.openDestination(row: Destination) {
    when (row.topic) {
        Topic.Events,
        Topic.Trips -> placeTapped(row.place())
        Topic.Hikes -> push(Panel.Addon("hiking", hikeId = "s:${row.key}"))
        Topic.Ski,
        Topic.Bike -> {
            val request =
                SportsTripRequest.toPlace(row.topic == Topic.Bike, LngLat(row.lon, row.lat), row.name, row.key)
                    .copy(publicTrip = true)
            push(Panel.Addon(checkNotNull(row.topic.addon), sportsTrip = request))
        }
    }
}

@Composable
private fun Suggestions(
    data: Catalogue,
    today: LocalDate,
    result: Result<List<Idea>>,
    state: ExploreState,
    events: Boolean,
    openEvents: () -> Unit,
    openAddons: () -> Unit,
) {
    val all = result.getOrNull().orEmpty()
    val current = all.filter { it.date == today }
    val tomorrow = all.filter { it.date == today.plusDays(1) }
    val cover = (current + if (current.size <= 1) tomorrow else emptyList()).take(4)
    val later = all.filter { it.date > today.plusDays(1) }
    val topics =
        remember(data, events) {
            Topic.entries.filter { topic ->
                if (topic == Topic.Events) events else data.available(topic)
            }
        }
    LazyColumn(
        state = state.home,
        contentPadding = PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        val missing = result.isFailure || data.incomplete || data.rows.isEmpty()
        if (missing) item { Text(tr("Places could not be loaded.")) }
        when {
            cover.isEmpty() && !missing -> item { Text(tr("Nothing more near you today. The lists below have more.")) }
            cover.isNotEmpty() ->
                item("cover") {
                    LazyRow(
                        state = state.cover,
                        flingBehavior = rememberSnapFlingBehavior(state.cover),
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        itemsIndexed(cover, key = { _, idea -> idea.destination.id }) { index, idea ->
                            Poster(
                                idea,
                                today,
                                data.photos,
                                Modifier.fillParentMaxWidth().clickable { state.selection = idea },
                                "${index + 1} / ${cover.size}",
                            )
                        }
                    }
                }
        }
        items(topics.chunked(2)) { pair ->
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                pair.forEach { topic ->
                    FilledTonalButton(
                        onClick = { if (topic == Topic.Events) openEvents() else state.topic = topic },
                        modifier = Modifier.weight(1f).heightIn(min = 64.dp),
                        shape = RoundedCornerShape(18.dp),
                        contentPadding = PaddingValues(10.dp),
                    ) {
                        Icon(topic.icon(), null)
                        Spacer(Modifier.width(8.dp))
                        Text(tr(topic.label))
                    }
                }
            }
        }
        fun LazyListScope.section(label: String, cards: List<Idea>) {
            if (cards.isEmpty()) return
            item { Text(tr(label), Modifier.semantics { heading() }, style = MaterialTheme.typography.titleLarge) }
            items(cards, key = { it.destination.id }) { idea ->
                IdeaRow(idea, today) { state.selection = idea }
            }
        }
        section("More ideas near you", current.drop(4))
        section("Good for tomorrow", tomorrow - cover.toSet())
        section("For the weekend", later)
        item { TextButton(onClick = openAddons) { Text(tr("Add-ons")) } }
        item { Sources { state.credits = true } }
    }
}

@Composable
private fun Browse(topic: Topic, data: Catalogue, state: ExploreState, today: LocalDate) {
    OutlinedTextField(
        state.query,
        {
            state.query = it
            state.results = LazyListState()
        },
        Modifier.fillMaxWidth().padding(horizontal = 16.dp),
        singleLine = true,
        label = { Text(tr("Search")) },
    )
    val query = state.query
    val rows by
        key(data, topic, query) {
            produceState<List<Destination>?>(null) {
                value = withContext(Dispatchers.Default) { data.list(topic, query) }
            }
        }
    val shown = rows ?: return LinearProgressIndicator(Modifier.fillMaxWidth())
    LazyColumn(
        state = state.results,
        contentPadding = PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        if (shown.isEmpty()) item { Text(tr("No results")) }
        items(shown, key = { it.id }) { row ->
            val idea = Idea(row, today, 0, false, row.hours.isNotBlank())
            IdeaRow(idea, today, false) { state.selection = idea }
        }
        item { Sources { state.credits = true } }
    }
}

internal fun Topic.icon() =
    when (this) {
        Topic.Trips -> Icons.Default.Castle
        Topic.Hikes -> Icons.Default.Hiking
        Topic.Ski -> Icons.Default.DownhillSkiing
        Topic.Bike -> Icons.AutoMirrored.Filled.DirectionsBike
        Topic.Events -> Icons.Default.Event
    }

@Composable
private fun IdeaRow(idea: Idea, today: LocalDate, timed: Boolean = true, open: () -> Unit) {
    val row = idea.destination
    val colors = MaterialTheme.colorScheme
    ListItem(
        modifier = Modifier.background(colors.surfaceContainer, RoundedCornerShape(16.dp)).clickable(onClick = open),
        colors = ListItemDefaults.colors(containerColor = androidx.compose.ui.graphics.Color.Transparent),
        leadingContent = { Icon(row.topic.icon(), null, tint = colors.primary) },
        overlineContent = { Text(if (timed) idea.kicker(today) else tr(row.label)) },
        headlineContent = { Text(row.name) },
        supportingContent = {
            val distance = if (row.hasDoor) distanceText(row.km * 1000) else tr("No stops found")
            val hours = if (timed) idea.visitHours() else ""
            Text(listOf(row.detail, distance, hours).filter { it.isNotEmpty() }.joinToString(" · "))
        },
    )
}
