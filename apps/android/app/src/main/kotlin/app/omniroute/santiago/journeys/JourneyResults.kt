package app.omniroute.santiago.journeys

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.snap
import androidx.compose.animation.core.tween
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.AlignmentLine
import androidx.compose.ui.layout.FirstBaseline
import androidx.compose.ui.layout.LastBaseline
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.layout.MeasurePolicy
import androidx.compose.ui.layout.Placeable
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.constrainHeight
import androidx.compose.ui.unit.constrainWidth
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.i18n.instructionText
import app.omniroute.santiago.i18n.languageTagOf
import app.omniroute.santiago.transfers.directionsUnavailable
import app.omniroute.santiago.transfers.stationWarning
import app.omniroute.santiago.ui.currentTranslationSnapshot
import app.omniroute.santiago.ui.tr
import java.time.LocalDate
import java.time.format.DateTimeFormatter
import kante.v1.AlertKind
import kante.v1.AlertSeverity
import kante.v1.Journey
import kante.v1.PlanResponse
import kotlin.math.roundToInt
import kotlinx.coroutines.delay

private enum class ResultsTab {
    PT,
    WALK,
}

/** The sheet owns its only scrolling container. Paging callbacks receive the cursor unchanged. */
@Composable
fun JourneyResults(
    plan: PlanResponse,
    onSelect: (Journey) -> Unit,
    modifier: Modifier = Modifier,
    selected: Journey? = null,
    onPage: ((String) -> Unit)? = null,
    loading: Boolean = false,
    lessOutside: Boolean = false,
    onLessOutside: ((Boolean) -> Unit)? = null,
    arriveBy: Boolean = false,
    onClose: (() -> Unit)? = null,
    onOnboard: (() -> Unit)? = null,
    from: String = "",
    to: String = "",
    collapsed: Boolean = false,
    onExpand: (() -> Unit)? = null,
    transferMarginS: Int = 0,
    stepFree: Boolean = false,
    onTime: (() -> Unit)? = null,
) {
    val kj = kjColors()
    val shelters = rememberShelters(lessOutside)
    val chosen =
        selected ?: remember(plan, arriveBy, lessOutside, shelters) { preferredJourney(plan, arriveBy, lessOutside) }
    val walk = if (plan.hasWalkOnly()) plan.walkOnly else null
    val rides = plan.journeysList
    val showTabs = walk != null && rides.isNotEmpty()
    val walkIsChosen = walk != null && chosen != null && walk.sameAs(chosen)
    var tab by
        rememberSaveable(plan.from.id, plan.to.id, walk?.id ?: "") {
            mutableStateOf(if (walkIsChosen) ResultsTab.WALK else ResultsTab.PT)
        }
    LaunchedEffect(showTabs, walkIsChosen) {
        if (!showTabs) tab = if (rides.isEmpty() && walk != null) ResultsTab.WALK else ResultsTab.PT
        else if (walkIsChosen) tab = ResultsTab.WALK
    }

    val earlier = onPage != null && plan.earlier.isNotEmpty()
    val later = onPage != null && plan.later.isNotEmpty()
    val now = journeyNow()
    val today = swissDate(now.toInt())

    // Start at a later chosen connection for an "arrive by" search. LazyColumn keeps the visible
    // option anchored by id when earlier connections are prepended, so a refresh doesn't jump.
    val index = rides.indexOfFirst { it.sameAs(chosen) }

    BoxWithConstraints(modifier.fillMaxWidth()) {
        val fontScale = LocalDensity.current.fontScale.coerceAtLeast(1f)
        val allowInlineEarlier =
            !collapsed &&
                !showTabs &&
                tab == ResultsTab.PT &&
                earlier &&
                fontScale < 1.2f &&
                maxWidth >= (if (onTime != null) 400.dp else 360.dp)
        val listEarlier = earlier && !allowInlineEarlier
        val headerItems =
            (if (onLessOutside != null) 1 else 0) + (if (onOnboard != null) 1 else 0) + (if (listEarlier) 1 else 0)
        val state =
            rememberLazyListState(
                initialFirstVisibleItemIndex = if (tab == ResultsTab.PT && index > 1) index + headerItems else 0,
            )
        val showRouteSubtitle = !collapsed && onTime != null && from.isNotBlank() && to.isNotBlank()

        Column(Modifier.fillMaxWidth()) {
            // .sheet-head (.sheet-title: Journeys or PT/Walk tabs + optional inline Earlier + round action buttons)
            Column(
                modifier =
                    Modifier.fillMaxWidth()
                        .padding(
                            start = 16.dp,
                            end = 10.dp,
                            bottom = if (allowInlineEarlier && !showRouteSubtitle) 2.dp else 8.dp,
                        ),
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth().heightIn(min = if (allowInlineEarlier) 48.dp else 40.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    if (walk != null && rides.isNotEmpty()) {
                        val fastestPt = remember(rides) { rides.minOf { shownSeconds(it.dep, it.shownArr) } }
                        ResultsTabBar(
                            active = tab,
                            ptSecs = fastestPt,
                            walkSecs = shownSeconds(walk.dep, walk.arr),
                            onSelect = { tab = it },
                            modifier = Modifier.weight(1f),
                        )
                    } else {
                        Column(
                            Modifier.weight(1f).expandOnTap(collapsed, onExpand).semantics(mergeDescendants = true) {
                                heading()
                            },
                        ) {
                            Text(
                                text = tr("Journeys"),
                                color = kj.ink,
                                fontSize = 18.sp,
                                lineHeight = 24.sp,
                                fontWeight = FontWeight.Bold,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                    }
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(2.dp),
                    ) {
                        if (allowInlineEarlier) {
                            InlineEarlierButton(loading = loading) { onPage?.invoke(plan.earlier) }
                        }
                        if (!collapsed && onTime != null) {
                            KjRoundButton(
                                onClick = onTime,
                                contentDescription = tr("Date and time"),
                                icon = KIcons.Clock,
                            )
                        }
                        if (collapsed && onExpand != null) {
                            KjRoundButton(
                                onClick = onExpand,
                                contentDescription = tr("All journeys"),
                                icon = KIcons.Up,
                            )
                        }
                        if (onClose != null) {
                            KjRoundButton(
                                onClick = onClose,
                                contentDescription = tr("Close journey"),
                                icon = KIcons.Close,
                            )
                        }
                    }
                }
                if (showRouteSubtitle) {
                    Text(
                        text = "$from → $to",
                        modifier = Modifier.fillMaxWidth().padding(top = 2.dp, end = 6.dp),
                        color = kj.ink2,
                        fontSize = 13.sp,
                        lineHeight = 17.sp,
                        fontWeight = FontWeight.Medium,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                if (collapsed && chosen != null) {
                    val chosenStatus =
                        when {
                            chosen.cancelled -> tr("Cancelled")
                            chosen.missed -> tr("Missed connection")
                            chosen.leftOut != null -> tr("No longer stops at") + " " + chosen.leftOut?.second
                            else -> ""
                        }
                    Row(
                        modifier = Modifier.fillMaxWidth().expandOnTap(true, onExpand).padding(top = 2.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        Text(
                            text = swissTime(chosen.dep) + " – " + swissTime(chosen.shownArr),
                            color = if (chosen.cancelled) kj.ink3 else kj.ink,
                            fontSize = 15.sp,
                            lineHeight = 19.sp,
                            fontWeight = FontWeight.Bold,
                            textDecoration = if (chosen.cancelled) TextDecoration.LineThrough else TextDecoration.None,
                            style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                            maxLines = 1,
                        )
                        Text(
                            text = "· " + shownDuration(chosen.dep, chosen.shownArr),
                            color = kj.ink2,
                            fontSize = 14.sp,
                            lineHeight = 18.sp,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        if (chosenStatus.isNotEmpty()) {
                            Text(
                                text = "· $chosenStatus",
                                color = kj.alarm,
                                fontSize = 13.sp,
                                lineHeight = 18.sp,
                                fontWeight = FontWeight.Bold,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                    }
                }
            }

            if (loading && rides.isNotEmpty()) {
                LinearProgressIndicator(
                    modifier = Modifier.fillMaxWidth().height(2.dp),
                    color = kj.ink,
                    trackColor = kj.line,
                )
            }

            // .sheet-body
            LazyColumn(
                state = state,
                modifier = Modifier.fillMaxWidth().weight(1f, fill = false).listWhenExpanded(collapsed),
                contentPadding = PaddingValues(start = 8.dp, end = 8.dp, top = 0.dp, bottom = 16.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                if (onLessOutside != null) {
                    item(key = "less-outside") {
                        LessOutsideToggleChip(
                            checked = lessOutside,
                            enabled = !loading,
                            onCheckedChange = onLessOutside,
                            modifier = Modifier.padding(horizontal = 4.dp),
                        )
                    }
                }
                if (onOnboard != null) {
                    item(key = "onboard") {
                        OnboardCard(onClick = onOnboard)
                    }
                }
                if (tab == ResultsTab.WALK && walk != null) {
                    item(key = "walk-card") {
                        WalkOnlyCard(walk = walk, shown = walk.sameAs(chosen)) { onSelect(walk) }
                    }
                } else {
                    if (listEarlier) {
                        item(key = "earlier") {
                            PageButton(earlier = true, loading = loading) { onPage?.invoke(plan.earlier) }
                        }
                    }
                    if (loading && rides.isEmpty()) {
                        items(4, key = { "skeleton-$it" }) {
                            SkeletonRow()
                        }
                    } else if (rides.isEmpty()) {
                        item(key = "empty") {
                            Surface(
                                shape = RoundedCornerShape(16.dp),
                                color = kj.card,
                                border = BorderStroke(1.dp, kj.line),
                                modifier = Modifier.fillMaxWidth(),
                            ) {
                                Column(
                                    modifier = Modifier.padding(16.dp),
                                    verticalArrangement = Arrangement.spacedBy(10.dp),
                                ) {
                                    Row(
                                        verticalAlignment = Alignment.Top,
                                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                                    ) {
                                        Icon(
                                            KIcons.Info,
                                            contentDescription = null,
                                            modifier = Modifier.padding(top = 2.dp).size(18.dp),
                                            tint = kj.ink2,
                                        )
                                        Text(
                                            text = tr("No public transport connection found for this trip."),
                                            color = kj.ink,
                                            fontSize = 15.sp,
                                            lineHeight = 20.sp,
                                        )
                                    }
                                    if (onTime != null) {
                                        KjPillButton(
                                            onClick = onTime,
                                            containerColor = kj.tonal,
                                            contentColor = kj.ink,
                                            minHeight = 40.dp,
                                        ) {
                                            Icon(
                                                KIcons.Clock,
                                                contentDescription = null,
                                                modifier = Modifier.size(16.dp),
                                            )
                                            Text(tr("Date and time"), fontSize = 14.sp, fontWeight = FontWeight.Bold)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    itemsIndexed(
                        rides,
                        key = { i, item -> "ride:" + item.id.ifBlank { item.rideKey().ifBlank { i.toString() } } },
                    ) { i, item ->
                        val day = swissDate(item.dep)
                        if (i == 0 || swissDate(rides[i - 1].dep) != day) {
                            if (day != today || i > 0) {
                                Row(
                                    modifier =
                                        Modifier.fillMaxWidth()
                                            .padding(
                                                start = 8.dp,
                                                end = 8.dp,
                                                top = if (i == 0) 4.dp else 12.dp,
                                                bottom = 4.dp,
                                            ),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                                ) {
                                    Text(
                                        text = dayLabel(day, today),
                                        modifier = Modifier.semantics { heading() },
                                        color = kj.ink2,
                                        fontSize = 13.5.sp,
                                        lineHeight = 18.sp,
                                        fontWeight = FontWeight.SemiBold,
                                    )
                                    HorizontalDivider(
                                        modifier = Modifier.weight(1f),
                                        thickness = 1.dp,
                                        color = kj.line,
                                    )
                                }
                            }
                        }
                        JourneyOption(
                            item,
                            item.sameAs(chosen),
                            lessOutside,
                            shelters,
                            now,
                            transferMarginS,
                            stepFree,
                        ) {
                            onSelect(item)
                        }
                    }
                    if (later) {
                        item(key = "later") {
                            PageButton(earlier = false, loading = loading) { onPage?.invoke(plan.later) }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun ResultsTabBar(
    active: ResultsTab,
    ptSecs: Int,
    walkSecs: Int,
    onSelect: (ResultsTab) -> Unit,
    modifier: Modifier = Modifier,
) {
    val kj = kjColors()
    Row(
        modifier =
            modifier.drawBehind {
                val h = 1.dp.toPx()
                drawLine(kj.line, Offset(0f, size.height - h / 2f), Offset(size.width, size.height - h / 2f), h)
            },
        horizontalArrangement = Arrangement.spacedBy(4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        ResultsTabButton(
            icon = KIcons.Rail,
            text = duration(ptSecs),
            spoken = tr("Public transport") + ", " + duration(ptSecs),
            isSelected = active == ResultsTab.PT,
            onClick = { onSelect(ResultsTab.PT) },
        )
        ResultsTabButton(
            icon = KIcons.Walk,
            text = duration(walkSecs),
            spoken = tr("On foot") + ", " + duration(walkSecs),
            isSelected = active == ResultsTab.WALK,
            onClick = { onSelect(ResultsTab.WALK) },
        )
    }
}

@Composable
private fun ResultsTabButton(
    icon: ImageVector,
    text: String,
    spoken: String,
    isSelected: Boolean,
    onClick: () -> Unit,
) {
    val kj = kjColors()
    val reduced = reduceJourneyMotion()
    val tint by
        animateColorAsState(
            targetValue = if (isSelected) kj.ink else kj.ink2,
            animationSpec = if (reduced) snap() else tween(180, easing = KjEase),
            label = "tabColor",
        )
    val indicatorAlpha =
        animateFloatAsState(
            targetValue = if (isSelected) 1f else 0f,
            animationSpec = if (reduced) snap() else tween(200, easing = KjEase),
            label = "tabIndicator",
        )
    Box(
        modifier =
            Modifier.heightIn(min = 44.dp)
                .clip(RoundedCornerShape(topStart = 8.dp, topEnd = 8.dp))
                .clickable(role = Role.Tab, onClick = onClick)
                .semantics {
                    selected = isSelected
                    contentDescription = spoken
                },
        contentAlignment = Alignment.Center,
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 10.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Icon(icon, contentDescription = null, modifier = Modifier.size(20.dp), tint = tint)
            Text(
                text = text,
                color = tint,
                fontSize = 14.sp,
                lineHeight = 18.sp,
                fontWeight = if (isSelected) FontWeight.Bold else FontWeight.Medium,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
        Box(
            modifier = Modifier.matchParentSize().padding(horizontal = 12.dp),
            contentAlignment = Alignment.BottomCenter,
        ) {
            Box(
                Modifier.fillMaxWidth()
                    .height(3.dp)
                    .graphicsLayer { alpha = indicatorAlpha.value }
                    .background(kj.ink, RoundedCornerShape(topStart = 3.dp, topEnd = 3.dp)),
            )
        }
    }
}

/** Matches `.chip.toggle` for "Less outside" with thermometer icon and navy active fill. */
@Composable
private fun LessOutsideToggleChip(
    checked: Boolean,
    enabled: Boolean,
    onCheckedChange: (Boolean) -> Unit,
    modifier: Modifier = Modifier,
) {
    val kj = kjColors()
    val reduced = reduceJourneyMotion()
    val bg by
        animateColorAsState(
            targetValue = if (checked) kj.navy else kj.tonal,
            animationSpec = if (reduced) snap() else tween(180, easing = KjEase),
            label = "outsideChipBg",
        )
    val fg by
        animateColorAsState(
            targetValue = if (checked) Color.White else kj.ink,
            animationSpec = if (reduced) snap() else tween(180, easing = KjEase),
            label = "outsideChipFg",
        )
    Box(
        modifier =
            modifier
                .heightIn(min = 44.dp)
                .toggleable(value = checked, enabled = enabled, role = Role.Checkbox, onValueChange = onCheckedChange)
                .alpha(if (enabled) 1f else 0.5f),
        contentAlignment = Alignment.CenterStart,
    ) {
        Row(
            modifier =
                Modifier.heightIn(min = 30.dp)
                    .background(bg, RoundedCornerShape(999.dp))
                    .padding(horizontal = 12.dp, vertical = 5.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(5.dp),
        ) {
            Icon(KIcons.Temp, contentDescription = null, modifier = Modifier.size(16.dp), tint = fg)
            Text(
                text = tr("Less outside"),
                color = fg,
                fontSize = 13.5.sp,
                lineHeight = 18.sp,
                fontWeight = FontWeight.SemiBold,
                maxLines = 1,
            )
        }
    }
}

/** Matches `.kj .obcard` + `.ob-ask` ("Already on board?"). */
@Composable
private fun OnboardCard(onClick: () -> Unit, modifier: Modifier = Modifier) {
    val kj = kjColors()
    Surface(
        onClick = onClick,
        shape = RoundedCornerShape(16.dp),
        color = kj.card,
        border = BorderStroke(1.dp, kj.line),
        modifier = modifier.fillMaxWidth(),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth().heightIn(min = 56.dp).padding(horizontal = 16.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Box(
                modifier = Modifier.size(36.dp).background(kj.tonal, CircleShape),
                contentAlignment = Alignment.Center,
            ) {
                Icon(KIcons.Tram, contentDescription = null, modifier = Modifier.size(20.dp), tint = kj.ink)
            }
            Column(Modifier.weight(1f)) {
                Text(
                    text = tr("Already on board?"),
                    color = kj.ink,
                    fontSize = 16.sp,
                    lineHeight = 20.sp,
                    fontWeight = FontWeight.Bold,
                )
                Text(
                    text = tr("Find your vehicle and where to get off"),
                    color = kj.ink2,
                    fontSize = 14.sp,
                    lineHeight = 18.sp,
                )
            }
            Icon(KIcons.Right, contentDescription = null, modifier = Modifier.size(16.dp), tint = kj.ink2)
        }
    }
}

/** Matches `.kj .walkcard` on the "On foot" tab. */
@Composable
private fun WalkOnlyCard(walk: Journey, shown: Boolean, onClick: () -> Unit) {
    val kj = kjColors()
    val borderColor = if (shown) kj.accentInk.copy(alpha = if (kj.dark) 0.80f else 0.78f) else kj.line
    val cardColor =
        if (shown) {
            if (kj.dark) lerp(kj.card, kj.accentInk, 0.05f) else lerp(kj.surface, kj.accentInk, 0.02f)
        } else {
            kj.card
        }
    val border = BorderStroke(if (shown) 1.5.dp else 1.dp, borderColor)
    Surface(
        onClick = onClick,
        shape = RoundedCornerShape(16.dp),
        color = cardColor,
        border = border,
        modifier = Modifier.fillMaxWidth().semantics { selected = shown },
    ) {
        Column(
            modifier = Modifier.padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Row(
                horizontalArrangement = Arrangement.spacedBy(12.dp),
                verticalAlignment = Alignment.Bottom,
            ) {
                Text(
                    text = shownDuration(walk.dep, walk.arr),
                    modifier = Modifier.alignByBaseline(),
                    color = kj.ink,
                    fontSize = 30.sp,
                    lineHeight = 33.sp,
                    fontWeight = FontWeight.Bold,
                )
                if (walk.walkM > 0) {
                    Text(
                        text = distance(walk.walkM),
                        modifier = Modifier.alignByBaseline(),
                        color = kj.ink,
                        fontSize = 16.sp,
                        lineHeight = 20.sp,
                    )
                }
            }
            Text(
                text = swissTime(walk.dep) + " – " + swissTime(walk.arr),
                color = kj.ink2,
                fontSize = 14.sp,
                lineHeight = 18.sp,
                style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
            )
            Row(
                modifier = Modifier.padding(top = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Text(
                    text = tr("Walking directions"),
                    color = kj.ink,
                    fontSize = 16.sp,
                    lineHeight = 20.sp,
                    fontWeight = FontWeight.Bold,
                )
                Icon(KIcons.Right, contentDescription = null, modifier = Modifier.size(16.dp), tint = kj.ink)
            }
        }
    }
}

/** Keep the close button in place while the first answer or retry is in flight. */
@Composable
internal fun JourneyStatusHeader(destination: String, loading: Boolean, onClose: () -> Unit) {
    val kj = kjColors()
    Row(
        Modifier.fillMaxWidth().padding(start = 16.dp, end = 10.dp, bottom = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Text(
            destination.ifBlank { tr("Journeys") },
            Modifier.weight(1f).semantics { heading() },
            fontWeight = FontWeight.Bold,
            fontSize = 18.sp,
            lineHeight = 24.sp,
            color = kj.ink,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
        KjRoundButton(onClick = onClose, contentDescription = tr("Close journey"), icon = KIcons.Close)
    }
    if (loading) {
        Text(
            tr("Finding connections…"),
            Modifier.padding(start = 16.dp, end = 16.dp, bottom = 10.dp).semantics {
                liveRegion = LiveRegionMode.Polite
            },
            fontSize = 15.sp,
            lineHeight = 20.sp,
            color = kj.ink2,
        )
        Column(Modifier.padding(horizontal = 8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            repeat(4) { SkeletonRow() }
        }
    }
}

@Composable
private fun SkeletonRow() {
    val kj = kjColors()
    val shift =
        if (reduceJourneyMotion()) null
        else {
            rememberInfiniteTransition(label = "skeleton")
                .animateFloat(
                    initialValue = -1f,
                    targetValue = 1f,
                    animationSpec = infiniteRepeatable(tween(1400, easing = LinearEasing), RepeatMode.Restart),
                    label = "shimmer",
                )
        }
    Surface(
        shape = RoundedCornerShape(16.dp),
        color = kj.card,
        border = BorderStroke(1.dp, kj.line),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Box(
            Modifier.fillMaxWidth()
                .drawWithCache {
                    val sheen =
                        Brush.horizontalGradient(
                            listOf(Color.Transparent, kj.tonal2.copy(alpha = 0.45f), Color.Transparent),
                        )
                    onDrawBehind {
                        if (shift != null) translate(left = shift.value * size.width) { drawRect(sheen) }
                    }
                }
                .padding(16.dp),
        ) {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        Box(Modifier.size(width = 44.dp, height = 20.dp).background(kj.tonal, RoundedCornerShape(4.dp)))
                        Box(Modifier.size(width = 36.dp, height = 20.dp).background(kj.tonal, RoundedCornerShape(4.dp)))
                    }
                    Box(Modifier.size(width = 52.dp, height = 18.dp).background(kj.tonal, RoundedCornerShape(4.dp)))
                }
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    Box(Modifier.size(width = 50.dp, height = 20.dp).background(kj.tonal, RoundedCornerShape(4.dp)))
                    Box(Modifier.weight(1f).height(6.dp).background(kj.tonal, RoundedCornerShape(3.dp)))
                    Box(Modifier.size(width = 50.dp, height = 20.dp).background(kj.tonal, RoundedCornerShape(4.dp)))
                }
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Box(Modifier.size(width = 110.dp, height = 16.dp).background(kj.tonal, RoundedCornerShape(4.dp)))
                    Box(Modifier.size(width = 76.dp, height = 16.dp).background(kj.tonal, RoundedCornerShape(4.dp)))
                }
            }
        }
    }
}

@Composable
internal fun dayLabel(day: LocalDate, today: LocalDate): String {
    return when (day) {
        today -> tr("Today")
        today.plusDays(1) -> tr("Tomorrow")
        today.minusDays(1) -> tr("Yesterday")
        else ->
            day.format(
                DateTimeFormatter.ofPattern(
                    if (day.year == today.year) "EEE d MMM" else "EEE d MMM yyyy",
                    java.util.Locale.forLanguageTag(languageTagOf(currentTranslationSnapshot().language)),
                ),
            )
    }
}

/** Compact inline "Earlier" pill for the Journeys header bar; keeps a 48dp touch target. */
@Composable
private fun InlineEarlierButton(loading: Boolean, onClick: () -> Unit) {
    val kj = kjColors()
    Box(
        modifier =
            Modifier.heightIn(min = 48.dp)
                .clip(RoundedCornerShape(24.dp))
                .clickable(enabled = !loading, role = Role.Button, onClick = onClick)
                .alpha(if (loading) 0.4f else 1f),
        contentAlignment = Alignment.Center,
    ) {
        Row(
            modifier =
                Modifier.heightIn(min = 32.dp)
                    .border(1.dp, kj.tonal2, RoundedCornerShape(16.dp))
                    .padding(horizontal = 10.dp, vertical = 5.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            Icon(
                imageVector = KIcons.Up,
                contentDescription = null,
                modifier = Modifier.size(15.dp),
                tint = if (loading) kj.ink3 else kj.ink,
            )
            Text(
                text = tr("Earlier"),
                color = if (loading) kj.ink3 else kj.ink,
                fontSize = 13.5.sp,
                lineHeight = 17.sp,
                fontWeight = FontWeight.Bold,
                maxLines = 1,
            )
        }
    }
}

/** Matches `.kj .more` (44dp full-width pill outline button). */
@Composable
private fun PageButton(earlier: Boolean, loading: Boolean, onClick: () -> Unit) {
    val kj = kjColors()
    KjPillButton(
        onClick = onClick,
        enabled = !loading,
        modifier = Modifier.fillMaxWidth(),
        containerColor = Color.Transparent,
        contentColor = if (loading) kj.ink3 else kj.ink,
        border = BorderStroke(1.dp, kj.tonal2),
    ) {
        Icon(if (earlier) KIcons.Up else KIcons.Down, contentDescription = null, modifier = Modifier.size(16.dp))
        Text(
            text = tr(if (earlier) "Earlier" else "Later"),
            fontSize = 14.sp,
            lineHeight = 18.sp,
            fontWeight = FontWeight.Bold,
        )
    }
}

@Composable
internal fun departureMessage(journey: Journey, now: Long): String {
    val leg = journey.legsList.firstOrNull() ?: return ""
    if (leg.hasRide() && leg.ride.onboard) return tr("On board")
    if (journey.cancelled) return tr("Cancelled")
    if (leg.hasWalk() && leg.walk.directionsUnavailable) return ""
    val walk = leg.hasWalk()
    val departure = if (leg.hasRide()) leg.ride.from.departure ?: journey.dep else journey.dep
    val seconds = departure - now
    return when {
        seconds < -45 -> phrase("Left {1} ago", duration((-seconds).toInt()))
        seconds < 60 -> tr(if (walk) "Leave now" else "Leaves now")
        seconds < 3600 -> phrase(if (walk) "Leave in {1} min" else "Leaves in {1} min", seconds / 60)
        else -> ""
    }
}

@Composable
private fun JourneyOption(
    journey: Journey,
    shown: Boolean,
    lessOutside: Boolean,
    shelters: Map<String, Shelter>?,
    now: Long,
    transferMarginS: Int,
    stepFree: Boolean,
    onClick: () -> Unit,
) {
    val kj = kjColors()
    val reduced = reduceJourneyMotion()
    val parts = remember(journey) { journey.parts() }
    val rides = remember(parts) { parts.filterIsInstance<Part.Ride>() }
    val first = rides.firstOrNull()
    val changes = remember(parts) { transfers(parts) }
    val outside = remember(journey, lessOutside, shelters) { journeyExposure(journey, lessOutside, shelters) }
    val longWalkLegs =
        remember(journey) {
            journey.alertsList
                .filter { it.kind == AlertKind.ALERT_KIND_LONG_WALK && it.hasLeg() }
                .mapTo(hashSetOf()) { it.leg }
        }

    val aboard = journey.legsList.firstOrNull()?.let { it.hasRide() && it.ride.onboard } == true
    val firstDep =
        journey.legsList.firstOrNull()?.let {
            if (it.hasRide()) it.ride.from.departure ?: journey.dep else journey.dep
        } ?: journey.dep
    val gone = !aboard && (firstDep - now) < -45
    val delay = journey.startDelay()
    val leftOut = journey.leftOut

    val changeLevel =
        when {
            journey.missed || changes.any { it.missed } -> SpareLevel.MISSED
            // (the engine also tells, as information, of a change that is only shorter than the official time)
            changes.any { !it.missingPath && it.spare < maxOf(120, transferMarginS) } ||
                journey.alertsList.any {
                    it.kind == AlertKind.ALERT_KIND_TIGHT_CHANGE &&
                        it.severityValue >= AlertSeverity.ALERT_SEVERITY_WARNING_VALUE
                } -> SpareLevel.TIGHT
            else -> SpareLevel.OK
        }
    // Nobody is to set out on a trip that cannot be made: only that it has left is still said of it
    val lost = !journey.cancelled && !aboard && !gone && (leftOut != null || changeLevel == SpareLevel.MISSED)
    val active = if (lost) "" else departureMessage(journey, now)
    val warning =
        when (changeLevel) {
            SpareLevel.MISSED -> tr("Missed connection")
            SpareLevel.TIGHT -> tr("Tight connection")
            SpareLevel.OK -> ""
        }
    val alert = remember(journey) { journey.rowAlert(first?.index) }
    val access = remember(parts, stepFree) { if (stepFree) parts.accessNotice() else null }

    val cancelled = journey.cancelled && !aboard
    val disrupted = cancelled || changeLevel == SpareLevel.MISSED
    val borderTarget =
        when {
            shown && disrupted -> kj.alarm.copy(alpha = if (kj.dark) 0.85f else 0.82f)
            shown -> kj.accentInk.copy(alpha = if (kj.dark) 0.80f else 0.78f)
            disrupted -> kj.alarm.copy(alpha = 0.45f)
            else -> kj.line
        }
    val cardTarget =
        when {
            shown && !disrupted ->
                if (kj.dark) lerp(kj.card, kj.accentInk, 0.05f) else lerp(kj.surface, kj.accentInk, 0.02f)
            else -> kj.card
        }
    val borderColor by
        animateColorAsState(
            targetValue = borderTarget,
            animationSpec = if (reduced) snap() else tween(180, easing = KjEase),
            label = "jrowBorder",
        )
    val cardColor by
        animateColorAsState(
            targetValue = cardTarget,
            animationSpec = if (reduced) snap() else tween(180, easing = KjEase),
            label = "jrowCard",
        )
    val fontScale = LocalDensity.current.fontScale.coerceAtLeast(1f)
    val timeW = (52f * fontScale).dp.coerceAtMost(100.dp)
    val colGap = (12f * fontScale).dp.coerceAtMost(20.dp)
    val largeOrRtl = isLargeTextOrRtl()
    val timeDecoration = if (cancelled) TextDecoration.LineThrough else TextDecoration.None
    val timeColor = if (cancelled) kj.ink3 else kj.ink

    Surface(
        onClick = onClick,
        shape = RoundedCornerShape(16.dp),
        color = cardColor,
        border = BorderStroke(if (shown) 1.5.dp else 1.dp, borderColor),
        modifier = Modifier.fillMaxWidth().alpha(if (gone) 0.68f else 1f).semantics { selected = shown },
    ) {
        Column(
            modifier = Modifier.padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            // Line 1 (.jrow-l1): leg chain + duration
            Row(
                modifier = Modifier.fillMaxWidth().heightIn(min = 20.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                PartChain(parts, Modifier.weight(1f), longWalkLegs = longWalkLegs, fadeWidth = 16.dp)
                Text(
                    text = shownDuration(journey.dep, journey.shownArr),
                    color = if (cancelled) kj.ink3 else kj.ink2,
                    fontSize = 15.sp,
                    lineHeight = 20.sp,
                    fontWeight = FontWeight.SemiBold,
                    style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                    maxLines = 1,
                )
            }

            // Line 2 (.jrow-l2): start time · RouteBar · end time
            Row(
                modifier = Modifier.fillMaxWidth().heightIn(min = 22.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(colGap),
            ) {
                Text(
                    text = swissTime(journey.dep),
                    modifier = Modifier.widthIn(min = timeW),
                    color = timeColor,
                    fontSize = 18.sp,
                    lineHeight = 22.sp,
                    fontWeight = FontWeight.Bold,
                    letterSpacing = (-0.2).sp,
                    textDecoration = timeDecoration,
                    style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                    maxLines = 1,
                )
                RouteBar(
                    journey = journey,
                    rides = rides,
                    outside = outside,
                    modifier = Modifier.weight(1f),
                    changes = changes,
                    transferMarginS = transferMarginS,
                    cancelled = cancelled,
                    ringSurface = cardColor,
                )
                val nights = swissDate(journey.shownArr).toEpochDay() - swissDate(journey.dep).toEpochDay()
                Row(
                    modifier = Modifier.widthIn(min = timeW),
                    horizontalArrangement = Arrangement.End,
                    verticalAlignment = Alignment.Bottom,
                ) {
                    Text(
                        text = swissTime(journey.shownArr),
                        color = timeColor,
                        fontSize = 18.sp,
                        lineHeight = 22.sp,
                        fontWeight = FontWeight.Bold,
                        letterSpacing = (-0.2).sp,
                        textDecoration = timeDecoration,
                        textAlign = TextAlign.End,
                        style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                        maxLines = 1,
                    )
                    if (nights > 0) {
                        Text(
                            text = "+$nights",
                            modifier = Modifier.padding(start = 2.dp),
                            color = kj.ink2,
                            fontSize = 11.sp,
                            fontWeight = FontWeight.SemiBold,
                            maxLines = 1,
                        )
                    }
                }
            }

            // Line 3 (.jrow-l3): platform · countdown/status · delay · changes summary
            val actColor =
                when {
                    cancelled -> kj.alarm
                    gone -> kj.ink3
                    aboard -> kj.ok
                    delay != null && delay > 0 -> kj.alarm
                    delay != null -> kj.ok
                    else -> kj.ink
                }
            val actWeight = if (gone) FontWeight.Normal else FontWeight.Bold
            val chgText =
                if (first == null) {
                    listOf(if (journey.walkM > 0) distance(journey.walkM) else "", tr("On foot"))
                        .filter { it.isNotBlank() }
                        .joinToString(" · ")
                } else {
                    val status = if (warning.isEmpty()) "" else "$warning · "
                    val gap =
                        changes
                            .minOfOrNull { it.gap }
                            ?.let {
                                if (it <= 0 || changeLevel == SpareLevel.MISSED) ""
                                else " · " + (if (changes.size > 1) "≥ " else "") + exactDuration(it)
                            }
                            .orEmpty()
                    // (when the first train leaves, where one walks to it: the time on the left is when to set out)
                    val boards =
                        first.from.departure
                            ?.takeIf { !cancelled && journey.getLegs(0).hasWalk() }
                            ?.let { " · " + phrase("Board {1}", swissTime(it)) }
                            .orEmpty()
                    status + changeLabel(rides.size - 1) + gap + boards
                }
            val chgColor =
                when (changeLevel) {
                    SpareLevel.MISSED -> kj.alarm
                    SpareLevel.TIGHT -> kj.warn
                    SpareLevel.OK -> kj.ink2
                }
            val chgWeight = if (changeLevel == SpareLevel.OK) FontWeight.Normal else FontWeight.Bold
            val platCall = first?.from?.takeIf { !cancelled && it.quay.label.isNotBlank() }
            // Preserve live delay visibility even when departure is > 60 min away (when `active` is empty).
            val delayMin = if (!gone && !journey.cancelled && delay != null && delay != 0) delay else null

            JourneyMetaLine(
                timeW = timeW,
                colGap = colGap,
                hasPlat = platCall != null,
                hasAct = active.isNotEmpty(),
                hasDelay = delayMin != null,
                modifier = Modifier.fillMaxWidth(),
            ) {
                if (platCall != null) {
                    PlatformBadge(platCall, long = false, bold = false, fontSize = 14.sp)
                }
                if (active.isNotEmpty()) {
                    if (cancelled || aboard) {
                        val pillBg = if (cancelled) kj.alarmBg else kj.okBg
                        Box(
                            modifier =
                                Modifier.background(pillBg, RoundedCornerShape(6.dp))
                                    .padding(horizontal = 6.dp, vertical = 1.5.dp),
                        ) {
                            Text(
                                text = active,
                                color = actColor,
                                fontSize = 13.5.sp,
                                lineHeight = 18.sp,
                                fontWeight = FontWeight.Bold,
                            )
                        }
                    } else {
                        Text(
                            text = active,
                            color = actColor,
                            fontSize = 14.sp,
                            lineHeight = 18.sp,
                            fontWeight = actWeight,
                        )
                    }
                }
                if (delayMin != null) {
                    DelayBadge(delayMin, fontSize = 13.sp)
                }
                Text(
                    text = chgText,
                    color = chgColor,
                    fontSize = 14.sp,
                    lineHeight = 18.sp,
                    fontWeight = chgWeight,
                )
            }

            // Line 4 (.jrow-alert): a stop left out, long walk, engine alert (never truncate severe disruptions),
            // step-free access notice
            if (leftOut != null && !cancelled)
                KjNoticeBanner(tr("No longer stops at") + " " + leftOut.second, severe = true)
            if (journey.longWalk) {
                Notice(tr("Longer than your maximum walk"), maxLines = if (largeOrRtl) 3 else 2)
            }
            if (alert != null) {
                if (alert.severity == AlertSeverity.ALERT_SEVERITY_SEVERE) {
                    KjNoticeBanner(instructionText(alert.text), severe = true)
                } else {
                    Notice(
                        instructionText(alert.text),
                        severe = false,
                        maxLines = if (largeOrRtl) 4 else 3,
                    )
                }
            }
            if (access != null && !(access.issue.uncertain && alert?.stationWarning == true)) {
                val message =
                    listOf(tr(access.issue.message), access.stop).filter { it.isNotBlank() }.joinToString(" · ")
                if (access.issue.severe) {
                    KjNoticeBanner(message, severe = true)
                } else {
                    Notice(message, severe = false, maxLines = if (largeOrRtl) 4 else 2)
                }
            }

            // Line 5 (.jrow-out): "Less outside" exposure minutes with thermometer icon
            if (outside != null) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Icon(KIcons.Temp, contentDescription = null, modifier = Modifier.size(15.dp), tint = kj.outInk)
                    Text(
                        text = phrase("{1} min outside", (outside.seconds / 60).roundToInt()),
                        color = kj.outInk,
                        fontSize = 14.sp,
                        lineHeight = 18.sp,
                        fontWeight = FontWeight.SemiBold,
                    )
                }
            }
        }
    }
}

/**
 * The shelter table while less outside is on, or null until it is read. Asks for it, and after a failed read asks again
 * once the cooldown is over, so a cold restored journey gets its roofs once they come.
 */
@Composable
internal fun rememberShelters(lessOutside: Boolean): Map<String, Shelter>? {
    val load by JourneyData.shelterLoad.collectAsState()
    LaunchedEffect(lessOutside, load) {
        if (!lessOutside) return@LaunchedEffect
        (load as? ShelterLoad.Failed)?.let { delay(maxOf(0L, it.retryAt - JourneyData.clock())) }
        JourneyData.ensureShelters()
    }
    return if (lessOutside) (load as? ShelterLoad.Ready)?.shelters else null
}

/** Minutes outside to show, or null when they are not known: never every minute counted as open. */
internal fun journeyExposure(journey: Journey, lessOutside: Boolean, shelters: Map<String, Shelter>?): Exposure? =
    if (lessOutside && shelters != null && !journey.unknownWalk) exposure(journey, shelters) else null

private fun Placeable.isMultiLine(): Boolean {
    val first = get(FirstBaseline)
    val last = get(LastBaseline)
    return first != AlignmentLine.Unspecified && last != AlignmentLine.Unspecified && first != last
}

/**
 * Responsive `.jrow-l3` layout: preserves the compact single-line alignment (platform at start, departure urgency/delay
 * aligned under the route bar, transfer detail flush at end) when all parts fit without clipping, and breaks cleanly
 * across lines when needed so platform, delay, urgency, and exact transfer minutes are never truncated or dropped.
 */
@Composable
private fun JourneyMetaLine(
    timeW: Dp,
    colGap: Dp,
    hasPlat: Boolean,
    hasAct: Boolean,
    hasDelay: Boolean,
    modifier: Modifier = Modifier,
    content: @Composable () -> Unit,
) {
    val measurePolicy =
        remember(timeW, colGap, hasPlat, hasAct, hasDelay) {
            MeasurePolicy { measurables, constraints ->
                val maxW = constraints.maxWidth
                val bounded = constraints.hasBoundedWidth
                val childConstraints =
                    Constraints(
                        minWidth = 0,
                        maxWidth = maxW,
                        minHeight = 0,
                        maxHeight = Constraints.Infinity,
                    )

                var idx = 0
                val plat = if (hasPlat) measurables.getOrNull(idx++)?.measure(childConstraints) else null
                val act = if (hasAct) measurables.getOrNull(idx++)?.measure(childConstraints) else null
                val delay = if (hasDelay) measurables.getOrNull(idx++)?.measure(childConstraints) else null
                val chg = measurables.getOrNull(idx)?.measure(childConstraints)

                val timeWPx = timeW.roundToPx()
                val colGapPx = colGap.roundToPx()
                val midGapPx = 8.dp.roundToPx()
                val delayGapPx = 6.dp.roundToPx()
                val lineGapPx = 4.dp.roundToPx()
                val minRowHPx = 22.dp.roundToPx()

                val platColW =
                    if (plat != null) {
                        val base = maxOf(plat.width, timeWPx)
                        if (bounded) base.coerceAtMost(maxW) else base
                    } else {
                        0
                    }
                val actMultiLine = act != null && act.isMultiLine()
                val chgMultiLine = chg != null && chg.isMultiLine()
                val delayJoinsAct =
                    act != null &&
                        delay != null &&
                        !actMultiLine &&
                        (!bounded || act.width + delayGapPx + delay.width <= maxW)
                val delayFitsInline = delay == null || act == null || delayJoinsAct
                val midUnitW =
                    when {
                        act != null && delayJoinsAct && delay != null -> act.width + delayGapPx + delay.width
                        act != null -> act.width
                        delay != null -> delay.width
                        else -> 0
                    }
                val hasMid = act != null || delay != null

                val leftW =
                    when {
                        plat != null && hasMid -> platColW + colGapPx + midUnitW
                        plat != null -> platColW
                        hasMid -> midUnitW
                        else -> 0
                    }
                val gapBeforeChg =
                    when {
                        chg == null || leftW == 0 -> 0
                        !hasMid -> colGapPx
                        else -> midGapPx
                    }
                val singleLineW = if (chg != null) leftW + gapBeforeChg + chg.width else leftW
                val fitsOneLine = !actMultiLine && !chgMultiLine && delayFitsInline && (!bounded || singleLineW <= maxW)

                if (fitsOneLine) {
                    val layoutW =
                        if (bounded) constraints.constrainWidth(maxW) else constraints.constrainWidth(singleLineW)
                    val rowH =
                        maxOf(
                            maxOf(minRowHPx, plat?.height ?: 0, act?.height ?: 0),
                            maxOf(delay?.height ?: 0, chg?.height ?: 0),
                        )
                    val layoutH = constraints.constrainHeight(rowH)
                    return@MeasurePolicy layout(layoutW, layoutH) {
                        plat?.placeRelative(0, (rowH - plat.height) / 2)
                        val midX = if (plat != null) platColW + colGapPx else 0
                        if (act != null) {
                            act.placeRelative(midX, (rowH - act.height) / 2)
                            delay?.placeRelative(midX + act.width + delayGapPx, (rowH - delay.height) / 2)
                        } else if (delay != null) {
                            delay.placeRelative(midX, (rowH - delay.height) / 2)
                        }
                        if (chg != null) {
                            val minChgX = if (leftW > 0) leftW + gapBeforeChg else 0
                            val chgX = (layoutW - chg.width).coerceAtLeast(minChgX)
                            chg.placeRelative(chgX, (rowH - chg.height) / 2)
                        }
                    }
                }

                val midJoinsPlat =
                    plat != null &&
                        hasMid &&
                        !actMultiLine &&
                        delayFitsInline &&
                        (!bounded || platColW + colGapPx + midUnitW <= maxW)
                val chgJoinsMid =
                    !midJoinsPlat &&
                        hasMid &&
                        chg != null &&
                        !actMultiLine &&
                        !chgMultiLine &&
                        delayFitsInline &&
                        (!bounded || midUnitW + midGapPx + chg.width <= maxW)

                var platX = 0
                var platY = 0
                var actX = 0
                var actY = 0
                var delayX = 0
                var delayY = 0
                var chgX = 0
                var chgY = 0
                var curY = 0
                var maxLineW = 0
                val boundedW = if (bounded) constraints.constrainWidth(maxW) else 0

                if (midJoinsPlat && plat != null) {
                    val rowH = maxOf(maxOf(minRowHPx, plat.height), maxOf(act?.height ?: 0, delay?.height ?: 0))
                    platX = 0
                    platY = (rowH - plat.height) / 2
                    val midX = platColW + colGapPx
                    if (act != null) {
                        actX = midX
                        actY = (rowH - act.height) / 2
                        if (delay != null) {
                            delayX = actX + act.width + delayGapPx
                            delayY = (rowH - delay.height) / 2
                        }
                    } else if (delay != null) {
                        delayX = midX
                        delayY = (rowH - delay.height) / 2
                    }
                    maxLineW = maxOf(maxLineW, platColW + colGapPx + midUnitW)
                    curY = rowH + lineGapPx
                } else {
                    if (plat != null) {
                        val rowH = maxOf(minRowHPx, plat.height)
                        platX = 0
                        platY = (rowH - plat.height) / 2
                        maxLineW = maxOf(maxLineW, plat.width)
                        curY = rowH + lineGapPx
                    }
                    if (hasMid) {
                        val rowMinH = if (curY == 0) minRowHPx else 0
                        if (chgJoinsMid && chg != null) {
                            val rowH = maxOf(maxOf(rowMinH, act?.height ?: 0), maxOf(delay?.height ?: 0, chg.height))
                            if (act != null) {
                                actX = 0
                                actY = curY + (rowH - act.height) / 2
                                if (delay != null) {
                                    delayX = act.width + delayGapPx
                                    delayY = curY + (rowH - delay.height) / 2
                                }
                            } else if (delay != null) {
                                delayX = 0
                                delayY = curY + (rowH - delay.height) / 2
                            }
                            val targetW = if (bounded) boundedW else midUnitW + midGapPx + chg.width
                            chgX = (targetW - chg.width).coerceAtLeast(midUnitW + midGapPx)
                            chgY = curY + (rowH - chg.height) / 2
                            maxLineW = maxOf(maxLineW, midUnitW + midGapPx + chg.width)
                            curY += rowH + lineGapPx
                        } else if (act != null && delayJoinsAct && delay != null) {
                            val rowH = maxOf(rowMinH, act.height, delay.height)
                            actX = 0
                            actY = curY + (rowH - act.height) / 2
                            delayX = act.width + delayGapPx
                            delayY = curY + (rowH - delay.height) / 2
                            maxLineW = maxOf(maxLineW, midUnitW)
                            curY += rowH + lineGapPx
                        } else if (act != null) {
                            val rowH = maxOf(rowMinH, act.height)
                            actX = 0
                            actY = curY + (rowH - act.height) / 2
                            maxLineW = maxOf(maxLineW, act.width)
                            curY += rowH + lineGapPx
                            if (delay != null) {
                                delayX = 0
                                delayY = curY
                                maxLineW = maxOf(maxLineW, delay.width)
                                curY += delay.height + lineGapPx
                            }
                        } else if (delay != null) {
                            val rowH = maxOf(rowMinH, delay.height)
                            delayX = 0
                            delayY = curY + (rowH - delay.height) / 2
                            maxLineW = maxOf(maxLineW, delay.width)
                            curY += rowH + lineGapPx
                        }
                    }
                }

                if (chg != null && !chgJoinsMid) {
                    chgX = 0
                    chgY = curY
                    maxLineW = maxOf(maxLineW, chg.width)
                    curY += chg.height
                } else if (curY > 0) {
                    curY -= lineGapPx
                }

                val finalW = if (bounded) boundedW else constraints.constrainWidth(maxLineW)
                val finalH = constraints.constrainHeight(maxOf(minRowHPx, curY))
                layout(finalW, finalH) {
                    plat?.placeRelative(platX, platY)
                    act?.placeRelative(actX, actY)
                    delay?.placeRelative(delayX, delayY)
                    chg?.placeRelative(chgX, chgY)
                }
            }
        }
    Layout(content = content, modifier = modifier, measurePolicy = measurePolicy)
}
