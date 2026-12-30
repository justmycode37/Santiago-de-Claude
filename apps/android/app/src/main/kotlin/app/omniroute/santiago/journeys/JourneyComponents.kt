package app.omniroute.santiago.journeys

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.snap
import androidx.compose.animation.core.tween
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.layout.layout
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.constrainHeight
import androidx.compose.ui.unit.constrainWidth
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import app.omniroute.santiago.board.isPlatformChanged
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.StationIdentity
import app.omniroute.santiago.transfers.directionsUnavailable
import app.omniroute.santiago.ui.tr
import kante.v1.Journey
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Quay
import kante.v1.QuayNoun
import kante.v1.StopCall
import kotlin.math.abs
import kotlin.math.roundToInt
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.collectLatest

// Route labels and place names stay untouched. Resolve the web dictionary's numbered templates
// before putting the time, station or count into the translated sentence.
@Composable
internal fun phrase(pattern: String, vararg args: Any): String {
    var result = tr(pattern)
    args.forEachIndexed { i, arg -> result = result.replace("{" + (i + 1) + "}", arg.toString()) }
    return result
}

/**
 * Sleeps until the next quarter of a minute. "in 3 min" for a departure on the minute flips on time. Walks and
 * real-time departures start at any second, so their "Leave now" is at most 15 s late. The rest of [TICK_SLACK_MS]
 * keeps a timer that fires a little early from reading the second before.
 */
internal fun journeyTickDelayMs(nowMs: Long): Long = TICK_MS - Math.floorMod(nowMs, TICK_MS) + TICK_SLACK_MS

private const val TICK_MS = 15_000L
private const val TICK_SLACK_MS = 20L

@Composable
internal fun journeyNow(): Long {
    val owner = LocalLifecycleOwner.current
    val now by
        produceState(EngineClock.nowS().toLong(), owner) {
            owner.lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
                EngineClock.offsetMs.collectLatest {
                    while (true) {
                        val nowMs = EngineClock.nowMs()
                        value = nowMs / 1_000L
                        delay(journeyTickDelayMs(nowMs))
                    }
                }
            }
        }
    return now
}

// Keep the list measured while the sheet peeks so the draggable sheet keeps its anchors,
// scroll position and expanded directions. Unplaced controls can't receive stray taps.
internal fun Modifier.listWhenExpanded(collapsed: Boolean): Modifier = layout { measurable, constraints ->
    val list = measurable.measure(constraints)
    layout(list.width, list.height) { if (!collapsed) list.placeRelative(0, 0) }
}

internal fun Modifier.expandOnTap(collapsed: Boolean, onExpand: (() -> Unit)?): Modifier =
    if (collapsed && onExpand != null) clickable(role = Role.Button, onClick = onExpand) else this

internal val darkSheet: Boolean
    @Composable get() = MaterialTheme.colorScheme.surface.luminance() < .4f

internal val warningColor: Color
    @Composable get() = kjColors().warn

internal val liveColor: Color
    @Composable get() = kjColors().ok

internal fun String.hexColor(): Color = Color(0xFF000000L or drop(1).toLong(16))

internal fun LineColors.stroke(dark: Boolean) = (if (dark) dline else line).hexColor()

internal fun modeIcon(mode: Mode): ImageVector = KIcons.forMode(mode)

internal fun modeName(mode: Mode) =
    when (mode) {
        Mode.MODE_RAIL -> "Train"
        Mode.MODE_RACK -> "Rack railway"
        Mode.MODE_TRAM -> "Tram"
        Mode.MODE_METRO -> "Metro"
        Mode.MODE_BOAT -> "Boat"
        Mode.MODE_FUNICULAR -> "Funicular"
        Mode.MODE_CABLEWAY -> "Cable car"
        Mode.MODE_LIFT -> "Lift"
        else -> "Bus"
    }

// ---- Timeline grid geometry (matches .kj .tl-row in index.html) ----

internal val TIMELINE_RAIL_WIDTH = 16.dp
internal val TIMELINE_NAME_GAP = 13.dp
internal val TIMELINE_LADDER_WIDTH = 42.dp

@Composable
internal fun timelineTimeWidth(): Dp {
    val scale = LocalDensity.current.fontScale.coerceAtLeast(1f)
    val base = if (LocalLayoutDirection.current == LayoutDirection.Rtl) 64f else 60f
    return (base * scale).dp.coerceAtMost(116.dp)
}

@Composable
internal fun isLargeTextOrRtl(): Boolean =
    LocalDensity.current.fontScale >= 1.15f || LocalLayoutDirection.current == LayoutDirection.Rtl

// ---- Badges (.kj .badge, .kj .badge.lg) ----

@Composable
fun LineBadge(line: Line, headsign: String = "", modifier: Modifier = Modifier) {
    KjLineBadge(line = line, headsign = headsign, modifier = modifier, large = false, showIcon = false)
}

@Composable
internal fun KjLineBadge(
    line: Line,
    headsign: String = "",
    modifier: Modifier = Modifier,
    large: Boolean = false,
    showIcon: Boolean = false,
) {
    val label = lineLabel(line)
    val colors = lineColors(line, headsign)
    val bg = colors.bg.hexColor()
    val fg = colors.fg.hexColor()
    val dark = darkSheet
    val edge = remember(colors, dark) { badgeEdgeColor(colors, dark) }
    val shape = RoundedCornerShape(if (large) 6.dp else 4.dp)
    val drawIcon = showIcon || label.isBlank()
    val isTrain = line.mode == Mode.MODE_RAIL || line.mode == Mode.MODE_RACK
    val description =
        if (isTrain && label.any { it.isLetter() }) label
        else listOf(tr(modeName(line.mode)), label).filter { it.isNotBlank() }.joinToString(" ")
    Row(
        modifier
            .widthIn(min = if (large) 36.dp else 24.dp, max = 144.dp)
            .heightIn(min = if (large) 28.dp else 20.dp)
            .background(bg, shape)
            .then(if (edge != null) Modifier.border(1.dp, edge, shape) else Modifier)
            .padding(
                horizontal = if (large) 7.dp else 5.dp,
                vertical = if (large) 2.dp else 1.dp,
            )
            .clearAndSetSemantics { contentDescription = description },
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(3.dp, Alignment.CenterHorizontally),
    ) {
        if (drawIcon) {
            Icon(modeIcon(line.mode), null, Modifier.size(if (large) 16.dp else 13.dp), tint = fg)
        }
        if (label.isNotBlank()) {
            Text(
                text = label,
                color = fg,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                fontSize = if (large) 16.sp else 12.sp,
                lineHeight = if (large) 21.sp else 16.sp,
                fontWeight = FontWeight.Bold,
                style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
            )
        }
    }
}

// ---- Platform (.kj .plat, .kj .plat.changed) ----

@Composable
internal fun platformName(quay: Quay, compact: Boolean = false): String {
    if (quay.label.isBlank()) return ""
    val noun =
        when (quay.noun) {
            QuayNoun.QUAY_NOUN_PIER -> "Pier"
            QuayNoun.QUAY_NOUN_EDGE,
            QuayNoun.QUAY_NOUN_BAY -> "Bay"
            else -> if (compact) "Pl." else "Platform"
        }
    return tr(noun) + " " + StationIdentity.number(quay.label)
}

@Composable
internal fun PlatformBadge(
    call: StopCall,
    modifier: Modifier = Modifier,
    long: Boolean = false,
    bold: Boolean = false,
    fontSize: TextUnit = 14.sp,
    maxWidth: Dp = 148.dp,
    sectors: String = "",
) {
    val quay = call.quay
    if (quay.label.isBlank()) return
    val kj = kjColors()
    val fontScale = LocalDensity.current.fontScale.coerceAtLeast(1f)
    val effectiveMaxWidth = maxOf(maxWidth, (148f * fontScale).dp.coerceAtMost(260.dp))
    val nounKey =
        when (quay.noun) {
            QuayNoun.QUAY_NOUN_PIER -> "Pier"
            QuayNoun.QUAY_NOUN_EDGE,
            QuayNoun.QUAY_NOUN_BAY -> "Bay"
            else -> if (long) "Platform" else "Pl."
        }
    val noun = tr(nounKey)
    val changed = isPlatformChanged(quay.label, call.plannedLabel)
    val shownSectors = StationIdentity.sectors(quay.label, sectors)
    val spoken =
        platformName(quay, compact = false) +
            (if (shownSectors.isBlank()) ""
            else ", " + tr(if (shownSectors.length == 1) "Sector" else "Sectors") + " " + shownSectors) +
            if (changed) phrase(", changed from {1}", call.plannedLabel) else ""
    val textColor = if (changed) kj.warn else kj.ink
    val bgColor = if (changed) kj.warnBg else kj.tonal
    val borderColor = if (changed) kj.warn.copy(alpha = 0.45f) else kj.line
    val shape = RoundedCornerShape(6.dp)
    val annotated = buildAnnotatedString {
        withStyle(SpanStyle(fontWeight = if (bold) FontWeight.Bold else FontWeight.Medium)) {
            append(noun)
            append(' ')
        }
        withStyle(SpanStyle(fontWeight = FontWeight.Bold)) {
            append(StationIdentity.number(quay.label))
            if (shownSectors.isNotBlank()) append(" $shownSectors")
        }
    }
    Row(
        modifier =
            modifier
                .widthIn(max = effectiveMaxWidth)
                .clearAndSetSemantics { contentDescription = spoken }
                .background(bgColor, shape)
                .border(1.dp, borderColor, shape)
                .padding(horizontal = 6.dp, vertical = 1.5.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(3.dp),
    ) {
        if (changed) {
            Icon(
                imageVector = KIcons.Alert,
                contentDescription = null,
                modifier = Modifier.size(12.dp),
                tint = kj.warn,
            )
        }
        Text(
            text = annotated,
            color = textColor,
            fontSize = fontSize,
            lineHeight = (fontSize.value * 1.2f).sp,
            style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
            maxLines = if (shownSectors.isBlank()) 1 else 2,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

// ---- Delay (.kj .delay, .kj .delay.late) ----

@Composable
internal fun DelayBadge(
    delayMin: Int,
    modifier: Modifier = Modifier,
    fontSize: TextUnit = 12.sp,
) {
    if (delayMin == 0) return
    val kj = kjColors()
    val late = delayMin > 0
    val absMin = abs(delayMin)
    val visual = (if (late) "+" else "−") + "$absMin min"
    val spoken = "$absMin ${tr(if (absMin == 1) "minute" else "minutes")} ${tr(if (late) "late" else "early")}"
    val bg = if (late) kj.alarmBg else kj.okBg
    val fg = if (late) kj.alarm else kj.ok
    Box(
        modifier =
            modifier
                .background(bg, RoundedCornerShape(5.dp))
                .padding(horizontal = 5.dp, vertical = 1.dp)
                .clearAndSetSemantics { contentDescription = spoken },
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text = visual,
            color = fg,
            fontSize = fontSize,
            lineHeight = (fontSize.value * 1.15f).sp,
            fontWeight = FontWeight.Bold,
            style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
            maxLines = 1,
        )
    }
}

@Composable
internal fun changeLabel(count: Int): String =
    when (count) {
        0 -> tr("Direct")
        1 -> phrase("{1} change", count)
        else -> phrase("{1} changes", count)
    }

// ---- Round & Pill Buttons (.kj .round-btn, .kj .pill-btn, .kj .view3d) ----

@Composable
internal fun KjRoundButton(
    onClick: () -> Unit,
    contentDescription: String,
    icon: ImageVector,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    visualSize: Dp = 32.dp,
    iconSize: Dp = 18.dp,
    containerColor: Color = kjColors().tonal,
    contentColor: Color = kjColors().ink,
    selected: Boolean? = null,
) {
    val reduced = reduceJourneyMotion()
    val bg by
        animateColorAsState(
            targetValue = containerColor,
            animationSpec = if (reduced) snap() else tween(180, easing = KjEase),
            label = "roundBg",
        )
    val fg by
        animateColorAsState(
            targetValue = contentColor,
            animationSpec = if (reduced) snap() else tween(180, easing = KjEase),
            label = "roundFg",
        )
    Box(
        modifier =
            modifier
                .size(maxOf(44.dp, visualSize))
                .clip(CircleShape)
                .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
                .semantics {
                    this.contentDescription = contentDescription
                    if (selected != null) this.selected = selected
                }
                .alpha(if (enabled) 1f else 0.35f),
        contentAlignment = Alignment.Center,
    ) {
        Box(
            modifier = Modifier.size(visualSize).background(bg, CircleShape),
            contentAlignment = Alignment.Center,
        ) {
            Icon(icon, contentDescription = null, modifier = Modifier.size(iconSize), tint = fg)
        }
    }
}

@Composable
internal fun KjPillButton(
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    containerColor: Color = kjColors().tonal,
    contentColor: Color = kjColors().ink,
    border: BorderStroke? = null,
    minHeight: Dp = 44.dp,
    horizontalPadding: Dp = 16.dp,
    contentDescription: String? = null,
    content: @Composable RowScope.() -> Unit,
) {
    val shape = RoundedCornerShape(22.dp)
    Surface(
        onClick = onClick,
        enabled = enabled,
        modifier =
            modifier
                .heightIn(min = minHeight)
                .alpha(if (enabled) 1f else 0.4f)
                .then(
                    if (contentDescription != null) Modifier.semantics { this.contentDescription = contentDescription }
                    else Modifier,
                ),
        shape = shape,
        color = containerColor,
        contentColor = contentColor,
        border = border,
    ) {
        Row(
            modifier = Modifier.padding(horizontal = horizontalPadding, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally),
            content = content,
        )
    }
}

/**
 * Matches `.kj .view3d` (dark pill button for 3D station / platform views). When [compact] is true, draws a sleek 32dp
 * pill inside a full 48dp touch target so it can sit inline beside walk metadata without bloating timeline row height.
 */
@Composable
internal fun KjView3DButton(
    label: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    compact: Boolean = false,
) {
    val kj = kjColors()
    if (!compact) {
        KjPillButton(
            onClick = onClick,
            modifier = modifier,
            containerColor = kj.ink,
            contentColor = kj.surface,
            minHeight = 48.dp,
            horizontalPadding = 14.dp,
        ) {
            Icon(KIcons.Cube, contentDescription = null, modifier = Modifier.size(16.dp))
            Text(
                text = label,
                fontSize = 14.sp,
                lineHeight = 18.sp,
                fontWeight = FontWeight.Bold,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
        }
        return
    }
    Box(
        modifier =
            modifier
                .heightIn(min = 48.dp)
                .clip(RoundedCornerShape(24.dp))
                .clickable(role = Role.Button, onClick = onClick),
        contentAlignment = Alignment.Center,
    ) {
        Row(
            modifier =
                Modifier.heightIn(min = 32.dp)
                    .background(kj.ink, RoundedCornerShape(16.dp))
                    .padding(horizontal = 12.dp, vertical = 5.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Icon(KIcons.Cube, contentDescription = null, modifier = Modifier.size(15.dp), tint = kj.surface)
            Text(
                text = label,
                color = kj.surface,
                fontSize = 13.5.sp,
                lineHeight = 17.sp,
                fontWeight = FontWeight.Bold,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

// ---- Tags, Spare Chips & Notices (.kj .tag, .kj .spare, .kj .notice) ----

internal enum class KjTagStyle {
    NEUTRAL,
    STRONG,
    OK,
    WARN,
    ALARM,
    LEVEL,
}

@Composable
internal fun KjTag(
    text: String,
    style: KjTagStyle = KjTagStyle.NEUTRAL,
    modifier: Modifier = Modifier,
) {
    val kj = kjColors()
    val (bg, fg, weight) =
        when (style) {
            KjTagStyle.NEUTRAL -> Triple(kj.tonal, kj.ink2, FontWeight.Medium)
            KjTagStyle.STRONG -> Triple(kj.ink, kj.surface, FontWeight.Bold)
            KjTagStyle.OK -> Triple(kj.okBg, kj.ok, FontWeight.Medium)
            KjTagStyle.WARN -> Triple(kj.warnBg, kj.warn, FontWeight.Medium)
            KjTagStyle.ALARM -> Triple(kj.alarmBg, kj.alarm, FontWeight.Bold)
            KjTagStyle.LEVEL -> Triple(kj.tonal, kj.ink, FontWeight.Bold)
        }
    Box(
        modifier =
            modifier
                .heightIn(min = 20.dp)
                .background(bg, RoundedCornerShape(4.dp))
                .padding(horizontal = 6.dp, vertical = 1.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text = text,
            color = fg,
            fontSize = 12.sp,
            lineHeight = 16.sp,
            fontWeight = weight,
            style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

internal enum class SpareLevel {
    OK,
    TIGHT,
    MISSED,
}

@Composable
internal fun KjSpareChip(
    primary: String,
    level: SpareLevel,
    modifier: Modifier = Modifier,
    secondary: String = "",
) {
    val kj = kjColors()
    val (bg, fg, icon) =
        when (level) {
            SpareLevel.OK -> Triple(kj.okBg, kj.ok, KIcons.Check)
            SpareLevel.TIGHT -> Triple(kj.warnBg, kj.warn, KIcons.Alert)
            SpareLevel.MISSED -> Triple(kj.alarmBg, kj.alarm, KIcons.Alert)
        }
    Row(
        modifier =
            modifier
                .background(bg, RoundedCornerShape(8.dp))
                .padding(start = 8.dp, end = 10.dp, top = 4.dp, bottom = 4.dp)
                .semantics(mergeDescendants = true) {},
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Icon(icon, contentDescription = null, modifier = Modifier.size(15.dp), tint = fg)
        val text = buildAnnotatedString {
            withStyle(SpanStyle(fontWeight = FontWeight.Bold, fontSize = 14.sp)) {
                append(primary)
            }
            if (secondary.isNotBlank()) {
                withStyle(SpanStyle(fontWeight = FontWeight.Normal, fontSize = 12.sp)) {
                    append(secondary)
                }
            }
        }
        Text(text = text, color = fg, lineHeight = 18.sp)
    }
}

/** Matches `.kj .notice` (top journey alerts) and inline alert lines. Never truncates text. */
@Composable
internal fun KjNoticeBanner(message: String, severe: Boolean = false, modifier: Modifier = Modifier) {
    if (message.isBlank()) return
    val kj = kjColors()
    val bg = if (severe) kj.alarmBg else kj.warnBg
    val fg = if (severe) kj.alarm else kj.warn
    val shape = RoundedCornerShape(12.dp)
    Row(
        modifier =
            modifier
                .fillMaxWidth()
                .background(bg, shape)
                .border(1.dp, fg.copy(alpha = if (severe) 0.4f else 0.3f), shape)
                .padding(horizontal = 12.dp, vertical = 9.dp)
                .semantics(mergeDescendants = true) {},
        verticalAlignment = Alignment.Top,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Icon(KIcons.Alert, contentDescription = null, modifier = Modifier.padding(top = 1.dp).size(16.dp), tint = fg)
        Text(
            text = message,
            color = fg,
            fontSize = 14.sp,
            lineHeight = 19.sp,
            fontWeight = if (severe) FontWeight.Bold else FontWeight.Medium,
        )
    }
}

/** Inline quiet alert line (`.kj .jrow-alert` / `.kj .quiet-line.warn`). */
@Composable
internal fun Notice(
    message: String,
    severe: Boolean = false,
    modifier: Modifier = Modifier,
    maxLines: Int = Int.MAX_VALUE,
) {
    if (message.isBlank()) return
    val kj = kjColors()
    val color = if (severe) kj.alarm else kj.warn
    Row(
        modifier = modifier.semantics(mergeDescendants = true) {},
        verticalAlignment = Alignment.Top,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Icon(KIcons.Alert, contentDescription = null, modifier = Modifier.padding(top = 2.dp).size(15.dp), tint = color)
        Text(
            text = message,
            color = color,
            fontSize = 14.sp,
            lineHeight = 18.sp,
            fontWeight = if (severe) FontWeight.SemiBold else FontWeight.Normal,
            maxLines = maxLines,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

/** Matches `.kj .expander` with draw-phase chevron rotation (no per-frame recomposition). */
@Composable
internal fun Disclosure(
    open: Boolean,
    toggle: () -> Unit,
    modifier: Modifier = Modifier,
    iconTint: Color = kjColors().ink,
    content: @Composable RowScope.() -> Unit,
) {
    val name = tr(if (open) "Expanded" else "Collapsed")
    val reduced = reduceJourneyMotion()
    val rotation =
        animateFloatAsState(
            targetValue = if (open) 180f else 0f,
            animationSpec = if (reduced) snap() else tween(220, easing = KjEase),
            label = "expanderChevron",
        )
    Row(
        modifier
            .clip(RoundedCornerShape(8.dp))
            .clickable(role = Role.Button, onClick = toggle)
            .semantics { stateDescription = name }
            .heightIn(min = 44.dp)
            .padding(vertical = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Icon(
            imageVector = KIcons.Down,
            contentDescription = null,
            modifier = Modifier.size(16.dp).graphicsLayer { rotationZ = rotation.value },
            tint = iconTint,
        )
        content()
    }
}

// ---- Leg Chain (.kj .chain) ----

private class OverflowState {
    var overflows by mutableStateOf(false)
}

private fun Modifier.trailingFade(fadeWidth: Dp, overflowState: OverflowState): Modifier =
    this.graphicsLayer {
            compositingStrategy =
                if (overflowState.overflows) {
                    CompositingStrategy.Offscreen
                } else {
                    CompositingStrategy.Auto
                }
        }
        .drawWithContent {
            drawContent()
            if (!overflowState.overflows) return@drawWithContent
            val fadePx = fadeWidth.toPx().coerceAtMost(size.width * 0.4f)
            if (fadePx > 0f) {
                val isRtl = layoutDirection == LayoutDirection.Rtl
                val brush =
                    if (isRtl) {
                        Brush.horizontalGradient(
                            colors = listOf(Color.Transparent, Color.Black),
                            startX = 0f,
                            endX = fadePx,
                        )
                    } else {
                        Brush.horizontalGradient(
                            colors = listOf(Color.Black, Color.Transparent),
                            startX = size.width - fadePx,
                            endX = size.width,
                        )
                    }
                drawRect(brush = brush, blendMode = BlendMode.DstIn)
            }
        }

@Composable
internal fun ChainWalkChip(durationS: Int, over: Boolean = false, modifier: Modifier = Modifier) {
    val kj = kjColors()
    val mins = (durationS / 60.0).roundToInt()
    val label = if (durationS in 1..59) "1" else if (mins < 60) mins.toString() else duration(durationS)
    val spoken = phrase("Walk {1}", duration(durationS)) + if (over) ", " + tr("Longer than your maximum walk") else ""
    val bg = if (over) kj.warnBg else kj.tonal2
    val fg = if (over) kj.warn else kj.ink
    Row(
        modifier =
            modifier
                .heightIn(min = 20.dp)
                .background(bg, RoundedCornerShape(4.dp))
                .padding(start = 3.dp, end = 5.dp, top = 1.dp, bottom = 1.dp)
                .clearAndSetSemantics { contentDescription = spoken },
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(1.dp),
    ) {
        Icon(KIcons.Walk, contentDescription = null, modifier = Modifier.size(14.dp), tint = fg)
        Text(
            text = label,
            color = fg,
            fontSize = 12.sp,
            lineHeight = 16.sp,
            fontWeight = FontWeight.Bold,
            style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
            maxLines = 1,
        )
    }
}

/**
 * A row of route badges, with long walks explicitly shown. Matches `.kj .chain` with trailing fade at normal scale and
 * clean wrapping at large accessibility text scales.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun PartChain(
    parts: List<Part>,
    modifier: Modifier = Modifier,
    longWalkLegs: Set<Int> = emptySet(),
    fadeWidth: Dp = 16.dp,
    allowWrap: Boolean = true,
) {
    val kj = kjColors()
    val shown =
        remember(parts) {
            val hasRide = parts.any { it is Part.Ride }
            parts.filter {
                it is Part.Ride ||
                    !hasRide ||
                    (it is Part.Foot && it.walk.durationS >= 210 && !it.walk.directionsUnavailable)
            }
        }
    val visible = if (shown.size > 7) 6 else shown.size
    val wrap = allowWrap && LocalDensity.current.fontScale >= 1.15f

    @Composable
    fun ChainItems() {
        for (i in 0 until visible) {
            if (i > 0) {
                Icon(KIcons.Right, contentDescription = null, modifier = Modifier.size(12.dp), tint = kj.ink3)
            }
            when (val part = shown[i]) {
                is Part.Ride -> {
                    val label = lineLabel(part.first.line)
                    val (before, after) = part.vias.partition { it.before }
                    @Composable
                    fun Next() =
                        Icon(KIcons.Right, contentDescription = null, modifier = Modifier.size(12.dp), tint = kj.ink3)
                    @Composable
                    fun Via(via: Stopover) {
                        val spoken = tr("Via") + " " + via.name
                        Text(
                            text = spoken,
                            color = kj.ink2,
                            fontSize = 12.sp,
                            lineHeight = 16.sp,
                            maxLines = 1,
                            modifier = Modifier.clearAndSetSemantics { contentDescription = spoken },
                        )
                    }
                    for (via in before) {
                        Via(via)
                        Next()
                    }
                    KjLineBadge(
                        line = part.first.line,
                        headsign = part.first.headsign,
                        large = false,
                        showIcon = showChainModeIcon(part.first.line, label),
                    )
                    for (via in after) {
                        Next()
                        Via(via)
                    }
                }
                is Part.Foot -> ChainWalkChip(part.walk.durationS, over = part.index in longWalkLegs)
            }
        }
        if (shown.size > visible) {
            val extra = shown.size - visible
            val spokenExtra = phrase("and {1} more", extra)
            Text(
                text = "+$extra",
                color = kj.ink2,
                fontSize = 12.sp,
                lineHeight = 16.sp,
                modifier =
                    Modifier.clearAndSetSemantics {
                        contentDescription = spokenExtra
                    },
            )
        }
    }

    if (wrap) {
        FlowRow(
            modifier = modifier,
            horizontalArrangement = Arrangement.spacedBy(4.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp),
            itemVerticalAlignment = Alignment.CenterVertically,
        ) {
            ChainItems()
        }
    } else {
        val overflowState = remember { OverflowState() }
        Layout(
            content = { ChainItems() },
            modifier =
                modifier
                    .clipToBounds()
                    .then(if (fadeWidth > 0.dp) Modifier.trailingFade(fadeWidth, overflowState) else Modifier),
        ) { measurables, constraints ->
            val gapPx = 4.dp.roundToPx()
            val childConstraints =
                Constraints(
                    minWidth = 0,
                    maxWidth = Constraints.Infinity,
                    minHeight = 0,
                    maxHeight = constraints.maxHeight,
                )
            val placeables = measurables.map { it.measure(childConstraints) }
            val totalW = placeables.sumOf { it.width } + (placeables.size - 1).coerceAtLeast(0) * gapPx
            val layoutW = constraints.constrainWidth(totalW)
            val layoutH = constraints.constrainHeight(placeables.maxOfOrNull { it.height } ?: 0)
            val isOverflow = constraints.hasBoundedWidth && totalW > layoutW
            if (overflowState.overflows != isOverflow) {
                overflowState.overflows = isOverflow
            }
            layout(layoutW, layoutH) {
                var x = 0
                for (placeable in placeables) {
                    placeable.placeRelative(x, (layoutH - placeable.height) / 2)
                    x += placeable.width + gapPx
                }
            }
        }
    }
}

// ---- Time Bar (.kj .tbar) ----

/**
 * The web sheet's time bar. Its ride lengths, dotted changes and exposed stretches all use the same clock scale.
 * Mirrors `.kj .tbar` geometry, colors, and RTL direction, while tinting tight/missed transfers and muting cancelled
 * segments for immediate scanability.
 */
@Composable
internal fun RouteBar(
    journey: Journey,
    rides: List<Part.Ride>,
    outside: Exposure?,
    modifier: Modifier = Modifier,
    changes: List<Transfer> = emptyList(),
    transferMarginS: Int = 0,
    cancelled: Boolean = false,
    ringSurface: Color? = null,
) {
    val kj = kjColors()
    val dark = kj.dark
    val rideColors = remember(rides, dark) { rides.map { lineColors(it.first.line, it.first.headsign).stroke(dark) } }
    val transferByAfterIndex = remember(changes) { changes.associateBy { it.after.index } }
    Canvas(modifier.height(20.dp).clearAndSetSemantics {}) {
        val endRadius = 4.5.dp.toPx()
        val run = size.width - endRadius * 2f
        if (run <= 0f) return@Canvas
        val centerY = size.height / 2f
        val span = maxOf(60, journey.arr - journey.dep)
        val isRtl = layoutDirection == LayoutDirection.Rtl

        fun frac(t: Number): Float = ((t.toDouble() - journey.dep) / span).coerceIn(0.0, 1.0).toFloat()
        fun xOfFrac(f: Float): Float = if (isRtl) size.width - endRadius - run * f else endRadius + run * f
        fun x(t: Number): Float = xOfFrac(frac(t))

        // .tbar-base: dotted baseline in --dot
        val dotRadius = 1.6.dp.toPx()
        val dotStep = 7.dp.toPx()
        var dotX = 4.dp.toPx() + dotRadius
        val dotEnd = size.width - 4.dp.toPx() - dotRadius
        while (dotX <= dotEnd) {
            drawCircle(kj.dot, dotRadius, Offset(dotX, centerY))
            dotX += dotStep
        }

        // .tbar-ride: 6dp rounded pill bars, minimum 4% width so short rides remain legible
        val barH = 6.dp.toPx()
        val barCorner = CornerRadius(3.dp.toPx(), 3.dp.toPx())
        val minRideW = maxOf(size.width * 0.04f, 6.dp.toPx())
        for ((i, ride) in rides.withIndex()) {
            val dep = ride.from.departure ?: continue
            val arr = ride.to.arrival ?: continue
            val x1 = x(dep)
            val x2 = x(arr)
            val left = minOf(x1, x2)
            val rawW = abs(x2 - x1)
            val w = maxOf(rawW, minRideW).coerceAtMost(size.width - left)
            val rideCancelled = cancelled || ride.cancelled
            val fill = if (rideCancelled) rideColors[i].copy(alpha = 0.38f) else rideColors[i]
            drawRoundRect(
                color = fill,
                topLeft = Offset(left, centerY - barH / 2f),
                size = Size(w, barH),
                cornerRadius = barCorner,
            )
            if (rideCancelled) {
                drawRoundRect(
                    color = kj.alarm.copy(alpha = 0.7f),
                    topLeft = Offset(left, centerY - barH / 2f),
                    size = Size(w, barH),
                    cornerRadius = barCorner,
                    style = Stroke(width = 1.dp.toPx()),
                )
            }
        }

        // .tbar-out: "Less outside" exposed stretches (roof at 45% alpha)
        outside?.spans?.forEach {
            if (!it.cover.outside) return@forEach
            val x1 = x(it.start)
            val x2 = x(it.end)
            val w = abs(x2 - x1)
            if (w < size.width * 0.005f) return@forEach
            drawRoundRect(
                color = kj.out.copy(alpha = if (it.cover == Cover.ROOF) 0.45f else 1f),
                topLeft = Offset(minOf(x1, x2), centerY - barH / 2f),
                size = Size(w, barH),
                cornerRadius = barCorner,
            )
        }

        // .tbar-change: 10dp diameter rings filled with --card (or alarm/warn tint when tight/missed)
        val changeRadius = 4.dp.toPx()
        val changeStroke = 2.dp.toPx()
        for (i in 1 until rides.size) {
            val previous = rides[i - 1].to.arrival ?: continue
            val next = rides[i].from.departure ?: continue
            val cx = (x(previous) + x(next)) * 0.5f
            val at = Offset(cx, centerY)
            val transfer = transferByAfterIndex[rides[i].index]
            val ringFill =
                when {
                    transfer?.missed == true -> kj.alarmBg
                    transfer?.level(transferMarginS) == SpareLevel.TIGHT -> kj.warnBg
                    else -> ringSurface ?: kj.card
                }
            val ringStroke =
                when {
                    transfer?.missed == true -> kj.alarm
                    transfer?.level(transferMarginS) == SpareLevel.TIGHT -> kj.warn
                    else -> kj.ink
                }
            drawCircle(ringFill, changeRadius + changeStroke / 2f, at)
            drawCircle(ringStroke, changeRadius, at, style = Stroke(changeStroke))
        }

        // .tbar-end a / b: solid endpoints
        val endColor = if (cancelled) kj.ink3 else kj.ink
        drawCircle(endColor, endRadius, Offset(endRadius, centerY))
        drawCircle(endColor, endRadius, Offset(size.width - endRadius, centerY))
    }
}

// ---- Timeline Origin / Destination Place Row (.kj .tl-place, .od-ring, .od-pin) ----

@Composable
internal fun PlaceRow(
    time: Int?,
    name: String,
    isOrigin: Boolean,
    modifier: Modifier = Modifier,
) {
    if (name.isBlank()) return
    val kj = kjColors()
    val timeW = timelineTimeWidth()
    Row(
        modifier =
            modifier.fillMaxWidth().heightIn(min = 32.dp).padding(horizontal = 16.dp).semantics(
                mergeDescendants = true,
            ) {},
        verticalAlignment = Alignment.Top,
    ) {
        Text(
            text = swissTime(time),
            modifier = Modifier.width(timeW).padding(top = 6.dp, bottom = 6.dp, end = 6.dp),
            color = kj.ink,
            fontSize = 16.sp,
            lineHeight = 20.sp,
            fontWeight = FontWeight.Bold,
            style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
            maxLines = 1,
        )
        Box(
            modifier = Modifier.width(TIMELINE_RAIL_WIDTH).padding(top = if (isOrigin) 8.dp else 7.dp),
            contentAlignment = Alignment.TopCenter,
        ) {
            if (isOrigin) {
                Canvas(Modifier.size(14.dp)) {
                    val stroke = 4.dp.toPx()
                    val r = (size.minDimension - stroke) / 2f
                    drawCircle(kj.surface, r + stroke / 2f)
                    drawCircle(kj.ink, r, style = Stroke(stroke))
                }
            } else {
                // Teardrop pin matching .od-pin: ink teardrop with Sun (#FFD34B) center
                Canvas(Modifier.size(16.dp)) {
                    val cx = size.width / 2f
                    val r = 6.dp.toPx()
                    val cy = r + 0.5.dp.toPx()
                    val tipY = size.height
                    val pin =
                        Path().apply {
                            moveTo(cx, tipY)
                            cubicTo(cx - r * 0.55f, cy + r * 0.9f, cx - r, cy + r * 0.45f, cx - r, cy)
                            arcTo(
                                rect = androidx.compose.ui.geometry.Rect(cx - r, cy - r, cx + r, cy + r),
                                startAngleDegrees = 180f,
                                sweepAngleDegrees = 180f,
                                forceMoveTo = false,
                            )
                            cubicTo(cx + r, cy + r * 0.45f, cx + r * 0.55f, cy + r * 0.9f, cx, tipY)
                            close()
                        }
                    drawPath(pin, kj.ink)
                    drawCircle(kj.brand, 2.8.dp.toPx(), Offset(cx, cy))
                }
            }
        }
        Text(
            text = name,
            modifier = Modifier.weight(1f).padding(start = TIMELINE_NAME_GAP, top = 6.dp, bottom = 6.dp),
            color = kj.ink,
            fontSize = 16.sp,
            lineHeight = 20.sp,
            fontWeight = FontWeight.Bold,
        )
    }
}
