package app.omniroute.santiago.journeys

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.i18n.instructionText
import app.omniroute.santiago.transfers.directionsUnavailable
import app.omniroute.santiago.transfers.stationWarning
import app.omniroute.santiago.ui.tr
import kante.v1.AlertSeverity
import kante.v1.ChangeStop
import kante.v1.JourneyAlert
import kante.v1.OtherWay
import kante.v1.RideLeg

/**
 * The same line can offer a different boarding or alighting stop. Only combine departures whose two stops match, in the
 * order the planner chose.
 */
internal fun groupOtherWays(ways: List<OtherWay>): List<List<OtherWay>> =
    ways
        .filter { it.hasRide() || it.hasWalk() || it.hasStay() }
        .groupBy { way ->
            if (way.hasRide())
                with(way.ride) {
                    listOf("ride", line.category, line.name, board.quay.stationName, alight.quay.stationName)
                }
            else listOf(if (way.hasWalk()) "walk" else "stay")
        }
        .values
        .toList()

/** Don't draw the two lines in parallel for an ordinary one-stop change with a walk. */
internal fun sharedStops(ride: RideLeg): List<ChangeStop> {
    val shared = ride.changeStopsList.filter { it.hasAlight() && it.hasBoard() }
    return if (shared.count { it.planned || it.spareS >= 0 } >= 2 || shared.any { it.planned && it.walkS == 0 }) shared
    else emptyList()
}

@Composable
private fun spareLabel(seconds: Int): String =
    when {
        seconds < 0 -> tr("too late")
        seconds < 60 -> tr("tight")
        else -> phrase("{1} to spare", exactDuration(seconds))
    }

@Composable
private fun wayResult(way: OtherWay, nextDeparture: Int?) =
    if (nextDeparture == null) phrase("there {1}", swissTime(way.arr)) else spareLabel(nextDeparture - way.arr)

/** Matches `.kj .way` card inside `.ways` (`wayRow()` in src/app/leeway.ts). */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun WayCard(group: List<OtherWay>, nextDeparture: Int?) {
    val kj = kjColors()
    val way = group.first()
    val onFoot = if (!way.hasWalk() && way.walkS >= 60) phrase("{1} on foot", duration(way.walkS)) else ""
    val end = wayResult(way, nextDeparture)
    val metaParts = buildList {
        if (way.hasRide()) add(way.ride.board.quay.stationName + " → " + way.ride.alight.quay.stationName)
        if (onFoot.isNotBlank()) add(if (way.hasStay()) tr("then") + " " + onFoot else onFoot)
        if (end.isNotBlank()) add(end)
        if (way.hasRide() && group.size > 1) {
            val later =
                group
                    .drop(1)
                    .map {
                        swissTime(it.dep) + " (" + wayResult(it, nextDeparture) + ")"
                    }
                    .joinToString(", ")
            add(tr("also") + " " + later)
        }
    }

    val cardShape = RoundedCornerShape(10.dp)
    Column(
        modifier =
            Modifier.fillMaxWidth()
                .background(kj.card, cardShape)
                .border(1.dp, kj.line, cardShape)
                .padding(horizontal = 10.dp, vertical = 8.dp),
        verticalArrangement = Arrangement.spacedBy(2.dp),
    ) {
        FlowRow(
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp),
            itemVerticalAlignment = Alignment.CenterVertically,
        ) {
            when {
                way.hasRide() -> {
                    KjLineBadge(way.ride.line, way.ride.headsign)
                    Text(
                        text = swissTime(way.dep),
                        color = kj.ink,
                        fontSize = 14.sp,
                        lineHeight = 18.sp,
                        fontWeight = FontWeight.Bold,
                        style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                    )
                }
                way.hasStay() -> {
                    KjLineBadge(way.stay.line, way.stay.headsign)
                    Text(
                        text = phrase("Stay on to {1}", way.stay.alight.quay.stationName),
                        color = kj.ink,
                        fontSize = 14.sp,
                        lineHeight = 18.sp,
                        fontWeight = FontWeight.Bold,
                    )
                }
                else -> {
                    Icon(KIcons.Walk, contentDescription = null, modifier = Modifier.size(16.dp), tint = kj.ink)
                    Text(
                        text = phrase("Walk {1}", duration(way.walkS)),
                        color = kj.ink,
                        fontSize = 14.sp,
                        lineHeight = 18.sp,
                        fontWeight = FontWeight.Bold,
                    )
                }
            }
        }
        if (metaParts.isNotEmpty()) {
            Text(
                text = metaParts.joinToString(" · "),
                color = if (nextDeparture != null && nextDeparture - way.arr < 60) kj.warn else kj.ink2,
                fontSize = 13.sp,
                lineHeight = 17.sp,
            )
        }
    }
}

/** Matches `rideWays()` in src/app/leeway.ts with smooth animated expand/collapse. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun OtherWays(ride: RideLeg, nextDeparture: Int?) {
    val groups = remember(ride) { groupOtherWays(ride.otherWaysList) }
    if (groups.isEmpty()) return
    val kj = kjColors()
    val reduced = reduceJourneyMotion()
    var open by rememberSaveable(ride.tripId) { mutableStateOf(false) }
    val badges =
        remember(groups) {
            groups
                .mapNotNull {
                    val way = it.first()
                    when {
                        way.hasRide() -> way.ride.line to way.ride.headsign
                        way.hasStay() -> way.stay.line to way.stay.headsign
                        else -> null
                    }
                }
                .distinctBy { it.first.category to it.first.name }
                .take(4)
        }
    val hasWalk = remember(groups) { groups.any { it.first().hasWalk() } }

    Column(Modifier.fillMaxWidth()) {
        Disclosure(open, { open = !open }, Modifier.fillMaxWidth(), iconTint = kj.ink2) {
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(5.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp),
                itemVerticalAlignment = Alignment.CenterVertically,
            ) {
                Text(tr("Or"), color = kj.ink2, fontSize = 14.sp, lineHeight = 18.sp)
                for ((line, headsign) in badges) {
                    KjLineBadge(line, headsign)
                }
                if (hasWalk) {
                    Text(
                        text = if (badges.isNotEmpty()) "· " + tr("walk") else tr("walk"),
                        color = kj.ink2,
                        fontSize = 14.sp,
                        lineHeight = 18.sp,
                    )
                }
            }
        }
        AnimatedVisibility(
            visible = open,
            enter =
                if (reduced) fadeIn(tween(1)) else expandVertically(tween(240, easing = KjEase)) + fadeIn(tween(180)),
            exit =
                if (reduced) fadeOut(tween(1)) else shrinkVertically(tween(200, easing = KjEase)) + fadeOut(tween(140)),
        ) {
            Column(
                modifier = Modifier.fillMaxWidth().padding(bottom = 6.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                val allMakeIt = nextDeparture == null || groups.all { group -> group.all { it.arr <= nextDeparture } }
                if (allMakeIt) {
                    val label =
                        if (nextDeparture == null) "Each gets you there about as soon"
                        else "Each still makes the next connection"
                    Text(tr(label), color = kj.ink2, fontSize = 13.sp, lineHeight = 17.sp)
                }
                for (group in groups) {
                    WayCard(group, nextDeparture)
                }
            }
        }
    }
}

// ---- Parallel Transfer Ladder (.kj .tl-ladder, ladderBlock() in src/app/leeway.ts) ----

private enum class LaneKind {
    NONE,
    FULL,
    IN,
    OUT,
    END,
}

private data class LadderLane(val color: Color, val kind: LaneKind, val dot: Boolean = false)

private enum class RungKind {
    NONE,
    OK,
    PLANNED,
}

@Composable
private fun LadderRow(
    time: String,
    lane0: LadderLane?,
    lane1: LadderLane?,
    modifier: Modifier = Modifier,
    rung: RungKind = RungKind.NONE,
    rungWalk: Boolean = false,
    muted: Boolean = false,
    click: (() -> Unit)? = null,
    content: @Composable ColumnScope.() -> Unit,
) {
    val kj = kjColors()
    val timeW = timelineTimeWidth()
    val ladderW = TIMELINE_LADDER_WIDTH
    val clickableMod = if (click != null) Modifier.clickable(role = Role.Button, onClick = click) else Modifier

    Row(
        modifier =
            modifier.fillMaxWidth().then(clickableMod).heightIn(min = 32.dp).padding(horizontal = 16.dp).drawBehind {
                val isRtl = layoutDirection == LayoutDirection.Rtl
                val laneW = 16.dp.toPx()
                val gapW = 10.dp.toPx()
                val ladderPx = ladderW.toPx()
                val railsOrigin = if (isRtl) size.width - timeW.toPx() - ladderPx else timeW.toPx()
                val l0Left = if (isRtl) railsOrigin + laneW + gapW else railsOrigin
                val l1Left = if (isRtl) railsOrigin else railsOrigin + laneW + gapW

                fun drawLane(lane: LadderLane?, left: Float) {
                    if (lane == null || lane.kind == LaneKind.NONE) return
                    val capR = laneW / 2f
                    when (lane.kind) {
                        LaneKind.FULL -> drawRect(lane.color, Offset(left, 0f), Size(laneW, size.height))
                        LaneKind.IN -> {
                            val top = 12.dp.toPx().coerceAtMost(size.height)
                            val h = (size.height - top).coerceAtLeast(0f)
                            if (h > 0f) {
                                val p =
                                    Path().apply {
                                        addRoundRect(
                                            RoundRect(
                                                rect = Rect(left, top, left + laneW, size.height),
                                                topLeft = CornerRadius(capR, capR),
                                                topRight = CornerRadius(capR, capR),
                                            ),
                                        )
                                    }
                                drawPath(
                                    path = p,
                                    brush =
                                        Brush.verticalGradient(
                                            0f to Color.Transparent,
                                            0.6f to lane.color,
                                            1f to lane.color,
                                            startY = top,
                                            endY = size.height,
                                        ),
                                )
                            }
                        }
                        LaneKind.OUT -> {
                            val h = 30.dp.toPx().coerceAtMost(size.height)
                            drawRect(
                                brush =
                                    Brush.verticalGradient(
                                        colors = listOf(lane.color, Color.Transparent),
                                        startY = 0f,
                                        endY = h,
                                    ),
                                topLeft = Offset(left, 0f),
                                size = Size(laneW, h),
                            )
                        }
                        LaneKind.END -> {
                            val h = 22.dp.toPx().coerceAtMost(size.height)
                            val p =
                                Path().apply {
                                    addRoundRect(
                                        RoundRect(
                                            rect = Rect(left, 0f, left + laneW, h),
                                            bottomLeft = CornerRadius(capR, capR),
                                            bottomRight = CornerRadius(capR, capR),
                                        ),
                                    )
                                }
                            drawPath(p, lane.color)
                        }
                        LaneKind.NONE -> Unit
                    }
                    if (lane.dot) {
                        drawCircle(kj.surface, 3.dp.toPx(), Offset(left + laneW / 2f, 16.dp.toPx()))
                    }
                }

                drawLane(lane0, l0Left)
                drawLane(lane1, l1Left)

                // .lad-swap: capsule joining both lanes (48dp × 20dp, planned in 3dp Sun #FFD34B)
                if (rung != RungKind.NONE) {
                    val bleed = 3.dp.toPx()
                    val rungLeft = railsOrigin - bleed
                    val rungTop = 6.dp.toPx()
                    val rungW = ladderPx + bleed * 2f
                    val rungH = 20.dp.toPx()
                    val corner = CornerRadius(10.dp.toPx(), 10.dp.toPx())
                    val strokeW = (if (rung == RungKind.PLANNED) 3.dp else 2.dp).toPx()
                    val borderCol = if (rung == RungKind.PLANNED) kj.brand else kj.dot
                    val effect =
                        if (rungWalk) PathEffect.dashPathEffect(floatArrayOf(3.dp.toPx(), 3.dp.toPx())) else null
                    drawRoundRect(
                        color = kj.surface,
                        topLeft = Offset(rungLeft, rungTop),
                        size = Size(rungW, rungH),
                        cornerRadius = corner,
                    )
                    drawRoundRect(
                        color = borderCol,
                        topLeft = Offset(rungLeft + strokeW / 2f, rungTop + strokeW / 2f),
                        size = Size(rungW - strokeW, rungH - strokeW),
                        cornerRadius =
                            CornerRadius(
                                (10.dp.toPx() - strokeW / 2f).coerceAtLeast(0f),
                                (10.dp.toPx() - strokeW / 2f).coerceAtLeast(0f),
                            ),
                        style = Stroke(width = strokeW, pathEffect = effect),
                    )
                    // Re-draw lane dots inside the capsule so the two stations remain distinct
                    val dotY = rungTop + rungH / 2f
                    if (lane0 != null) drawCircle(lane0.color, 3.dp.toPx(), Offset(l0Left + laneW / 2f, dotY))
                    if (lane1 != null) drawCircle(lane1.color, 3.dp.toPx(), Offset(l1Left + laneW / 2f, dotY))
                }
            },
        verticalAlignment = Alignment.Top,
    ) {
        Box(
            modifier = Modifier.width(timeW).padding(top = 6.dp, bottom = 6.dp, end = 6.dp),
        ) {
            if (time.isNotBlank()) {
                Text(
                    text = time,
                    color = if (muted) kj.ink2 else kj.ink,
                    fontSize = if (muted) 14.sp else 16.sp,
                    lineHeight = if (muted) 18.sp else 20.sp,
                    fontWeight = if (muted) FontWeight.Normal else FontWeight.Bold,
                    style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                    maxLines = 1,
                )
            }
        }
        Spacer(Modifier.width(ladderW))
        Column(
            modifier = Modifier.weight(1f).padding(start = 10.dp, top = 6.dp, bottom = 6.dp),
            verticalArrangement = Arrangement.spacedBy(3.dp),
            content = content,
        )
    }
}

/** Matches `.kj .lad-jog`: smooth 16dp cubic Bezier curve bringing lane 1 into the main rail column. */
@Composable
private fun LadderJog(color: Color) {
    val timeW = timelineTimeWidth()
    Canvas(
        Modifier.fillMaxWidth().height(24.dp).padding(horizontal = 16.dp),
    ) {
        val isRtl = layoutDirection == LayoutDirection.Rtl
        val timePx = timeW.toPx()
        val startX = if (isRtl) size.width - timePx - 34.dp.toPx() else timePx + 34.dp.toPx()
        val endX = if (isRtl) size.width - timePx - 8.dp.toPx() else timePx + 8.dp.toPx()
        val h = size.height
        val path =
            Path().apply {
                moveTo(startX, 0f)
                cubicTo(startX, h / 2f, endX, h / 2f, endX, h)
            }
        drawPath(path, color, style = Stroke(width = 16.dp.toPx(), cap = StrokeCap.Butt))
    }
}

/** Full web transfer ladder (`ladderBlock()` in src/app/leeway.ts) used when two rides share a stretch. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun TransferLadder(
    change: Transfer,
    stops: List<ChangeStop>,
    actions: JourneyActions,
    wait: StopWait?,
    transferMarginS: Int,
    stepFree: Boolean,
    walkWarnings: List<JourneyAlert>,
    activeLeg: Int,
    activeStep: Int,
    fewerStairs: Boolean = false,
) {
    val kj = kjColors()
    val reduced = reduceJourneyMotion()
    val incoming = change.before.legs.last()
    val outgoing = change.after.first
    val firstTrack = lineColors(incoming.line, incoming.headsign).stroke(kj.dark)
    val secondTrack = lineColors(outgoing.line, outgoing.headsign).stroke(kj.dark)
    val choices = remember(stops) { stops.filter { it.planned || it.spareS >= 0 } }
    val planned = remember(stops, choices) { stops.firstOrNull { it.planned } ?: choices.firstOrNull() }
    var expanded by rememberSaveable(incoming.tripId, outgoing.tripId) { mutableStateOf(false) }
    val foldable = choices.size > 2
    val folded = foldable && !expanded
    val endsAtLast = stops.lastOrNull()?.alight?.quay?.stationName == incoming.headsign
    val spareUi = if (!change.missingPath) rememberTransferSpare(change, transferMarginS) else null
    val active = change.walks.any { it.index == activeLeg }
    val firstWalk = change.walks.firstOrNull()
    val headClick = firstWalk?.let { w -> actions.onLeg?.let { show -> { show(w.index) } } }

    Column(Modifier.fillMaxWidth()) {
        // Header row: "Change to [badge] → Headsign"
        LadderRow(
            time = "",
            lane0 = LadderLane(firstTrack, LaneKind.FULL),
            lane1 = LadderLane(secondTrack, LaneKind.IN),
            click = headClick,
        ) {
            FlowRow(
                modifier = Modifier.fillMaxWidth().heightIn(min = 32.dp),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp),
                itemVerticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    text = tr("Change to"),
                    color = kj.ink,
                    fontSize = 16.sp,
                    lineHeight = 20.sp,
                    fontWeight = FontWeight.Bold,
                    textDecoration = if (active) TextDecoration.Underline else TextDecoration.None,
                )
                KjLineBadge(outgoing.line, outgoing.headsign)
                val dest = outgoing.headsign.ifBlank { outgoing.to.quay.stationName }
                if (dest.isNotBlank()) {
                    Text(
                        text = "→ $dest",
                        color = kj.ink,
                        fontSize = 16.sp,
                        lineHeight = 20.sp,
                        fontWeight = FontWeight.Normal,
                    )
                }
            }
        }

        // Shared stop rows (planned always shown; extra shared stops expand smoothly)
        @Composable
        fun SharedStopItem(stop: ChangeStop, isLast: Boolean) {
            val ok = stop.planned || stop.spareS >= 0
            val arrive = stop.alight.arrival
            val depart = stop.board.departure
            val name = stop.alight.quay.stationName
            val boardName = stop.board.quay.stationName.takeIf { it.isNotBlank() && it != name }
            val lineText = lineLabel(outgoing.line)
            val l0Kind = if (isLast && endsAtLast && !folded) LaneKind.END else LaneKind.FULL
            val openStation = actions.onStation?.let { open -> { open(stop.alight.quay) } }

            if (!ok) {
                val why =
                    if (depart != null && arrive != null && depart < arrive) {
                        phrase("{1} leaves first", lineText)
                    } else {
                        "$lineText ${swissTime(depart)} · ${spareLabel(stop.spareS)}"
                    }
                LadderRow(
                    time = swissTime(arrive),
                    lane0 = LadderLane(firstTrack, l0Kind, dot = true),
                    lane1 = LadderLane(secondTrack, LaneKind.FULL, dot = true),
                    muted = true,
                    click = openStation,
                ) {
                    FlowRow(
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        verticalArrangement = Arrangement.spacedBy(2.dp),
                    ) {
                        Text(name, color = kj.ink2, fontSize = 14.sp, lineHeight = 18.sp)
                        Text(
                            why,
                            color = kj.ink2,
                            fontSize = 13.sp,
                            lineHeight = 17.sp,
                            modifier = Modifier.alpha(0.8f),
                        )
                    }
                }
            } else {
                val showWarnHere = stop.planned && spareUi != null && !spareUi.easy
                LadderRow(
                    time = swissTime(arrive),
                    lane0 = LadderLane(firstTrack, l0Kind, dot = true),
                    lane1 = LadderLane(secondTrack, LaneKind.FULL, dot = true),
                    modifier = if (stop.planned) Modifier.background(kj.brandTint.copy(alpha = 0.2f)) else Modifier,
                    rung = if (stop.planned) RungKind.PLANNED else RungKind.OK,
                    rungWalk = stop.walkS > 0,
                    click = openStation,
                ) {
                    Text(
                        text = name,
                        color = kj.ink,
                        fontSize = 15.sp,
                        lineHeight = 19.sp,
                        fontWeight = if (stop.planned) FontWeight.Bold else FontWeight.Normal,
                    )
                    FlowRow(
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        verticalArrangement = Arrangement.spacedBy(4.dp),
                        itemVerticalAlignment = Alignment.CenterVertically,
                    ) {
                        if (stop.walkS > 0) {
                            ChainWalkChip(stop.walkS)
                        }
                        val depInfo =
                            "$lineText ${swissTime(depart)}" +
                                (if (boardName != null) " " + tr("from") + " $boardName" else "") +
                                " ·"
                        Text(depInfo, color = kj.ink2, fontSize = 13.sp, lineHeight = 17.sp)
                        if (stop.planned) {
                            KjTag(tr("Planned"), KjTagStyle.STRONG)
                        }
                        if (!showWarnHere) {
                            Text(
                                text = spareLabel(stop.spareS),
                                color = if (stop.spareS < 60) kj.warn else kj.ink2,
                                fontSize = 13.sp,
                                lineHeight = 17.sp,
                            )
                        }
                    }
                    if (showWarnHere) {
                        KjSpareChip(
                            primary = spareUi.primary,
                            level = spareUi.level,
                            secondary = spareUi.secondary,
                            modifier = Modifier.padding(top = 4.dp),
                        )
                    }
                }
            }
        }

        val plannedIndex = if (planned != null) stops.indexOf(planned) else -1
        if (foldable && plannedIndex >= 0) {
            val enterAnim =
                if (reduced) fadeIn(tween(1)) else expandVertically(tween(260, easing = KjEase)) + fadeIn(tween(180))
            val exitAnim =
                if (reduced) fadeOut(tween(1)) else shrinkVertically(tween(220, easing = KjEase)) + fadeOut(tween(140))
            AnimatedVisibility(visible = !folded, enter = enterAnim, exit = exitAnim) {
                Column(Modifier.fillMaxWidth()) {
                    for (idx in 0 until plannedIndex) {
                        SharedStopItem(stops[idx], isLast = false)
                    }
                }
            }
            SharedStopItem(stops[plannedIndex], isLast = !folded && plannedIndex == stops.lastIndex)
            AnimatedVisibility(visible = !folded, enter = enterAnim, exit = exitAnim) {
                Column(Modifier.fillMaxWidth()) {
                    for (idx in (plannedIndex + 1)..stops.lastIndex) {
                        SharedStopItem(stops[idx], isLast = idx == stops.lastIndex)
                    }
                }
            }
        } else {
            stops.forEachIndexed { idx, stop ->
                SharedStopItem(stop, isLast = idx == stops.lastIndex)
            }
        }

        if (foldable) {
            val others = choices.filter { it != planned }.joinToString(", ") { it.alight.quay.stationName }
            val goneAfter = endsAtLast && !folded
            LadderRow(
                time = "",
                lane0 = if (goneAfter) null else LadderLane(firstTrack, LaneKind.FULL),
                lane1 = LadderLane(secondTrack, LaneKind.FULL),
            ) {
                Disclosure(expanded, { expanded = !expanded }, Modifier.fillMaxWidth(), iconTint = kj.ink2) {
                    Text(
                        text = if (expanded) tr("Fewer stops") else phrase("Also at {1}", others),
                        color = kj.ink2,
                        fontSize = 14.sp,
                        lineHeight = 18.sp,
                    )
                }
            }
        }

        // Extras row: walk features, official short, shelter wait, 3D view, walk directions
        val gone = endsAtLast && !folded
        val uncheckedStairs =
            fewerStairs && !stepFree && change.walks.any { it.walk.approximate && !it.walk.directionsUnavailable }
        val hasExtras =
            (change.officialSeconds != null && change.gap < change.officialSeconds) ||
                (wait != null && wait.seconds >= 120) ||
                uncheckedStairs ||
                walkWarnings.isNotEmpty() ||
                change.walks.any { it.walk.stepsCount > 0 || it.walk.distanceM > 0 } ||
                actions.onStationWalk != null ||
                actions.onStationWalkBoarding != null
        if (hasExtras) {
            LadderRow(
                time = "",
                lane0 = if (gone) null else LadderLane(firstTrack, LaneKind.FULL),
                lane1 = LadderLane(secondTrack, LaneKind.FULL),
            ) {
                if (firstWalk != null) {
                    val (meta, isStepFree) =
                        walkMetaSummary(firstWalk.walk, stepFree, walkWarnings.any { it.stationWarning })
                    if (meta.isNotBlank() || isStepFree) {
                        FlowRow(
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                            verticalArrangement = Arrangement.spacedBy(2.dp),
                            itemVerticalAlignment = Alignment.CenterVertically,
                        ) {
                            if (meta.isNotBlank()) Text(meta, color = kj.ink2, fontSize = 14.sp, lineHeight = 18.sp)
                            if (isStepFree) KjTag(tr("Step-free"), KjTagStyle.OK)
                        }
                    }
                }
                if (change.officialSeconds != null && change.gap < change.officialSeconds) {
                    val msg =
                        phrase("Shorter than the official {1} min change time here", (change.officialSeconds + 59) / 60)
                    if (spareUi != null && !spareUi.easy)
                        Text(msg, color = kj.ink2, fontSize = 14.sp, lineHeight = 18.sp)
                    else Notice(msg)
                }
                if (!change.missingPath) WaitShelterLine(wait)
                if (uncheckedStairs) Notice(tr("Not checked for stairs"))
                for (alert in walkWarnings) {
                    if (alert.severityValue >= AlertSeverity.ALERT_SEVERITY_WARNING_VALUE) {
                        Notice(
                            instructionText(alert.text),
                            severe = alert.severity == AlertSeverity.ALERT_SEVERITY_SEVERE,
                        )
                    } else {
                        Text(instructionText(alert.text), color = kj.ink2, fontSize = 14.sp, lineHeight = 18.sp)
                    }
                }
                StationTransfer3DButton(change, actions)
                for (walkPart in change.walks) {
                    WalkDirectionsExpander(
                        part = walkPart,
                        actions = actions,
                        activeStep = if (activeLeg == walkPart.index) activeStep else -1,
                    )
                }
            }
        }

        // Tail row: "<line> ends at / goes on to <headsign>"
        val incomingLabel = lineLabel(incoming.line)
        val tailText =
            if (incoming.headsign.isNotBlank()) {
                "$incomingLabel ${tr(if (endsAtLast) "ends at" else "goes on to")} ${incoming.headsign}"
            } else ""
        LadderRow(
            time = "",
            lane0 = if (gone) null else LadderLane(firstTrack, LaneKind.OUT),
            lane1 = LadderLane(secondTrack, LaneKind.FULL),
        ) {
            if (tailText.isNotBlank()) {
                Text(tailText, color = kj.ink2, fontSize = 13.sp, lineHeight = 17.sp)
            }
        }

        // Jog: lane 1 curves smoothly into the standard ride rail column
        LadderJog(secondTrack)
    }
}

/** Inline fallback shared-stops list when [TransferBlock] is rendered standalone. */
@Composable
internal fun ChangeStops(change: Transfer, actions: JourneyActions) {
    val incoming = change.before.legs.last()
    val stops = remember(incoming) { sharedStops(incoming) }
    if (stops.isEmpty()) return
    TransferLadder(
        change = change,
        stops = stops,
        actions = actions,
        wait = null,
        transferMarginS = 0,
        stepFree = false,
        walkWarnings = emptyList(),
        activeLeg = -1,
        activeStep = -1,
    )
}
