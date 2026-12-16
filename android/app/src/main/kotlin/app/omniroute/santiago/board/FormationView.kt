package app.omniroute.santiago.board

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Accessible
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.ChildFriendly
import androidx.compose.material.icons.rounded.DirectionsBike
import androidx.compose.material.icons.rounded.FamilyRestroom
import androidx.compose.material.icons.rounded.Hotel
import androidx.compose.material.icons.rounded.Luggage
import androidx.compose.material.icons.rounded.Restaurant
import androidx.compose.material.icons.rounded.Work
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.ui.tr
import kante.v1.Occupancy

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun TrainFormationCard(
    formationState: FormationLoadState,
    stopView: StopFormationView,
    selectedStopName: String?,
    selectableStops: List<TripStopItem>,
    selectedStopSeq: Int?,
    onSelectStop: (Int) -> Unit,
    occupancy: Occupancy?,
    selectedClass: Int,
    wheelchairRequired: Boolean,
    onSelectClass: (Int) -> Unit,
    onToggleWheelchair: () -> Unit,
    onRetry: () -> Unit,
    modifier: Modifier = Modifier,
    /** Inline in a journey's ride (no outer margin, tighter padding); the sheet keeps the default. */
    compact: Boolean = false,
    /** The crowding forecast is still being asked for (the public station board). */
    crowdLoading: Boolean = false,
    /** The crowding forecast could not be asked for (no answer): not the same as none for this train. */
    crowdFailed: Boolean = false,
    /** Asks for the forecast again after [crowdFailed]; null: no button. */
    onRetryCrowd: (() -> Unit)? = null,
) {
    val palette = rememberBoardPalette()
    val coaches = stopView.coaches ?: stopView.unplacedCoaches
    val hasOccupancy = hasOccupancyData(occupancy)
    val isLoading = formationState is FormationLoadState.Loading
    val isFailed = formationState is FormationLoadState.Unavailable &&
        formationState.reason == FormationMissing.FAILED
    val pending = (formationState as? FormationLoadState.Unavailable)
        ?.takeIf { it.reason == FormationMissing.PENDING }
    val pendingText = pending?.let { p ->
        p.availableFromMs?.let { "${tr("Coach order published from")} ${formatSwissTimeMs(it)}" }
            ?: tr("Coach order not published yet")
    }

    Surface(
        modifier = modifier
            .fillMaxWidth()
            .padding(horizontal = if (compact) 0.dp else 16.dp, vertical = if (compact) 2.dp else 6.dp),
        shape = RoundedCornerShape(if (compact) 10.dp else 14.dp),
        color = MaterialTheme.colorScheme.surfaceContainerLow,
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.6f)),
    ) {
        Column(
            modifier = Modifier.padding(if (compact) 10.dp else 12.dp),
            verticalArrangement = Arrangement.spacedBy(if (compact) 6.dp else 8.dp),
        ) {
            // Single-line quiet state when neither formation nor crowding is published for this train.
            if (!isLoading &&
                coaches == null &&
                !hasOccupancy &&
                !crowdLoading &&
                !crowdFailed &&
                stopView.sectors.isEmpty() &&
                !isFailed &&
                pending == null
            ) {
                Text(
                    text = tr("No coach order or crowding forecast is published for this train"),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                return@Column
            }

            // Header row: heading + optional retry
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Column(modifier = Modifier.weight(1f)) {
                    val headingText = when {
                        stopView.coaches != null -> tr("Platform sector · Coach class")
                        stopView.unplacedCoaches != null -> tr("Coach order · Sectors unknown")
                        isLoading -> tr("Loading coach order…")
                        isFailed -> tr("Coach order couldn’t be loaded")
                        pendingText != null -> pendingText
                        else -> tr("No coach order is published for this train")
                    }
                    Text(
                        text = headingText,
                        style = MaterialTheme.typography.labelLarge,
                        fontWeight = FontWeight.SemiBold,
                        color = MaterialTheme.colorScheme.onSurface,
                    )
                    if (!selectedStopName.isNullOrBlank() && (coaches != null || stopView.sectors.isNotEmpty())) {
                        val sectorLine = if (stopView.sectors.isNotEmpty()) {
                            "$selectedStopName · ${tr("Sectors")} ${stopView.sectors.joinToString("–").let {
                                if (stopView.sectors.size > 2) "${stopView.sectors.first()}–${stopView.sectors.last()}" else stopView.sectors.joinToString("·")
                            }}"
                        } else {
                            selectedStopName
                        }
                        Text(
                            text = sectorLine,
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                }
                if ((isFailed || pending != null) && !isLoading) {
                    TextButton(onClick = onRetry) {
                        Text(text = tr("Try again"))
                    }
                }
            }

            if (isLoading) {
                LinearProgressIndicator(modifier = Modifier.fillMaxWidth())
            }

            // Stop switcher when formation covers multiple stops on this trip
            if (selectableStops.size > 1 && formationState is FormationLoadState.Loaded) {
                LazyRow(
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    contentPadding = PaddingValues(vertical = 2.dp),
                ) {
                    items(selectableStops, key = { it.seq }) { stop ->
                        val selected = stop.seq == selectedStopSeq
                        FilterChip(
                            selected = selected,
                            onClick = { onSelectStop(stop.seq) },
                            label = {
                                Text(
                                    text = stop.stationName,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            },
                        )
                    }
                }
            }

            // Coach strip + class/wheelchair recommendation controls
            if (coaches != null) {
                val pickResult = coachesFor(coaches, selectedClass, wheelchairRequired)

                // (wraps at large text sizes instead of pushing chips off screen)
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    itemVerticalAlignment = Alignment.CenterVertically,
                ) {
                    FilterChip(
                        selected = selectedClass == 1,
                        onClick = { onSelectClass(1) },
                        label = { Text(text = tr("1st")) },
                        leadingIcon = if (selectedClass == 1) {
                            { Icon(Icons.Rounded.Check, contentDescription = null, modifier = Modifier.size(15.dp)) }
                        } else {
                            null
                        },
                    )
                    FilterChip(
                        selected = selectedClass == 2,
                        onClick = { onSelectClass(2) },
                        label = { Text(text = tr("2nd")) },
                        leadingIcon = if (selectedClass == 2) {
                            { Icon(Icons.Rounded.Check, contentDescription = null, modifier = Modifier.size(15.dp)) }
                        } else {
                            null
                        },
                    )
                    FilterChip(
                        selected = wheelchairRequired,
                        onClick = onToggleWheelchair,
                        label = { Text(text = tr("Wheelchair accessible")) },
                        leadingIcon = {
                            Icon(
                                imageVector = Icons.Rounded.Accessible,
                                contentDescription = null,
                                modifier = Modifier.size(15.dp),
                            )
                        },
                    )
                }

                // Split train portion summary if multiple destinations exist
                val portions = coaches.mapNotNull { it.goesTo }.distinct()
                if (portions.size > 1) {
                    val splitText = portions.joinToString(" · ")
                    Text(
                        text = "${tr("goes on to")} $splitText",
                        style = MaterialTheme.typography.labelSmall,
                        color = palette.warn,
                    )
                }

                LazyRow(
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    contentPadding = PaddingValues(vertical = 2.dp),
                ) {
                    itemsIndexed(coaches, key = { index, coach -> "${coach.id}#$index" }) { index, coach ->
                        CoachCell(
                            coach = coach,
                            recommended = index in pickResult.picks,
                            palette = palette,
                        )
                    }
                }

                if (pickResult.missing != null) {
                    val hint = when (pickResult.missing) {
                        CoachPickMissing.PORTION -> tr("This train splits on the way")
                        CoachPickMissing.CLASS -> tr("No matching class coach available")
                        CoachPickMissing.WHEELCHAIR -> tr("No wheelchair coach in this class")
                    }
                    Text(
                        text = hint,
                        style = MaterialTheme.typography.labelSmall,
                        color = palette.warn,
                    )
                }
            } else if (stopView.sectors.isNotEmpty() && !isLoading) {
                // Timetable-only sectors fallback when no coach order is available
                Row(
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        text = tr("Sectors"),
                        style = MaterialTheme.typography.labelSmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    for (sector in stopView.sectors) {
                        Surface(
                            shape = RoundedCornerShape(6.dp),
                            color = MaterialTheme.colorScheme.surfaceContainerHigh,
                        ) {
                            Text(
                                text = sector,
                                style = MaterialTheme.typography.labelMedium,
                                fontWeight = FontWeight.Bold,
                                modifier = Modifier.padding(horizontal = 8.dp, vertical = 3.dp),
                            )
                        }
                    }
                }
            }

            // Occupancy forecast row (whole-train per class from this stop)
            if (hasOccupancy && occupancy != null) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Text(
                        text = tr("Expected crowding"),
                        style = MaterialTheme.typography.labelSmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        // the meter's own description starts with this heading
                        modifier = Modifier.clearAndSetSemantics {},
                    )
                    OccupancyMeter(occupancy = occupancy, compact = false)
                }
            } else if (crowdFailed || (crowdLoading && !isLoading)) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Text(
                        text = tr(if (crowdLoading) "Loading crowding…" else "Crowding couldn’t be loaded"),
                        style = MaterialTheme.typography.labelSmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.weight(1f),
                    )
                    // (one button at a time: the coach order's own retry already asks for both)
                    if (!crowdLoading && onRetryCrowd != null && !isFailed && pending == null) {
                        TextButton(onClick = onRetryCrowd) { Text(text = tr("Try again")) }
                    }
                }
            } else if (!isLoading) {
                Text(
                    text = tr("No crowding forecast for this train"),
                    style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
    }
}

@Composable
private fun CoachCell(
    coach: TrainCoach,
    recommended: Boolean,
    palette: BoardPalette,
) {
    val kindWord = when (coach.kind) {
        CoachKind.COACH -> tr("Coach")
        CoachKind.LOCO -> tr("Loco")
        CoachKind.RESTAURANT -> tr("Dining")
        CoachKind.SLEEPER -> tr("Sleeper")
        CoachKind.LUGGAGE -> tr("Luggage")
        CoachKind.OTHER -> tr("Unit")
    }
    val clsText = when (coach.travelClass) {
        12 -> "1/2"
        1 -> "1"
        2 -> "2"
        else -> ""
    }
    val mainLabel = if (coach.kind == CoachKind.COACH && clsText.isNotEmpty()) {
        clsText
    } else {
        listOf(kindWord, clsText).filter { it.isNotEmpty() }.joinToString(" ")
    }
    val sectorText = if (coach.sectors.isNotEmpty()) coach.sectors.joinToString("·") else "—"

    val closedWord = tr("Closed")
    val openToAllWord = tr("Open to all")
    val businessWord = tr("Business")
    val sectorWord = tr("Sector")
    val sectorUnknownWord = tr("Sector unknown")
    val classWord = tr("Class")
    val wheelchairWord = tr("Wheelchair accessible")
    val bikeWord = tr("Bike")
    val familyWord = tr("Family")
    val goesOnToWord = tr("goes on to")

    val a11y = buildList {
        add(if (coach.number != null) "$kindWord ${coach.number}" else kindWord)
        if (clsText.isNotEmpty()) add("$classWord $clsText")
        add(if (coach.sectors.isNotEmpty()) "$sectorWord ${coach.sectors.joinToString(", ")}" else sectorUnknownWord)
        if (coach.closed) add(closedWord)
        if (coach.declassed) add(openToAllWord)
        if (coach.wheelchair) add(wheelchairWord)
        if (coach.bike) add(bikeWord)
        if (coach.family) add(familyWord)
        if (coach.business) add(businessWord)
        if (!coach.goesTo.isNullOrBlank()) add("$goesOnToWord ${coach.goesTo}")
    }.joinToString(", ")

    val topBandColor: Color? = when {
        coach.kind == CoachKind.RESTAURANT -> palette.diningBand
        coach.travelClass == 1 || coach.travelClass == 12 -> palette.firstClassBand
        else -> null
    }

    val borderStroke = when {
        recommended -> BorderStroke(2.dp, MaterialTheme.colorScheme.primary)
        coach.closed -> BorderStroke(1.dp, palette.alert.copy(alpha = 0.5f))
        else -> BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant)
    }
    val bgColor = when {
        recommended -> MaterialTheme.colorScheme.primaryContainer.copy(alpha = 0.55f)
        coach.closed -> MaterialTheme.colorScheme.surfaceContainerHighest.copy(alpha = 0.5f)
        else -> MaterialTheme.colorScheme.surface
    }

    Surface(
        modifier = Modifier
            .defaultMinSize(minWidth = 58.dp)
            .alpha(if (coach.closed) 0.58f else 1f)
            .clearAndSetSemantics { contentDescription = a11y },
        shape = RoundedCornerShape(10.dp),
        color = bgColor,
        border = borderStroke,
    ) {
        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            // Swiss yellow 1st-class band or red dining band
            if (topBandColor != null) {
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(4.dp)
                        .background(topBandColor),
                )
            } else {
                Spacer(modifier = Modifier.height(4.dp))
            }

            Column(
                modifier = Modifier.padding(horizontal = 8.dp, vertical = 5.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(2.dp),
            ) {
                // Platform sector(s) — never translated
                Text(
                    text = sectorText,
                    style = MaterialTheme.typography.labelSmall,
                    fontWeight = FontWeight.SemiBold,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 1,
                )

                // Class / kind numeral
                Text(
                    text = mainLabel,
                    style = MaterialTheme.typography.titleSmall,
                    fontWeight = FontWeight.Bold,
                    color = MaterialTheme.colorScheme.onSurface,
                    textDecoration = if (coach.closed) TextDecoration.LineThrough else TextDecoration.None,
                    maxLines = 1,
                )

                // Coach reservation number
                if (coach.number != null) {
                    Text(
                        text = "#${coach.number}",
                        style = MaterialTheme.typography.labelSmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1,
                    )
                }

                // Pictograms row
                val hasIcons = coach.wheelchair || coach.bike || coach.family ||
                    coach.stroller || coach.business ||
                    coach.kind == CoachKind.RESTAURANT ||
                    coach.kind == CoachKind.SLEEPER ||
                    coach.kind == CoachKind.LUGGAGE
                if (hasIcons) {
                    Row(
                        horizontalArrangement = Arrangement.spacedBy(3.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        val iconTint = MaterialTheme.colorScheme.onSurfaceVariant
                        if (coach.wheelchair) {
                            Icon(Icons.Rounded.Accessible, null, tint = palette.accessibleOk, modifier = Modifier.size(13.dp))
                        }
                        if (coach.bike) {
                            Icon(Icons.Rounded.DirectionsBike, null, tint = iconTint, modifier = Modifier.size(13.dp))
                        }
                        if (coach.family) {
                            Icon(Icons.Rounded.FamilyRestroom, null, tint = iconTint, modifier = Modifier.size(13.dp))
                        }
                        if (coach.stroller) {
                            Icon(Icons.Rounded.ChildFriendly, null, tint = iconTint, modifier = Modifier.size(13.dp))
                        }
                        if (coach.business) {
                            Icon(Icons.Rounded.Work, null, tint = iconTint, modifier = Modifier.size(13.dp))
                        }
                        if (coach.kind == CoachKind.RESTAURANT) {
                            Icon(Icons.Rounded.Restaurant, null, tint = palette.diningBand, modifier = Modifier.size(13.dp))
                        }
                        if (coach.kind == CoachKind.SLEEPER) {
                            Icon(Icons.Rounded.Hotel, null, tint = iconTint, modifier = Modifier.size(13.dp))
                        }
                        if (coach.kind == CoachKind.LUGGAGE) {
                            Icon(Icons.Rounded.Luggage, null, tint = iconTint, modifier = Modifier.size(13.dp))
                        }
                    }
                }

                // Closed / Declassed / Split destination tags
                when {
                    coach.closed -> Text(
                        text = closedWord,
                        style = MaterialTheme.typography.labelSmall,
                        color = palette.alert,
                        maxLines = 1,
                    )
                    coach.declassed -> Text(
                        text = openToAllWord,
                        style = MaterialTheme.typography.labelSmall,
                        color = palette.accessibleOk,
                        maxLines = 1,
                    )
                    !coach.goesTo.isNullOrBlank() -> Text(
                        text = coach.goesTo,
                        style = MaterialTheme.typography.labelSmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }
        }
    }
}
