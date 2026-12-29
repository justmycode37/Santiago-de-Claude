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
import androidx.compose.material.icons.automirrored.filled.Accessible
import androidx.compose.material.icons.automirrored.filled.DirectionsWalk
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Bookmark
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.DepartureBoard
import androidx.compose.material.icons.filled.Home
import androidx.compose.material.icons.filled.MyLocation
import androidx.compose.material.icons.filled.Schedule
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material.icons.filled.SwapVert
import androidx.compose.material.icons.filled.Tune
import androidx.compose.material.icons.filled.Work
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.AssistChip
import androidx.compose.material3.Button
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.InputChip
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.api.LineColorCatalog
import app.omniroute.santiago.api.SwissFormat
import app.omniroute.santiago.data.I18n
import app.omniroute.santiago.data.SavedPlaceRole
import app.omniroute.santiago.data.UserSettings
import kante.v1.AlertKind
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.Mode

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun PlannerSheet(
    state: SantiagoUiState,
    onOpenSearch: (SearchTarget) -> Unit,
    onSwap: () -> Unit,
    onRemoveVia: (Int) -> Unit,
    onUseCurrentLocation: () -> Unit,
    onSetTime: (Long?, Boolean) -> Unit,
    onToggleOptions: () -> Unit,
    onToggleStepFree: (Boolean) -> Unit,
    onToggleMode: (Mode) -> Unit,
    onPlan: () -> Unit,
    onLoadEarlier: () -> Unit,
    onLoadLater: () -> Unit,
    onOpenJourney: (Journey) -> Unit,
    onOpenBoard: () -> Unit,
    onOpenSaved: () -> Unit,
    onOpenSettings: () -> Unit,
    onQuickToSaved: (SavedPlaceRole) -> Unit,
    modifier: Modifier = Modifier,
) {
    val i18n = state.i18n
    var showTimeDialog by remember { mutableStateOf(false) }

    Column(modifier = modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp)) {
        // Unified From / To / Via Route Card
        Surface(
            shape = RoundedCornerShape(16.dp),
            color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.55f),
            border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
            modifier = Modifier.fillMaxWidth(),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Column(modifier = Modifier.weight(1f)) {
                    RouteFieldRow(
                        label = i18n.t("From"),
                        value = state.from?.name,
                        onClick = { onOpenSearch(SearchTarget.FROM) },
                        modifier = Modifier.testTag("planner_from"),
                    )
                    HorizontalDivider(
                        modifier = Modifier.padding(vertical = 4.dp),
                        color = MaterialTheme.colorScheme.outlineVariant,
                    )
                    RouteFieldRow(
                        label = i18n.t("Destination"),
                        value = state.to?.name,
                        onClick = { onOpenSearch(SearchTarget.TO) },
                        modifier = Modifier.testTag("planner_to"),
                    )
                }
                Column(horizontalAlignment = Alignment.CenterHorizontally) {
                    IconButton(onClick = onUseCurrentLocation, modifier = Modifier.testTag("planner_locate")) {
                        Icon(
                            Icons.Default.MyLocation,
                            contentDescription = i18n.t("Current location"),
                            modifier = Modifier.size(20.dp),
                        )
                    }
                    IconButton(onClick = onSwap, modifier = Modifier.testTag("planner_swap")) {
                        Icon(
                            Icons.Default.SwapVert,
                            contentDescription = i18n.t("Swap start and destination"),
                            modifier = Modifier.size(20.dp),
                        )
                    }
                }
            }
        }

        // Via chips
        if (state.via.isNotEmpty()) {
            Spacer(Modifier.height(6.dp))
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                state.via.forEachIndexed { index, viaPlace ->
                    InputChip(
                        selected = true,
                        onClick = { onRemoveVia(index) },
                        label = { Text("${i18n.t("Via")}: ${viaPlace.name}", maxLines = 1) },
                        trailingIcon = {
                            Icon(
                                Icons.Default.Close,
                                contentDescription = i18n.t("Remove"),
                                modifier = Modifier.size(16.dp),
                            )
                        },
                    )
                }
            }
        }

        Spacer(Modifier.height(8.dp))

        // Time, Via, and Options Controls
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            val timeLabel =
                when {
                    state.timeEpochSec == null -> i18n.t("Now")
                    state.arriveBy -> "${i18n.t("Arrive by")} ${SwissFormat.formatTime(state.timeEpochSec)}"
                    else -> "${i18n.t("Leave at")} ${SwissFormat.formatTime(state.timeEpochSec)}"
                }
            AssistChip(
                onClick = { showTimeDialog = true },
                label = { Text(timeLabel) },
                leadingIcon = {
                    Icon(Icons.Default.Schedule, contentDescription = null, modifier = Modifier.size(16.dp))
                },
                modifier = Modifier.testTag("planner_time"),
            )
            if (state.via.size < 3) {
                AssistChip(
                    onClick = { onOpenSearch(SearchTarget.VIA) },
                    label = { Text(i18n.t("Via")) },
                    leadingIcon = {
                        Icon(Icons.Default.Add, contentDescription = null, modifier = Modifier.size(16.dp))
                    },
                    modifier = Modifier.testTag("planner_add_via"),
                )
            }
            Spacer(Modifier.weight(1f))
            FilterChip(
                selected = state.showOptions || state.settings.stepFree || state.settings.excludedModes.isNotEmpty(),
                onClick = onToggleOptions,
                label = { Text(i18n.t("Options")) },
                leadingIcon = { Icon(Icons.Default.Tune, contentDescription = null, modifier = Modifier.size(16.dp)) },
                modifier = Modifier.testTag("planner_options"),
            )
        }

        if (state.showOptions) {
            Spacer(Modifier.height(6.dp))
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                FilterChip(
                    selected = state.settings.stepFree,
                    onClick = { onToggleStepFree(!state.settings.stepFree) },
                    label = { Text(i18n.t("Step-free")) },
                    leadingIcon = {
                        Icon(
                            Icons.AutoMirrored.Filled.Accessible,
                            contentDescription = null,
                            modifier = Modifier.size(16.dp),
                        )
                    },
                    modifier = Modifier.testTag("option_step_free"),
                )
                for (mode in UserSettings.FILTERABLE_MODES) {
                    val enabled = mode.name !in state.settings.excludedModes
                    FilterChip(
                        selected = enabled,
                        onClick = { onToggleMode(mode) },
                        label = { Text(i18n.t(SwissFormat.modeLabel(mode))) },
                    )
                }
            }
        }

        if (state.isPlanning) {
            Spacer(Modifier.height(8.dp))
            LinearProgressIndicator(modifier = Modifier.fillMaxWidth())
        }

        if (state.planError != null) {
            Spacer(Modifier.height(8.dp))
            Surface(
                shape = RoundedCornerShape(12.dp),
                color = MaterialTheme.colorScheme.errorContainer,
                modifier = Modifier.fillMaxWidth(),
            ) {
                Row(
                    modifier = Modifier.padding(12.dp),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        text = state.planError,
                        color = MaterialTheme.colorScheme.onErrorContainer,
                        style = MaterialTheme.typography.bodyMedium,
                        modifier = Modifier.weight(1f),
                    )
                    TextButton(onClick = onPlan) {
                        Text(i18n.t("Try again"))
                    }
                }
            }
        }

        Spacer(Modifier.height(8.dp))

        if (state.journeys.isEmpty() && state.walkOnly == null && !state.isPlanning) {
            QuickShortcutsSection(
                state = state,
                onOpenBoard = onOpenBoard,
                onOpenSaved = onOpenSaved,
                onOpenSettings = onOpenSettings,
                onQuickToSaved = onQuickToSaved,
            )
        } else {
            LazyColumn(
                modifier = Modifier.fillMaxWidth().weight(1f, fill = false),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                if (state.earlierPage != null) {
                    item(key = "earlier") {
                        OutlinedButton(
                            onClick = onLoadEarlier,
                            enabled = !state.isPlanning,
                            modifier = Modifier.fillMaxWidth().testTag("planner_earlier"),
                        ) {
                            Text(i18n.t("Earlier"))
                        }
                    }
                }

                items(state.journeys, key = { it.id.ifBlank { "${it.dep}-${it.arr}-${it.transfers}" } }) { journey ->
                    JourneySummaryCard(
                        journey = journey,
                        lineColors = state.lineColors,
                        i18n = i18n,
                        realtime = state.planRealtime,
                        onClick = { onOpenJourney(journey) },
                    )
                }

                state.walkOnly?.let { walkOnly ->
                    item(key = "walk_only") {
                        JourneySummaryCard(
                            journey = walkOnly,
                            lineColors = state.lineColors,
                            i18n = i18n,
                            realtime = false,
                            onClick = { onOpenJourney(walkOnly) },
                        )
                    }
                }

                if (state.laterPage != null) {
                    item(key = "later") {
                        OutlinedButton(
                            onClick = onLoadLater,
                            enabled = !state.isPlanning,
                            modifier = Modifier.fillMaxWidth().testTag("planner_later"),
                        ) {
                            Text(i18n.t("Later"))
                        }
                    }
                }
            }
        }
    }

    if (showTimeDialog) {
        TimePickerDialog(
            currentEpochSec = state.timeEpochSec,
            arriveBy = state.arriveBy,
            i18n = i18n,
            onDismiss = { showTimeDialog = false },
            onConfirm = { epochSec, arrive ->
                showTimeDialog = false
                onSetTime(epochSec, arrive)
            },
        )
    }
}

@Composable
private fun RouteFieldRow(
    label: String,
    value: String?,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    Row(
        modifier = modifier.fillMaxWidth().clickable(onClick = onClick).padding(vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            text = label,
            style = MaterialTheme.typography.labelMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.width(68.dp),
            maxLines = 1,
        )
        Text(
            text = value?.takeIf { it.isNotBlank() } ?: label,
            style = MaterialTheme.typography.bodyLarge,
            color =
                if (value.isNullOrBlank()) {
                    MaterialTheme.colorScheme.onSurfaceVariant
                } else {
                    MaterialTheme.colorScheme.onSurface
                },
            fontWeight = if (value.isNullOrBlank()) FontWeight.Normal else FontWeight.Medium,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun QuickShortcutsSection(
    state: SantiagoUiState,
    onOpenBoard: () -> Unit,
    onOpenSaved: () -> Unit,
    onOpenSettings: () -> Unit,
    onQuickToSaved: (SavedPlaceRole) -> Unit,
) {
    val i18n = state.i18n
    FlowRow(
        modifier = Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        AssistChip(
            onClick = { onQuickToSaved(SavedPlaceRole.HOME) },
            label = { Text(i18n.t("Home")) },
            leadingIcon = { Icon(Icons.Default.Home, contentDescription = null, modifier = Modifier.size(16.dp)) },
        )
        AssistChip(
            onClick = { onQuickToSaved(SavedPlaceRole.WORK) },
            label = { Text(i18n.t("Work")) },
            leadingIcon = { Icon(Icons.Default.Work, contentDescription = null, modifier = Modifier.size(16.dp)) },
        )
        AssistChip(
            onClick = onOpenBoard,
            label = { Text(i18n.t("Departures")) },
            leadingIcon = {
                Icon(Icons.Default.DepartureBoard, contentDescription = null, modifier = Modifier.size(16.dp))
            },
            modifier = Modifier.testTag("shortcut_departures"),
        )
        AssistChip(
            onClick = onOpenSaved,
            label = { Text(i18n.t("Saved")) },
            leadingIcon = { Icon(Icons.Default.Bookmark, contentDescription = null, modifier = Modifier.size(16.dp)) },
            modifier = Modifier.testTag("shortcut_saved"),
        )
        AssistChip(
            onClick = onOpenSettings,
            label = { Text(i18n.t("Settings")) },
            leadingIcon = { Icon(Icons.Default.Settings, contentDescription = null, modifier = Modifier.size(16.dp)) },
            modifier = Modifier.testTag("shortcut_settings"),
        )
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun JourneySummaryCard(
    journey: Journey,
    lineColors: LineColorCatalog,
    i18n: I18n,
    realtime: Boolean,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val firstRide = journey.legsList.firstOrNull { it.kindCase == Leg.KindCase.RIDE }?.ride
    val cancelled = journey.legsList.any { it.kindCase == Leg.KindCase.RIDE && it.ride.cancelled }
    val missed = journey.alertsList.any { it.kind == AlertKind.ALERT_KIND_MISSED_CONNECTION }
    val tight = journey.alertsList.any { it.kind == AlertKind.ALERT_KIND_TIGHT_CHANGE }
    val depDelay =
        when {
            journey.hasSaid() && journey.said.hasLateMin() -> journey.said.lateMin
            firstRide != null && firstRide.from.hasDep() && firstRide.from.hasAimedDep() ->
                SwissFormat.delayMinutes(
                    firstRide.from.dep.toLong() and 0xFFFFFFFFL,
                    firstRide.from.aimedDep.toLong() and 0xFFFFFFFFL,
                )
            else -> 0
        }

    Surface(
        modifier = modifier.fillMaxWidth().clickable(onClick = onClick).testTag("journey_card_${journey.id}"),
        shape = RoundedCornerShape(14.dp),
        color = MaterialTheme.colorScheme.surface,
        border =
            BorderStroke(
                1.dp,
                if (cancelled || missed) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.outlineVariant,
            ),
    ) {
        Column(modifier = Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Text(
                        text = "${SwissFormat.formatTime(journey.dep)} → ${SwissFormat.formatTime(journey.arr)}",
                        style = MaterialTheme.typography.titleMedium,
                        textDecoration = if (cancelled) TextDecoration.LineThrough else TextDecoration.None,
                    )
                    DelayBadge(delayMinutes = depDelay)
                }
                Text(
                    text = SwissFormat.formatDuration(journey.durationS),
                    style = MaterialTheme.typography.titleSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }

            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                for (leg in journey.legsList) {
                    when (leg.kindCase) {
                        Leg.KindCase.RIDE -> {
                            val ride = leg.ride
                            LineBadge(
                                label = SwissFormat.displayLineName(ride.line),
                                style = lineColors.styleFor(ride.line, ride.headsign),
                                cancelled = ride.cancelled,
                            )
                        }
                        Leg.KindCase.WALK -> {
                            if (leg.walk.durationS >= 60) {
                                Row(
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(2.dp),
                                ) {
                                    Icon(
                                        Icons.AutoMirrored.Filled.DirectionsWalk,
                                        contentDescription = null,
                                        tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                        modifier = Modifier.size(14.dp),
                                    )
                                    Text(
                                        text = SwissFormat.formatDuration(leg.walk.durationS),
                                        style = MaterialTheme.typography.labelSmall,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    )
                                }
                            }
                        }
                        else -> Unit
                    }
                }
            }

            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                val transferText =
                    if (journey.transfers == 0) {
                        i18n.t("Direct")
                    } else {
                        i18n.t("{1} changes", journey.transfers.toString())
                    }
                val platform = firstRide?.let { SwissFormat.formatPlatform(it.from.quay, it.from.plannedLabel) }
                Row(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        text = transferText,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    if (platform != null) {
                        PlatformBadge(platform = platform)
                    }
                }

                Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    when {
                        cancelled ->
                            StatusPill(
                                text = i18n.t("Cancelled"),
                                containerColor = MaterialTheme.colorScheme.errorContainer,
                                contentColor = MaterialTheme.colorScheme.onErrorContainer,
                            )
                        missed ->
                            StatusPill(
                                text = i18n.t("Missed connection"),
                                containerColor = MaterialTheme.colorScheme.errorContainer,
                                contentColor = MaterialTheme.colorScheme.onErrorContainer,
                            )
                        tight ->
                            StatusPill(
                                text = i18n.t("Tight connection"),
                                containerColor = MaterialTheme.colorScheme.secondaryContainer,
                                contentColor = MaterialTheme.colorScheme.onSecondaryContainer,
                            )
                        realtime ->
                            StatusPill(
                                text = i18n.t("Live"),
                                containerColor = MaterialTheme.colorScheme.tertiary.copy(alpha = 0.16f),
                                contentColor = MaterialTheme.colorScheme.tertiary,
                            )
                    }
                }
            }
        }
    }
}

@Composable
private fun TimePickerDialog(
    currentEpochSec: Long?,
    arriveBy: Boolean,
    i18n: I18n,
    onDismiss: () -> Unit,
    onConfirm: (Long?, Boolean) -> Unit,
) {
    val nowSec = remember { System.currentTimeMillis() / 1000L }
    var selectedArriveBy by remember { mutableStateOf(arriveBy) }
    var selectedEpochSec by remember { mutableStateOf(currentEpochSec ?: nowSec) }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(i18n.t("Departure")) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    FilterChip(
                        selected = !selectedArriveBy,
                        onClick = { selectedArriveBy = false },
                        label = { Text(i18n.t("Leave")) },
                    )
                    FilterChip(
                        selected = selectedArriveBy,
                        onClick = { selectedArriveBy = true },
                        label = { Text(i18n.t("Arrive")) },
                    )
                }
                Text(
                    text = SwissFormat.formatDateTime(selectedEpochSec),
                    style = MaterialTheme.typography.titleMedium,
                )
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedButton(onClick = { selectedEpochSec -= 900L }) { Text("-15m") }
                    OutlinedButton(onClick = { selectedEpochSec += 900L }) { Text("+15m") }
                    OutlinedButton(onClick = { selectedEpochSec += 3600L }) { Text("+1h") }
                }
                TextButton(onClick = { onConfirm(null, false) }) {
                    Text(i18n.t("Now"))
                }
            }
        },
        confirmButton = {
            Button(onClick = { onConfirm(selectedEpochSec, selectedArriveBy) }) {
                Text(i18n.t("Search"))
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) {
                Text(i18n.t("Cancel"))
            }
        },
    )
}
