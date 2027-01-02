package app.omniroute.santiago.journeys

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.board.isPlatformChanged
import app.omniroute.santiago.ui.currentTranslationSnapshot
import app.omniroute.santiago.ui.currentTranslator
import app.omniroute.santiago.ui.tr
import kante.v1.*
import kotlin.math.roundToInt

private enum class RideRailKind {
    FIRST,
    MIDDLE,
    STOP,
    TURN,
    LAST,
}

private val NodeWhite = Color.White
private val NodeGlyphDark = Color(0xFF14161A)

/**
 * Matches `.kj .tl-row` with the bold `16dp` Swiss transit rail bar (`.tl-rail.ride`), white `24dp` mode badge on
 * boarding, `6dp` stop dots, gradient turn node, and `10dp` end dot.
 */
@Composable
private fun TlRideRow(
    stroke: Color,
    kind: RideRailKind,
    modifier: Modifier = Modifier,
    previousStroke: Color = stroke,
    mode: Mode? = null,
    cueOffset: Dp = 0.dp,
    click: (() -> Unit)? = null,
    timeContent: @Composable ColumnScope.() -> Unit = {},
    mainContent: @Composable RowScope.() -> Unit,
) {
    val timeW = timelineTimeWidth()
    val railW = TIMELINE_RAIL_WIDTH
    val clickableMod = if (click != null) Modifier.clickable(role = Role.Button, onClick = click) else Modifier

    Box(
        modifier =
            modifier.fillMaxWidth().then(clickableMod).padding(horizontal = 16.dp).drawBehind {
                val isRtl = layoutDirection == LayoutDirection.Rtl
                val railPx = railW.toPx()
                val railLeft = if (isRtl) size.width - timeW.toPx() - railPx else timeW.toPx()
                val railCenter = railLeft + railPx / 2f
                val capR = railPx / 2f
                val cuePx = cueOffset.toPx()

                when (kind) {
                    RideRailKind.FIRST -> {
                        val top = 8.dp.toPx()
                        if (size.height > top) {
                            val p =
                                Path().apply {
                                    addRoundRect(
                                        RoundRect(
                                            rect = Rect(railLeft, top, railLeft + railPx, size.height),
                                            topLeft = CornerRadius(capR, capR),
                                            topRight = CornerRadius(capR, capR),
                                        ),
                                    )
                                }
                            drawPath(p, stroke)
                        }
                    }
                    RideRailKind.MIDDLE -> {
                        drawRect(stroke, Offset(railLeft, 0f), Size(railPx, size.height))
                    }
                    RideRailKind.STOP -> {
                        drawRect(stroke, Offset(railLeft, 0f), Size(railPx, size.height))
                        drawCircle(NodeWhite, 3.dp.toPx(), Offset(railCenter, 15.dp.toPx()))
                    }
                    RideRailKind.TURN -> {
                        drawRect(
                            brush = Brush.verticalGradient(listOf(previousStroke, stroke)),
                            topLeft = Offset(railLeft, 0f),
                            size = Size(railPx, size.height),
                        )
                    }
                    RideRailKind.LAST -> {
                        val bottom = (24.dp.toPx() + cuePx).coerceAtMost(size.height)
                        val p =
                            Path().apply {
                                addRoundRect(
                                    RoundRect(
                                        rect = Rect(railLeft, 0f, railLeft + railPx, bottom),
                                        bottomLeft = CornerRadius(capR, capR),
                                        bottomRight = CornerRadius(capR, capR),
                                    ),
                                )
                            }
                        drawPath(p, stroke)
                        drawCircle(NodeWhite, 5.dp.toPx(), Offset(railCenter, 16.dp.toPx() + cuePx))
                    }
                }
            },
    ) {
        Row(
            modifier = Modifier.fillMaxWidth().heightIn(min = if (kind == RideRailKind.STOP) 30.dp else 32.dp),
            verticalAlignment = Alignment.Top,
        ) {
            Column(
                modifier =
                    Modifier.width(timeW)
                        .padding(
                            top =
                                when (kind) {
                                    RideRailKind.LAST -> 6.dp + cueOffset
                                    RideRailKind.TURN -> 14.dp
                                    RideRailKind.STOP -> 5.dp
                                    else -> 6.dp
                                },
                            bottom = if (kind == RideRailKind.STOP) 5.dp else 6.dp,
                            end = 6.dp,
                        ),
                content = timeContent,
            )
            // Rail column with optional 24dp floating node (extends 4dp beyond the 16dp rail)
            Box(
                modifier = Modifier.width(railW),
                contentAlignment = Alignment.TopCenter,
            ) {
                if (kind == RideRailKind.FIRST && mode != null) {
                    Box(
                        modifier =
                            Modifier.padding(top = 4.dp)
                                .requiredSize(24.dp)
                                .shadow(2.dp, CircleShape)
                                .background(NodeWhite, CircleShape)
                                .border(2.dp, stroke, CircleShape),
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(
                            modeIcon(mode),
                            contentDescription = null,
                            modifier = Modifier.size(15.dp),
                            tint = NodeGlyphDark,
                        )
                    }
                } else if (kind == RideRailKind.TURN) {
                    Box(
                        modifier =
                            Modifier.padding(top = 12.dp)
                                .requiredSize(24.dp)
                                .shadow(2.dp, CircleShape)
                                .background(NodeWhite, CircleShape)
                                .border(3.dp, stroke, CircleShape),
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(
                            KIcons.Stay,
                            contentDescription = null,
                            modifier = Modifier.size(15.dp),
                            tint = NodeGlyphDark,
                        )
                    }
                }
            }
            Row(
                modifier =
                    Modifier.weight(1f)
                        .padding(
                            start = TIMELINE_NAME_GAP,
                            top =
                                when (kind) {
                                    RideRailKind.TURN -> 12.dp
                                    RideRailKind.STOP -> 5.dp
                                    else -> 6.dp
                                },
                            bottom = if (kind == RideRailKind.STOP) 5.dp else 6.dp,
                        ),
                verticalAlignment = Alignment.Top,
                content = mainContent,
            )
        }
    }
}

@Composable
private fun StopTimeColumn(call: StopCall, boarding: Boolean, bold: Boolean, muted: Boolean = false) {
    val kj = kjColors()
    // When it really comes: the delay beside it is in it already
    val time = if (boarding) call.departure ?: call.arrival else call.arrival ?: call.departure
    val delay = call.delay(boarding)
    val skipped = call.skipped
    Text(
        text = swissTime(time),
        color =
            when {
                skipped -> kj.ink3
                muted -> kj.ink2
                else -> kj.ink
            },
        fontSize = if (muted) 14.sp else 17.sp,
        lineHeight = if (muted) 18.sp else 21.sp,
        fontWeight = if (bold) FontWeight.Bold else FontWeight.Normal,
        letterSpacing = if (muted) 0.sp else (-0.2).sp,
        textDecoration = if (skipped) TextDecoration.LineThrough else TextDecoration.None,
        style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
        maxLines = 1,
    )
    if (delay != null && delay != 0) {
        Spacer(Modifier.height(2.dp))
        DelayBadge(delay, fontSize = 11.5.sp)
    }
}

/** The stop to get on or off at has no train: it is cancelled, or runs and leaves this stop out. */
@Composable
private fun SkippedNotice(part: Part.Ride, call: StopCall) {
    if (!call.skipped) return
    Notice(
        if (part.cancelled) tr("Cancelled") else tr("No longer stops at") + " " + call.quay.stationName,
        severe = true,
    )
}

@Composable
private fun ViaText(text: String) {
    Text(text, color = kjColors().ink2, fontSize = 14.sp, lineHeight = 18.sp, fontWeight = FontWeight.Medium)
}

@Composable
private fun stayText(via: Stopover): String = if (via.stayS > 0) " · " + phrase("Stay {1}", duration(via.stayS)) else ""

/** Beside the stop to get on ([boarding]) or off at: what the trip was asked to go through there. */
@Composable
private fun ViaNotice(part: Part.Ride, boarding: Boolean) {
    val here = if (boarding) part.from else part.to
    part.vias
        .filter { it.passing == null && it.before == boarding }
        .forEach {
            ViaText(tr("Via") + (if (it.name == here.quay.stationName) "" else " " + it.name) + stayText(it))
        }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun BoardStopRow(
    part: Part.Ride,
    stroke: Color,
    actions: JourneyActions,
    onboard: Boolean,
) {
    val kj = kjColors()
    val call = part.from
    val action = if (call.hasQuay()) actions.onStation?.let { open -> { open(call.quay) } } else null
    val wrapPlatform = !onboard && call.quay.label.isNotBlank() && LocalDensity.current.fontScale >= 1.25f
    val nameDecoration = if (call.skipped) TextDecoration.LineThrough else TextDecoration.None
    val nameColor = if (call.skipped) kj.ink3 else kj.ink
    TlRideRow(
        stroke = stroke,
        kind = RideRailKind.FIRST,
        mode = part.first.line.mode,
        click = action,
        timeContent = {
            if (onboard) {
                Text(
                    text = tr("Now"),
                    color = kj.ink,
                    fontSize = 16.sp,
                    lineHeight = 20.sp,
                    fontWeight = FontWeight.Bold,
                    maxLines = 1,
                )
            } else {
                StopTimeColumn(call, boarding = true, bold = true)
            }
        },
    ) {
        if (wrapPlatform) {
            FlowRow(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Column(Modifier.padding(end = 12.dp)) {
                    Text(
                        text = call.quay.stationName.ifBlank { tr("This stop") },
                        color = nameColor,
                        fontSize = 16.5.sp,
                        lineHeight = 21.sp,
                        fontWeight = FontWeight.Bold,
                        textDecoration = nameDecoration,
                    )
                    SkippedNotice(part, call)
                    ViaNotice(part, boarding = true)
                }
                PlatformBadge(
                    call = call,
                    long = false,
                    bold = true,
                    fontSize = 14.5.sp,
                    maxWidth = 220.dp,
                )
            }
        } else {
            Column(Modifier.weight(1f)) {
                if (onboard) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        Text(
                            text = tr("Already on"),
                            color = kj.ink,
                            fontSize = 16.5.sp,
                            lineHeight = 21.sp,
                            fontWeight = FontWeight.Bold,
                        )
                        KjLineBadge(part.first.line, part.first.headsign)
                    }
                    if (call.quay.stationName.isNotBlank()) {
                        Text(
                            text = phrase("since {1}", call.quay.stationName),
                            color = kj.ink2,
                            fontSize = 12.sp,
                            lineHeight = 16.sp,
                        )
                    }
                } else {
                    Text(
                        text = call.quay.stationName.ifBlank { tr("This stop") },
                        color = nameColor,
                        fontSize = 16.5.sp,
                        lineHeight = 21.sp,
                        fontWeight = FontWeight.Bold,
                        textDecoration = nameDecoration,
                    )
                    SkippedNotice(part, call)
                    ViaNotice(part, boarding = true)
                }
            }
            if (!onboard && call.quay.label.isNotBlank()) {
                PlatformBadge(
                    call = call,
                    modifier = Modifier.padding(start = 10.dp),
                    long = false,
                    bold = true,
                    fontSize = 14.5.sp,
                )
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun AlightStopRow(
    part: Part.Ride,
    stroke: Color,
    actions: JourneyActions,
) {
    val call = part.to
    val kj = kjColors()
    val fontScale = LocalDensity.current.fontScale.coerceAtLeast(1f)
    val cueHeight = (16f * fontScale).dp
    val action = if (call.hasQuay()) actions.onStation?.let { open -> { open(call.quay) } } else null
    val wrapPlatform = call.quay.label.isNotBlank() && fontScale >= 1.25f
    val nameDecoration = if (call.skipped) TextDecoration.LineThrough else TextDecoration.None
    val nameColor = if (call.skipped) kj.ink3 else kj.ink
    TlRideRow(
        stroke = stroke,
        kind = RideRailKind.LAST,
        cueOffset = cueHeight,
        click = action,
        timeContent = { StopTimeColumn(call, boarding = false, bold = true) },
    ) {
        if (wrapPlatform) {
            Column(Modifier.fillMaxWidth()) {
                Text(
                    text = tr("Get off at"),
                    color = kj.ink2,
                    fontSize = 12.sp,
                    lineHeight = 16.sp,
                    fontWeight = FontWeight.Medium,
                )
                FlowRow(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    Column(Modifier.padding(end = 12.dp)) {
                        Text(
                            text = call.quay.stationName.ifBlank { tr("This stop") },
                            color = nameColor,
                            fontSize = 16.5.sp,
                            lineHeight = 21.sp,
                            fontWeight = FontWeight.Bold,
                            textDecoration = nameDecoration,
                        )
                        SkippedNotice(part, call)
                        ViaNotice(part, boarding = false)
                    }
                    PlatformBadge(
                        call = call,
                        long = false,
                        bold = false,
                        fontSize = 14.5.sp,
                        maxWidth = 220.dp,
                    )
                }
            }
        } else {
            Column(Modifier.weight(1f)) {
                Text(
                    text = tr("Get off at"),
                    color = kj.ink2,
                    fontSize = 12.sp,
                    lineHeight = 16.sp,
                    fontWeight = FontWeight.Medium,
                )
                Text(
                    text = call.quay.stationName.ifBlank { tr("This stop") },
                    color = nameColor,
                    fontSize = 16.5.sp,
                    lineHeight = 21.sp,
                    fontWeight = FontWeight.Bold,
                    textDecoration = nameDecoration,
                )
                SkippedNotice(part, call)
                ViaNotice(part, boarding = false)
            }
            if (call.quay.label.isNotBlank()) {
                PlatformBadge(
                    call = call,
                    modifier = Modifier.padding(start = 10.dp, top = cueHeight),
                    long = false,
                    bold = false,
                    fontSize = 14.5.sp,
                )
            }
        }
    }
}

@Composable
private fun IntermediateStopRow(call: StopCall, stroke: Color, actions: JourneyActions) {
    val kj = kjColors()
    val changed = isPlatformChanged(call.quay.label, call.plannedLabel)
    val action = if (call.hasQuay()) actions.onStation?.let { open -> { open(call.quay) } } else null
    val skipped = call.skipped
    val decoration = if (skipped) TextDecoration.LineThrough else TextDecoration.None
    val textColor = if (skipped) kj.ink3 else kj.ink2
    TlRideRow(
        stroke = stroke,
        kind = RideRailKind.STOP,
        click = action,
        timeContent = {
            val t = call.arrival ?: call.departure
            Text(
                text = swissTime(t),
                color = textColor,
                fontSize = 14.sp,
                lineHeight = 18.sp,
                textDecoration = decoration,
                style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                maxLines = 1,
            )
        },
    ) {
        Column(Modifier.weight(1f)) {
            Text(
                text = call.quay.stationName.ifBlank { tr("This stop") },
                color = textColor,
                fontSize = 14.sp,
                lineHeight = 18.sp,
                textDecoration = decoration,
            )
            if (skipped) Notice(tr("Cancelled"), severe = true)
        }
        if (call.onRequest) {
            Text(
                text = tr("On request"),
                modifier = Modifier.padding(start = 12.dp),
                color = kj.ink2,
                fontSize = 12.sp,
                lineHeight = 16.sp,
                maxLines = 1,
            )
        } else if (changed) {
            PlatformBadge(
                call,
                modifier = Modifier.padding(start = 12.dp),
                long = false,
                bold = false,
                fontSize = 13.sp,
            )
        }
    }
}

/** Matches `.kj .stand` ("where to stand" card inside a ride block). */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun StandCard(leg: RideLeg, legIndex: Int, stepFree: Boolean, actions: JourneyActions) {
    val kj = kjColors()
    val call = leg.from
    val quay = call.quay
    val sideText = if (quay.hasSide()) quaySideText(quay.side) else ""
    val sectors = quay.sectors.trim()
    val singleSector = sectors.count { it.isLetterOrDigit() } == 1
    val sectorText =
        if (sectors.isNotEmpty()) {
            tr(if (singleSector) "Sector" else "Sectors") + " " + sectors
        } else ""
    val levelText = if (quay.hasLevel() && quay.level != 0f) phrase("Level {1}", formatLevel(quay.level)) else ""
    val accessTag: Pair<String, KjTagStyle>? =
        if (stepFree)
            when (quay.access) {
                QuayAccess.QUAY_ACCESS_AUTONOMOUS -> tr("Step-free boarding") to KjTagStyle.OK
                QuayAccess.QUAY_ACCESS_ASSISTED -> tr("Boarding with staff help") to KjTagStyle.WARN
                QuayAccess.QUAY_ACCESS_ASSISTED_ON_NOTICE -> tr("Boarding help must be booked ahead") to KjTagStyle.WARN
                QuayAccess.QUAY_ACCESS_NOT_ACCESSIBLE -> tr("Not wheelchair accessible") to KjTagStyle.ALARM
                else -> null
            }
        else null
    val direction = remember(leg) { leg.boardingDirection() }
    val changed = isPlatformChanged(quay.label, call.plannedLabel)
    val unknownPlat = quay.precision == QuayPrecision.QUAY_PRECISION_STATION && quay.label.isBlank()
    val hasTags = sectorText.isNotEmpty() || levelText.isNotEmpty() || accessTag != null
    val hasContent = sideText.isNotEmpty() || hasTags || direction != null || changed || unknownPlat
    if (!hasContent) return

    val clickAction = actions.onLeg?.let { show -> { show(legIndex) } }
    Surface(
        onClick = { clickAction?.invoke() },
        enabled = clickAction != null,
        shape = RoundedCornerShape(14.dp),
        color = kj.card,
        border = BorderStroke(1.dp, kj.line),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth().heightIn(min = 44.dp).padding(horizontal = 12.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Column(
                modifier = Modifier.weight(1f),
                verticalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                if (sideText.isNotEmpty()) {
                    Text(
                        text = sideText,
                        color = kj.ink,
                        fontSize = 15.sp,
                        lineHeight = 20.sp,
                        fontWeight = FontWeight.Bold,
                    )
                }
                if (hasTags) {
                    FlowRow(
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        verticalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        if (sectorText.isNotEmpty()) KjTag(sectorText, KjTagStyle.STRONG)
                        if (levelText.isNotEmpty()) KjTag(levelText, KjTagStyle.NEUTRAL)
                        if (accessTag != null) KjTag(accessTag.first, accessTag.second)
                    }
                }
                if (direction != null) {
                    val thenText = buildAnnotatedString {
                        val template = tr("Then stops at {1}")
                        val idx = template.indexOf("{1}")
                        if (idx >= 0) {
                            append(template.substring(0, idx))
                            withStyle(SpanStyle(color = kj.ink, fontWeight = FontWeight.Bold)) {
                                append(direction.stop)
                            }
                            append(template.substring(idx + 3))
                        } else {
                            append(tr("Then stops at"))
                            append(' ')
                            withStyle(SpanStyle(color = kj.ink, fontWeight = FontWeight.Bold)) {
                                append(direction.stop)
                            }
                        }
                    }
                    Row(
                        modifier = Modifier.semantics(mergeDescendants = true) {},
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        if (direction.bearing != null) {
                            val dirDesc = tr("Leaves towards the " + compassName(direction.bearing))
                            Box(
                                modifier =
                                    Modifier.size(20.dp).background(kj.ink, CircleShape).clearAndSetSemantics {
                                        contentDescription = dirDesc
                                    },
                                contentAlignment = Alignment.Center,
                            ) {
                                Icon(
                                    imageVector = KIcons.Arrow,
                                    contentDescription = null,
                                    modifier = Modifier.size(13.dp).rotate(direction.bearing),
                                    tint = kj.surface,
                                )
                            }
                        }
                        Text(
                            text = thenText,
                            color = kj.ink2,
                            fontSize = 14.sp,
                            lineHeight = 18.sp,
                        )
                    }
                }
                if (changed) {
                    val word =
                        tr(
                            when (quay.noun) {
                                QuayNoun.QUAY_NOUN_PIER -> "Pier"
                                QuayNoun.QUAY_NOUN_EDGE,
                                QuayNoun.QUAY_NOUN_BAY -> "Bay"
                                else -> "Platform"
                            },
                        )
                    val warnShape = RoundedCornerShape(8.dp)
                    Row(
                        modifier =
                            Modifier.fillMaxWidth()
                                .background(kj.warnBg, warnShape)
                                .border(1.dp, kj.warn.copy(alpha = 0.4f), warnShape)
                                .padding(horizontal = 10.dp, vertical = 6.dp)
                                .semantics(mergeDescendants = true) {},
                        verticalAlignment = Alignment.Top,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Icon(
                            KIcons.Alert,
                            contentDescription = null,
                            modifier = Modifier.padding(top = 1.dp).size(16.dp),
                            tint = kj.warn,
                        )
                        Text(
                            text = phrase("Changed today: {1} {2} (was {3})", word, quay.label, call.plannedLabel),
                            color = kj.warn,
                            fontSize = 14.sp,
                            lineHeight = 18.sp,
                            fontWeight = FontWeight.Bold,
                        )
                    }
                }
                if (unknownPlat) {
                    Row(
                        modifier = Modifier.semantics(mergeDescendants = true) {},
                        verticalAlignment = Alignment.Top,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Icon(
                            KIcons.Info,
                            contentDescription = null,
                            modifier = Modifier.padding(top = 1.dp).size(16.dp),
                            tint = kj.ink2,
                        )
                        Text(
                            text = tr("Platform or bay unknown. Map pin shows the stop."),
                            color = kj.ink2,
                            fontSize = 14.sp,
                            lineHeight = 18.sp,
                        )
                    }
                }
            }
            if (clickAction != null) {
                Icon(KIcons.Map, contentDescription = null, modifier = Modifier.size(18.dp), tint = kj.ink2)
            }
        }
    }
}

/** Matches `.kj .crowd-forecast` with 3-bar ascending occupancy indicator per class. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun OccupancySummary(value: Occupancy) {
    val kj = kjColors()
    fun levelInt(level: OccupancyLevel): Int =
        when (level) {
            OccupancyLevel.OCCUPANCY_LEVEL_LOW -> 1
            OccupancyLevel.OCCUPANCY_LEVEL_MEDIUM -> 2
            OccupancyLevel.OCCUPANCY_LEVEL_HIGH -> 3
            else -> 0
        }
    val first = levelInt(value.first)
    val second = levelInt(value.second)
    if (first == 0 && second == 0) return

    @Composable
    fun CrowdBars(cls: String, level: Int) {
        val word =
            when (level) {
                1 -> tr("low")
                2 -> tr("moderate")
                else -> tr("high")
            }
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            Row(
                modifier = Modifier.clearAndSetSemantics {},
                verticalAlignment = Alignment.Bottom,
                horizontalArrangement = Arrangement.spacedBy(1.dp),
            ) {
                val heights = listOf(4.dp, 7.dp, 10.dp)
                for (n in 1..3) {
                    Box(
                        Modifier.width(3.dp).height(heights[n - 1]).background(if (n <= level) kj.ink2 else kj.tonal2),
                    )
                }
            }
            Text("$cls $word", color = kj.ink2, fontSize = 12.sp, lineHeight = 16.sp)
        }
    }

    FlowRow(
        modifier = Modifier.semantics(mergeDescendants = true) {},
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalArrangement = Arrangement.spacedBy(2.dp),
        itemVerticalAlignment = Alignment.CenterVertically,
    ) {
        Text(tr("Expected crowding"), color = kj.ink2, fontSize = 12.sp, lineHeight = 16.sp)
        if (first > 0) CrowdBars(tr("1st"), first)
        if (second > 0) CrowdBars(tr("2nd"), second)
    }
}

/** Matches `.kj .ride-line.follow`: large line badge + arrow + headsign + Follow cue. */
@Composable
private fun RideLine(leg: RideLeg, actions: JourneyActions, follow: Boolean) {
    val kj = kjColors()
    val onTrain = actions.onTrain
    val onFollow = actions.onFollowVehicle?.takeIf { follow && leg.tripId.isNotBlank() }
    val primaryClick = onTrain?.let { { it(leg) } } ?: onFollow?.let { { it(leg) } }

    Surface(
        shape = RoundedCornerShape(12.dp),
        color = kj.card,
        border = BorderStroke(1.dp, kj.line),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth().heightIn(min = 44.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Row(
                modifier =
                    Modifier.weight(1f)
                        .then(
                            if (primaryClick != null)
                                Modifier.clickable(
                                    role = Role.Button,
                                    onClickLabel = tr(if (onTrain != null) "Journey details" else "Follow vehicle"),
                                    onClick = primaryClick,
                                )
                            else Modifier,
                        )
                        .heightIn(min = 44.dp)
                        .padding(
                            start = 8.dp,
                            end = if (onFollow != null && onTrain != null) 4.dp else 12.dp,
                            top = 6.dp,
                            bottom = 6.dp,
                        ),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                KjLineBadge(leg.line, leg.headsign, large = true, showIcon = false)
                Icon(KIcons.Go, contentDescription = null, modifier = Modifier.size(14.dp), tint = kj.ink2)
                Text(
                    text = leg.headsign.ifBlank { leg.to.quay.stationName },
                    modifier = Modifier.weight(1f),
                    color = kj.ink,
                    fontSize = 16.sp,
                    lineHeight = 20.sp,
                    fontWeight = FontWeight.Medium,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            if (onFollow != null && onTrain != null) {
                val followLabel = tr("Follow vehicle")
                Box(
                    modifier =
                        Modifier.heightIn(min = 44.dp)
                            .clip(RoundedCornerShape(12.dp))
                            .clickable(role = Role.Button, onClick = { onFollow(leg) })
                            .semantics { contentDescription = followLabel }
                            .padding(horizontal = 8.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    Box(
                        modifier =
                            Modifier.background(kj.tonal, RoundedCornerShape(999.dp))
                                .border(1.dp, kj.line, RoundedCornerShape(999.dp))
                                .padding(horizontal = 10.dp, vertical = 5.dp),
                        contentAlignment = Alignment.Center,
                    ) {
                        Text(
                            text = tr("Follow"),
                            color = kj.ink,
                            fontSize = 12.5.sp,
                            lineHeight = 16.sp,
                            fontWeight = FontWeight.Bold,
                            maxLines = 1,
                        )
                    }
                }
            } else if (onFollow != null) {
                Text(
                    text = tr("Follow"),
                    modifier = Modifier.padding(end = 12.dp),
                    color = kj.ink2,
                    fontSize = 13.sp,
                    lineHeight = 16.sp,
                    fontWeight = FontWeight.Bold,
                    maxLines = 1,
                )
            }
        }
    }
}

/** Matches `.kj .live-tag` using a calm static concentric beacon (no per-frame composition pulse). */
@Composable
private fun LiveTag(live: Boolean, paused: Boolean = false) {
    val kj = kjColors()
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(5.dp),
    ) {
        if (paused) {
            Icon(KIcons.Clock, contentDescription = null, modifier = Modifier.size(12.dp), tint = kj.ink2)
            Text(
                tr("Live updates paused"),
                color = kj.ink2,
                fontSize = 12.sp,
                lineHeight = 16.sp,
                fontWeight = FontWeight.Medium,
            )
        } else if (live) {
            Box(
                Modifier.size(11.dp).drawBehind {
                    drawCircle(kj.ok.copy(alpha = 0.22f), radius = size.minDimension / 2f)
                    drawCircle(kj.ok, radius = 3.dp.toPx())
                },
            )
            Text(
                tr("Live times"),
                color = kj.ok,
                fontSize = 12.sp,
                lineHeight = 16.sp,
                fontWeight = FontWeight.SemiBold,
            )
        } else {
            Icon(KIcons.Clock, contentDescription = null, modifier = Modifier.size(12.dp), tint = kj.ink2)
            Text(tr("Timetable"), color = kj.ink2, fontSize = 12.sp, lineHeight = 16.sp, fontWeight = FontWeight.Medium)
        }
    }
}

internal data class BoardingDirection(val stop: String, val bearing: Float?)

/**
 * A stop beyond the boarding point helps distinguish opposite platforms. If the next call is skipped, its old compass
 * bearing no longer applies.
 */
internal fun RideLeg.boardingDirection(): BoardingDirection? {
    if (cancelled || from.skipped || onboard) return null
    val skipped = (intermediateList.firstOrNull() ?: to).skipped
    val name =
        towards.takeIf { !skipped && it.isNotBlank() }
            ?: intermediateList.firstOrNull { !it.skipped }?.quay?.stationName
            ?: to.takeIf { !it.skipped }?.quay?.stationName
            ?: return null
    if (name.isBlank()) return null
    val heading = bearing.takeIf { !skipped && hasBearing() && it.isFinite() }?.let { (it % 360f + 360f) % 360f }
    return BoardingDirection(name, heading)
}

private val compass = listOf("north", "north-east", "east", "south-east", "south", "south-west", "west", "north-west")
private val compassDe = listOf("Nord", "Nordost", "Ost", "Südost", "Süd", "Südwest", "West", "Nordwest")
private val compassFr = listOf("nord", "nord-est", "est", "sud-est", "sud", "sud-ouest", "ouest", "nord-ouest")
private val compassIt = listOf("nord", "nord-est", "est", "sud-est", "sud", "sud-ovest", "ovest", "nord-ovest")
private val sideTextPattern =
    Regex(
        "^(?:on (.+?), )?(north|north-east|east|south-east|south|south-west|west|north-west) side of (.+)$",
        RegexOption.IGNORE_CASE,
    )

internal fun compassName(degrees: Float) = compass[(degrees / 45f).roundToInt().mod(8)]

private fun compassIndexOf(c: Compass): Int? =
    when (c) {
        Compass.COMPASS_N -> 0
        Compass.COMPASS_NE -> 1
        Compass.COMPASS_E -> 2
        Compass.COMPASS_SE -> 3
        Compass.COMPASS_S -> 4
        Compass.COMPASS_SW -> 5
        Compass.COMPASS_W -> 6
        Compass.COMPASS_NW -> 7
        else -> null
    }

/**
 * Localizes Kante's boarding side phrase (`"north side of Bahnhofplatz"`, `"on Bärenplatz, west side of the road"`) for
 * Swiss German, French and Italian without changing raw street or place names.
 */
internal fun formatQuaySide(
    side: QuaySide,
    language: String,
    fallbackTranslate: (String) -> String = { it },
): String {
    val raw = side.text.trim()
    val match = raw.takeIf { it.isNotEmpty() }?.let { sideTextPattern.matchEntire(it) }
    val compassIdx =
        compassIndexOf(side.side)
            ?: match?.groupValues?.get(2)?.lowercase()?.let { compass.indexOf(it) }?.takeIf { it >= 0 }
    if (compassIdx == null) {
        if (raw.isEmpty()) return ""
        return fallbackTranslate(raw).replaceFirstChar { it.uppercase() }
    }
    val onPlace = match?.groupValues?.get(1)?.isNotBlank() == true
    val rawTarget = match?.groupValues?.get(3)?.trim().orEmpty()
    val resolvedOf =
        when (side.of) {
            SideOf.SIDE_OF_ROAD,
            SideOf.SIDE_OF_TRAM_TRACK,
            SideOf.SIDE_OF_RAIL_TRACK -> side.of
            else ->
                when (rawTarget.lowercase()) {
                    "the tram tracks" -> SideOf.SIDE_OF_TRAM_TRACK
                    "the tracks" -> SideOf.SIDE_OF_RAIL_TRACK
                    else -> SideOf.SIDE_OF_ROAD
                }
        }
    val isGeneric =
        rawTarget.lowercase() in setOf("the road", "the tram tracks", "the tracks") ||
            (side.street.isBlank() && rawTarget.isBlank())
    val placeOrStreet =
        when {
            onPlace -> side.street.ifBlank { match.groupValues[1] }.trim()
            !isGeneric -> side.street.ifBlank { rawTarget }.trim()
            else -> ""
        }
    val code = language.lowercase().substringBefore('-').substringBefore('_')
    return when (code) {
        "fr" -> {
            val generic =
                when (resolvedOf) {
                    SideOf.SIDE_OF_TRAM_TRACK -> "des voies du tram"
                    SideOf.SIDE_OF_RAIL_TRACK -> "des voies"
                    else -> "de la route"
                }
            when {
                onPlace && placeOrStreet.isNotBlank() -> "Sur $placeOrStreet, côté ${compassFr[compassIdx]} $generic"
                placeOrStreet.isNotBlank() -> "Côté ${compassFr[compassIdx]} de $placeOrStreet"
                else -> "Côté ${compassFr[compassIdx]} $generic"
            }
        }
        "de" -> {
            val generic =
                when (resolvedOf) {
                    SideOf.SIDE_OF_TRAM_TRACK -> "der Tramgleise"
                    SideOf.SIDE_OF_RAIL_TRACK -> "der Gleise"
                    else -> "der Strasse"
                }
            when {
                onPlace && placeOrStreet.isNotBlank() -> "Auf $placeOrStreet, ${compassDe[compassIdx]}seite $generic"
                placeOrStreet.isNotBlank() -> "${compassDe[compassIdx]}seite von $placeOrStreet"
                else -> "${compassDe[compassIdx]}seite $generic"
            }
        }
        "it" -> {
            val generic =
                when (resolvedOf) {
                    SideOf.SIDE_OF_TRAM_TRACK -> "dei binari del tram"
                    SideOf.SIDE_OF_RAIL_TRACK -> "dei binari"
                    else -> "della strada"
                }
            when {
                onPlace && placeOrStreet.isNotBlank() -> "Su $placeOrStreet, lato ${compassIt[compassIdx]} $generic"
                placeOrStreet.isNotBlank() -> "Lato ${compassIt[compassIdx]} di $placeOrStreet"
                else -> "Lato ${compassIt[compassIdx]} $generic"
            }
        }
        "en" -> {
            if (raw.isNotEmpty()) raw.replaceFirstChar { it.uppercase() }
            else {
                val generic =
                    when (resolvedOf) {
                        SideOf.SIDE_OF_TRAM_TRACK -> "the tram tracks"
                        SideOf.SIDE_OF_RAIL_TRACK -> "the tracks"
                        else -> "the road"
                    }
                when {
                    onPlace && placeOrStreet.isNotBlank() ->
                        "On $placeOrStreet, ${compass[compassIdx]} side of $generic"
                    placeOrStreet.isNotBlank() ->
                        "${compass[compassIdx].replaceFirstChar { it.uppercase() }} side of $placeOrStreet"
                    else -> "${compass[compassIdx].replaceFirstChar { it.uppercase() }} side of $generic"
                }
            }
        }
        else -> (if (raw.isNotEmpty()) fallbackTranslate(raw) else "").replaceFirstChar { it.uppercase() }
    }
}

@Composable
internal fun quaySideText(side: QuaySide): String {
    val language = currentTranslationSnapshot().language
    return formatQuaySide(side, language, currentTranslator())
}

/**
 * A vehicle can continue under another name. Give each line its own expandable stops without adding a transfer or
 * duplicating the join.
 */
internal fun Part.Ride.sections(): List<Part.Ride> = buildList {
    var start = 0
    for (n in turns() + legs.size) {
        val section = Part.Ride(index + start, legs.subList(start, n))
        add(
            section.copy(
                vias =
                    vias.filter { v ->
                        if (v.passing == null) if (v.before) start == 0 else n == legs.size
                        else
                            (section.intermediate() + section.to).any {
                                it.quay.stationId == v.passing.quay.stationId
                            }
                    },
            ),
        )
        start = n
    }
}

@Composable
internal fun RideBlock(
    part: Part.Ride,
    next: Part.Ride?,
    actions: JourneyActions,
    stepFree: Boolean,
    beforeLadder: List<ChangeStop>? = null,
    afterLadder: List<ChangeStop>? = null,
) {
    val dark = darkSheet
    val sections = remember(part) { part.sections() }
    Column(Modifier.fillMaxWidth()) {
        for ((i, section) in sections.withIndex()) {
            val prevSection = sections.getOrNull(i - 1)
            val prevPaint = prevSection?.let { lineColors(it.first.line, it.first.headsign).stroke(dark) }
            RideSection(
                part = section,
                previous = prevSection?.to,
                previousPaint = prevPaint,
                next = next,
                actions = actions,
                stepFree = stepFree,
                follow = i == 0 && !part.cancelled,
                split = part.split?.takeIf { !part.cancelled && !part.from.skipped && !part.to.skipped },
                showAlternatives = part.legs.size == 1,
                fromLadder = i == 0 && beforeLadder != null,
                beforeLadder = if (i == 0) beforeLadder else null,
                afterLadder = if (i == sections.lastIndex) afterLadder else null,
            )
        }
        if (afterLadder == null) {
            val last = part.legs.last()
            AlightStopRow(part, lineColors(last.line, last.headsign).stroke(dark), actions)
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun RideSection(
    part: Part.Ride,
    previous: StopCall?,
    previousPaint: Color?,
    next: Part.Ride?,
    actions: JourneyActions,
    stepFree: Boolean,
    follow: Boolean,
    split: TrainSplit?,
    showAlternatives: Boolean,
    fromLadder: Boolean,
    beforeLadder: List<ChangeStop>?,
    afterLadder: List<ChangeStop>?,
) {
    val kj = kjColors()
    val reduced = reduceJourneyMotion()
    var expanded by rememberSaveable(part.first.tripId, part.index) { mutableStateOf(false) }
    val legs = part.legs
    val rawStops = remember(part) { part.intermediate() }
    // Exclude stops already rendered by an adjacent transfer ladder (mirrors ownStops() in leeway.ts).
    val stops =
        remember(rawStops, beforeLadder, afterLadder) {
            val minSeq = beforeLadder?.lastOrNull()?.board?.seq?.takeIf { it > 0 }
            val maxSeq = afterLadder?.firstOrNull()?.alight?.seq?.takeIf { it > 0 }
            rawStops.filter { stop ->
                val seq = stop.seq
                if (seq <= 0) true else (minSeq == null || seq > minSeq) && (maxSeq == null || seq < maxSeq)
            }
        }
    val paint = lineColors(part.first.line, part.first.headsign).stroke(kj.dark)
    val live = part.from.delay(true) != null || part.to.delay(false) != null
    val paused = part.legs.any { it.live == LiveState.LIVE_STATE_STALE }
    val onboard = part.first.onboard
    val start = beforeLadder?.lastOrNull()?.board?.departure ?: part.from.departure ?: previous?.arrival
    val end = afterLadder?.firstOrNull()?.alight?.arrival ?: part.to.arrival
    // (from one time to the other as they stand there)
    val length = if (start != null && end != null) duration(maxOf(0, end - start)) else ""
    val stopCount = stops.size + if (beforeLadder == null && afterLadder == null) 1 else 0
    val stopLabel =
        if (stops.isEmpty()) {
            if (stopCount > 0) phrase("Non-stop · {1}", length) else length
        } else {
            val seconds = if (start != null && end != null) maxOf(0, end - start) else 0
            val mins = (seconds / 60.0).roundToInt()
            val unit = if (stopCount == 1) "stop" else "stops"
            when {
                mins in 1..59 -> phrase("{1} $unit · {2} min", stopCount, mins)
                mins >= 60 && mins % 60 == 0 -> phrase("{1} $unit · {2} h", stopCount, mins / 60)
                mins >= 60 ->
                    phrase(
                        "{1} $unit · {2} h {3} min",
                        stopCount,
                        mins / 60,
                        (mins % 60).toString().padStart(2, '0'),
                    )
                else -> "$stopCount " + tr(unit) + " · " + length
            }
        }

    if (previous == null) {
        if (!fromLadder) BoardStopRow(part, paint, actions, onboard)
    } else {
        // Through-service turn row (.tl-row.turn): gradient rail + "Stay on board"
        val open = actions.onStation?.takeIf { part.from.hasQuay() && !part.from.skipped }
        TlRideRow(
            stroke = paint,
            previousStroke = previousPaint ?: paint,
            kind = RideRailKind.TURN,
            click = open?.let { { it(part.from.quay) } },
            timeContent = { StopTimeColumn(previous, boarding = false, bold = true) },
        ) {
            Column(Modifier.weight(1f)) {
                Text(
                    text = tr("Stay on board"),
                    color = kj.ink,
                    fontSize = 19.sp,
                    lineHeight = 24.sp,
                    fontWeight = FontWeight.ExtraBold,
                )
                val name = part.from.quay.stationName
                if (!part.from.skipped && name.isNotBlank()) {
                    val atLine = buildAnnotatedString {
                        append(tr(if (split?.next === part.first) "Train splits at" else "at"))
                        append(' ')
                        withStyle(SpanStyle(color = kj.ink, fontWeight = FontWeight.SemiBold)) {
                            append(name)
                        }
                    }
                    Text(atLine, color = kj.ink2, fontSize = 15.sp, lineHeight = 20.sp)
                }
            }
        }
    }

    // Ride body row (.tl-row with continuous 16dp rail)
    TlRideRow(stroke = paint, kind = RideRailKind.MIDDLE) {
        Column(
            modifier = Modifier.weight(1f),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            if (part.cancelled) {
                KjSpareChip(tr("Cancelled"), SpareLevel.MISSED)
            }
            if (previous == null && !onboard) {
                StandCard(part.first, part.index, stepFree, actions)
            }
            val boardable = remember(part) { part.boardingTrain() != null }
            val strip = previous == null && !onboard && actions.boarding != null && boardable
            if (strip) {
                BoardingStrip(part, actions)
            }
            RideLine(part.first, actions, follow = follow)
            if (previous == null && split != null) {
                Notice(
                    phrase(
                        if (onboard) "Stay in the section for {1}. Train splits at {2}."
                        else "Board the section for {1}. Train splits at {2}.",
                        split.destination,
                        split.at,
                    ),
                )
            }
            // (where one gets off there, the stop itself says it, unless a ladder is drawn in its place)
            part.vias.forEach { via ->
                if (via.passing != null)
                    ViaText(
                        tr("Via") + " " + via.name + " · " + swissTime(via.passing.arrival ?: via.passing.departure),
                    )
                else if (afterLadder != null && !via.before) ViaText(tr("Via") + " " + via.name + stayText(via))
            }
            if (part.from.hasOccupancy() && !strip) {
                OccupancySummary(part.from.occupancy)
            }
            val headway = legs.firstOrNull { it.headwayS > 0 }?.headwayS
            if (headway != null) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Icon(KIcons.Clock, contentDescription = null, modifier = Modifier.size(14.dp), tint = kj.ink2)
                    Text(
                        text = phrase("Runs about every {1}; times are approximate", duration(headway)),
                        color = kj.ink2,
                        fontSize = 14.sp,
                        lineHeight = 18.sp,
                    )
                }
            }
            when (part.first.bikes) {
                Bikes.BIKES_RESERVATION ->
                    Text(tr("Bike reservation required"), color = kj.ink2, fontSize = 14.sp, lineHeight = 18.sp)
                Bikes.BIKES_NONE -> Text(tr("No bikes"), color = kj.ink2, fontSize = 14.sp, lineHeight = 18.sp)
                else -> Unit
            }
            if (
                stepFree &&
                    previous == null &&
                    !onboard &&
                    remember(part) { listOf(part).boardingNotice()?.issue == AccessIssue.BOARDING_UNKNOWN }
            ) {
                Text(
                    text = tr("Step-free boarding and paths can’t be guaranteed. Check with the operator."),
                    color = kj.ink2,
                    fontSize = 13.sp,
                    lineHeight = 17.sp,
                )
            }
            // .ride-sum: stops expander (or Non-stop) + LiveTag (wraps cleanly at 1.3x+ on 360dp)
            val wrapSummary = LocalDensity.current.fontScale >= 1.25f
            if (wrapSummary) {
                FlowRow(
                    modifier = Modifier.fillMaxWidth().heightIn(min = 36.dp),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                    itemVerticalAlignment = Alignment.CenterVertically,
                ) {
                    if (stops.isNotEmpty()) {
                        Disclosure(
                            expanded,
                            { expanded = !expanded },
                            Modifier.padding(end = 8.dp),
                            iconTint = kj.ink,
                        ) {
                            Text(
                                text = stopLabel,
                                color = kj.ink,
                                fontSize = 14.sp,
                                lineHeight = 18.sp,
                                fontWeight = FontWeight.Bold,
                            )
                        }
                    } else {
                        Text(
                            text = stopLabel,
                            modifier = Modifier.padding(end = 8.dp, top = 6.dp, bottom = 6.dp),
                            color = kj.ink2,
                            fontSize = 14.sp,
                            lineHeight = 18.sp,
                        )
                    }
                    if (previous == null) LiveTag(live, paused)
                }
            } else {
                Row(
                    modifier = Modifier.fillMaxWidth().heightIn(min = 36.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    if (stops.isNotEmpty()) {
                        Disclosure(expanded, { expanded = !expanded }, Modifier.weight(1f), iconTint = kj.ink) {
                            Text(
                                text = stopLabel,
                                color = kj.ink,
                                fontSize = 14.sp,
                                lineHeight = 18.sp,
                                fontWeight = FontWeight.Bold,
                            )
                        }
                    } else {
                        Text(
                            text = stopLabel,
                            modifier = Modifier.weight(1f).padding(vertical = 6.dp),
                            color = kj.ink2,
                            fontSize = 14.sp,
                            lineHeight = 18.sp,
                        )
                    }
                    if (previous == null) LiveTag(live, paused)
                }
            }
            if (showAlternatives && !onboard && part.first.otherWaysCount > 0) {
                OtherWays(part.first, next?.from?.departure)
            }
        }
    }

    // Animated intermediate stops (.tl-row.mid) with uninterrupted 16dp rail
    AnimatedVisibility(
        visible = expanded && stops.isNotEmpty(),
        enter = if (reduced) fadeIn(tween(1)) else expandVertically(tween(260, easing = KjEase)) + fadeIn(tween(200)),
        exit = if (reduced) fadeOut(tween(1)) else shrinkVertically(tween(220, easing = KjEase)) + fadeOut(tween(150)),
    ) {
        Column(Modifier.fillMaxWidth()) {
            for (call in stops) {
                IntermediateStopRow(call, paint, actions)
            }
        }
    }
}
