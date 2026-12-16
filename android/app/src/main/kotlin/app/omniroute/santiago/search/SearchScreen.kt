package app.omniroute.santiago.search

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.DirectionsWalk
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.*
import app.omniroute.santiago.community.CommunityLaunch
import app.omniroute.santiago.community.searchCommunity
import app.omniroute.santiago.storage.*
import app.omniroute.santiago.ui.*
import app.omniroute.santiago.places.localizedPlaceDetail
import androidx.compose.ui.platform.LocalContext
import kante.v1.Place
import kante.v1.PlaceKind
import app.omniroute.santiago.map.VehicleLineResults
import kotlinx.coroutines.delay

@Composable
internal fun SearchScreen(model: Planner, search: Panel.Search, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    val keyboard = LocalSoftwareKeyboardController.current
    val focus = remember { FocusRequester() }
    val list = rememberLazyListState()
    val cat = model.category
    val title = when (search.role) {
        "home" -> "Search for your home"
        "work" -> "Search for your work"
        else -> if (search.start) "Starting point" else "Search places"
    }
    val query = model.query
    var text by remember(cat) { mutableStateOf(TextFieldValue(query, TextRange(query.length))) }
    val empty = query.isBlank() && cat == null
    val results = model.searchReply
    val library = model.library
    val prefs = model.settings.prefs
    var allCategories by remember { mutableStateOf(false) }
    // Matched on the device only: a saved place's own label never goes into a request.
    val saved = remember(library.places, query, cat) { if (cat == null) savedMatches(library.places, query) else emptyList() }
    val shownResults = remember(results, saved) { withoutSaved(results?.items.orEmpty(), saved) }
    val typedHistory = remember(library.recents, query, shownResults, saved, prefs.searchHistory, cat, search.start) {
        if (!prefs.searchHistory || cat != null || search.role != null) emptyList()
        else recentMatches(library.recents, query, shownResults, saved, System.currentTimeMillis())
    }
    val suggested = remember(model.categories, query, cat, results?.category) {
        if (cat != null || search.start || search.role != null || results?.category != null) emptyList()
        else suggestCategories(model.categories, query)
    }
    val addons = model.settings.addons
    // an add-on's own category for what was typed ("wandern" → Hikes, "Deutschkurs" → Language courses); not when
    // a trip's start or a home or work is being picked: those need a place
    val endpoint = search.start || search.role != null
    val addonTyped = remember(addons, query, cat, endpoint) { if (cat != null || endpoint) null else addonForText(addons, query) }
    val hour = remember(empty) { swissHour(System.currentTimeMillis()) }
    val forYou = remember(model.categories, addons, prefs.newcomer, hour, endpoint) {
        val all = categoriesForYou(model.categories, addons, prefs.newcomer, hour)
        if (!endpoint) all else ForYou(all.first.filterIsInstance<ExploreItem.Places>(), all.rest)
    }
    val listCategory = cat ?: results?.category
    val manyPlaces = cat == null && results?.category == null && shownResults.count { it.kind == PlaceKind.PLACE_KIND_POI } >= 2
    val nearby by produceState<List<Place>>(emptyList(), query, cat, addons) {
        value = emptyList()
        if (query.trim().length >= 3 && cat == null && (addons["events"] == true || addons["places"] == true)) {
            delay(250)
            value = searchCommunity(context, query, model.searchNear ?: model.center, 8)
                .filter { addons[if (it.id.startsWith("ev:")) "events" else "places"] == true }
        }
    }

    // swisstopo while the engine is out: asked only after the tap, for the typed text alone; forgotten when it changes
    val language = model.settings.language
    var swisstopoAsked by remember(query, model.searchArea, model.searchAttempt, language, cat) { mutableStateOf(0) }
    val swisstopo by produceState<SwisstopoState>(SwisstopoState.Idle, swisstopoAsked, query, model.searchArea) {
        if (swisstopoAsked == 0) { value = SwisstopoState.Idle; return@produceState }
        value = SwisstopoState.Busy
        value = try {
            SwisstopoState.Done(searchSwisstopo(query, language, model.searchArea)
                .filter { p -> shownResults.none { samePlace(it, p) } })
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (_: Exception) {
            SwisstopoState.Failed
        }
    }

    /** An add-on's category: its sheet, on the map (the language courses: the events sheet showing them). */
    fun openAddon(item: ExploreItem.Addon) {
        keyboard?.hide()
        SearchFill.clear()
        if (item == LANGUAGE_COURSES) CommunityLaunch.openLanguageCourses() else CommunityLaunch.clear()
        model.back()
        model.push(Panel.Addon(item.addon))
    }
    fun explore(item: ExploreItem) = when (item) {
        is ExploreItem.Places -> model.showCategory(item.category)
        is ExploreItem.Addon -> openAddon(item)
    }
    fun choose(place: Place) { SearchFill.clear(); model.choose(place, search.start, search.role) }
    fun setText(value: String) {
        val clipped = value.take(200)
        text = TextFieldValue(clipped, TextRange(clipped.length))
        model.query = clipped
        model.searchArea = null
    }
    fun fill(place: Place) {
        val address = place.kind == PlaceKind.PLACE_KIND_ADDRESS
        val next = fillText(place.name, address, query)
        val where = placeOf(address, place.detail)
        if (address && where != null && next.trim() != place.name.trim()) {
            SearchFill.street = next.trim(); SearchFill.place = where
        } else SearchFill.clear()
        setText(next)
        focus.requestFocus()
    }
    /** Enter: the row drawn on top when it is clearly what was meant. */
    fun enter() {
        keyboard?.hide()
        if (model.searchBusy || cat != null) return
        val top = shownResults.firstOrNull()
        when {
            saved.isNotEmpty() -> choose(saved.first().place)
            addonTyped != null && addonTyped.namedBy(query) -> openAddon(addonTyped)
            top != null && (shownResults.size == 1 || nameFit(top.name, query) == 0) -> choose(top)
            typedHistory.isNotEmpty() -> model.startFromHistory(typedHistory.first())
        }
    }
    fun dismiss() {
        keyboard?.hide()
        SearchFill.clear()
        if (cat == null) model.back()
        else { model.category = null; model.query = ""; model.pins = emptyList() }
    }
    LaunchedEffect(cat, search) {
        if (cat == null) focus.requestFocus() else keyboard?.hide()
    }
    LaunchedEffect(query, cat, model.searchArea, model.searchAttempt) {
        if (list.firstVisibleItemIndex != 0) list.scrollToItem(0)
        model.performSearch()
    }
    DisposableEffect(Unit) { onDispose { SearchFill.clear() } }
    LaunchedEffect(list.isScrollInProgress) { if (list.isScrollInProgress) keyboard?.hide() }

    Column(modifier.background(MaterialTheme.colorScheme.surface)) {
        Row(Modifier.fillMaxWidth().padding(top = 6.dp, bottom = 4.dp, end = 10.dp),
            verticalAlignment = Alignment.CenterVertically) {
            ActionIcon(Icons.AutoMirrored.Rounded.ArrowBack, "Back", action = ::dismiss)
            TextField(
                value = text, onValueChange = {
                    if (it.text.length <= 200) {
                        val changed = it.text != model.query
                        text = it
                        if (changed) { model.query = it.text; model.searchArea = null }
                    }
                },
                modifier = Modifier.weight(1f).focusRequester(focus),
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                keyboardActions = KeyboardActions(onSearch = { enter() }),
                placeholder = { Text(tr(cat?.label ?: title), maxLines = 1) },
                singleLine = true, shape = RoundedCornerShape(24.dp),
                trailingIcon = {
                    if (query.isNotEmpty()) ActionIcon(Icons.Rounded.Close, "Clear") {
                        SearchFill.clear()
                        setText("")
                        focus.requestFocus()
                    } else Icon(Icons.Rounded.Search, null)
                },
                colors = TextFieldDefaults.colors(
                    focusedContainerColor = MaterialTheme.colorScheme.surfaceVariant,
                    unfocusedContainerColor = MaterialTheme.colorScheme.surfaceVariant,
                    focusedIndicatorColor = androidx.compose.ui.graphics.Color.Transparent,
                    unfocusedIndicatorColor = androidx.compose.ui.graphics.Color.Transparent,
                ),
            )
        }
        if (model.searchBusy) LinearProgressIndicator(Modifier.fillMaxWidth().height(2.dp))
        else Spacer(Modifier.height(2.dp))
        if (listCategory != null || manyPlaces) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 15.dp),
                verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text(if (listCategory != null) tr(listCategory.label) else tr("Places"),
                        style = MaterialTheme.typography.titleMedium, maxLines = 1)
                    val around = results?.around
                    val count = shownResults.size
                    if (!model.searchBusy && results != null && count > 0) Text(
                        if (around != null) "${tr("Near")} ${around.name} · $count" else "$count",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1)
                }
                TextButton(onClick = {
                    model.searchNear = model.center
                    model.searchArea = model.bounds
                    model.searchAttempt++
                }) { Text(tr("Search this area")) }
            }
        }
        LazyColumn(state = list, modifier = Modifier.fillMaxWidth().weight(1f),
            contentPadding = PaddingValues(bottom = 20.dp)) {
            if (empty) {
                if (search.role == null) item {
                    Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp),
                        horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        if (search.start) {
                            AssistChip(onClick = { model.locate(Locate.Start) }, label = { Text(tr("Your location")) },
                                leadingIcon = { Icon(Icons.Rounded.MyLocation, null, Modifier.size(18.dp)) })
                            AssistChip(onClick = { model.back(); model.push(Panel.Onboard) },
                                label = { Text(tr("Already on board?")) },
                                leadingIcon = { Icon(Icons.Rounded.Train, null, Modifier.size(18.dp)) })
                        }
                        for (role in listOf("home", "work")) {
                            val favorite = library.places.find { it.role == role }
                            AssistChip(onClick = {
                                if (favorite == null) model.search(search.start, role = role) else choose(favorite.place)
                            }, label = { Text(tr(if (role == "home") "Home" else "Work")) },
                                leadingIcon = {
                                    Icon(if (role == "home") Icons.Rounded.Home else Icons.Rounded.Work,
                                        null, Modifier.size(18.dp))
                                })
                        }
                        AssistChip(onClick = { model.push(Panel.Saved) }, label = { Text(tr("Saved")) },
                            leadingIcon = { Icon(Icons.Rounded.Star, null, Modifier.size(18.dp)) })
                    }
                }
                item {
                    Entry(tr("Choose on map"), Icons.Rounded.PinDrop, onClick = { model.chooseOnMap(search) })
                }
                if (search.role == null) {
                    val favorites = library.places.filter { it.role == "fav" }.take(5)
                    if (favorites.isNotEmpty()) item { Section("Favorites") }
                    items(favorites) { p ->
                        PlaceRow(p.place, { choose(p.place) }, { model.show(p.place) }, p.label, Icons.Rounded.Star)
                    }
                    if (!search.start && library.trips.isNotEmpty()) item {
                        Section("Saved journeys")
                        for (trip in library.trips.take(3)) TripEntry(trip, { model.openShared(trip.share) })
                    }
                    if (prefs.searchHistory && library.recents.isNotEmpty()) {
                        val recent = library.recents.filter { !search.start || it.origin == null }.take(6)
                        val frequent = library.recents.filterNot { it in recent || search.start && it.origin != null }
                            .filter { it.score >= 1.5 }.sortedByDescending { it.weight(System.currentTimeMillis()) }.take(4)
                        for ((section, entries) in listOf("Recent" to recent, "Frequent" to frequent)) {
                            if (entries.isNotEmpty()) item { Section(section) }
                            items(entries, key = { it.id }) { rec ->
                                val to = rec.destination
                                Entry(when {
                                    rec.origin != null -> rec.origin.name + " → " + to?.name.orEmpty()
                                    to != null -> to.name
                                    else -> tr(rec.label)
                                }, if (rec.origin != null) Icons.Rounded.Route else Icons.Rounded.History,
                                    if (rec.origin == null) localizedPlaceDetail(to?.detail.orEmpty(), language) else "",
                                    onClick = { model.startFromHistory(rec) }) {
                                    ActionIcon(Icons.Rounded.Close, "Remove") { library.forget(rec.id) }
                                }
                            }
                        }
                    }
                }
                if (forYou.all.isNotEmpty()) {
                    item {
                        Section("Explore") {
                            if (forYou.rest.isNotEmpty()) TextButton(onClick = { allCategories = !allCategories }) {
                                Text(tr(if (allCategories) "Show less" else "Show all"))
                            }
                        }
                    }
                    val shown = if (allCategories) forYou.all else forYou.first
                    items(shown.chunked(2)) { pair ->
                        Row(Modifier.padding(horizontal = 12.dp, vertical = 4.dp),
                            horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            for (item in pair) {
                                Surface(onClick = { explore(item) }, modifier = Modifier.weight(1f),
                                    shape = RoundedCornerShape(16.dp), color = MaterialTheme.colorScheme.surfaceContainer) {
                                    Row(Modifier.heightIn(min = 52.dp).padding(10.dp),
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                                        Icon(exploreIcon(item), null, Modifier.size(21.dp), tint = MaterialTheme.colorScheme.primary)
                                        Text(tr(item.label), style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.Medium)
                                    }
                                }
                            }
                            if (pair.size == 1) Spacer(Modifier.weight(1f))
                        }
                    }
                }
            } else {
                if (cat == null && !search.start && search.role == null && model.active == null && saved.isEmpty()) {
                    item(key = "live-lines") {
                        VehicleLineResults(query, model.client, model.center, model.bounds,
                            onExplore = { line, vehicles, box, time ->
                                keyboard?.hide()
                                model.back()
                                model.gesture()
                                model.explorer.explore(line, vehicles, box, time)
                            }, userLocation = model.fix?.takeIf { it.current }?.point)
                    }
                }
                if (cat == null && saved.isNotEmpty()) {
                    item { Section("Saved") }
                    items(saved, key = { "saved:" + it.id }) { p ->
                        PlaceRow(p.place, { choose(p.place) }, { model.show(p.place) }, p.label, savedIcon(p.role))
                    }
                }
                if (typedHistory.isNotEmpty()) {
                    items(typedHistory, key = { "recent:" + it.id }) { rec ->
                        val to = rec.destination
                        Entry(to?.displayName() ?: tr(rec.label), Icons.Rounded.History, localizedPlaceDetail(to?.detail.orEmpty(), language),
                            onClick = { model.startFromHistory(rec) }) {
                            if (to != null) FillIcon { fill(to) }
                        }
                    }
                }
                if (addonTyped != null) item(key = addonTyped.key) {
                    Entry(tr(addonTyped.label), addonIcon(addonTyped.addon), tr(addonTyped.subtitle),
                        onClick = { openAddon(addonTyped) })
                }
                if (suggested.isNotEmpty()) {
                    items(suggested, key = { "cat:" + it.id }) { c ->
                        Entry(tr(c.label), categoryIcon(c.label), tr("The best ones in this area"),
                            onClick = { keyboard?.hide(); SearchFill.clear(); model.showCategory(c) })
                    }
                }
                if (results?.offline == true) item(key = "outage") {
                    Notice(if (listCategory != null) "Search is unavailable. Showing only places of this kind saved on this device."
                        else "Search is unavailable. Showing only stops and map places saved on this device.", "Retry") {
                        model.searchAttempt++
                    }
                }
                if (results?.offline == true && results.swisstopo && listCategory == null) item(key = "swisstopo") {
                    SwisstopoOffer(swisstopo) { swisstopoAsked++ }
                }
                val fromSwisstopo = (swisstopo as? SwisstopoState.Done)?.items.orEmpty()
                if (fromSwisstopo.isNotEmpty()) {
                    item { Section("From swisstopo") }
                    items(fromSwisstopo, key = { "swisstopo:" + it.id }) { place ->
                        ResultRow(place, choose = { choose(place) }, inspect = { model.show(place) }, fill = { fill(place) })
                    }
                }
                if (!model.searchBusy && results != null && shownResults.isEmpty() && nearby.isEmpty() && saved.isEmpty() &&
                    typedHistory.isEmpty() && addonTyped == null && !results.offline) item {
                    Notice("No results found", "Choose on map") { model.chooseOnMap(search) }
                }
                items(shownResults) { place ->
                    ResultRow(place,
                        choose = { if (listCategory != null && search.role == null) model.show(place) else choose(place) },
                        inspect = { model.show(place) },
                        fill = if (listCategory == null) ({ fill(place) }) else null)
                }
                if (nearby.isNotEmpty()) {
                    item { Section("On the map") }
                    items(nearby) { place ->
                        PlaceRow(place, { model.placeTapped(place) }, { choose(place) })
                    }
                }
            }
        }
    }
}

private fun exploreIcon(item: ExploreItem) = when (item) {
    is ExploreItem.Places -> categoryIcon(item.label)
    is ExploreItem.Addon -> addonIcon(item.addon)
}

private fun savedIcon(role: String) = when (role) {
    "home" -> Icons.Rounded.Home
    "work" -> Icons.Rounded.Work
    else -> Icons.Rounded.Star
}

/** ↖: puts the suggestion's name in the box without picking it (an address without its house number), to type on. */
@Composable
private fun FillIcon(action: () -> Unit) = ActionIcon(Icons.Rounded.NorthWest, "Fill in the search box", action = action)

/** A result: its name, kind, distance, and on the right ↖ and the departures or details. */
@Composable
private fun ResultRow(place: Place, choose: () -> Unit, inspect: () -> Unit, fill: (() -> Unit)?) {
    val language = currentTranslationSnapshot().language
    val description = buildList {
        if (place.detail.isNotBlank() && place.detail != place.name) add(localizedPlaceDetail(place.detail, language))
        if (place.hasDistM()) add(distanceLabel(place.distM))
    }.joinToString(" \u00b7 ")
    Entry(place.displayName(), placeIcon(place), description, choose) {
        if (fill != null) FillIcon(fill)
        ActionIcon(if (place.isStation) Icons.Rounded.DepartureBoard else Icons.Rounded.Info,
            if (place.isStation) "Departures" else "Details", true, inspect)
    }
}

internal sealed interface SwisstopoState {
    data object Idle : SwisstopoState
    data object Busy : SwisstopoState
    data object Failed : SwisstopoState
    data class Done(val items: List<Place>) : SwisstopoState
}

/** "Search with swisstopo": what goes out, said before the tap. */
@Composable
private fun SwisstopoOffer(state: SwisstopoState, ask: () -> Unit) {
    Column(Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 4.dp),
        horizontalAlignment = Alignment.CenterHorizontally) {
        when (state) {
            SwisstopoState.Busy -> CircularProgressIndicator(Modifier.size(22.dp), strokeWidth = 2.dp)
            is SwisstopoState.Done -> if (state.items.isEmpty()) Muted(tr("swisstopo found nothing for this text."))
            else -> OutlinedButton(onClick = ask) {
                Icon(Icons.Rounded.Search, null, Modifier.size(18.dp))
                Spacer(Modifier.width(8.dp))
                Text(tr(if (state == SwisstopoState.Failed) "Try swisstopo again" else "Search with swisstopo"))
            }
        }
        if (state !is SwisstopoState.Done) Muted(tr(if (state == SwisstopoState.Failed) "swisstopo did not answer."
            else "Only the text you typed is sent to swisstopo (geo.admin.ch). Not your location, saved places or history."))
    }
}
