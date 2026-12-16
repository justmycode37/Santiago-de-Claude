package app.omniroute.santiago.ui

import app.omniroute.santiago.places.localizedPlaceDetail
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.*
import app.omniroute.santiago.storage.*
import app.omniroute.santiago.i18n.languageTagOf
import app.omniroute.santiago.sharing.shareFrom
import app.omniroute.santiago.sharing.shareTo
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

internal val swissZone: ZoneId = ZoneId.of("Europe/Zurich")
internal fun formatSwissDate(time: Int, pattern: String, language: String): String =
    Instant.ofEpochSecond(time.toLong()).atZone(swissZone)
        .format(DateTimeFormatter.ofPattern(pattern, Locale.forLanguageTag(languageTagOf(language))))

@Composable
internal fun formatted(time: Int, pattern: String): String =
    formatSwissDate(time, pattern, currentTranslationSnapshot().language)

@Composable
internal fun TripEntry(trip: SavedTrip, open: () -> Unit, remove: (() -> Unit)? = null) {
    val label = shareFrom(trip.share).displayName() + " → " + shareTo(trip.share).displayName()
    Entry(label, Icons.Rounded.Bookmark, formatted(trip.dep, "EEE d MMM · HH:mm") + " – " +
        formatted(trip.arr, "HH:mm"), open) {
        if (remove != null) ActionIcon(Icons.Rounded.DeleteOutline, "Remove", action = remove)
    }
}

@Composable
internal fun SavedScreen(model: Planner, modifier: Modifier = Modifier) {
    val library = model.library
    var edit by remember { mutableStateOf<SavedPlace?>(null) }
    var remove by remember { mutableStateOf<SavedTrip?>(null) }
    val origin = model.stack.filterIsInstance<Panel.Search>().lastOrNull()?.start == true
    LaunchedEffect(Unit) { library.refreshTrips() }

    Column(modifier) {
        TopBar(tr("Saved"), { model.back() })
        LazyColumn(contentPadding = PaddingValues(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(3.dp)) {
            item { Section("Saved places") }
            item {
                Group {
                    for (role in listOf("home", "work")) {
                        val place = library.places.firstOrNull { it.role == role }
                        val home = role == "home"
                        Entry(tr(if (home) "Home" else "Work"), if (home) Icons.Rounded.Home else Icons.Rounded.Work,
                            place?.label ?: tr(if (home) "Set home" else "Set work"), onClick = {
                                if (place == null) model.search(false, role = role)
                                else model.choose(place.place, origin)
                            }) {
                            if (place != null) ActionIcon(Icons.Rounded.Edit, "Edit") { edit = place }
                            else Icon(Icons.Rounded.Add, null)
                        }
                    }
                }
            }
            items(library.places.filter { it.role == "fav" }) { record ->
                Group {
                    Entry(record.label, Icons.Rounded.Star, record.place.name.takeIf { it != record.label }
                        ?: localizedPlaceDetail(record.place.detail, currentTranslationSnapshot().language), { model.choose(record.place, origin) }) {
                        ActionIcon(Icons.Rounded.Edit, "Edit") { edit = record }
                    }
                }
            }
            item {
                Group {
                    Entry(tr("Add a place"), Icons.Rounded.Add, onClick = { model.search(false, role = "fav") })
                }
            }
            item { Section("Saved journeys") }
            if (library.trips.isEmpty()) item {
                Notice("Save a journey to find it here until two hours after arrival.")
            }
            items(library.trips) { trip ->
                Group { TripEntry(trip, { model.openShared(trip.share) }, { remove = trip }) }
            }
            if (model.settings.prefs.searchHistory && library.recents.isNotEmpty()) item {
                Section("Search history")
                Group {
                    for (entry in library.recents) {
                        val name = listOfNotNull(entry.origin?.displayName(), entry.destination?.displayName()).joinToString(" → ")
                        Entry(name.ifBlank { tr(entry.label) }, Icons.Rounded.History, onClick = {
                            model.startFromHistory(entry)
                        }) {
                            ActionIcon(Icons.Rounded.Close, "Remove") { library.forget(entry.id) }
                        }
                    }
                    TextButton({ library.clear() }, Modifier.padding(horizontal = 12.dp)) {
                        Text(tr("Clear search history"), color = MaterialTheme.colorScheme.error)
                    }
                }
            }
        }
    }
    edit?.let { record ->
        var title by remember(record) { mutableStateOf(record.name) }
        var deleting by remember(record) { mutableStateOf(false) }
        AlertDialog(onDismissRequest = { edit = null }, title = { Text(record.place.name) }, text = {
            Column {
                if (!deleting) {
                    OutlinedTextField(title, { title = it.take(60) }, label = { Text(tr("Name")) },
                        placeholder = { Text(record.place.name) }, singleLine = true)
                    Spacer(Modifier.height(10.dp))
                    TextButton(onClick = { edit = null; model.show(record.place) }) { Text(tr("Show on map")) }
                    if (record.role != "fav") TextButton(onClick = {
                        edit = null
                        model.search(false, role = record.role)
                    }) { Text(tr("Change address")) }
                    TextButton(onClick = { deleting = true }) {
                        Text(tr("Remove"), color = MaterialTheme.colorScheme.error)
                    }
                } else Text(tr("Remove this saved place?"))
            }
        }, confirmButton = {
            TextButton(onClick = {
                if (deleting) library.removePlace(record.id) else library.rename(record.id, title)
                edit = null
            }) { Text(tr(if (deleting) "Remove" else "Save"), fontWeight = FontWeight.Bold) }
        }, dismissButton = { TextButton({ edit = null }) { Text(tr("Cancel")) } })
    }
    remove?.let { trip ->
        AlertDialog(onDismissRequest = { remove = null }, title = { Text(tr("Remove this journey?")) },
            text = { Text(shareFrom(trip.share).displayName() + " → " + shareTo(trip.share).displayName()) },
            confirmButton = {
                TextButton({ library.removeTrip(trip.id); remove = null }) { Text(tr("Remove")) }
            }, dismissButton = { TextButton({ remove = null }) { Text(tr("Cancel")) } })
    }
}
