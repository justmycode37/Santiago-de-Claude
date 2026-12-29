package app.omniroute.santiago.ui

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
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
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Directions
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.AssistChip
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.api.LineColorCatalog
import app.omniroute.santiago.api.SwissFormat
import kante.v1.Departure
import kante.v1.Place
import kante.v1.PlaceKind
import kante.v1.Quay
import kante.v1.StopCall

@Composable
fun BoardSheet(
    state: SantiagoUiState,
    nowEpochSec: Long,
    onBack: () -> Unit,
    onSearchStation: () -> Unit,
    onRefresh: () -> Unit,
    onSelectQuay: (String?) -> Unit,
    onSelectDeparture: (Departure) -> Unit,
    onPlanFromStation: (Place) -> Unit,
    onPlanToStation: (Place) -> Unit,
    modifier: Modifier = Modifier,
) {
    val i18n = state.i18n
    val quayById = state.boardQuays.associateBy { it.id }
    val filteredDepartures =
        if (state.boardSelectedQuayId == null) {
            state.departures
        } else {
            state.departures.filter { it.quayId == state.boardSelectedQuayId }
        }

    Column(modifier = modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp)) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            IconButton(onClick = onBack, modifier = Modifier.testTag("board_back")) {
                Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = i18n.t("Close"))
            }
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = state.boardStation?.name ?: i18n.t("Departures"),
                    style = MaterialTheme.typography.titleMedium,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.testTag("board_station_name"),
                )
                if (state.boardRealtime) {
                    Text(
                        text = i18n.t("Live"),
                        style = MaterialTheme.typography.labelSmall,
                        color = MaterialTheme.colorScheme.tertiary,
                    )
                }
            }
            IconButton(onClick = onSearchStation, modifier = Modifier.testTag("board_search")) {
                Icon(Icons.Default.Search, contentDescription = i18n.t("Search"))
            }
            IconButton(
                onClick = onRefresh,
                enabled = !state.isBoardLoading,
                modifier = Modifier.testTag("board_refresh"),
            ) {
                Icon(Icons.Default.Refresh, contentDescription = i18n.t("Try again"))
            }
        }

        state.boardStation?.let { station ->
            Row(
                modifier = Modifier.fillMaxWidth().padding(vertical = 4.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                AssistChip(
                    onClick = { onPlanFromStation(station) },
                    label = { Text(i18n.t("From")) },
                    leadingIcon = {
                        Icon(Icons.Default.Directions, contentDescription = null, modifier = Modifier.size(16.dp))
                    },
                )
                AssistChip(
                    onClick = { onPlanToStation(station) },
                    label = { Text(i18n.t("To here")) },
                    leadingIcon = {
                        Icon(Icons.Default.Directions, contentDescription = null, modifier = Modifier.size(16.dp))
                    },
                )
            }
        }

        val distinctQuays = state.boardQuays.filter { it.label.isNotBlank() }.distinctBy { it.id }
        if (distinctQuays.size > 1) {
            Row(
                modifier = Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(vertical = 4.dp),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                FilterChip(
                    selected = state.boardSelectedQuayId == null,
                    onClick = { onSelectQuay(null) },
                    label = { Text("All") },
                )
                for (quay in distinctQuays) {
                    val label = SwissFormat.formatPlatform(quay)?.text ?: quay.label
                    FilterChip(
                        selected = state.boardSelectedQuayId == quay.id,
                        onClick = { onSelectQuay(quay.id) },
                        label = { Text(label) },
                    )
                }
            }
        }

        if (state.isBoardLoading) {
            LinearProgressIndicator(modifier = Modifier.fillMaxWidth().padding(vertical = 4.dp))
        }

        if (state.boardError != null) {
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
                        text = state.boardError,
                        color = MaterialTheme.colorScheme.onErrorContainer,
                        style = MaterialTheme.typography.bodyMedium,
                        modifier = Modifier.weight(1f),
                    )
                    TextButton(onClick = onRefresh) { Text(i18n.t("Try again")) }
                }
            }
        }

        Spacer(Modifier.height(4.dp))

        if (filteredDepartures.isEmpty() && !state.isBoardLoading && state.boardError == null) {
            Text(
                text = i18n.t("No departures in the next hours."),
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(12.dp),
            )
        } else {
            LazyColumn(
                modifier = Modifier.fillMaxWidth().weight(1f, fill = false),
                verticalArrangement = Arrangement.spacedBy(2.dp),
            ) {
                items(
                    filteredDepartures,
                    key = { "${it.tripId}|${it.serviceDate}|${it.seq}|${it.dep}" },
                ) { dep ->
                    DepartureRow(
                        departure = dep,
                        quay = quayById[dep.quayId],
                        nowEpochSec = nowEpochSec,
                        lineColors = state.lineColors,
                        onClick = { onSelectDeparture(dep) },
                    )
                    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                }
            }
        }
    }
}

@Composable
private fun DepartureRow(
    departure: Departure,
    quay: Quay?,
    nowEpochSec: Long,
    lineColors: LineColorCatalog,
    onClick: () -> Unit,
) {
    val depSec = departure.dep.toLong() and 0xFFFFFFFFL
    val aimedSec = if (departure.hasAimedDep()) departure.aimedDep.toLong() and 0xFFFFFFFFL else 0L
    val delayMin = SwissFormat.delayMinutes(depSec, aimedSec)
    val style = lineColors.styleFor(departure.line, departure.headsign)
    val platform =
        SwissFormat.formatPlatform(
            quay = quay,
            plannedLabel = if (departure.hasPlannedLabel()) departure.plannedLabel else null,
        )

    Row(
        modifier = Modifier.fillMaxWidth().clickable(onClick = onClick).padding(horizontal = 4.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        LineBadge(
            label = SwissFormat.displayLineName(departure.line),
            style = style,
            cancelled = departure.cancelled,
        )
        Column(modifier = Modifier.weight(1f)) {
            Text(
                text = departure.headsign,
                style = MaterialTheme.typography.bodyLarge,
                fontWeight = FontWeight.Medium,
                textDecoration = if (departure.cancelled) TextDecoration.LineThrough else TextDecoration.None,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Text(
                    text = SwissFormat.formatTime(depSec),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                DelayBadge(delayMinutes = delayMin)
                if (platform != null) {
                    PlatformBadge(platform = platform)
                }
            }
        }
        Text(
            text = SwissFormat.formatCountdown(depSec, nowEpochSec),
            style = MaterialTheme.typography.titleMedium,
            color =
                when {
                    departure.cancelled -> MaterialTheme.colorScheme.error
                    departure.live -> MaterialTheme.colorScheme.tertiary
                    else -> MaterialTheme.colorScheme.onSurface
                },
        )
    }
}

@Composable
fun TripStopsSheet(
    state: SantiagoUiState,
    onBack: () -> Unit,
    onPlanToStop: (Place) -> Unit,
    modifier: Modifier = Modifier,
) {
    val i18n = state.i18n
    val trip = state.selectedTrip

    Column(modifier = modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp)) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            IconButton(onClick = onBack, modifier = Modifier.testTag("trip_back")) {
                Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = i18n.t("Close"))
            }
            if (trip != null) {
                LineBadge(
                    label = SwissFormat.displayLineName(trip.line),
                    style = state.lineColors.styleFor(trip.line, trip.headsign),
                    cancelled = trip.cancelled,
                )
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = trip.headsign,
                        style = MaterialTheme.typography.titleMedium,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    if (trip.line.operator.isNotBlank()) {
                        Text(
                            text = trip.line.operator,
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
            } else {
                Text(text = i18n.t("Stops"), style = MaterialTheme.typography.titleMedium)
            }
        }

        if (state.isTripLoading) {
            LinearProgressIndicator(modifier = Modifier.fillMaxWidth().padding(vertical = 6.dp))
        }

        if (state.tripError != null) {
            Text(
                text = state.tripError,
                color = MaterialTheme.colorScheme.error,
                style = MaterialTheme.typography.bodyMedium,
                modifier = Modifier.padding(12.dp),
            )
        }

        if (trip != null) {
            val accent = Color(state.lineColors.styleFor(trip.line, trip.headsign).backgroundArgb)
            LazyColumn(
                modifier = Modifier.fillMaxWidth().weight(1f, fill = false),
                verticalArrangement = Arrangement.spacedBy(2.dp),
            ) {
                items(trip.callsList, key = { it.seq }) { call ->
                    TripStopRow(
                        call = call,
                        accent = accent,
                        onClick = {
                            val place =
                                Place.newBuilder()
                                    .setId(call.quay.stationId)
                                    .setName(call.quay.stationName)
                                    .setKind(PlaceKind.PLACE_KIND_STATION)
                                    .apply { if (call.quay.hasPos()) setPos(call.quay.pos) }
                                    .build()
                            onPlanToStop(place)
                        },
                    )
                    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                }
            }
        }
    }
}

@Composable
private fun TripStopRow(
    call: StopCall,
    accent: Color,
    onClick: () -> Unit,
) {
    val timeSec =
        when {
            call.hasDep() -> call.dep.toLong() and 0xFFFFFFFFL
            call.hasArr() -> call.arr.toLong() and 0xFFFFFFFFL
            else -> 0L
        }
    val aimedSec =
        when {
            call.hasAimedDep() -> call.aimedDep.toLong() and 0xFFFFFFFFL
            call.hasAimedArr() -> call.aimedArr.toLong() and 0xFFFFFFFFL
            else -> 0L
        }
    val delay = SwissFormat.delayMinutes(timeSec, aimedSec)
    val platform =
        SwissFormat.formatPlatform(
            quay = call.quay,
            plannedLabel = if (call.hasPlannedLabel()) call.plannedLabel else null,
        )

    Row(
        modifier = Modifier.fillMaxWidth().clickable(onClick = onClick).padding(vertical = 8.dp, horizontal = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Text(
            text = SwissFormat.formatTime(timeSec),
            style = MaterialTheme.typography.titleSmall,
            textDecoration = if (call.skipped) TextDecoration.LineThrough else TextDecoration.None,
            modifier = Modifier.width(46.dp),
        )
        Box(modifier = Modifier.size(10.dp).background(accent, CircleShape))
        Text(
            text = call.quay.stationName,
            style = MaterialTheme.typography.bodyMedium,
            textDecoration = if (call.skipped) TextDecoration.LineThrough else TextDecoration.None,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f),
        )
        DelayBadge(delayMinutes = delay)
        if (platform != null) {
            PlatformBadge(platform = platform)
        }
    }
}
