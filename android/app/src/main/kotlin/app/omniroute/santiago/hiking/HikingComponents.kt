package app.omniroute.santiago.hiking

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.ErrorOutline
import androidx.compose.material.icons.rounded.Hiking
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.ProgressBarRangeInfo
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.progressBarRangeInfo
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.setProgress
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.ui.Navy
import app.omniroute.santiago.ui.Sun
import app.omniroute.santiago.ui.tr
import java.util.Locale
import kotlin.math.max
import kotlin.math.roundToInt

@Immutable
internal data class HikingPalette(
    val isDark: Boolean,
    val signGreen: Color,
    val signInk: Color,
    val trailAccent: Color,
    val trailFillTop: Color,
    val trailFillBottom: Color,
    val gridLine: Color,
    val importedBg: Color,
    val importedFg: Color,
    val startBadge: Color,
    val endBadge: Color,
)

@Composable
internal fun rememberHikingPalette(): HikingPalette {
    val scheme = MaterialTheme.colorScheme
    val isDark = scheme.surface.luminance() < 0.5f
    val accent = if (isDark) Color(0xFFE078A0) else Color(0xFFC55A82)
    return HikingPalette(
        isDark = isDark,
        signGreen = Color(HIKING_SIGN_GREEN_ARGB),
        signInk = Color.White,
        trailAccent = accent,
        trailFillTop = accent.copy(alpha = if (isDark) 0.28f else 0.20f),
        trailFillBottom = accent.copy(alpha = 0.02f),
        gridLine = scheme.outlineVariant.copy(alpha = if (isDark) 0.45f else 0.65f),
        importedBg = Sun,
        importedFg = Navy,
        startBadge = if (isDark) Color(0xFF66D19E) else Color(0xFF1B7F4E),
        endBadge = accent,
    )
}

/**
 * Swiss hiking signpost route number badge (Pantone 368 C green, square-cornered, bold italic
 * white number, scaling font size for 3-digit local routes).
 */
@Composable
internal fun RouteSignBadge(
    sign: RouteSign,
    large: Boolean = false,
    decorative: Boolean = false,
    modifier: Modifier = Modifier,
) {
    val palette = rememberHikingPalette()
    val size = if (large) 42.dp else 36.dp
    val fontSize = when {
        large && sign.number > 99 -> 17.sp
        large -> 22.sp
        sign.number > 99 -> 14.sp
        else -> 19.sp
    }
    val desc = routeSignLabel(sign)
    Box(
        modifier = modifier
            .size(size)
            .clip(RoundedCornerShape(2.dp))
            .background(palette.signGreen)
            // (a badge beside text that already says it is not read twice)
            .then(if (decorative) Modifier.clearAndSetSemantics {} else Modifier.semantics { contentDescription = desc }),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text = sign.number.toString(),
            color = palette.signInk,
            fontSize = fontSize,
            fontWeight = FontWeight.Black,
            fontStyle = FontStyle.Italic,
            letterSpacing = (-0.5).sp,
            maxLines = 1,
            softWrap = false,
        )
    }
}

/** Circular hiking glyph badge used for imported GPX hikes and the sheet header. */
@Composable
internal fun ImportedHikeBadge(
    large: Boolean = false,
    modifier: Modifier = Modifier,
) {
    val palette = rememberHikingPalette()
    val size = if (large) 42.dp else 36.dp
    val iconSize = if (large) 22.dp else 20.dp
    Box(
        modifier = modifier
            .size(size)
            .clip(CircleShape)
            .background(palette.importedBg),
        contentAlignment = Alignment.Center,
    ) {
        Icon(
            imageVector = Icons.Rounded.Hiking,
            contentDescription = null,
            tint = palette.importedFg,
            modifier = Modifier.size(iconSize),
        )
    }
}

/** Section header styled consistently with other Santiago sheets. */
@Composable
internal fun HikingSectionHeader(
    title: String,
    modifier: Modifier = Modifier,
) {
    Text(
        text = title.uppercase(androidx.compose.ui.platform.LocalConfiguration.current.locales[0]),
        style = MaterialTheme.typography.labelSmall,
        fontWeight = FontWeight.SemiBold,
        letterSpacing = 0.5.sp,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
        modifier = modifier
            .fillMaxWidth()
            .padding(start = 16.dp, end = 16.dp, top = 12.dp, bottom = 4.dp)
            .semantics { heading() },
    )
}

/** Single hike row in either "Your hikes" or "On the map" / "Routes". */
@Composable
internal fun HikeListRow(
    id: String,
    name: String,
    subtitle: String,
    isLoading: Boolean = false,
    unsavedBadge: Boolean = false,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val sign = remember(id) { routeSign(id) }
    val signText = sign?.let { routeSignLabel(it) }
    val temporaryText = if (unsavedBadge) tr("Temporary") else null
    val loadingText = if (isLoading) tr("Loading…") else null
    // One line for a screen reader, once: the sign, the name, the stretch. The visible texts below are cleared from
    // the row's semantics, so they are not read again after it.
    val spoken = remember(signText, name, subtitle, temporaryText) {
        spokenLine(signText, name, subtitle, temporaryText)
    }

    Row(
        modifier = modifier
            .fillMaxWidth()
            .defaultMinSize(minHeight = 56.dp)
            .clickable(enabled = !isLoading, role = Role.Button, onClick = onClick)
            .padding(horizontal = 16.dp, vertical = 10.dp)
            .clearAndSetSemantics {
                contentDescription = spoken
                if (loadingText != null) stateDescription = loadingText
            },
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (sign != null) {
            RouteSignBadge(sign = sign, decorative = true)
        } else {
            ImportedHikeBadge()
        }
        Spacer(modifier = Modifier.width(12.dp))
        Column(
            modifier = Modifier.weight(1f),
            verticalArrangement = Arrangement.spacedBy(2.dp),
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Text(
                    text = name,
                    style = MaterialTheme.typography.bodyMedium,
                    fontWeight = FontWeight.SemiBold,
                    color = MaterialTheme.colorScheme.onSurface,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f, fill = false),
                )
                if (unsavedBadge) {
                    Surface(
                        shape = RoundedCornerShape(4.dp),
                        color = MaterialTheme.colorScheme.surfaceContainerHigh,
                    ) {
                        Text(
                            text = tr("Temporary"),
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.padding(horizontal = 5.dp, vertical = 1.dp),
                        )
                    }
                }
            }
            if (subtitle.isNotBlank()) {
                Text(
                    text = subtitle,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
        Spacer(modifier = Modifier.width(8.dp))
        if (isLoading) {
            CircularProgressIndicator(
                modifier = Modifier.size(18.dp),
                strokeWidth = 2.dp,
            )
        } else {
            Icon(
                imageVector = Icons.AutoMirrored.Rounded.KeyboardArrowRight,
                contentDescription = null,
                tint = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.7f),
                modifier = Modifier.size(18.dp),
            )
        }
    }
}

/** Four-column hike summary strip: Distance, Up, Down, Walking time. */
@Composable
internal fun HikeStatsRow(
    stats: HikeStats,
    heightsStatus: HeightsStatus,
    modifier: Modifier = Modifier,
) {
    val placeholder = if (heightsStatus == HeightsStatus.LOADING) "…" else "–"
    val distValue = String.format(Locale.US, "%.1f km", stats.distanceKm)
    val upValue = stats.climb?.let { "${it.up} m" } ?: placeholder
    val downValue = stats.climb?.let { "${it.down} m" } ?: placeholder
    val timeValue = if (heightsStatus == HeightsStatus.LOADING) "…" else formatDuration(stats.walkingMinutes)

    val loadingWord = tr("Loading…")
    val unavailableWord = tr("Not available")
    val spokenOf = { value: String ->
        when (value) {
            "…" -> loadingWord
            "–" -> unavailableWord
            else -> value
        }
    }
    val distanceLabel = tr("Distance")
    val upLabel = tr("Up")
    val downLabel = tr("Down")
    val timeLabel = tr("Walking time")
    // From about 130 % text, four cells in a row ellipsize their values: two rows of two keep them whole.
    val roomy = LocalDensity.current.fontScale < 1.3f

    Surface(
        modifier = modifier.fillMaxWidth(),
        shape = RoundedCornerShape(12.dp),
        color = MaterialTheme.colorScheme.surfaceContainerLow,
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f)),
    ) {
        if (roomy) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 12.dp, vertical = 10.dp),
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                HikeStatCell(distValue, distanceLabel, spokenOf(distValue), Modifier.weight(1f))
                HikeStatCell(upValue, upLabel, spokenOf(upValue), Modifier.weight(0.85f))
                HikeStatCell(downValue, downLabel, spokenOf(downValue), Modifier.weight(0.85f))
                HikeStatCell(timeValue, timeLabel, spokenOf(timeValue), Modifier.weight(1.1f))
            }
        } else {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 12.dp, vertical = 10.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    HikeStatCell(distValue, distanceLabel, spokenOf(distValue), Modifier.weight(1f))
                    HikeStatCell(timeValue, timeLabel, spokenOf(timeValue), Modifier.weight(1f))
                }
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    HikeStatCell(upValue, upLabel, spokenOf(upValue), Modifier.weight(1f))
                    HikeStatCell(downValue, downLabel, spokenOf(downValue), Modifier.weight(1f))
                }
            }
        }
    }
}

@Composable
private fun HikeStatCell(
    value: String,
    label: String,
    spoken: String,
    modifier: Modifier = Modifier,
) {
    Column(
        // read as "Distance: 12.3 km", label first
        modifier = modifier.clearAndSetSemantics { contentDescription = "$label: $spoken" },
        verticalArrangement = Arrangement.spacedBy(2.dp),
    ) {
        Text(
            text = value,
            style = MaterialTheme.typography.titleSmall.copy(fontFeatureSettings = "tnum"),
            fontWeight = FontWeight.Bold,
            color = MaterialTheme.colorScheme.onSurface,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
        Text(
            text = label,
            style = MaterialTheme.typography.labelSmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

/**
 * Native Compose elevation profile chart with filled area, min/max altitude axis, distance scale,
 * and interactive tap/horizontal-drag scrub readout.
 */
@Composable
internal fun ElevationProfileChart(
    heights: List<Double>,
    distanceKm: Double,
    modifier: Modifier = Modifier,
    /** The scrubbed place as a 0..1 fraction of the trail's length, null when the scrub is cleared or the chart leaves. */
    onScrub: (Double?) -> Unit = {},
) {
    val palette = rememberHikingPalette()
    val finite = remember(heights) { heights.filter { it.isFinite() } }
    if (finite.size < 2) return

    val lo = remember(finite) { finite.min() }
    val hi = remember(finite) { finite.max() }
    val span = remember(lo, hi) { max(hi - lo, 50.0) }
    var scrubFraction by remember(heights) { mutableStateOf<Float?>(null) }

    val scrubbedInfo = remember(scrubFraction, heights, distanceKm) {
        val frac = scrubFraction ?: return@remember null
        val idx = (frac * (heights.size - 1)).roundToInt().coerceIn(0, heights.lastIndex)
        val ele = heights[idx].takeIf { it.isFinite() } ?: return@remember null
        val km = (frac.toDouble() * distanceKm).coerceAtLeast(0.0)
        Triple(idx, ele, km)
    }

    val chartA11y = "${tr("Height profile")}: ${lo.roundToInt()} m – ${hi.roundToInt()} m"
    val chartHint = tr("Height profile: drag or swipe up and down to move along the trail")
    val scrubSpoken = scrubbedInfo?.let { (_, ele, km) ->
        String.format(Locale.US, "%d m, %.1f km", ele.roundToInt(), km)
    }

    // The map's marker follows the scrub; it goes when the scrub is cleared, the heights change or the chart leaves.
    val currentOnScrub by rememberUpdatedState(onScrub)
    LaunchedEffect(scrubFraction) { currentOnScrub(scrubFraction?.toDouble()) }
    DisposableEffect(Unit) { onDispose { currentOnScrub(null) } }

    Surface(
        modifier = modifier.fillMaxWidth(),
        shape = RoundedCornerShape(12.dp),
        color = MaterialTheme.colorScheme.surfaceContainerLow,
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f)),
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 12.dp, vertical = 10.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    text = tr("Height profile"),
                    style = MaterialTheme.typography.labelMedium,
                    fontWeight = FontWeight.SemiBold,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                if (scrubbedInfo != null) {
                    val (_, ele, km) = scrubbedInfo
                    Surface(
                        shape = RoundedCornerShape(6.dp),
                        color = palette.trailAccent.copy(alpha = 0.14f),
                    ) {
                        Text(
                            text = String.format(Locale.US, "%d m · %.1f km", ele.roundToInt(), km),
                            style = MaterialTheme.typography.labelSmall.copy(fontFeatureSettings = "tnum"),
                            fontWeight = FontWeight.SemiBold,
                            color = palette.trailAccent,
                            modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp),
                        )
                    }
                } else {
                    Text(
                        text = "${lo.roundToInt()}–${hi.roundToInt()} m",
                        style = MaterialTheme.typography.labelSmall.copy(fontFeatureSettings = "tnum"),
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }

            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(82.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                // Y-axis max / min labels
                Column(
                    modifier = Modifier
                        .widthIn(min = 46.dp)
                        .heightIn(min = 82.dp),
                    verticalArrangement = Arrangement.SpaceBetween,
                    horizontalAlignment = Alignment.End,
                ) {
                    Text(
                        text = "${hi.roundToInt()} m",
                        style = MaterialTheme.typography.labelSmall.copy(fontFeatureSettings = "tnum"),
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1,
                    )
                    Text(
                        text = "${lo.roundToInt()} m",
                        style = MaterialTheme.typography.labelSmall.copy(fontFeatureSettings = "tnum"),
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1,
                    )
                }
                Spacer(modifier = Modifier.width(8.dp))
                Box(
                    modifier = Modifier
                        .weight(1f)
                        .height(82.dp)
                        .semantics {
                            contentDescription = chartA11y
                            // Touch scrubbing as a slider too: a screen reader's up and down swipes move along the trail.
                            stateDescription = scrubSpoken ?: chartHint
                            progressBarRangeInfo = ProgressBarRangeInfo(scrubFraction ?: 0f, 0f..1f, 19)
                            setProgress { value ->
                                scrubFraction = value.coerceIn(0f, 1f)
                                true
                            }
                        }
                        .pointerInput(heights) {
                            detectTapGestures { offset ->
                                val w = size.width.toFloat().coerceAtLeast(1f)
                                val next = (offset.x / w).coerceIn(0f, 1f)
                                scrubFraction = if (scrubFraction != null && kotlin.math.abs(scrubFraction!! - next) < 0.04f) {
                                    null
                                } else {
                                    next
                                }
                            }
                        }
                        .pointerInput(heights) {
                            detectHorizontalDragGestures(
                                onDragStart = { offset ->
                                    val w = size.width.toFloat().coerceAtLeast(1f)
                                    scrubFraction = (offset.x / w).coerceIn(0f, 1f)
                                },
                                onHorizontalDrag = { change, _ ->
                                    change.consume()
                                    val w = size.width.toFloat().coerceAtLeast(1f)
                                    scrubFraction = (change.position.x / w).coerceIn(0f, 1f)
                                },
                            )
                        },
                ) {
                    val surfaceColor = MaterialTheme.colorScheme.surfaceContainerLow
                    Canvas(modifier = Modifier.fillMaxSize()) {
                        val w = size.width
                        val h = size.height
                        if (w <= 2f || h <= 2f) return@Canvas
                        val topPad = 5.dp.toPx()
                        val bottomPad = 4.dp.toPx()
                        val plotH = (h - topPad - bottomPad).coerceAtLeast(1f)

                        // Subtle horizontal reference gridlines
                        for (frac in listOf(0f, 0.5f, 1f)) {
                            val y = topPad + plotH * frac
                            drawLine(
                                color = palette.gridLine,
                                start = Offset(0f, y),
                                end = Offset(w, y),
                                strokeWidth = 0.8.dp.toPx(),
                            )
                        }

                        val linePath = Path()
                        val areaPath = Path()
                        var firstX = 0f
                        var lastX = w
                        var started = false
                        val denom = (heights.size - 1).coerceAtLeast(1).toFloat()

                        for (i in heights.indices) {
                            val v = heights[i]
                            if (!v.isFinite()) continue
                            val x = (i / denom) * w
                            val norm = ((v - lo) / span).toFloat().coerceIn(0f, 1f)
                            val y = topPad + plotH * (1f - norm)
                            if (!started) {
                                firstX = x
                                linePath.moveTo(x, y)
                                areaPath.moveTo(x, h)
                                areaPath.lineTo(x, y)
                                started = true
                            } else {
                                linePath.lineTo(x, y)
                                areaPath.lineTo(x, y)
                            }
                            lastX = x
                        }

                        if (started) {
                            areaPath.lineTo(lastX, h)
                            areaPath.lineTo(firstX, h)
                            areaPath.close()

                            drawPath(
                                path = areaPath,
                                brush = Brush.verticalGradient(
                                    colors = listOf(palette.trailFillTop, palette.trailFillBottom),
                                    startY = topPad,
                                    endY = h,
                                ),
                            )
                            drawPath(
                                path = linePath,
                                color = palette.trailAccent,
                                style = Stroke(
                                    width = 2.2.dp.toPx(),
                                    cap = StrokeCap.Round,
                                    join = StrokeJoin.Round,
                                ),
                            )
                        }

                        // Scrub cursor
                        val active = scrubbedInfo
                        if (active != null) {
                            val (idx, ele, _) = active
                            val x = (idx / denom) * w
                            val norm = ((ele - lo) / span).toFloat().coerceIn(0f, 1f)
                            val y = topPad + plotH * (1f - norm)
                            drawLine(
                                color = palette.trailAccent.copy(alpha = 0.65f),
                                start = Offset(x, topPad),
                                end = Offset(x, h),
                                strokeWidth = 1.2.dp.toPx(),
                            )
                            drawCircle(
                                color = surfaceColor,
                                radius = 5.5.dp.toPx(),
                                center = Offset(x, y),
                            )
                            drawCircle(
                                color = palette.trailAccent,
                                radius = 3.8.dp.toPx(),
                                center = Offset(x, y),
                            )
                        }
                    }
                }
            }

            // Distance axis labels
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(start = 54.dp),
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Text(
                    text = "0 km",
                    style = MaterialTheme.typography.labelSmall.copy(fontFeatureSettings = "tnum"),
                    fontSize = 10.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Text(
                    text = String.format(Locale.US, "%.1f km", distanceKm),
                    style = MaterialTheme.typography.labelSmall.copy(fontFeatureSettings = "tnum"),
                    fontSize = 10.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
    }
}

/** Inline dismissible notice banner for import/export/storage feedback. */
@Composable
internal fun HikingNoticeBanner(
    message: String,
    isError: Boolean,
    onDismiss: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val scheme = MaterialTheme.colorScheme
    val bg = if (isError) scheme.error.copy(alpha = 0.13f) else scheme.secondaryContainer
    val fg = if (isError) scheme.error else scheme.onSecondaryContainer

    Surface(
        modifier = modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp, vertical = 4.dp)
            // announced when it appears: an import or export result is not always on screen where it was asked for
            .semantics { liveRegion = LiveRegionMode.Polite },
        shape = RoundedCornerShape(10.dp),
        color = bg,
        contentColor = fg,
    ) {
        Row(
            modifier = Modifier.padding(start = 12.dp, end = 4.dp, top = 6.dp, bottom = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            if (isError) {
                Icon(
                    imageVector = Icons.Rounded.ErrorOutline,
                    contentDescription = null,
                    modifier = Modifier.size(16.dp),
                )
                Spacer(modifier = Modifier.width(8.dp))
            }
            Text(
                text = message,
                style = MaterialTheme.typography.bodySmall,
                modifier = Modifier.weight(1f),
            )
            IconButton(onClick = onDismiss, modifier = Modifier.size(32.dp)) {
                Icon(
                    imageVector = Icons.Rounded.Close,
                    contentDescription = tr("Close"),
                    modifier = Modifier.size(16.dp),
                )
            }
        }
    }
}

/** Confirmation dialog before deleting a locally stored GPX hike. */
@Composable
internal fun DeleteHikeDialog(
    hikeName: String,
    onConfirm: () -> Unit,
    onDismiss: () -> Unit,
) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(text = tr("Delete hike")) },
        text = { Text(text = tr("Delete “{1}” from this device?").replace("{1}", hikeName)) },
        confirmButton = {
            Button(
                onClick = onConfirm,
                colors = ButtonDefaults.buttonColors(
                    containerColor = MaterialTheme.colorScheme.error,
                    contentColor = MaterialTheme.colorScheme.onError,
                ),
            ) {
                Text(text = tr("Delete"))
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) {
                Text(text = tr("Cancel"))
            }
        },
    )
}

/** Dialog for renaming an imported GPX hike and its optional stretch description. */
@Composable
internal fun RenameHikeDialog(
    initialName: String,
    initialStretch: String,
    onSave: (name: String, stretch: String) -> Unit,
    onDismiss: () -> Unit,
) {
    var name by remember(initialName) { mutableStateOf(initialName) }
    var stretch by remember(initialStretch) { mutableStateOf(initialStretch) }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(text = tr("Rename hike")) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                OutlinedTextField(
                    value = name,
                    onValueChange = { name = it.take(160) },
                    label = { Text(text = tr("Name")) },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedTextField(
                    value = stretch,
                    onValueChange = { stretch = it.take(200) },
                    label = { Text(text = tr("From – To")) },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
            }
        },
        confirmButton = {
            Button(
                onClick = {
                    val trimmed = name.trim()
                    if (trimmed.isNotEmpty()) {
                        onSave(trimmed, stretch.trim())
                    }
                },
                enabled = name.isNotBlank(),
            ) {
                Text(text = tr("Save"))
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) {
                Text(text = tr("Cancel"))
            }
        },
    )
}
