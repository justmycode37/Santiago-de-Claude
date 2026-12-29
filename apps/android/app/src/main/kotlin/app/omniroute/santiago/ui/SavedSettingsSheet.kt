package app.omniroute.santiago.ui

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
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
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Home
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Star
import androidx.compose.material.icons.filled.Work
import androidx.compose.material3.AssistChip
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.api.SwissFormat
import app.omniroute.santiago.data.AppLanguage
import app.omniroute.santiago.data.SavedJourney
import app.omniroute.santiago.data.SavedPlace
import app.omniroute.santiago.data.SavedPlaceRole
import app.omniroute.santiago.data.ThemePreference
import app.omniroute.santiago.data.UserSettings
import app.omniroute.santiago.data.WalkSpeed
import kante.v1.Mode

@Composable
fun SavedSheet(
    state: SantiagoUiState,
    onBack: () -> Unit,
    onAddSavedPlace: (SearchTarget) -> Unit,
    onSelectSavedPlace: (SavedPlace) -> Unit,
    onDeleteSavedPlace: (String) -> Unit,
    onOpenSavedJourney: (SavedJourney) -> Unit,
    onDeleteSavedJourney: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    val i18n = state.i18n

    Column(modifier = modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp)) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            IconButton(onClick = onBack, modifier = Modifier.testTag("saved_back")) {
                Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = i18n.t("Close"))
            }
            Text(text = i18n.t("Saved"), style = MaterialTheme.typography.titleLarge)
        }

        Row(
            modifier = Modifier.fillMaxWidth().padding(vertical = 4.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            AssistChip(
                onClick = { onAddSavedPlace(SearchTarget.SAVE_HOME) },
                label = { Text(i18n.t("Home")) },
                leadingIcon = { Icon(Icons.Default.Home, contentDescription = null, modifier = Modifier.size(16.dp)) },
            )
            AssistChip(
                onClick = { onAddSavedPlace(SearchTarget.SAVE_WORK) },
                label = { Text(i18n.t("Work")) },
                leadingIcon = { Icon(Icons.Default.Work, contentDescription = null, modifier = Modifier.size(16.dp)) },
            )
            AssistChip(
                onClick = { onAddSavedPlace(SearchTarget.SAVE_FAVORITE) },
                label = { Text(i18n.t("Save")) },
                leadingIcon = { Icon(Icons.Default.Add, contentDescription = null, modifier = Modifier.size(16.dp)) },
            )
        }

        LazyColumn(
            modifier = Modifier.fillMaxWidth().weight(1f, fill = false),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            item {
                SectionHeader(title = i18n.t("Saved places"), modifier = Modifier.fillMaxWidth())
            }
            if (state.savedPlaces.isEmpty()) {
                item {
                    Text(
                        text = i18n.t("Not set"),
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.padding(vertical = 4.dp),
                    )
                }
            } else {
                items(state.savedPlaces, key = { "sp_${it.id}" }) { saved ->
                    SavedPlaceItemRow(
                        saved = saved,
                        deleteLabel = i18n.t("Delete"),
                        onClick = { onSelectSavedPlace(saved) },
                        onDelete = { onDeleteSavedPlace(saved.id) },
                    )
                }
            }

            item {
                Spacer(Modifier.height(8.dp))
                SectionHeader(title = i18n.t("Saved journeys"), modifier = Modifier.fillMaxWidth())
            }
            if (state.savedJourneys.isEmpty()) {
                item {
                    Text(
                        text = i18n.t("None"),
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.padding(vertical = 4.dp),
                    )
                }
            } else {
                items(state.savedJourneys, key = { "sj_${it.id}" }) { journey ->
                    SavedJourneyItemRow(
                        journey = journey,
                        deleteLabel = i18n.t("Delete"),
                        onClick = { onOpenSavedJourney(journey) },
                        onDelete = { onDeleteSavedJourney(journey.id) },
                    )
                }
            }
        }
    }
}

@Composable
private fun SavedPlaceItemRow(
    saved: SavedPlace,
    deleteLabel: String,
    onClick: () -> Unit,
    onDelete: () -> Unit,
) {
    val icon =
        when (saved.role) {
            SavedPlaceRole.HOME -> Icons.Default.Home
            SavedPlaceRole.WORK -> Icons.Default.Work
            SavedPlaceRole.FAVORITE -> Icons.Default.Star
        }
    Surface(
        shape = RoundedCornerShape(12.dp),
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
        modifier = Modifier.fillMaxWidth().clickable(onClick = onClick),
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(
                icon,
                contentDescription = null,
                tint = MaterialTheme.colorScheme.primary,
                modifier = Modifier.size(20.dp),
            )
            Spacer(Modifier.width(12.dp))
            Column(modifier = Modifier.weight(1f)) {
                Text(text = saved.label, style = MaterialTheme.typography.bodyLarge, fontWeight = FontWeight.Medium)
                if (saved.place.name != saved.label) {
                    Text(
                        text = saved.place.name,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }
            IconButton(onClick = onDelete) {
                Icon(Icons.Default.Delete, contentDescription = deleteLabel)
            }
        }
    }
}

@Composable
private fun SavedJourneyItemRow(
    journey: SavedJourney,
    deleteLabel: String,
    onClick: () -> Unit,
    onDelete: () -> Unit,
) {
    Surface(
        shape = RoundedCornerShape(12.dp),
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
        modifier = Modifier.fillMaxWidth().clickable(onClick = onClick),
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = "${journey.from.name} → ${journey.to.name}",
                    style = MaterialTheme.typography.bodyLarge,
                    fontWeight = FontWeight.Medium,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                val meta = buildString {
                    append(SwissFormat.formatTime(journey.depEpochSec))
                    append(" → ")
                    append(SwissFormat.formatTime(journey.arrEpochSec))
                    append(" · ")
                    append(SwissFormat.formatDuration(journey.durationSec))
                    if (journey.lines.isNotEmpty()) {
                        append(" · ")
                        append(journey.lines.joinToString(", "))
                    }
                }
                Text(
                    text = meta,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            IconButton(onClick = onDelete) {
                Icon(Icons.Default.Delete, contentDescription = deleteLabel)
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun SettingsSheet(
    state: SantiagoUiState,
    onBack: () -> Unit,
    onSetTheme: (ThemePreference) -> Unit,
    onSetLanguage: (AppLanguage) -> Unit,
    onSetWalkSpeed: (WalkSpeed) -> Unit,
    onSetStepFree: (Boolean) -> Unit,
    onSetShowVehicles: (Boolean) -> Unit,
    onToggleMode: (Mode) -> Unit,
    onClearHistory: () -> Unit,
    onRefreshMeta: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val i18n = state.i18n
    val settings = state.settings

    Column(modifier = modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp)) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            IconButton(onClick = onBack, modifier = Modifier.testTag("settings_back")) {
                Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = i18n.t("Close"))
            }
            Text(text = i18n.t("Settings"), style = MaterialTheme.typography.titleLarge)
        }

        LazyColumn(
            modifier = Modifier.fillMaxWidth().weight(1f, fill = false),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            item {
                SectionHeader(title = "Theme", modifier = Modifier.fillMaxWidth())
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    for (theme in ThemePreference.entries) {
                        FilterChip(
                            selected = settings.theme == theme,
                            onClick = { onSetTheme(theme) },
                            label = { Text(theme.label) },
                            modifier = Modifier.testTag("theme_${theme.name}"),
                        )
                    }
                }
            }

            item {
                SectionHeader(title = i18n.t("Language"), modifier = Modifier.fillMaxWidth())
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    for (lang in AppLanguage.entries) {
                        FilterChip(
                            selected = settings.language == lang,
                            onClick = { onSetLanguage(lang) },
                            label = { Text(lang.label) },
                            modifier = Modifier.testTag("lang_${lang.code}"),
                        )
                    }
                }
            }

            item {
                SectionHeader(title = i18n.t("Walking speed"), modifier = Modifier.fillMaxWidth())
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    for (speed in WalkSpeed.entries) {
                        FilterChip(
                            selected = settings.walkSpeed == speed,
                            onClick = { onSetWalkSpeed(speed) },
                            label = { Text(speed.label) },
                            modifier = Modifier.testTag("speed_${speed.name}"),
                        )
                    }
                }
            }

            item {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(text = i18n.t("Step-free"), style = MaterialTheme.typography.bodyLarge)
                    Switch(
                        checked = settings.stepFree,
                        onCheckedChange = onSetStepFree,
                        modifier = Modifier.testTag("settings_step_free"),
                    )
                }
            }

            item {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(text = i18n.t("Live"), style = MaterialTheme.typography.bodyLarge)
                    Switch(
                        checked = settings.showLiveVehicles,
                        onCheckedChange = onSetShowVehicles,
                    )
                }
            }

            item {
                SectionHeader(title = i18n.t("Options"), modifier = Modifier.fillMaxWidth())
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    for (mode in UserSettings.FILTERABLE_MODES) {
                        val enabled = mode.name !in settings.excludedModes
                        FilterChip(
                            selected = enabled,
                            onClick = { onToggleMode(mode) },
                            label = { Text(i18n.t(SwissFormat.modeLabel(mode))) },
                        )
                    }
                }
            }

            item {
                OutlinedButton(
                    onClick = onClearHistory,
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Text(i18n.t("Clear"))
                }
            }

            item {
                HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                Spacer(Modifier.height(4.dp))
                SectionHeader(
                    title = i18n.t("About"),
                    modifier = Modifier.fillMaxWidth(),
                    trailing = {
                        IconButton(onClick = onRefreshMeta) {
                            Icon(Icons.Default.Refresh, contentDescription = i18n.t("Try again"))
                        }
                    },
                )
                Surface(
                    shape = RoundedCornerShape(12.dp),
                    color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.5f),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Column(modifier = Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        Text(
                            text = "Engine: ${state.engineUrl}",
                            style = MaterialTheme.typography.bodySmall,
                        )
                        val meta = state.meta
                        if (meta != null) {
                            Text(
                                text =
                                    "${i18n.t("Timetable")}: ${meta.feedVersion} (${meta.validFrom} – ${meta.validTo})",
                                style = MaterialTheme.typography.bodySmall,
                            )
                            if (meta.hasCounts()) {
                                Text(
                                    text = "Stations: ${meta.counts.stations} · Trips: ${meta.counts.trips}",
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                            if (meta.hasRealtime()) {
                                val rtStatus = if (meta.realtime.enabled) i18n.t("Live") else i18n.t("Timetable")
                                Text(
                                    text = "Realtime: $rtStatus (${meta.realtime.trips} trips)",
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.tertiary,
                                )
                            }
                        } else if (state.metaError != null) {
                            Text(
                                text = state.metaError,
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.error,
                            )
                        } else if (state.isMetaLoading) {
                            Text(
                                text = i18n.t("Loading…"),
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                    }
                }
            }
        }
    }
}
