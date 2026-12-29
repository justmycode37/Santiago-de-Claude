package app.omniroute.santiago.board

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.animateContentSize
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Accessible
import androidx.compose.material.icons.rounded.ChildFriendly
import androidx.compose.material.icons.rounded.DirectionsBike
import androidx.compose.material.icons.rounded.FamilyRestroom
import androidx.compose.material.icons.rounded.Hotel
import androidx.compose.material.icons.rounded.Luggage
import androidx.compose.material.icons.rounded.Restaurant
import androidx.compose.material.icons.rounded.Work
import androidx.compose.material3.Icon
import androidx.compose.material3.LocalTextStyle
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.ui.SantiagoMotion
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
    val reducedMotion = rememberBoardReducedMotion()
    val coaches = stopView.coaches ?: stopView.unplacedCoaches
    val hasOccupancy = hasOccupancyData(occupancy)
    val isLoading = formationState is FormationLoadState.Loading
    val isFailed = formationState is FormationLoadState.Unavailable && formationState.reason == FormationMissing.FAILED
    val pending = (formationState as? FormationLoadState.Unavailable)?.takeIf { it.reason == FormationMissing.PENDING }
    val pendingText = pending?.let { p ->
        p.availableFromMs?.let { "${tr("Coach order published from")} ${formatSwissTimeMs(it)}" }
            ?: tr("Coach order not published yet")
    }

    Surface(
        modifier =
            modifier
                .fillMaxWidth()
                .padding(horizontal = if (compact) 0.dp else 16.dp, vertical = if (compact) 2.dp else 6.dp),
        shape = RoundedCornerShape(if (compact) 12.dp else 16.dp),
        color = palette.card,
        border = BorderStroke(1.dp, palette.line),
    ) {
        Column(
            modifier =
                Modifier.animateContentSize(animationSpec = SantiagoMotion.sizeSpring(reducedMotion))
                    .padding(if (compact) 10.dp else 14.dp),
            verticalArrangement = Arrangement.spacedBy(if (compact) 6.dp else 8.dp),
        ) {
            // Single-line quiet state when neither formation nor crowding is published for this train.
            if (
                !isLoading &&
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
                    fontSize = 12.sp,
                    lineHeight = 16.sp,
                    color = palette.ink2,
                )
                return@Column
            }

            // Header row: heading + optional web .coach-retry button
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Column(modifier = Modifier.weight(1f)) {
                    val headingText =
                        when {
                            stopView.coaches != null -> tr("Platform sector · Coach class")
                            stopView.unplacedCoaches != null -> tr("Coach order · Sectors unknown")
                            isLoading -> tr("Loading coach order…")
                            isFailed -> tr("Coach order couldn’t be loaded")
                            pendingText != null -> pendingText
                            else -> tr("No coach order is published for this train")
                        }
                    Text(
                        text = headingText,
                        fontSize = if (compact) 12.5.sp else 14.sp,
                        lineHeight = if (compact) 17.sp else 19.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = if (coaches != null || isFailed) palette.ink else palette.ink2,
                    )
                    if (!selectedStopName.isNullOrBlank() && (coaches != null || stopView.sectors.isNotEmpty())) {
                        val sectorLine =
                            if (stopView.sectors.isNotEmpty()) {
                                val rangeText =
                                    if (stopView.sectors.size > 2) {
                                        "${stopView.sectors.first()}–${stopView.sectors.last()}"
                                    } else {
                                        stopView.sectors.joinToString("·")
                                    }
                                "$selectedStopName · ${tr("Sectors")} $rangeText"
                            } else {
                                selectedStopName
                            }
                        Text(
                            text = sectorLine,
                            fontSize = 12.sp,
                            lineHeight = 16.sp,
                            color = palette.ink2,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                }
                if ((isFailed || pending != null) && !isLoading) {
                    FormationRetryLink(onClick = onRetry)
                }
            }

            if (isLoading) {
                FormationSkeletonRow(compact = compact)
            }

            // Stop switcher when formation covers multiple stops on this trip
            if (selectableStops.size > 1 && formationState is FormationLoadState.Loaded) {
                LazyRow(
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    contentPadding = PaddingValues(vertical = 2.dp),
                ) {
                    items(selectableStops, key = { it.seq }) { stop ->
                        val selected = stop.seq == selectedStopSeq
                        BoardFilterPill(
                            label = stop.stationName,
                            selected = selected,
                            onClick = { onSelectStop(stop.seq) },
                        )
                    }
                }
            }

            // Coach strip + class/wheelchair recommendation controls
            if (coaches != null) {
                val pickResult = coachesFor(coaches, selectedClass, wheelchairRequired)

                // Wraps cleanly at large accessibility text sizes
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                    itemVerticalAlignment = Alignment.CenterVertically,
                ) {
                    BoardFilterPill(
                        label = tr("1st"),
                        selected = selectedClass == 1,
                        onClick = { onSelectClass(1) },
                        leadingIcon = if (selectedClass == 1) BoardIcons.Check else null,
                    )
                    BoardFilterPill(
                        label = tr("2nd"),
                        selected = selectedClass == 2,
                        onClick = { onSelectClass(2) },
                        leadingIcon = if (selectedClass == 2) BoardIcons.Check else null,
                    )
                    BoardFilterPill(
                        label = tr("Wheelchair accessible"),
                        selected = wheelchairRequired,
                        onClick = onToggleWheelchair,
                        leadingIcon = Icons.Rounded.Accessible,
                    )
                }

                // Split train portion summary if multiple destinations exist
                val portions = coaches.mapNotNull { it.goesTo }.distinct()
                if (portions.size > 1) {
                    val splitText = portions.joinToString(" · ")
                    BoardTag(
                        text = "${tr("goes on to")} $splitText",
                        style = BoardTagStyle.WARN,
                    )
                }

                LazyRow(
                    horizontalArrangement = Arrangement.spacedBy(if (compact) 4.dp else 5.dp),
                    contentPadding = PaddingValues(vertical = 2.dp),
                ) {
                    itemsIndexed(coaches, key = { index, coach -> "${coach.id}#$index" }) { index, coach ->
                        CoachCell(
                            coach = coach,
                            recommended = index in pickResult.picks,
                            compact = compact,
                            palette = palette,
                            reducedMotion = reducedMotion,
                        )
                    }
                }

                BoardExpandVisibility(visible = pickResult.missing != null) {
                    val missing = pickResult.missing
                    if (missing != null) {
                        val hint =
                            when (missing) {
                                CoachPickMissing.PORTION -> tr("This train splits on the way")
                                CoachPickMissing.CLASS -> tr("No matching class coach available")
                                CoachPickMissing.WHEELCHAIR -> tr("No wheelchair coach in this class")
                            }
                        Text(
                            text = hint,
                            fontSize = 12.sp,
                            lineHeight = 16.sp,
                            fontWeight = FontWeight.Medium,
                            color = palette.warnTextOnTint,
                        )
                    }
                }
            } else if (stopView.sectors.isNotEmpty() && !isLoading) {
                // Timetable-only sectors fallback when no coach order is available
                Row(
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        text = tr("Sectors"),
                        fontSize = 12.sp,
                        lineHeight = 16.sp,
                        color = palette.ink2,
                    )
                    for (sector in stopView.sectors) {
                        BoardTag(text = sector, style = BoardTagStyle.LEVEL)
                    }
                }
            }

            // Occupancy forecast row (whole-train per class from this stop, mirrors .kj .crowd-forecast)
            if (hasOccupancy && occupancy != null) {
                CrowdingForecast(occupancy)
            } else if (crowdFailed || (crowdLoading && !isLoading)) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Text(
                        text = tr(if (crowdLoading) "Loading crowding…" else "Crowding couldn’t be loaded"),
                        fontSize = 12.sp,
                        lineHeight = 16.sp,
                        color = palette.ink2,
                        modifier = Modifier.weight(1f),
                    )
                    // (one button at a time: the coach order's own retry already asks for both)
                    if (!crowdLoading && onRetryCrowd != null && !isFailed && pending == null) {
                        FormationRetryLink(onClick = onRetryCrowd)
                    }
                }
            } else if (!isLoading) {
                Text(
                    text = tr("No crowding forecast for this train"),
                    fontSize = 12.sp,
                    lineHeight = 16.sp,
                    color = palette.ink2,
                )
            }
        }
    }
}

/** Matches `.kj .coach-retry` (`min-height: 48dp`, underlined `--accent-ink`). */
@Composable
private fun FormationRetryLink(
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val palette = rememberBoardPalette()
    Box(
        modifier =
            modifier
                .defaultMinSize(minWidth = 48.dp, minHeight = 48.dp)
                .clip(RoundedCornerShape(8.dp))
                .clickable(role = Role.Button, onClick = onClick)
                .padding(horizontal = 8.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text = tr("Try again"),
            fontSize = 13.sp,
            fontWeight = FontWeight.SemiBold,
            color = palette.accentInk,
            textDecoration = TextDecoration.Underline,
        )
    }
}

@Composable
private fun FormationSkeletonRow(compact: Boolean) {
    val palette = rememberBoardPalette()
    val shimmer = rememberBoardShimmerProgress()
    Row(
        modifier = Modifier.fillMaxWidth().padding(vertical = 2.dp),
        horizontalArrangement = Arrangement.spacedBy(5.dp),
    ) {
        repeat(if (compact) 4 else 5) {
            Box(
                modifier =
                    Modifier.width(if (compact) 44.dp else 52.dp)
                        .height(if (compact) 46.dp else 54.dp)
                        .boardSkeletonFill(palette, shimmer, cornerRadius = 6.dp),
            )
        }
    }
}

/**
 * Matches `.kj .coach-cell` (`index.html:1355-1359`, `src/app/boarding-strip.ts`) with platform sector above, Swiss
 * yellow 1st-class / red dining top stripe, animated recommendation framing, feature icons, and single-node spoken
 * accessibility description.
 */
@Composable
private fun CoachCell(
    coach: TrainCoach,
    recommended: Boolean,
    compact: Boolean,
    palette: BoardPalette,
    reducedMotion: Boolean,
) {
    val kindWord =
        when (coach.kind) {
            CoachKind.COACH -> tr("Coach")
            CoachKind.LOCO -> tr("Loco")
            CoachKind.RESTAURANT -> tr("Dining")
            CoachKind.SLEEPER -> tr("Sleeper")
            CoachKind.LUGGAGE -> tr("Luggage")
            CoachKind.OTHER -> tr("Unit")
        }
    val clsText =
        when (coach.travelClass) {
            12 -> "1/2"
            1 -> "1"
            2 -> "2"
            else -> ""
        }
    val mainLabel =
        if (coach.kind == CoachKind.COACH && clsText.isNotEmpty()) {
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
    }
        .joinToString(", ")

    val topBandColor: Color? =
        when {
            coach.kind == CoachKind.RESTAURANT -> palette.diningBand
            coach.travelClass == 1 || coach.travelClass == 12 -> palette.firstClassBand
            else -> null
        }

    val targetBorderColor =
        when {
            recommended -> if (palette.isDark) palette.accentInk else palette.navy
            coach.closed -> palette.alert.copy(alpha = 0.55f)
            else -> palette.ink2.copy(alpha = 0.45f)
        }
    val targetBgColor =
        when {
            recommended -> palette.okContainer
            coach.closed -> palette.tonal2.copy(alpha = 0.5f)
            else -> palette.tonal
        }
    val borderColor by
        animateColorAsState(
            targetValue = targetBorderColor,
            animationSpec = SantiagoMotion.easeTween(180, reducedMotion),
            label = "coachBorder",
        )
    val bgColor by
        animateColorAsState(
            targetValue = targetBgColor,
            animationSpec = SantiagoMotion.easeTween(180, reducedMotion),
            label = "coachBg",
        )

    Column(
        modifier =
            Modifier.defaultMinSize(minWidth = if (compact) 46.dp else 56.dp)
                .alpha(if (coach.closed) 0.56f else 1f)
                .clearAndSetSemantics { contentDescription = a11y },
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(2.dp),
    ) {
        // Platform sector(s) above the coach box — never translated (matches .kj .coach-cell small)
        Text(
            text = sectorText,
            fontSize = 11.5.sp,
            lineHeight = 14.sp,
            fontWeight = FontWeight.SemiBold,
            color = palette.ink2,
            maxLines = 1,
        )

        // Coach car box (matches .kj .coach-cell b with 1st-class yellow stripe)
        Surface(
            modifier = Modifier.defaultMinSize(minWidth = if (compact) 46.dp else 56.dp),
            shape = RoundedCornerShape(6.dp),
            color = bgColor,
            border = BorderStroke(if (recommended) 2.dp else 1.dp, borderColor),
        ) {
            Column(
                modifier =
                    Modifier.drawBehind {
                            if (topBandColor != null) {
                                drawRect(
                                    color = topBandColor,
                                    topLeft = Offset.Zero,
                                    size = Size(size.width, 3.5.dp.toPx()),
                                )
                            }
                        }
                        .padding(start = 7.dp, end = 7.dp, top = 7.dp, bottom = 5.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(2.dp),
            ) {
                Text(
                    text = mainLabel,
                    fontSize = if (compact) 13.5.sp else 14.5.sp,
                    lineHeight = 18.sp,
                    fontWeight = FontWeight.Bold,
                    color = palette.ink,
                    textDecoration = if (coach.closed) TextDecoration.LineThrough else TextDecoration.None,
                    style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                    maxLines = 1,
                )

                if (coach.number != null) {
                    Text(
                        text = "#${coach.number}",
                        fontSize = 11.sp,
                        lineHeight = 13.sp,
                        color = palette.ink2,
                        style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                        maxLines = 1,
                    )
                }

                val hasIcons =
                    coach.wheelchair ||
                        coach.bike ||
                        coach.family ||
                        coach.stroller ||
                        coach.business ||
                        coach.kind == CoachKind.RESTAURANT ||
                        coach.kind == CoachKind.SLEEPER ||
                        coach.kind == CoachKind.LUGGAGE
                if (hasIcons) {
                    Row(
                        horizontalArrangement = Arrangement.spacedBy(3.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        if (coach.wheelchair) {
                            Icon(
                                Icons.Rounded.Accessible,
                                null,
                                tint = palette.accessibleOk,
                                modifier = Modifier.size(13.dp),
                            )
                        }
                        if (coach.bike) {
                            Icon(
                                Icons.Rounded.DirectionsBike,
                                null,
                                tint = palette.ink2,
                                modifier = Modifier.size(13.dp),
                            )
                        }
                        if (coach.family) {
                            Icon(
                                Icons.Rounded.FamilyRestroom,
                                null,
                                tint = palette.ink2,
                                modifier = Modifier.size(13.dp),
                            )
                        }
                        if (coach.stroller) {
                            Icon(
                                Icons.Rounded.ChildFriendly,
                                null,
                                tint = palette.ink2,
                                modifier = Modifier.size(13.dp),
                            )
                        }
                        if (coach.business) {
                            Icon(Icons.Rounded.Work, null, tint = palette.ink2, modifier = Modifier.size(13.dp))
                        }
                        if (coach.kind == CoachKind.RESTAURANT) {
                            Icon(
                                Icons.Rounded.Restaurant,
                                null,
                                tint = palette.diningBand,
                                modifier = Modifier.size(13.dp),
                            )
                        }
                        if (coach.kind == CoachKind.SLEEPER) {
                            Icon(Icons.Rounded.Hotel, null, tint = palette.ink2, modifier = Modifier.size(13.dp))
                        }
                        if (coach.kind == CoachKind.LUGGAGE) {
                            Icon(Icons.Rounded.Luggage, null, tint = palette.ink2, modifier = Modifier.size(13.dp))
                        }
                    }
                }
            }
        }

        // Caption below coach box: Business / Closed / Open to all / split destination
        when {
            coach.closed ->
                Text(
                    text = closedWord,
                    fontSize = 11.sp,
                    lineHeight = 14.sp,
                    fontWeight = FontWeight.Medium,
                    color = palette.alert,
                    maxLines = 1,
                )
            coach.declassed ->
                Text(
                    text = openToAllWord,
                    fontSize = 11.sp,
                    lineHeight = 14.sp,
                    fontWeight = FontWeight.Medium,
                    color = palette.accessibleOk,
                    maxLines = 1,
                )
            coach.business ->
                Text(
                    text = businessWord,
                    fontSize = 11.sp,
                    lineHeight = 14.sp,
                    color = palette.ink2,
                    maxLines = 1,
                )
            !coach.goesTo.isNullOrBlank() ->
                Text(
                    text = coach.goesTo,
                    fontSize = 11.sp,
                    lineHeight = 14.sp,
                    color = palette.ink2,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
        }
    }
}
