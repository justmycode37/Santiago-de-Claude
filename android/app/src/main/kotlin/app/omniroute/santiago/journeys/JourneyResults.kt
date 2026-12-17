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
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Tune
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
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.i18n.instructionText
import app.omniroute.santiago.i18n.languageTagOf
import app.omniroute.santiago.transfers.directionsUnavailable
import app.omniroute.santiago.transfers.stationWarning
import app.omniroute.santiago.ui.currentTranslationSnapshot
import app.omniroute.santiago.ui.tr
import kante.v1.AlertKind
import kante.v1.AlertSeverity
import kante.v1.Journey
import kante.v1.PlanResponse
import kotlinx.coroutines.delay
import java.time.LocalDate
import java.time.format.DateTimeFormatter
import kotlin.math.roundToInt

private enum class ResultsTab { PT, WALK }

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
    onFilters: (() -> Unit)? = null,
    onCollapse: (() -> Unit)? = null,
    collapsed: Boolean = false,
    onExpand: (() -> Unit)? = null,
    transferMarginS: Int = 0,
    stepFree: Boolean = false,
    onTime: (() -> Unit)? = null,
) {
    val kj = kjColors()
    val shelters = rememberShelters(lessOutside)
    val chosen = selected ?: remember(plan, arriveBy, lessOutside, shelters) { preferredJourney(plan, arriveBy, lessOutside) }
    val walk = if (plan.hasWalkOnly()) plan.walkOnly else null
    val rides = plan.journeysList
    val showTabs = walk != null && rides.isNotEmpty()
    val walkIsChosen = walk != null && chosen != null && walk.sameAs(chosen)
    var tab by rememberSaveable(plan.from.id, plan.to.id, walk?.id ?: "") {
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
    val headerItems = (if (onLessOutside != null) 1 else 0) + (if (onOnboard != null) 1 else 0) + (if (earlier) 1 else 0)
    val state = rememberLazyListState(
        initialFirstVisibleItemIndex = if (tab == ResultsTab.PT && index > 1) index + headerItems else 0,
    )

    Column(modifier.fillMaxWidth()) {
        // .sheet-head (.sheet-title: Journeys or PT/Walk tabs + round action buttons)
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(start = 16.dp, end = 10.dp, bottom = 8.dp),
        ) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(min = 40.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                if (walk != null && rides.isNotEmpty()) {
                    val fastestPt = remember(rides) { rides.minOf { maxOf(0, it.arr - it.dep) } }
                    ResultsTabBar(
                        active = tab,
                        ptSecs = fastestPt,
                        walkSecs = walk.durationS,
                        onSelect = { tab = it },
                        modifier = Modifier.weight(1f),
                    )
                } else {
                    Column(
                        Modifier
                            .weight(1f)
                            .expandOnTap(collapsed, onExpand)
                            .semantics(mergeDescendants = true) { heading() },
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
                Row(verticalAlignment = Alignment.CenterVertically) {
                    if (!collapsed && onTime != null) {
                        KjRoundButton(
                            onClick = onTime,
                            contentDescription = tr("Date and time"),
                            icon = KIcons.Clock,
                        )
                    }
                    if (!collapsed && onFilters != null) {
                        KjRoundButton(
                            onClick = onFilters,
                            contentDescription = tr("How to travel"),
                            icon = Icons.Default.Tune,
                        )
                    }
                    if (collapsed && onExpand != null) {
                        KjRoundButton(
                            onClick = onExpand,
                            contentDescription = tr("All journeys"),
                            icon = KIcons.Up,
                        )
                    }
                    if (!collapsed && onCollapse != null) {
                        KjRoundButton(
                            onClick = onCollapse,
                            contentDescription = tr("Show on map"),
                            icon = KIcons.Map,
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
            if (collapsed && chosen != null) {
                Text(
                    text = swissTime(chosen.dep) + " – " + swissTime(chosen.arr) + " · " + duration(chosen.durationS),
                    modifier = Modifier
                        .fillMaxWidth()
                        .expandOnTap(true, onExpand)
                        .padding(top = 2.dp),
                    color = kj.ink2,
                    fontSize = 14.sp,
                    lineHeight = 18.sp,
                    style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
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
            modifier = Modifier
                .fillMaxWidth()
                .weight(1f, fill = false)
                .listWhenExpanded(collapsed),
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
                if (earlier) {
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
                        Text(
                            text = tr("No public transport connection found for this trip."),
                            modifier = Modifier.padding(16.dp),
                            color = kj.ink2,
                            fontSize = 15.sp,
                            lineHeight = 20.sp,
                        )
                    }
                }
                itemsIndexed(
                    rides,
                    key = { i, item -> "ride:" + item.id.ifBlank { item.rideKey().ifBlank { i.toString() } } },
                ) { i, item ->
                    val day = swissDate(item.dep)
                    if (i == 0 || swissDate(rides[i - 1].dep) != day) {
                        if (day != today || i > 0) {
                            Text(
                                text = dayLabel(day, today),
                                modifier = Modifier
                                    .padding(start = 8.dp, end = 8.dp, top = if (i == 0) 4.dp else 10.dp, bottom = 6.dp)
                                    .semantics { heading() },
                                color = kj.ink2,
                                fontSize = 14.sp,
                                lineHeight = 18.sp,
                            )
                        }
                    }
                    JourneyOption(item, item.sameAs(chosen), lessOutside, shelters, now, transferMarginS, stepFree) {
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
        modifier = modifier
            .drawBehind {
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
    val tint by animateColorAsState(
        targetValue = if (isSelected) kj.ink else kj.ink2,
        animationSpec = if (reduced) snap() else tween(180, easing = KjEase),
        label = "tabColor",
    )
    val indicatorAlpha by animateFloatAsState(
        targetValue = if (isSelected) 1f else 0f,
        animationSpec = if (reduced) snap() else tween(200, easing = KjEase),
        label = "tabIndicator",
    )
    Box(
        modifier = Modifier
            .heightIn(min = 44.dp)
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
        if (indicatorAlpha > 0f) {
            Box(
                modifier = Modifier
                    .matchParentSize()
                    .padding(horizontal = 12.dp),
                contentAlignment = Alignment.BottomCenter,
            ) {
                Box(
                    Modifier
                        .fillMaxWidth()
                        .height(3.dp)
                        .alpha(indicatorAlpha)
                        .background(kj.ink, RoundedCornerShape(topStart = 3.dp, topEnd = 3.dp)),
                )
            }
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
    val bg by animateColorAsState(
        targetValue = if (checked) kj.navy else kj.tonal,
        animationSpec = if (reduced) snap() else tween(180, easing = KjEase),
        label = "outsideChipBg",
    )
    val fg by animateColorAsState(
        targetValue = if (checked) Color.White else kj.ink,
        animationSpec = if (reduced) snap() else tween(180, easing = KjEase),
        label = "outsideChipFg",
    )
    Box(
        modifier = modifier
            .heightIn(min = 44.dp)
            .toggleable(value = checked, enabled = enabled, role = Role.Checkbox, onValueChange = onCheckedChange)
            .alpha(if (enabled) 1f else 0.5f),
        contentAlignment = Alignment.CenterStart,
    ) {
        Row(
            modifier = Modifier
                .heightIn(min = 30.dp)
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
        modifier = modifier.fillMaxWidth(),
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .heightIn(min = 56.dp)
                .padding(horizontal = 16.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Box(
                modifier = Modifier
                    .size(36.dp)
                    .background(kj.tonal, CircleShape),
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
    val border = if (shown) BorderStroke(2.dp, kj.ink) else null
    Surface(
        onClick = onClick,
        shape = RoundedCornerShape(16.dp),
        color = kj.card,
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
                    text = duration(walk.durationS),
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

@Composable
private fun SkeletonRow() {
    val kj = kjColors()
    val reduced = reduceJourneyMotion()
    val brush = if (reduced) {
        Brush.horizontalGradient(listOf(kj.tonal, kj.tonal))
    } else {
        val transition = rememberInfiniteTransition(label = "skeleton")
        val shift by transition.animateFloat(
            initialValue = -1f,
            targetValue = 2f,
            animationSpec = infiniteRepeatable(tween(1400, easing = LinearEasing), RepeatMode.Restart),
            label = "shimmer",
        )
        Brush.horizontalGradient(
            colors = listOf(kj.tonal, kj.tonal2, kj.tonal),
            startX = shift * 400f,
            endX = (shift + 1f) * 400f,
        )
    }
    Box(
        Modifier
            .fillMaxWidth()
            .height(64.dp)
            .padding(horizontal = 4.dp)
            .clip(RoundedCornerShape(12.dp))
            .background(brush),
    )
}

@Composable
internal fun dayLabel(day: LocalDate, today: LocalDate): String {
    return when (day) {
        today -> tr("Today")
        today.plusDays(1) -> tr("Tomorrow")
        today.minusDays(1) -> tr("Yesterday")
        else -> day.format(
            DateTimeFormatter.ofPattern(
                if (day.year == today.year) "EEE d MMM" else "EEE d MMM yyyy",
                java.util.Locale.forLanguageTag(languageTagOf(currentTranslationSnapshot().language)),
            ),
        )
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
    if (journey.cancelled) return tr("Cancelled")
    if (leg.hasRide() && leg.ride.onboard) return tr("On board")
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

@OptIn(ExperimentalLayoutApi::class)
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
    val longWalkLegs = remember(journey) {
        journey.alertsList
            .filter { it.kind == AlertKind.ALERT_KIND_LONG_WALK && it.hasLeg() }
            .mapTo(hashSetOf()) { it.leg }
    }

    val aboard = journey.legsList.firstOrNull()?.let { it.hasRide() && it.ride.onboard } == true
    val firstDep = journey.legsList.firstOrNull()?.let {
        if (it.hasRide()) it.ride.from.departure ?: journey.dep else journey.dep
    } ?: journey.dep
    val gone = !aboard && (firstDep - now) < -45
    val active = departureMessage(journey, now)
    val delay = first?.from?.delay(true)

    val changeLevel = when {
        journey.missed || changes.any { it.missed } -> SpareLevel.MISSED
        changes.any { !it.missingPath && it.spare < maxOf(120, transferMarginS) } ||
            journey.alertsList.any { it.kind == AlertKind.ALERT_KIND_TIGHT_CHANGE } -> SpareLevel.TIGHT
        else -> SpareLevel.OK
    }
    val warning = when (changeLevel) {
        SpareLevel.MISSED -> tr("Missed")
        SpareLevel.TIGHT -> tr("Tight")
        SpareLevel.OK -> ""
    }
    val alert = remember(journey) { journey.rowAlert(first?.index) }
    val access = remember(parts, stepFree) { if (stepFree) parts.accessNotice() else null }

    val borderColor by animateColorAsState(
        targetValue = if (shown) kj.ink else Color.Transparent,
        animationSpec = if (reduced) snap() else tween(180, easing = KjEase),
        label = "jrowBorder",
    )
    val fontScale = LocalDensity.current.fontScale.coerceAtLeast(1f)
    val timeW = (46f * fontScale).dp.coerceAtMost(92.dp)
    val colGap = (12f * fontScale).dp.coerceAtMost(20.dp)
    val wrapLine3 = isLargeTextOrRtl()

    Surface(
        onClick = onClick,
        shape = RoundedCornerShape(16.dp),
        color = kj.card,
        border = if (borderColor.alpha > 0.01f) BorderStroke(2.dp, borderColor) else null,
        modifier = Modifier
            .fillMaxWidth()
            .alpha(if (gone || (journey.cancelled && !aboard)) 0.6f else 1f)
            .semantics { selected = shown },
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
                    text = duration(journey.arr - journey.dep),
                    color = kj.ink,
                    fontSize = 16.sp,
                    lineHeight = 20.sp,
                    fontWeight = FontWeight.Bold,
                    maxLines = 1,
                )
            }

            // Line 2 (.jrow-l2): start time · RouteBar · end time
            Row(
                modifier = Modifier.fillMaxWidth().heightIn(min = 20.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(colGap),
            ) {
                Text(
                    text = swissTime(journey.dep),
                    modifier = Modifier.widthIn(min = timeW),
                    color = kj.ink,
                    fontSize = 16.sp,
                    lineHeight = 20.sp,
                    fontWeight = FontWeight.Bold,
                    style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                    maxLines = 1,
                )
                RouteBar(journey, rides, outside, Modifier.weight(1f))
                val nights = swissDate(journey.arr).toEpochDay() - swissDate(journey.dep).toEpochDay()
                Row(
                    modifier = Modifier.widthIn(min = timeW),
                    horizontalArrangement = Arrangement.End,
                    verticalAlignment = Alignment.Bottom,
                ) {
                    Text(
                        text = swissTime(journey.arr),
                        color = kj.ink,
                        fontSize = 16.sp,
                        lineHeight = 20.sp,
                        fontWeight = FontWeight.Bold,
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

            // Line 3 (.jrow-l3): platform · countdown/delay · changes summary
            val actColor = when {
                journey.cancelled && !aboard -> kj.alarm
                gone -> kj.ink3
                delay != null && delay > 0 -> kj.alarm
                delay != null -> kj.ok
                else -> kj.ink
            }
            val actWeight = if (gone) FontWeight.Normal else FontWeight.Bold
            val chgText = if (first == null) {
                listOf(if (journey.walkM > 0) distance(journey.walkM) else "", tr("On foot"))
                    .filter { it.isNotBlank() }.joinToString(" · ")
            } else {
                val status = if (warning.isEmpty()) "" else "$warning · "
                val gap = changes.minOfOrNull { it.gap }?.let {
                    if (it <= 0 || changeLevel == SpareLevel.MISSED) ""
                    else " · " + (if (changes.size > 1) "≥ " else "") + exactDuration(it)
                }.orEmpty()
                status + changeLabel(rides.size - 1) + gap
            }
            val chgColor = when (changeLevel) {
                SpareLevel.MISSED -> kj.alarm
                SpareLevel.TIGHT -> kj.warn
                SpareLevel.OK -> kj.ink2
            }
            val chgWeight = if (changeLevel == SpareLevel.OK) FontWeight.Normal else FontWeight.Bold
            val platCall = first?.from?.takeIf { it.quay.label.isNotBlank() }

            if (wrapLine3) {
                FlowRow(
                    modifier = Modifier.fillMaxWidth().heightIn(min = 20.dp),
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                    itemVerticalAlignment = Alignment.CenterVertically,
                ) {
                    if (platCall != null) {
                        PlatformBadge(platCall, Modifier.widthIn(min = timeW), long = false, bold = false, fontSize = 14.sp)
                    }
                    if (active.isNotEmpty()) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            Text(active, color = actColor, fontSize = 14.sp, lineHeight = 18.sp, fontWeight = actWeight)
                            if (!gone && !journey.cancelled && delay != null && delay != 0) {
                                DelayBadge(delay, fontSize = 14.sp)
                            }
                        }
                    }
                    Text(chgText, color = chgColor, fontSize = 14.sp, lineHeight = 18.sp, fontWeight = chgWeight)
                }
            } else {
                Row(
                    modifier = Modifier.fillMaxWidth().heightIn(min = 20.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(colGap),
                ) {
                    if (platCall != null) {
                        PlatformBadge(
                            platCall,
                            Modifier.widthIn(min = timeW, max = 128.dp),
                            long = false,
                            bold = false,
                            fontSize = 14.sp,
                        )
                    }
                    Row(
                        modifier = Modifier.weight(1f),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        if (active.isNotEmpty()) {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                            ) {
                                Text(
                                    text = active,
                                    color = actColor,
                                    fontSize = 14.sp,
                                    lineHeight = 18.sp,
                                    fontWeight = actWeight,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                                if (!gone && !journey.cancelled && delay != null && delay != 0) {
                                    DelayBadge(delay, fontSize = 14.sp)
                                }
                            }
                        }
                        Text(
                            text = chgText,
                            modifier = Modifier.weight(1f),
                            color = chgColor,
                            fontSize = 14.sp,
                            lineHeight = 18.sp,
                            fontWeight = chgWeight,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            textAlign = TextAlign.End,
                        )
                    }
                }
            }

            // Line 4 (.jrow-alert): long walk, engine alert, step-free access notice
            if (journey.longWalk) {
                Notice(tr("Longer than your maximum walk"), maxLines = 2)
            }
            if (alert != null) {
                Notice(
                    instructionText(alert.text),
                    severe = alert.severity == AlertSeverity.ALERT_SEVERITY_SEVERE,
                    maxLines = if (wrapLine3) 3 else 1,
                )
            }
            if (access != null && !(access.issue.uncertain && alert?.stationWarning == true)) {
                val message = listOf(tr(access.issue.message), access.stop)
                    .filter { it.isNotBlank() }.joinToString(" · ")
                Notice(message, severe = access.issue.severe, maxLines = 2)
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

/** The shelter table while less outside is on, or null until it is read. Asks for it, and after a failed
 * read asks again once the cooldown is over, so a cold restored journey gets its roofs once they come. */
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
