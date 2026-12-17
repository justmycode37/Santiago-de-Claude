package app.omniroute.santiago.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.DeleteOutline
import androidx.compose.material.icons.rounded.Edit
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.i18n.languageTagOf
import app.omniroute.santiago.places.localizedPlaceDetail
import app.omniroute.santiago.sharing.shareFrom
import app.omniroute.santiago.sharing.shareTo
import app.omniroute.santiago.storage.SavedPlace
import app.omniroute.santiago.storage.SavedTrip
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
    WebSettingsEntry(
        title = label,
        iconPath = WebIcons.Bookmark,
        iconColor = santiagoColors.navy,
        detail = formatted(trip.dep, "EEE d MMM · HH:mm") + " – " + formatted(trip.arr, "HH:mm"),
        onClick = open,
        end = if (remove != null) {
            { ActionIcon(Icons.Rounded.DeleteOutline, "Remove", action = remove) }
        } else {
            null
        },
    )
}

@Composable
internal fun SavedScreen(model: Planner, modifier: Modifier = Modifier) {
    val library = model.library
    val colors = santiagoColors
    var edit by remember { mutableStateOf<SavedPlace?>(null) }
    var remove by remember { mutableStateOf<SavedTrip?>(null) }
    val origin = model.stack.filterIsInstance<Panel.Search>().lastOrNull()?.start == true
    val favs = library.places.filter { it.role == "fav" }
    LaunchedEffect(Unit) { library.refreshTrips() }

    Box(
        modifier = modifier
            .fillMaxSize()
            .background(colors.settingsBg),
        contentAlignment = Alignment.TopCenter,
    ) {
        Column(
            modifier = Modifier
                .widthIn(max = 632.dp)
                .fillMaxSize(),
        ) {
            SantiagoPageHeader(
                title = tr("Saved"),
                onBack = { model.back() },
            )
            LazyColumn(
                modifier = Modifier.weight(1f),
                contentPadding = PaddingValues(top = 4.dp, bottom = 28.dp),
            ) {
                item(key = "places-head") { Section("Saved places") }
                item(key = "places-group") {
                    Group {
                        for ((index, role) in listOf("home", "work").withIndex()) {
                            if (index > 0) GroupDivider()
                            val place = library.places.firstOrNull { it.role == role }
                            val home = role == "home"
                            WebSettingsEntry(
                                title = tr(if (home) "Home" else "Work"),
                                iconPath = if (home) WebIcons.Home else WebIcons.Work,
                                iconColor = colors.navy,
                                detail = place?.label ?: tr("Not set"),
                                onClick = {
                                    if (place == null) model.search(false, role = role)
                                    else model.choose(place.place, origin)
                                },
                                end = {
                                    if (place != null) {
                                        ActionIcon(Icons.Rounded.Edit, "Edit") { edit = place }
                                    } else {
                                        SantiagoMiniButton(
                                            text = tr("Set"),
                                            onClick = { model.search(false, role = role) },
                                        )
                                    }
                                },
                            )
                        }
                        for (record in favs) {
                            GroupDivider()
                            val detail = record.place.name.takeIf { it != record.label }
                                ?: localizedPlaceDetail(record.place.detail, currentTranslationSnapshot().language)
                            WebSettingsEntry(
                                title = record.label,
                                iconPath = WebIcons.Star,
                                iconColor = colors.sun,
                                detail = detail,
                                onClick = { model.choose(record.place, origin) },
                                end = {
                                    ActionIcon(Icons.Rounded.Edit, "Edit") { edit = record }
                                },
                            )
                        }
                        GroupDivider()
                        WebSettingsEntry(
                            title = tr("Add a place"),
                            iconPath = WebIcons.Add,
                            iconColor = colors.navy,
                            onClick = { model.search(false, role = "fav") },
                        )
                    }
                    GroupFootnote(
                        tr("Home, Work and the places you star. Kept on this device; clearing the search history keeps them."),
                    )
                }

                item(key = "trips-head") { Section("Saved journeys") }
                if (library.trips.isEmpty()) {
                    item(key = "trips-empty") {
                        Group {
                            Notice("Save a journey to find it here until two hours after arrival.")
                        }
                    }
                } else {
                    item(key = "trips-group") {
                        Group {
                            library.trips.forEachIndexed { index, trip ->
                                if (index > 0) GroupDivider()
                                TripEntry(trip, { model.openShared(trip.share) }, { remove = trip })
                            }
                        }
                    }
                }

                if (model.settings.prefs.searchHistory && library.recents.isNotEmpty()) {
                    item(key = "history-section") {
                        Column {
                            Section("Search history")
                            Group {
                                library.recents.forEachIndexed { index, entry ->
                                    if (index > 0) GroupDivider()
                                    val name = listOfNotNull(
                                        entry.origin?.displayName(),
                                        entry.destination?.displayName(),
                                    ).joinToString(" → ")
                                    WebSettingsEntry(
                                        title = name.ifBlank { tr(entry.label) },
                                        iconPath = WebIcons.History,
                                        iconColor = colors.navy,
                                        onClick = { model.startFromHistory(entry) },
                                        end = {
                                            ActionIcon(Icons.Rounded.Close, "Remove") {
                                                library.forget(entry.id)
                                            }
                                        },
                                    )
                                }
                                GroupDivider(insetWithIcon = false)
                                GroupActionButton(
                                    label = tr("Clear search history"),
                                    onClick = { library.clear() },
                                    destructive = true,
                                )
                            }
                        }
                    }
                }
            }
        }
    }

    edit?.let { record ->
        var title by remember(record) { mutableStateOf(record.name) }
        var deleting by remember(record) { mutableStateOf(false) }
        AlertDialog(
            onDismissRequest = { edit = null },
            title = { Text(record.place.name) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    if (!deleting) {
                        OutlinedTextField(
                            value = title,
                            onValueChange = { title = it.take(60) },
                            label = { Text(tr("Name")) },
                            placeholder = { Text(record.place.name) },
                            singleLine = true,
                            shape = RoundedCornerShape(12.dp),
                            modifier = Modifier.fillMaxWidth(),
                        )
                        Spacer(Modifier.height(6.dp))
                        TextButton(onClick = { edit = null; model.show(record.place) }) {
                            Text(tr("Show on map"), color = colors.accentInk)
                        }
                        if (record.role != "fav") {
                            TextButton(onClick = {
                                edit = null
                                model.search(false, role = record.role)
                            }) {
                                Text(tr("Change address"), color = colors.accentInk)
                            }
                        }
                        TextButton(onClick = { deleting = true }) {
                            Text(tr("Remove"), color = colors.alert)
                        }
                    } else {
                        Text(tr("Remove this saved place?"))
                    }
                }
            },
            confirmButton = {
                TextButton(onClick = {
                    if (deleting) library.removePlace(record.id) else library.rename(record.id, title)
                    edit = null
                }) {
                    Text(
                        tr(if (deleting) "Remove" else "Save"),
                        color = if (deleting) colors.alert else colors.accentInk,
                        fontWeight = FontWeight.Bold,
                    )
                }
            },
            dismissButton = {
                TextButton({ edit = null }) {
                    Text(tr("Cancel"), color = colors.accentInk)
                }
            },
        )
    }

    remove?.let { trip ->
        AlertDialog(
            onDismissRequest = { remove = null },
            title = { Text(tr("Remove this journey?")) },
            text = { Text(shareFrom(trip.share).displayName() + " → " + shareTo(trip.share).displayName()) },
            confirmButton = {
                TextButton({ library.removeTrip(trip.id); remove = null }) {
                    Text(tr("Remove"), color = colors.alert, fontWeight = FontWeight.SemiBold)
                }
            },
            dismissButton = {
                TextButton({ remove = null }) {
                    Text(tr("Cancel"), color = colors.accentInk)
                }
            },
        )
    }
}
