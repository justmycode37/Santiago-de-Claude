package app.omniroute.santiago.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.BookmarkBorder
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.DepartureBoard
import androidx.compose.material.icons.filled.History
import androidx.compose.material.icons.filled.Home
import androidx.compose.material.icons.filled.LocationOn
import androidx.compose.material.icons.filled.MyLocation
import androidx.compose.material.icons.filled.Place
import androidx.compose.material.icons.filled.Star
import androidx.compose.material.icons.filled.Train
import androidx.compose.material.icons.filled.Work
import androidx.compose.material3.AssistChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.api.SwissFormat
import app.omniroute.santiago.data.I18n
import app.omniroute.santiago.data.SavedPlace
import app.omniroute.santiago.data.SavedPlaceRole
import app.omniroute.santiago.data.StoredPlace
import kante.v1.Place
import kante.v1.PlaceKind

@Composable
fun SearchSheet(
    state: SantiagoUiState,
    onQueryChange: (String) -> Unit,
    onSelectPlace: (Place) -> Unit,
    onOpenBoard: (Place) -> Unit,
    onSavePlace: (Place) -> Unit,
    onUseCurrentLocation: () -> Unit,
    onClearHistory: () -> Unit,
    onBack: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val i18n = state.i18n
    val placeholder =
        when (state.searchTarget) {
            SearchTarget.FROM -> i18n.t("From")
            SearchTarget.TO -> i18n.t("Destination")
            SearchTarget.VIA -> i18n.t("Via")
            SearchTarget.BOARD -> i18n.t("Departures")
            SearchTarget.SAVE_HOME -> i18n.t("Home")
            SearchTarget.SAVE_WORK -> i18n.t("Work")
            SearchTarget.SAVE_FAVORITE -> i18n.t("Save this place")
        }

    Column(modifier = modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp)) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            IconButton(onClick = onBack, modifier = Modifier.testTag("search_back")) {
                Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = i18n.t("Close"))
            }
            OutlinedTextField(
                value = state.searchQuery,
                onValueChange = onQueryChange,
                modifier = Modifier.weight(1f).testTag("search_input"),
                placeholder = { Text(placeholder) },
                singleLine = true,
                shape = RoundedCornerShape(14.dp),
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                keyboardActions =
                    KeyboardActions(
                        onSearch = {
                            state.searchResults.firstOrNull()?.let(onSelectPlace)
                        },
                    ),
                trailingIcon = {
                    if (state.searchQuery.isNotEmpty()) {
                        IconButton(onClick = { onQueryChange("") }) {
                            Icon(Icons.Default.Close, contentDescription = i18n.t("Clear"))
                        }
                    }
                },
            )
        }

        if (state.isSearching) {
            Spacer(Modifier.height(6.dp))
            LinearProgressIndicator(modifier = Modifier.fillMaxWidth())
        }

        Spacer(Modifier.height(8.dp))

        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            AssistChip(
                onClick = onUseCurrentLocation,
                label = { Text(i18n.t("Current location")) },
                leadingIcon = {
                    Icon(
                        Icons.Default.MyLocation,
                        contentDescription = null,
                        modifier = Modifier.size(16.dp),
                    )
                },
                modifier = Modifier.testTag("search_current_location"),
            )
            val home = state.savedPlaces.firstOrNull { it.role == SavedPlaceRole.HOME }
            if (home != null && state.searchTarget != SearchTarget.SAVE_HOME) {
                AssistChip(
                    onClick = { onSelectPlace(home.place.toProtoPlace()) },
                    label = { Text(i18n.t("Home")) },
                    leadingIcon = {
                        Icon(Icons.Default.Home, contentDescription = null, modifier = Modifier.size(16.dp))
                    },
                )
            }
            val work = state.savedPlaces.firstOrNull { it.role == SavedPlaceRole.WORK }
            if (work != null && state.searchTarget != SearchTarget.SAVE_WORK) {
                AssistChip(
                    onClick = { onSelectPlace(work.place.toProtoPlace()) },
                    label = { Text(i18n.t("Work")) },
                    leadingIcon = {
                        Icon(Icons.Default.Work, contentDescription = null, modifier = Modifier.size(16.dp))
                    },
                )
            }
        }

        Spacer(Modifier.height(6.dp))

        if (state.searchError != null) {
            Surface(
                shape = RoundedCornerShape(12.dp),
                color = MaterialTheme.colorScheme.errorContainer,
                modifier = Modifier.fillMaxWidth().padding(vertical = 4.dp),
            ) {
                Row(
                    modifier = Modifier.padding(12.dp),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        text = state.searchError,
                        color = MaterialTheme.colorScheme.onErrorContainer,
                        style = MaterialTheme.typography.bodyMedium,
                        modifier = Modifier.weight(1f),
                    )
                    TextButton(onClick = { onQueryChange(state.searchQuery) }) {
                        Text(i18n.t("Try again"))
                    }
                }
            }
        }

        val queryTrimmed = state.searchQuery.trim()
        LazyColumn(
            modifier = Modifier.fillMaxWidth().weight(1f, fill = false),
            verticalArrangement = Arrangement.spacedBy(2.dp),
        ) {
            if (queryTrimmed.isNotEmpty()) {
                if (state.searchResults.isEmpty() && !state.isSearching && state.searchError == null) {
                    item {
                        Text(
                            text = i18n.t("No results"),
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.padding(vertical = 16.dp, horizontal = 8.dp),
                        )
                    }
                } else {
                    items(state.searchResults, key = { "${it.id}|${it.name}|${it.detail}" }) { place ->
                        SearchPlaceRow(
                            place = place,
                            i18n = i18n,
                            showQuickActions = state.searchTarget != SearchTarget.BOARD,
                            onClick = { onSelectPlace(place) },
                            onBoard = { onOpenBoard(place) },
                            onSave = { onSavePlace(place) },
                        )
                        HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                    }
                }
            } else {
                if (state.savedPlaces.isNotEmpty()) {
                    item {
                        SectionHeader(
                            title = i18n.t("Saved places"),
                            modifier = Modifier.fillMaxWidth(),
                        )
                    }
                    items(state.savedPlaces, key = { "saved_${it.id}" }) { saved ->
                        SavedShortcutRow(
                            saved = saved,
                            onClick = { onSelectPlace(saved.place.toProtoPlace()) },
                        )
                        HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                    }
                }

                if (state.searchHistory.isNotEmpty()) {
                    item {
                        Spacer(Modifier.height(6.dp))
                        SectionHeader(
                            title = i18n.t("Recent"),
                            modifier = Modifier.fillMaxWidth(),
                            trailing = {
                                TextButton(onClick = onClearHistory) {
                                    Text(i18n.t("Clear"))
                                }
                            },
                        )
                    }
                    items(state.searchHistory, key = { "hist_${it.id}|${it.name}" }) { item ->
                        HistoryRow(
                            place = item,
                            onClick = { onSelectPlace(item.toProtoPlace()) },
                        )
                        HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                    }
                }
            }
        }
    }
}

@Composable
private fun SearchPlaceRow(
    place: Place,
    i18n: I18n,
    showQuickActions: Boolean,
    onClick: () -> Unit,
    onBoard: () -> Unit,
    onSave: () -> Unit,
) {
    val icon =
        when (place.kind) {
            PlaceKind.PLACE_KIND_STATION -> Icons.Default.Train
            PlaceKind.PLACE_KIND_POI -> Icons.Default.Place
            else -> Icons.Default.LocationOn
        }
    Row(
        modifier =
            Modifier.fillMaxWidth()
                .testTag("search_result_${place.id}")
                .clickable(onClick = onClick)
                .padding(horizontal = 6.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(
            imageVector = icon,
            contentDescription = null,
            tint = MaterialTheme.colorScheme.primary,
            modifier = Modifier.size(20.dp),
        )
        Spacer(Modifier.width(12.dp))
        Column(modifier = Modifier.weight(1f)) {
            Text(
                text = place.name,
                style = MaterialTheme.typography.bodyLarge,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            val subtitleParts = buildList {
                if (place.hasDetail() && place.detail.isNotBlank()) add(place.detail)
                if (place.modesCount > 0) {
                    add(place.modesList.distinct().take(3).joinToString(" · ") { i18n.t(SwissFormat.modeLabel(it)) })
                }
                if (place.hasDistM() && place.distM > 0) {
                    add(SwissFormat.formatDistance(place.distM))
                }
            }
            if (subtitleParts.isNotEmpty()) {
                Text(
                    text = subtitleParts.joinToString(" · "),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
        if (showQuickActions) {
            if (place.kind == PlaceKind.PLACE_KIND_STATION && place.id.isNotBlank()) {
                IconButton(onClick = onBoard) {
                    Icon(
                        Icons.Default.DepartureBoard,
                        contentDescription = i18n.t("Departures"),
                        tint = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
            IconButton(onClick = onSave) {
                Icon(
                    Icons.Default.BookmarkBorder,
                    contentDescription = i18n.t("Save"),
                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
    }
}

@Composable
private fun SavedShortcutRow(
    saved: SavedPlace,
    onClick: () -> Unit,
) {
    val icon =
        when (saved.role) {
            SavedPlaceRole.HOME -> Icons.Default.Home
            SavedPlaceRole.WORK -> Icons.Default.Work
            SavedPlaceRole.FAVORITE -> Icons.Default.Star
        }
    Row(
        modifier =
            Modifier.fillMaxWidth()
                .testTag("saved_shortcut_${saved.id}")
                .clickable(onClick = onClick)
                .padding(horizontal = 6.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(
            icon,
            contentDescription = null,
            tint = MaterialTheme.colorScheme.secondary,
            modifier = Modifier.size(20.dp),
        )
        Spacer(Modifier.width(12.dp))
        Column(modifier = Modifier.weight(1f)) {
            Text(text = saved.label, style = MaterialTheme.typography.bodyLarge, maxLines = 1)
            if (saved.place.name != saved.label) {
                Text(
                    text = saved.place.name,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 1,
                )
            }
        }
    }
}

@Composable
private fun HistoryRow(
    place: StoredPlace,
    onClick: () -> Unit,
) {
    Row(
        modifier =
            Modifier.fillMaxWidth()
                .testTag("history_item_${place.id}")
                .clickable(onClick = onClick)
                .padding(horizontal = 6.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(
            Icons.Default.History,
            contentDescription = null,
            tint = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.size(20.dp),
        )
        Spacer(Modifier.width(12.dp))
        Column(modifier = Modifier.weight(1f)) {
            Text(text = place.name, style = MaterialTheme.typography.bodyLarge, maxLines = 1)
            if (place.detail.isNotBlank()) {
                Text(
                    text = place.detail,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 1,
                )
            }
        }
    }
}
