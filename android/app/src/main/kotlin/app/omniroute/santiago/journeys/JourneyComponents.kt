package app.omniroute.santiago.journeys

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.DirectionsWalk
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.layout
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.transfers.directionsUnavailable
import app.omniroute.santiago.ui.tr
import kante.v1.Journey
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Quay
import kante.v1.QuayNoun
import kante.v1.StopCall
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

@Composable
internal fun journeyNow(): Long {
    val owner = LocalLifecycleOwner.current
    val now by produceState(EngineClock.nowS().toLong(), owner) {
        owner.lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            EngineClock.offsetMs.collectLatest {
                while (true) {
                    value = EngineClock.nowS().toLong()
                    delay(15_000)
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
    @Composable get() = if (darkSheet) Color(0xFFFFC173) else Color(0xFF884200)

internal val liveColor: Color
    @Composable get() = if (darkSheet) Color(0xFF83D9B6) else Color(0xFF006747)

internal fun String.hexColor(): Color = Color(0xFF000000L or drop(1).toLong(16))
internal fun LineColors.stroke(dark: Boolean) = (if (dark) dline else line).hexColor()

internal fun modeIcon(mode: Mode): ImageVector = when (mode) {
    Mode.MODE_RAIL, Mode.MODE_RACK -> Icons.Default.Train
    Mode.MODE_TRAM -> Icons.Default.Tram
    Mode.MODE_METRO -> Icons.Default.Subway
    Mode.MODE_BOAT -> Icons.Default.DirectionsBoat
    Mode.MODE_FUNICULAR, Mode.MODE_CABLEWAY, Mode.MODE_LIFT -> Icons.Default.DirectionsTransit
    else -> Icons.Default.DirectionsBus
}

private fun modeName(mode: Mode) = when (mode) {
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

@Composable
fun LineBadge(line: Line, headsign: String = "", modifier: Modifier = Modifier) {
    val label = lineLabel(line)
    val colors = lineColors(line, headsign)
    val fg = colors.fg.hexColor()
    val shape = RoundedCornerShape(5.dp)
    val description = tr(modeName(line.mode)) + " " + label
    Row(
        modifier.widthIn(max = 144.dp)
            .background(colors.bg.hexColor(), shape)
            .border(1.dp, fg.copy(alpha = .22f), shape)
            .padding(horizontal = 5.dp, vertical = 2.dp)
            .clearAndSetSemantics { contentDescription = description },
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(3.dp),
    ) {
        Icon(modeIcon(line.mode), null, Modifier.size(15.dp), tint = fg)
        Text(label, color = fg, maxLines = 1, overflow = TextOverflow.Ellipsis,
            style = MaterialTheme.typography.labelMedium.copy(fontSize = 13.sp, fontWeight = FontWeight.Bold))
    }
}

@Composable
internal fun platformName(quay: Quay, compact: Boolean = false): String {
    if (quay.label.isBlank()) return ""
    val noun = when (quay.noun) {
        QuayNoun.QUAY_NOUN_PIER -> "Pier"
        QuayNoun.QUAY_NOUN_EDGE, QuayNoun.QUAY_NOUN_BAY -> "Bay"
        else -> if (compact) "Pl." else "Platform"
    }
    return tr(noun) + " " + quay.label
}

@Composable
internal fun PlatformBadge(call: StopCall, modifier: Modifier = Modifier) {
    val label = platformName(call.quay, compact = true)
    if (label.isEmpty()) return
    val changed = call.plannedLabel.isNotBlank() && call.plannedLabel != call.quay.label
    val colors = MaterialTheme.colorScheme
    val textColor = if (changed) colors.onErrorContainer else colors.onSurface
    val background = if (changed) colors.errorContainer else colors.surfaceContainerHigh
    val spoken = platformName(call.quay) + if (changed) phrase(", changed from {1}", call.plannedLabel) else ""
    Text(if (changed) "! $label" else label,
        modifier.widthIn(max = 132.dp)
            .background(background, RoundedCornerShape(5.dp))
            .padding(horizontal = 6.dp, vertical = 2.dp)
            .clearAndSetSemantics { contentDescription = spoken },
        color = textColor, style = MaterialTheme.typography.labelMedium,
        fontWeight = FontWeight.Bold, maxLines = 2, overflow = TextOverflow.Ellipsis)
}

@Composable
internal fun changeLabel(count: Int): String = when (count) {
    0 -> tr("Direct")
    1 -> phrase("{1} change", count)
    else -> phrase("{1} changes", count)
}

@Composable
internal fun Notice(message: String, severe: Boolean = false, modifier: Modifier = Modifier) {
    if (message.isBlank()) return
    val color = if (severe) MaterialTheme.colorScheme.error else warningColor
    Row(modifier.semantics(mergeDescendants = true) {}, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        Icon(Icons.Default.WarningAmber, null, Modifier.size(18.dp), tint = color)
        Text(message, color = color, style = MaterialTheme.typography.bodySmall, fontWeight = FontWeight.Medium)
    }
}

@Composable
internal fun Disclosure(open: Boolean, toggle: () -> Unit, modifier: Modifier = Modifier,
                        content: @Composable RowScope.() -> Unit) {
    val name = tr(if (open) "Expanded" else "Collapsed")
    Row(modifier.clip(RoundedCornerShape(10.dp))
        .clickable(role = Role.Button, onClick = toggle)
        .semantics { stateDescription = name }
        .heightIn(min = 44.dp).padding(horizontal = 3.dp, vertical = 4.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
        Icon(if (open) Icons.Default.ExpandLess else Icons.Default.ExpandMore, null, Modifier.size(18.dp),
            tint = MaterialTheme.colorScheme.primary)
        content()
    }
}

/** A row of route badges, with long walks explicitly shown. It wraps with the text scale. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun PartChain(parts: List<Part>, modifier: Modifier = Modifier) {
    val hasRide = parts.any { it is Part.Ride }
    val shown = parts.filter {
        it is Part.Ride || !hasRide || (it is Part.Foot && it.walk.durationS >= 210 && !it.walk.directionsUnavailable)
    }
    val visible = if (shown.size > 7) 6 else shown.size
    FlowRow(modifier, horizontalArrangement = Arrangement.spacedBy(2.dp), verticalArrangement = Arrangement.spacedBy(3.dp)) {
        for (i in 0 until visible) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                if (i > 0) Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, null, Modifier.size(14.dp),
                    tint = MaterialTheme.colorScheme.onSurfaceVariant)
                when (val part = shown[i]) {
                    is Part.Ride -> LineBadge(part.first.line, part.first.headsign)
                    is Part.Foot -> {
                        Row(Modifier.background(MaterialTheme.colorScheme.surfaceContainerHighest, RoundedCornerShape(6.dp))
                            .padding(horizontal = 4.dp, vertical = 2.dp), verticalAlignment = Alignment.CenterVertically) {
                            Icon(Icons.AutoMirrored.Filled.DirectionsWalk, tr("On foot"), Modifier.size(15.dp))
                            Text(duration(part.walk.durationS), style = MaterialTheme.typography.labelMedium)
                        }
                    }
                }
            }
        }
        if (shown.size > visible) Text("+" + (shown.size - visible), style = MaterialTheme.typography.labelLarge)
    }
}

/** The web sheet's time bar. Its ride lengths, dotted changes and exposed stretches all use
 * the same clock scale. All numeric detail is also available in text. */
@Composable
internal fun RouteBar(journey: Journey, rides: List<Part.Ride>, outside: Exposure?, modifier: Modifier = Modifier) {
    val dot = MaterialTheme.colorScheme.onSurface
    val ground = MaterialTheme.colorScheme.surface
    val exposure = if (darkSheet) Color(0xFF80D2F7) else Color(0xFF097BBA)
    val dark = darkSheet
    val colors = rides.map { lineColors(it.first.line, it.first.headsign).stroke(dark) }
    Canvas(modifier.height(22.dp)) {
        val ring = minOf(4.5.dp.toPx(), size.width / 2)
        val run = size.width - ring * 2
        if (run <= 0f) return@Canvas
        val center = size.height / 2
        val span = maxOf(60, journey.arr - journey.dep)
        fun x(t: Number) = ring + run * ((t.toDouble() - journey.dep) / span).coerceIn(0.0, 1.0).toFloat()
        var dotX = ring
        while (dotX < size.width - ring) {
            drawCircle(dot.copy(alpha = .45f), 1.6.dp.toPx(), Offset(dotX, center))
            dotX += 7.dp.toPx()
        }
        for ((i, ride) in rides.withIndex()) {
            val start = x(ride.from.departure ?: continue)
            val end = x(ride.to.arrival ?: continue)
            drawLine(colors[i], Offset(start, center), Offset(maxOf(start, end), center),
                strokeWidth = 5.dp.toPx(), cap = StrokeCap.Round)
        }
        outside?.spans?.forEach {
            if (it.cover.outside) drawLine(exposure.copy(alpha = if (it.cover == Cover.ROOF) .5f else 1f),
                Offset(x(it.start), center), Offset(x(it.end), center), 4.dp.toPx(), StrokeCap.Round)
        }
        for (i in 1 until rides.size) {
            val previous = rides[i - 1].to.arrival ?: continue
            val next = rides[i].from.departure ?: continue
            val at = Offset((x(previous) + x(next)) * .5f, center)
            drawCircle(ground, ring, at)
            drawCircle(dot, ring, at, style = Stroke(1.8.dp.toPx()))
        }
        drawCircle(dot, ring, Offset(ring, center))
        drawCircle(dot, ring, Offset(size.width - ring, center))
    }
}
