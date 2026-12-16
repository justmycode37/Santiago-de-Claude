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
import app.omniroute.santiago.community.searchCommunity
import app.omniroute.santiago.storage.*
import app.omniroute.santiago.ui.*
import androidx.compose.ui.platform.LocalContext
import kante.v1.Place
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
    val saved = remember(library.places, query) {
        val trimmed = folded(query)
        library.places.filter { trimmed.isNotEmpty() && folded(it.label + " " + it.place.name).contains(trimmed) }
    }
    val addons = model.settings.addons
    val nearby by produceState<List<Place>>(emptyList(), query, cat, addons) {
        value = emptyList()
        if (query.trim().length >= 3 && cat == null && (addons["events"] == true || addons["places"] == true)) {
            delay(250)
            value = searchCommunity(context, query, model.searchNear ?: model.center, 8)
                .filter { addons[if (it.id.startsWith("ev:")) "events" else "places"] == true }
        }
    }

    fun choose(place: Place) = model.choose(place, search.start, search.role)
    fun dismiss() {
        keyboard?.hide()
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
    LaunchedEffect(list.isScrollInProgress) { if (list.isScrollInProgress) keyboard?.hide() }

    Column(modifier.background(MaterialTheme.colorScheme.surface)) {
        Row(Modifier.fillMaxWidth().padding(top = 6.dp, bottom = 4.dp, end = 10.dp),
            verticalAlignment = Alignment.CenterVertically) {
            ActionIcon(Icons.AutoMirrored.Rounded.ArrowBack, "Back", action = ::dismiss)
            TextField(
                value = text, onValueChange = {
                    if (it.text.length <= 200) { text = it; model.query = it.text }
                },
                modifier = Modifier.weight(1f).focusRequester(focus),
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                keyboardActions = KeyboardActions(onSearch = {
                    keyboard?.hide()
                    if (!model.searchBusy && cat == null && results?.items?.size == 1) choose(results.items.first())
                }),
                placeholder = { Text(tr(cat?.label ?: title), maxLines = 1) },
                singleLine = true, shape = RoundedCornerShape(24.dp),
                trailingIcon = {
                    if (query.isNotEmpty()) ActionIcon(Icons.Rounded.Close, "Clear") {
                        text = TextFieldValue("")
                        model.query = ""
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
        if (cat != null) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 15.dp),
                verticalAlignment = Alignment.CenterVertically) {
                Text(tr(cat.label), Modifier.weight(1f), style = MaterialTheme.typography.titleMedium)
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
                                    if (rec.origin == null) to?.detail.orEmpty() else "",
                                    onClick = { model.startFromHistory(rec) }) {
                                    ActionIcon(Icons.Rounded.Close, "Remove") { library.forget(rec.id) }
                                }
                            }
                        }
                    }
                }
                if (model.categories.isNotEmpty()) {
                    item {
                        Section("Explore") {
                            TextButton(onClick = { allCategories = !allCategories }) {
                                Text(tr(if (allCategories) "Show less" else "Show all"))
                            }
                        }
                    }
                    val shown = if (allCategories) model.categories else model.categories.take(8)
                    items(shown.chunked(2)) { pair ->
                        Row(Modifier.padding(horizontal = 12.dp, vertical = 4.dp),
                            horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            for (item in pair) {
                                Surface(onClick = { model.showCategory(item) }, modifier = Modifier.weight(1f),
                                    shape = RoundedCornerShape(16.dp), color = MaterialTheme.colorScheme.surfaceContainer) {
                                    Row(Modifier.heightIn(min = 52.dp).padding(10.dp),
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                                        Icon(categoryIcon(item.label), null, Modifier.size(21.dp), tint = MaterialTheme.colorScheme.primary)
                                        Text(tr(item.label), style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.Medium)
                                    }
                                }
                            }
                            if (pair.size == 1) Spacer(Modifier.weight(1f))
                        }
                    }
                }
            } else {
                if (cat == null && saved.isNotEmpty()) {
                    item { Section("Saved") }
                    items(saved) { p ->
                        PlaceRow(p.place, { choose(p.place) }, { model.show(p.place) }, p.label, Icons.Rounded.Star)
                    }
                }
                if (results?.offline == true) item {
                    Notice("Offline. Showing stops saved on this device.", "Retry") { model.searchAttempt++ }
                }
                if (!model.searchBusy && results != null && results.items.isEmpty() && nearby.isEmpty() && saved.isEmpty())
                    item { Notice("No results found", "Choose on map") { model.chooseOnMap(search) } }
                items(results?.items.orEmpty()) { place ->
                    PlaceRow(place, { if (cat != null && search.role == null) model.show(place) else choose(place) },
                        { model.show(place) })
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
