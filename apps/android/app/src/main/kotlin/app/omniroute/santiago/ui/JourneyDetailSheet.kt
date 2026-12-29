package app.omniroute.santiago.ui

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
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
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.DirectionsWalk
import androidx.compose.material.icons.filled.BookmarkBorder
import androidx.compose.material.icons.filled.ExpandLess
import androidx.compose.material.icons.filled.ExpandMore
import androidx.compose.material.icons.filled.MyLocation
import androidx.compose.material.icons.filled.NotificationsActive
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Share
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.AssistChip
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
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
import app.omniroute.santiago.data.I18n
import kante.v1.ChangeLevel
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.RideLeg
import kante.v1.Walk

@Composable
fun JourneyDetailSheet(
    state: SantiagoUiState,
    onBack: () -> Unit,
    onToggleLegExpanded: (Int) -> Unit,
    onRefresh: () -> Unit,
    onToggleFollow: () -> Unit,
    onSaveJourney: () -> Unit,
    onShareJourney: () -> Unit,
    onOpenTrip: (tripId: String, serviceDate: String) -> Unit,
    modifier: Modifier = Modifier,
) {
    val journey = state.selectedJourney ?: return
    val i18n = state.i18n
    val isFollowing = state.followSnapshot?.journeyId == journey.id

    Column(modifier = modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp)) {
        // Header row
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            IconButton(onClick = onBack, modifier = Modifier.testTag("detail_back")) {
                Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = i18n.t("Back to the list"))
            }
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = "${SwissFormat.formatTime(journey.dep)} → ${SwissFormat.formatTime(journey.arr)}",
                    style = MaterialTheme.typography.titleMedium,
                )
                val subtitle = buildString {
                    append(SwissFormat.formatDuration(journey.durationS))
                    append(" · ")
                    append(
                        if (journey.transfers == 0) {
                            i18n.t("Direct")
                        } else {
                            i18n.t("{1} changes", journey.transfers.toString())
                        },
                    )
                    if (journey.walkM > 0) {
                        append(" · ")
                        append(SwissFormat.formatDistance(journey.walkM))
                    }
                }
                Text(
                    text = subtitle,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            IconButton(
                onClick = onRefresh,
                enabled = !state.isRefreshing,
                modifier = Modifier.testTag("detail_refresh"),
            ) {
                Icon(Icons.Default.Refresh, contentDescription = i18n.t("Live"))
            }
        }

        // Action row: Follow, Save, Share
        Row(
            modifier = Modifier.fillMaxWidth().padding(vertical = 4.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            FilterChip(
                selected = isFollowing,
                onClick = onToggleFollow,
                label = { Text(if (isFollowing) i18n.t("Following") else i18n.t("Follow")) },
                leadingIcon = {
                    Icon(
                        if (isFollowing) Icons.Default.NotificationsActive else Icons.Default.MyLocation,
                        contentDescription = null,
                        modifier = Modifier.size(16.dp),
                    )
                },
                modifier = Modifier.testTag("detail_follow"),
            )
            AssistChip(
                onClick = onSaveJourney,
                label = { Text(i18n.t("Save")) },
                leadingIcon = {
                    Icon(Icons.Default.BookmarkBorder, contentDescription = null, modifier = Modifier.size(16.dp))
                },
                modifier = Modifier.testTag("detail_save"),
            )
            AssistChip(
                onClick = onShareJourney,
                label = { Text(i18n.t("Share")) },
                leadingIcon = {
                    Icon(Icons.Default.Share, contentDescription = null, modifier = Modifier.size(16.dp))
                },
                modifier = Modifier.testTag("detail_share"),
            )
        }

        if (state.isRefreshing) {
            LinearProgressIndicator(modifier = Modifier.fillMaxWidth().padding(vertical = 4.dp))
        }

        if (state.refreshError != null) {
            Text(
                text = state.refreshError,
                color = MaterialTheme.colorScheme.error,
                style = MaterialTheme.typography.bodySmall,
                modifier = Modifier.padding(vertical = 4.dp),
            )
        }

        if (journey.alertsCount > 0) {
            Surface(
                shape = RoundedCornerShape(12.dp),
                color = MaterialTheme.colorScheme.errorContainer,
                modifier = Modifier.fillMaxWidth().padding(vertical = 4.dp),
            ) {
                Row(
                    modifier = Modifier.padding(10.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Icon(
                        Icons.Default.Warning,
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.onErrorContainer,
                        modifier = Modifier.size(18.dp),
                    )
                    Text(
                        text = journey.alertsList.joinToString(" · ") { it.text },
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onErrorContainer,
                    )
                }
            }
        }

        Spacer(Modifier.height(4.dp))

        LazyColumn(
            modifier = Modifier.fillMaxWidth().weight(1f, fill = false),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            itemsIndexed(journey.legsList) { index, leg ->
                val expanded = index in state.expandedLegIndices
                when (leg.kindCase) {
                    Leg.KindCase.RIDE -> {
                        RideLegCard(
                            ride = leg.ride,
                            lineColors = state.lineColors,
                            i18n = i18n,
                            expanded = expanded,
                            onToggleExpanded = { onToggleLegExpanded(index) },
                            onOpenTrip = { onOpenTrip(leg.ride.tripId, leg.ride.serviceDate) },
                        )
                    }
                    Leg.KindCase.WALK -> {
                        WalkLegCard(
                            walk = leg.walk,
                            i18n = i18n,
                            expanded = expanded,
                            onToggleExpanded = { onToggleLegExpanded(index) },
                        )
                    }
                    else -> Unit
                }

                // Show transfer / connection badge between rides when `said.changes` reports tight/missed
                val changeHint = changeHintAfterLeg(journey, index, i18n)
                if (changeHint != null) {
                    Text(
                        text = changeHint.first,
                        color =
                            if (changeHint.second) MaterialTheme.colorScheme.error
                            else MaterialTheme.colorScheme.onSurfaceVariant,
                        style = MaterialTheme.typography.labelMedium,
                        modifier = Modifier.padding(start = 12.dp, top = 2.dp),
                    )
                }
            }
        }
    }
}

@Composable
private fun RideLegCard(
    ride: RideLeg,
    lineColors: LineColorCatalog,
    i18n: I18n,
    expanded: Boolean,
    onToggleExpanded: () -> Unit,
    onOpenTrip: () -> Unit,
) {
    val style = lineColors.styleFor(ride.line, ride.headsign)
    val accent = Color(style.backgroundArgb)
    val depSec = if (ride.from.hasDep()) ride.from.dep.toLong() and 0xFFFFFFFFL else 0L
    val aimedDep = if (ride.from.hasAimedDep()) ride.from.aimedDep.toLong() and 0xFFFFFFFFL else 0L
    val arrSec = if (ride.to.hasArr()) ride.to.arr.toLong() and 0xFFFFFFFFL else 0L
    val aimedArr = if (ride.to.hasAimedArr()) ride.to.aimedArr.toLong() and 0xFFFFFFFFL else 0L
    val depDelay = SwissFormat.delayMinutes(depSec, aimedDep)
    val arrDelay = SwissFormat.delayMinutes(arrSec, aimedArr)
    val fromPlatform = SwissFormat.formatPlatform(ride.from.quay, ride.from.plannedLabel)
    val toPlatform = SwissFormat.formatPlatform(ride.to.quay, ride.to.plannedLabel)

    Surface(
        shape = RoundedCornerShape(14.dp),
        color = MaterialTheme.colorScheme.surface,
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(modifier = Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                LineBadge(
                    label = SwissFormat.displayLineName(ride.line),
                    style = style,
                    cancelled = ride.cancelled,
                )
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = ride.headsign.ifBlank { ride.to.quay.stationName },
                        style = MaterialTheme.typography.titleSmall,
                        textDecoration = if (ride.cancelled) TextDecoration.LineThrough else TextDecoration.None,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    if (ride.line.operator.isNotBlank()) {
                        Text(
                            text = ride.line.operator,
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                }
                if (ride.tripId.isNotBlank() && ride.serviceDate.isNotBlank()) {
                    Text(
                        text = i18n.t("Stops"),
                        style = MaterialTheme.typography.labelMedium,
                        color = MaterialTheme.colorScheme.primary,
                        modifier = Modifier.clickable(onClick = onOpenTrip).padding(4.dp),
                    )
                }
            }

            // Boarding stop
            StopTimelineRow(
                timeText = SwissFormat.formatTime(depSec),
                delayMinutes = depDelay,
                stationName = ride.from.quay.stationName,
                platform = fromPlatform,
                dotColor = accent,
                cancelled = ride.cancelled,
            )

            // Intermediate stops expander
            if (ride.intermediateCount > 0) {
                Row(
                    modifier = Modifier.fillMaxWidth().clickable(onClick = onToggleExpanded).padding(vertical = 2.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Spacer(Modifier.width(56.dp))
                    Icon(
                        if (expanded) Icons.Default.ExpandLess else Icons.Default.ExpandMore,
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.size(18.dp),
                    )
                    Spacer(Modifier.width(4.dp))
                    Text(
                        text = "${ride.intermediateCount} ${i18n.t("Stops")}",
                        style = MaterialTheme.typography.labelMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }

                if (expanded) {
                    Column(
                        modifier = Modifier.padding(start = 12.dp),
                        verticalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        for (stop in ride.intermediateList) {
                            val stopTime =
                                when {
                                    stop.hasDep() -> stop.dep.toLong() and 0xFFFFFFFFL
                                    stop.hasArr() -> stop.arr.toLong() and 0xFFFFFFFFL
                                    else -> 0L
                                }
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                Text(
                                    text = SwissFormat.formatTime(stopTime),
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    modifier = Modifier.width(44.dp),
                                )
                                Box(
                                    modifier = Modifier.size(6.dp).background(accent.copy(alpha = 0.6f), CircleShape),
                                )
                                Text(
                                    text = stop.quay.stationName,
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                    modifier = Modifier.weight(1f),
                                )
                            }
                        }
                    }
                }
            }

            // Alighting stop
            StopTimelineRow(
                timeText = SwissFormat.formatTime(arrSec),
                delayMinutes = arrDelay,
                stationName = ride.to.quay.stationName,
                platform = toPlatform,
                dotColor = accent,
                cancelled = ride.cancelled,
            )
        }
    }
}

@Composable
private fun StopTimelineRow(
    timeText: String,
    delayMinutes: Int,
    stationName: String,
    platform: app.omniroute.santiago.api.PlatformLabel?,
    dotColor: Color,
    cancelled: Boolean,
) {
    Row(
        modifier = Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Text(
            text = timeText,
            style = MaterialTheme.typography.titleSmall,
            textDecoration = if (cancelled) TextDecoration.LineThrough else TextDecoration.None,
            modifier = Modifier.width(46.dp),
        )
        Box(modifier = Modifier.size(10.dp).background(dotColor, CircleShape))
        Column(modifier = Modifier.weight(1f)) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Text(
                    text = stationName,
                    style = MaterialTheme.typography.bodyMedium,
                    fontWeight = FontWeight.Medium,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f, fill = false),
                )
                DelayBadge(delayMinutes = delayMinutes)
            }
        }
        if (platform != null) {
            PlatformBadge(platform = platform)
        }
    }
}

@Composable
private fun WalkLegCard(
    walk: Walk,
    i18n: I18n,
    expanded: Boolean,
    onToggleExpanded: () -> Unit,
) {
    Surface(
        shape = RoundedCornerShape(12.dp),
        color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.45f),
        modifier = Modifier.fillMaxWidth().clickable(enabled = walk.stepsCount > 0, onClick = onToggleExpanded),
    ) {
        Column(modifier = Modifier.padding(10.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Icon(
                    Icons.AutoMirrored.Filled.DirectionsWalk,
                    contentDescription = null,
                    tint = SantiagoColors.WalkBlue,
                    modifier = Modifier.size(20.dp),
                )
                Column(modifier = Modifier.weight(1f)) {
                    val toName = walk.to.name.ifBlank { i18n.t("Destination") }
                    Text(
                        text = "${i18n.t("Walk")} → $toName",
                        style = MaterialTheme.typography.bodyMedium,
                        fontWeight = FontWeight.Medium,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    val meta = buildList {
                        add(SwissFormat.formatDuration(walk.durationS))
                        if (walk.distanceM > 0) add(SwissFormat.formatDistance(walk.distanceM))
                        if (walk.climbM > 0) add("↑${walk.climbM} m")
                        if (walk.stepFree) add(i18n.t("Step-free"))
                    }
                    Text(
                        text = meta.joinToString(" · "),
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                if (walk.stepsCount > 0) {
                    Icon(
                        if (expanded) Icons.Default.ExpandLess else Icons.Default.ExpandMore,
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
            if (expanded && walk.stepsCount > 0) {
                HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                for (step in walk.stepsList) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween,
                    ) {
                        Text(
                            text = step.text.ifBlank { step.kind.name },
                            style = MaterialTheme.typography.bodySmall,
                            modifier = Modifier.weight(1f),
                        )
                        if (step.distM > 0) {
                            Text(
                                text = SwissFormat.formatDistance(step.distM),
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

private fun changeHintAfterLeg(journey: Journey, legIndex: Int, i18n: I18n): Pair<String, Boolean>? {
    if (!journey.hasSaid() || journey.said.changesCount == 0) return null
    val rideIndex = journey.said.ridesList.indexOfFirst { it.lastLeg == legIndex }
    if (rideIndex < 0 || rideIndex >= journey.said.changesCount) return null
    val change = journey.said.changesList[rideIndex]
    return when (change.level) {
        ChangeLevel.CHANGE_LEVEL_MISSED -> i18n.t("Missed connection") to true
        ChangeLevel.CHANGE_LEVEL_TIGHT -> {
            val spare = if (change.hasSpareS()) " (${SwissFormat.formatDuration(change.spareS)})" else ""
            "${i18n.t("Tight connection")}$spare" to true
        }
        else -> null
    }
}
