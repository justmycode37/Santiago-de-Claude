package app.omniroute.santiago.board

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Accessible
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Commute
import androidx.compose.material.icons.rounded.DirectionsBoat
import androidx.compose.material.icons.rounded.DirectionsBus
import androidx.compose.material.icons.rounded.ErrorOutline
import androidx.compose.material.icons.rounded.NotAccessible
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.Subway
import androidx.compose.material.icons.rounded.Terrain
import androidx.compose.material.icons.rounded.Train
import androidx.compose.material.icons.rounded.Tram
import androidx.compose.material.icons.rounded.Warning
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.ui.tr
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Occupancy
import kante.v1.OccupancyLevel
import kante.v1.QuayAccess
import app.omniroute.santiago.journeys.lineColors

@Immutable
internal data class BoardPalette(
    val isDark: Boolean,
    val alert: Color,
    val alertContainer: Color,
    val warn: Color,
    val warnContainer: Color,
    val live: Color,
    val firstClassBand: Color,
    val diningBand: Color,
    val crowdLow: Color,
    val crowdMedium: Color,
    val crowdHigh: Color,
    val accessibleOk: Color,
)

@Composable
internal fun rememberBoardPalette(): BoardPalette {
    val scheme = MaterialTheme.colorScheme
    val isDark = scheme.surface.luminance() < 0.5f
    return if (isDark) {
        BoardPalette(
            isDark = true,
            alert = scheme.error,
            alertContainer = scheme.error.copy(alpha = 0.16f),
            warn = scheme.tertiary,
            warnContainer = scheme.tertiary.copy(alpha = 0.16f),
            live = Color(0xFF66D19E),
            firstClassBand = Color(0xFFF5C400),
            diningBand = Color(0xFFE05252),
            crowdLow = Color(0xFF66D19E),
            crowdMedium = Color(0xFFF0B44C),
            crowdHigh = scheme.error,
            accessibleOk = Color(0xFF66D19E),
        )
    } else {
        BoardPalette(
            isDark = false,
            alert = scheme.error,
            alertContainer = scheme.error.copy(alpha = 0.11f),
            warn = scheme.tertiary,
            warnContainer = scheme.tertiary.copy(alpha = 0.11f),
            live = Color(0xFF1B7F4E),
            firstClassBand = Color(0xFFE5B300),
            diningBand = Color(0xFFC81D25),
            crowdLow = Color(0xFF1B7F4E),
            crowdMedium = Color(0xFFB7791F),
            crowdHigh = scheme.error,
            accessibleOk = Color(0xFF1B7F4E),
        )
    }
}

@Immutable
internal data class BadgeStyle(
    val container: Color,
    val content: Color,
    val border: Color? = null,
)

@Composable
internal fun badgeStyleFor(line: Line?, headsign: String = ""): BadgeStyle {
    val surface = MaterialTheme.colorScheme.surface
    val colors = lineColors(line ?: Line.getDefaultInstance(), headsign)
    val bg = Color(android.graphics.Color.parseColor(colors.bg))
    val fg = Color(android.graphics.Color.parseColor(colors.fg))

    val needsBorder = kotlin.math.abs(bg.luminance() - surface.luminance()) < 0.08f
    return BadgeStyle(
        container = bg,
        content = fg,
        border = if (needsBorder) MaterialTheme.colorScheme.outlineVariant else null,
    )
}

internal fun modeIconVector(mode: Mode?): ImageVector = when (mode) {
    Mode.MODE_RAIL, Mode.MODE_RACK -> Icons.Rounded.Train
    Mode.MODE_TRAM -> Icons.Rounded.Tram
    Mode.MODE_BUS, Mode.MODE_ON_DEMAND -> Icons.Rounded.DirectionsBus
    Mode.MODE_METRO -> Icons.Rounded.Subway
    Mode.MODE_BOAT -> Icons.Rounded.DirectionsBoat
    Mode.MODE_CABLEWAY, Mode.MODE_FUNICULAR, Mode.MODE_LIFT -> Icons.Rounded.Terrain
    else -> Icons.Rounded.Commute
}

@Composable
internal fun LineBadge(
    line: Line?,
    fallbackNumber: String? = null,
    modifier: Modifier = Modifier,
    headsign: String = "",
) {
    val label = formatLineLabel(line, fallbackNumber).ifEmpty { "—" }
    val style = badgeStyleFor(line, headsign)
    Surface(
        modifier = modifier.defaultMinSize(minWidth = 42.dp),
        shape = RoundedCornerShape(6.dp),
        color = style.container,
        contentColor = style.content,
        border = style.border?.let { BorderStroke(1.dp, it) },
    ) {
        Box(
            modifier = Modifier.padding(horizontal = 7.dp, vertical = 3.dp),
            contentAlignment = Alignment.Center,
        ) {
            Text(
                text = label,
                style = MaterialTheme.typography.labelMedium,
                fontWeight = FontWeight.Bold,
                maxLines = 1,
                softWrap = false,
            )
        }
    }
}

@Composable
internal fun PlatformChip(
    label: String,
    plannedLabel: String?,
    nounKey: String,
    sectors: String? = null,
    modifier: Modifier = Modifier,
) {
    if (label.isBlank()) return
    val palette = rememberBoardPalette()
    val changed = isPlatformChanged(label, plannedLabel)
    val nounText = tr(nounKey)
    val notWord = tr("not")
    val sectorsWord = tr("Sectors")
    val sectorText = sectors?.takeIf { it.isNotBlank() }
    val displayText = if (sectorText != null) "$label $sectorText" else label
    val a11y = buildString {
        append(nounText).append(' ').append(label)
        if (sectorText != null) {
            append(", ").append(sectorsWord).append(' ').append(sectorText)
        }
        if (changed && !plannedLabel.isNullOrBlank()) {
            append(", ").append(notWord).append(' ').append(plannedLabel)
        }
    }

    val containerColor = if (changed) palette.warnContainer else MaterialTheme.colorScheme.surfaceContainerHigh
    val contentColor = if (changed) palette.warn else MaterialTheme.colorScheme.onSurfaceVariant

    Column(
        modifier = modifier.semantics(mergeDescendants = true) {
            contentDescription = a11y
        },
        horizontalAlignment = Alignment.End,
    ) {
        Surface(
            shape = RoundedCornerShape(6.dp),
            color = containerColor,
            contentColor = contentColor,
            border = if (changed) BorderStroke(1.dp, palette.warn.copy(alpha = 0.5f)) else null,
        ) {
            Row(
                modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(3.dp),
            ) {
                if (changed) {
                    Icon(
                        imageVector = Icons.Rounded.Warning,
                        contentDescription = null,
                        modifier = Modifier.size(12.dp),
                    )
                }
                Text(
                    text = displayText,
                    style = MaterialTheme.typography.labelMedium,
                    fontWeight = if (changed) FontWeight.Bold else FontWeight.SemiBold,
                    maxLines = 1,
                    softWrap = false,
                )
            }
        }
        if (changed && !plannedLabel.isNullOrBlank()) {
            Text(
                text = "$notWord $plannedLabel",
                style = MaterialTheme.typography.labelSmall,
                color = palette.warn,
                maxLines = 1,
            )
        }
    }
}

@Composable
internal fun WheelchairBadge(
    access: QuayAccess,
    compact: Boolean = false,
    modifier: Modifier = Modifier,
) {
    val labelKey = quayAccessKey(access) ?: return
    val palette = rememberBoardPalette()
    val translated = tr(labelKey)
    val (icon, tint) = when (access) {
        QuayAccess.QUAY_ACCESS_AUTONOMOUS -> Icons.Rounded.Accessible to palette.accessibleOk
        QuayAccess.QUAY_ACCESS_ASSISTED,
        QuayAccess.QUAY_ACCESS_ASSISTED_ON_NOTICE,
        -> Icons.Rounded.Accessible to palette.warn
        QuayAccess.QUAY_ACCESS_NOT_ACCESSIBLE -> Icons.Rounded.NotAccessible to palette.alert
        else -> return
    }
    Row(
        modifier = modifier.semantics(mergeDescendants = true) {
            contentDescription = translated
        },
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        Icon(
            imageVector = icon,
            contentDescription = null,
            tint = tint,
            modifier = Modifier.size(if (compact) 14.dp else 16.dp),
        )
        if (!compact) {
            Text(
                text = translated,
                style = MaterialTheme.typography.labelSmall,
                color = tint,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

@Composable
internal fun OccupancyMeter(
    occupancy: Occupancy,
    compact: Boolean = false,
    modifier: Modifier = Modifier,
) {
    val first = occupancyLevelInt(occupancy.first)
    val second = occupancyLevelInt(occupancy.second)
    if (first == null && second == null) return

    val firstKey = occupancyWordKey(occupancy.first)
    val secondKey = occupancyWordKey(occupancy.second)
    val firstWord = if (firstKey != null) tr(firstKey) else null
    val secondWord = if (secondKey != null) tr(secondKey) else null
    val cls1 = tr("1st")
    val cls2 = tr("2nd")
    val crowdingWord = tr("Expected crowding")
    val a11y = buildString {
        append(crowdingWord).append(": ")
        val parts = mutableListOf<String>()
        if (firstWord != null) parts.add("$cls1 $firstWord")
        if (secondWord != null) parts.add("$cls2 $secondWord")
        append(parts.joinToString(", "))
    }

    Row(
        modifier = modifier.semantics(mergeDescendants = true) {
            contentDescription = a11y
        },
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(if (compact) 8.dp else 12.dp),
    ) {
        if (first != null && firstWord != null) {
            OccupancyClassPill(
                classLabel = cls1,
                level = first,
                word = if (compact) null else firstWord,
            )
        }
        if (second != null && secondWord != null) {
            OccupancyClassPill(
                classLabel = cls2,
                level = second,
                word = if (compact) null else secondWord,
            )
        }
    }
}

@Composable
private fun OccupancyClassPill(
    classLabel: String,
    level: Int,
    word: String?,
) {
    val palette = rememberBoardPalette()
    val activeColor = when (level) {
        1 -> palette.crowdLow
        2 -> palette.crowdMedium
        else -> palette.crowdHigh
    }
    val inactiveColor = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.55f)

    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        Row(
            horizontalArrangement = Arrangement.spacedBy(2.dp),
            verticalAlignment = Alignment.Bottom,
        ) {
            for (bar in 1..3) {
                Box(
                    modifier = Modifier
                        .width(3.dp)
                        .height((5 + bar * 2).dp)
                        .clip(RoundedCornerShape(1.dp))
                        .background(if (bar <= level) activeColor else inactiveColor),
                )
            }
        }
        Text(
            text = if (word != null) "$classLabel $word" else classLabel,
            style = MaterialTheme.typography.labelSmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            maxLines = 1,
        )
    }
}

@Composable
internal fun LiveDot(
    live: Boolean,
    modifier: Modifier = Modifier,
) {
    val palette = rememberBoardPalette()
    Box(
        modifier = modifier
            .size(7.dp)
            .clip(CircleShape)
            .background(if (live) palette.live else MaterialTheme.colorScheme.outlineVariant),
    )
}

@Composable
internal fun CompactSheetHeader(
    title: String,
    subtitle: String?,
    leading: @Composable () -> Unit,
    isRefreshing: Boolean,
    onRefresh: () -> Unit,
    onClose: () -> Unit,
    extraAction: (@Composable () -> Unit)? = null,
    modifier: Modifier = Modifier,
) {
    Row(
        modifier = modifier
            .fillMaxWidth()
            .padding(start = 16.dp, end = 8.dp, top = 8.dp, bottom = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        leading()
        Spacer(modifier = Modifier.width(10.dp))
        Column(modifier = Modifier.weight(1f)) {
            Text(
                text = title,
                style = MaterialTheme.typography.titleMedium,
                fontWeight = FontWeight.SemiBold,
                color = MaterialTheme.colorScheme.onSurface,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.semantics { heading() },
            )
            if (!subtitle.isNullOrBlank()) {
                Text(
                    text = subtitle,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
        if (extraAction != null) {
            extraAction()
        }
        IconButton(
            onClick = onRefresh,
            enabled = !isRefreshing,
        ) {
            if (isRefreshing) {
                CircularProgressIndicator(
                    modifier = Modifier.size(18.dp),
                    strokeWidth = 2.dp,
                )
            } else {
                Icon(
                    imageVector = Icons.Rounded.Refresh,
                    contentDescription = tr("Refresh"),
                )
            }
        }
        IconButton(onClick = onClose) {
            Icon(
                imageVector = Icons.Rounded.Close,
                contentDescription = tr("Close"),
            )
        }
    }
}

@Composable
internal fun StaleNoticeBanner(
    message: String,
    onRetry: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val palette = rememberBoardPalette()
    Surface(
        modifier = modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp, vertical = 4.dp),
        shape = RoundedCornerShape(10.dp),
        color = palette.warnContainer,
        contentColor = palette.warn,
    ) {
        Row(
            modifier = Modifier.padding(start = 12.dp, end = 4.dp, top = 4.dp, bottom = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(
                imageVector = Icons.Rounded.Warning,
                contentDescription = null,
                modifier = Modifier.size(16.dp),
            )
            Spacer(modifier = Modifier.width(8.dp))
            Text(
                text = message,
                style = MaterialTheme.typography.bodySmall,
                modifier = Modifier.weight(1f),
            )
            TextButton(onClick = onRetry) {
                Text(text = tr("Try again"))
            }
        }
    }
}

@Composable
internal fun SheetLoadingState(
    message: String,
    modifier: Modifier = Modifier,
) {
    Column(
        modifier = modifier
            .fillMaxWidth()
            .padding(horizontal = 24.dp, vertical = 28.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        CircularProgressIndicator(modifier = Modifier.size(28.dp), strokeWidth = 2.5.dp)
        Text(
            text = message,
            style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}

@Composable
internal fun SheetErrorState(
    message: String,
    onRetry: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val palette = rememberBoardPalette()
    Column(
        modifier = modifier
            .fillMaxWidth()
            .padding(horizontal = 24.dp, vertical = 24.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Icon(
            imageVector = Icons.Rounded.ErrorOutline,
            contentDescription = null,
            tint = palette.alert,
            modifier = Modifier.size(28.dp),
        )
        Text(
            text = message,
            style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.onSurface,
        )
        Button(onClick = onRetry) {
            Text(text = tr("Try again"))
        }
    }
}
