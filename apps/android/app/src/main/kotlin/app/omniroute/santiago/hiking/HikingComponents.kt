package app.omniroute.santiago.hiking

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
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
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.RectangleShape
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.withTransform
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.graphics.vector.PathParser
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.ProgressBarRangeInfo
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.progressBarRangeInfo
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.setProgress
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.ui.Navy
import app.omniroute.santiago.ui.SantiagoMotion
import app.omniroute.santiago.ui.Sun
import app.omniroute.santiago.ui.isReducedMotion
import app.omniroute.santiago.ui.rememberPressScale
import app.omniroute.santiago.ui.santiagoColors
import app.omniroute.santiago.ui.tr
import java.util.Locale
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * Exact 24×24 stroked SVG glyphs from `apps/web/src/extensions/hiking/index.ts`, `manifest.ts`, and `.kj` place sheets.
 */
internal object HikingGlyphs {
    const val Hike = "M2.5 19.5l6.5-11 4.5 7 2.5-3.5 5.5 7.5zM9 8.5V3.5l3.5 1.5L9 6.5"
    const val Back = "M15 5l-7 7 7 7"
    const val Close = "M6 6l12 12M18 6L6 18"
    const val Go = "M12 3l8 8-8 8M20 11H4"
    const val FileImport = "M14 3H7a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2V8zM14 3v5h5M12 18v-6M9 15l3 3 3-3"
    const val FileExport = "M14 3H7a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2V8zM14 3v5h5M12 12v6M9 15l3-3 3 3"
    const val Swap = "M7 4v16M4 7l3-3 3 3M17 20V4M14 17l3 3 3-3"
    const val Trash = "M4 7h16M9 7V4h6v3M6 7l1 13h10l1-13"
    const val Edit = "M16.5 3.5a2.1 2.1 0 0 1 3 3L8 18l-4 1 1-4z"
    const val Flag = "M5 21V4M5 4.5h12l-2.5 4L17 12.5H5"
    const val ExternalLink = "M14 4h6v6M10 14L20 4M19 13v6a1 1 0 0 1-1 1H5a1 1 0 0 1-1-1V6a1 1 0 0 1 1-1h6"
    const val Refresh = "M20 12a8 8 0 1 1-2.34-5.66M20 4v4.5h-4.5"
    const val Alert = "M20.5 12a8.5 8.5 0 1 0-17 0a8.5 8.5 0 1 0 17 0M12 8v4.5M12 16h.01"

    val allPaths: List<String> =
        listOf(
            Hike,
            Back,
            Close,
            Go,
            FileImport,
            FileExport,
            Swap,
            Trash,
            Edit,
            Flag,
            ExternalLink,
            Refresh,
            Alert,
        )
}

/** Stroked 24×24 SVG path glyph drawn with rounded caps and joins as on the web sheet. */
@Composable
internal fun HikingGlyphIcon(
    path: String,
    tint: Color,
    modifier: Modifier = Modifier.size(20.dp),
    stroke: Float = 2f,
    mirrorInRtl: Boolean = false,
) {
    val rtl = LocalLayoutDirection.current == LayoutDirection.Rtl
    val parsed = remember(path) { PathParser().parsePathString(path).toPath() }
    Canvas(
        modifier =
            modifier.graphicsLayer {
                if (mirrorInRtl && rtl) scaleX = -1f
            },
    ) {
        val scaleFactor = size.minDimension / 24f
        withTransform({ scale(scaleFactor, scaleFactor, pivot = Offset.Zero) }) {
            drawPath(
                path = parsed,
                color = tint,
                style = Stroke(width = stroke, cap = StrokeCap.Round, join = StrokeJoin.Round),
            )
        }
    }
}

/** Palette tokens mirroring `.kj`, `.kj.psheet`, and `hiking.css` in `index.html` across light and dark themes. */
@Immutable
internal data class HikingPalette(
    val isDark: Boolean,
    val surface: Color,
    val tonal: Color,
    val tonal2: Color,
    val ink: Color,
    val ink2: Color,
    val ink3: Color,
    val line: Color,
    val primaryBg: Color,
    val primaryPressedBg: Color,
    val accentInk: Color,
    val clearBg: Color,
    val signGreen: Color,
    val signInk: Color,
    val trailCurve: Color,
    val trailArea: Color,
    val trailText: Color,
    val importedBg: Color,
    val importedFg: Color,
    val alarm: Color,
    val alarmBg: Color,
)

@Composable
internal fun rememberHikingPalette(): HikingPalette {
    val colors = santiagoColors
    val hostSurface = MaterialTheme.colorScheme.surface
    val isDark = colors.isDark || hostSurface.luminance() < 0.45f
    return remember(isDark, hostSurface) {
        if (isDark) {
            HikingPalette(
                isDark = true,
                surface = hostSurface,
                tonal = Color(0xFF262A31),
                tonal2 = Color(0xFF333842),
                ink = Color(0xFFF2F3F5),
                ink2 = Color(0xFFBCC2CC),
                ink3 = Color(0xFF9299A5),
                line = Color(0xFF2C3139),
                primaryBg = Color(0xFF4A6AA3),
                primaryPressedBg = Color(0xFF3D5786),
                accentInk = Color(0xFF9DB4DD),
                clearBg = Color(0xFF636366),
                signGreen = Color(HIKING_SIGN_GREEN_ARGB),
                signInk = Color.White,
                trailCurve = Color(0xFFD46891),
                trailArea = Color(0xFFC55A82).copy(alpha = 0.22f),
                trailText = Color(0xFFE28CAD),
                importedBg = Sun,
                importedFg = Navy,
                alarm = Color(0xFFE28CAD),
                alarmBg = Color(0xFF402936),
            )
        } else {
            HikingPalette(
                isDark = false,
                surface = hostSurface,
                tonal = Color(0xFFECEEF1),
                tonal2 = Color(0xFFDFE2E7),
                ink = Color(0xFF14161A),
                ink2 = Color(0xFF4A515C),
                ink3 = Color(0xFF68707D),
                line = Color(0xFFE3E5E9),
                primaryBg = Color(0xFF344D77),
                primaryPressedBg = Color(0xFF2A3F61),
                accentInk = Color(0xFF344D77),
                clearBg = Color(0xFFC7C7CC),
                signGreen = Color(HIKING_SIGN_GREEN_ARGB),
                signInk = Color.White,
                trailCurve = Color(0xFFC55A82),
                trailArea = Color(0xFFC55A82).copy(alpha = 0.16f),
                trailText = Color(0xFFA8456B),
                importedBg = Sun,
                importedFg = Navy,
                alarm = Color(0xFFA8456B),
                alarmBg = Color(0xFFF7EAEF),
            )
        }
    }
}

/** Web `.kj .ps-btn`: 36×36 dp circular tonal icon button with a 44 dp tap target and reduced-motion press scale. */
@Composable
internal fun HikingCircleButton(
    glyphPath: String,
    contentDescriptionText: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    mirrorInRtl: Boolean = false,
    iconSize: Dp = 18.dp,
    stroke: Float = 2.4f,
) {
    val palette = rememberHikingPalette()
    val reduced = isReducedMotion
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by
        animateFloatAsState(
            targetValue = rememberPressScale(interaction, 0.92f),
            animationSpec = SantiagoMotion.springTween(180, reduced),
            label = "hkCircleBtnScale",
        )
    val bg by
        animateColorAsState(
            targetValue = if (pressed) palette.tonal2 else palette.tonal,
            animationSpec = SantiagoMotion.easeTween(120, reduced),
            label = "hkCircleBtnBg",
        )

    Box(
        modifier =
            modifier
                .defaultMinSize(minWidth = 44.dp, minHeight = 44.dp)
                .clickable(
                    role = Role.Button,
                    interactionSource = interaction,
                    indication = null,
                    onClick = onClick,
                )
                .semantics { contentDescription = contentDescriptionText },
        contentAlignment = Alignment.Center,
    ) {
        Box(
            modifier = Modifier.size(36.dp).scale(scale).clip(CircleShape).background(bg),
            contentAlignment = Alignment.Center,
        ) {
            HikingGlyphIcon(
                path = glyphPath,
                tint = palette.ink,
                modifier = Modifier.size(iconSize),
                stroke = stroke,
                mirrorInRtl = mirrorInRtl,
            )
        }
    }
}

/** Web `.kj .ps-action` / `.ps-action.primary`: rounded pill action with 17 dp stroked glyph and 44 dp touch zone. */
@Composable
internal fun HikingActionPill(
    label: String,
    glyphPath: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    primary: Boolean = false,
    destructive: Boolean = false,
    enabled: Boolean = true,
    loading: Boolean = false,
    mirrorGlyphInRtl: Boolean = false,
) {
    val palette = rememberHikingPalette()
    val reduced = isReducedMotion
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by
        animateFloatAsState(
            targetValue = if (enabled) rememberPressScale(interaction, 0.97f) else 1f,
            animationSpec = SantiagoMotion.springTween(180, reduced),
            label = "hkActionScale",
        )
    val bg by
        animateColorAsState(
            targetValue =
                when {
                    primary && pressed -> palette.primaryPressedBg
                    primary -> palette.primaryBg
                    pressed -> palette.tonal2
                    else -> palette.tonal
                },
            animationSpec = SantiagoMotion.easeTween(120, reduced),
            label = "hkActionBg",
        )
    val fg =
        when {
            primary -> Color.White
            destructive -> palette.alarm
            else -> palette.accentInk
        }

    Box(
        modifier =
            modifier
                .defaultMinSize(minHeight = 44.dp)
                .alpha(if (enabled) 1f else 0.5f)
                .clickable(
                    enabled = enabled,
                    role = Role.Button,
                    interactionSource = interaction,
                    indication = null,
                    onClick = onClick,
                ),
        contentAlignment = Alignment.CenterStart,
    ) {
        Row(
            modifier =
                Modifier.scale(scale)
                    .defaultMinSize(minHeight = 36.dp)
                    .clip(RoundedCornerShape(percent = 50))
                    .background(bg)
                    .padding(horizontal = 14.dp, vertical = 7.dp),
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            if (loading) {
                CircularProgressIndicator(
                    modifier = Modifier.size(16.dp),
                    strokeWidth = 2.dp,
                    color = fg,
                )
            } else {
                HikingGlyphIcon(
                    path = glyphPath,
                    tint = fg,
                    modifier = Modifier.size(17.dp),
                    stroke = 2.2f,
                    mirrorInRtl = mirrorGlyphInRtl,
                )
            }
            Text(
                text = label,
                color = fg,
                fontSize = 14.sp,
                lineHeight = 18.sp,
                fontWeight = FontWeight.SemiBold,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

/** Web `.kj .hk-search`: borderless 12 dp tonal search input (`height: 44px` min, expanding cleanly at 200% text). */
@Composable
internal fun HikingSearchField(
    query: String,
    onQueryChange: (String) -> Unit,
    onSearchSubmit: () -> Unit,
    placeholder: String,
    modifier: Modifier = Modifier,
) {
    val palette = rememberHikingPalette()
    val clearLabel = tr("Clear")

    Row(
        modifier =
            modifier
                .fillMaxWidth()
                .defaultMinSize(minHeight = 44.dp)
                .clip(RoundedCornerShape(12.dp))
                .background(palette.tonal)
                .padding(start = 14.dp, end = if (query.isNotEmpty()) 4.dp else 14.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        BasicTextField(
            value = query,
            onValueChange = onQueryChange,
            singleLine = true,
            textStyle =
                TextStyle(
                    color = palette.ink,
                    fontSize = 16.sp,
                    lineHeight = 21.sp,
                ),
            cursorBrush = SolidColor(palette.primaryBg),
            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
            keyboardActions = KeyboardActions(onSearch = { onSearchSubmit() }),
            modifier =
                Modifier.weight(1f).defaultMinSize(minHeight = 44.dp).semantics { contentDescription = placeholder },
            decorationBox = { innerTextField ->
                Box(
                    modifier = Modifier.fillMaxWidth().padding(vertical = 10.dp),
                    contentAlignment = Alignment.CenterStart,
                ) {
                    if (query.isEmpty()) {
                        Text(
                            text = placeholder,
                            color = palette.ink3,
                            fontSize = 16.sp,
                            lineHeight = 21.sp,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                    innerTextField()
                }
            },
        )
        if (query.isNotEmpty()) {
            Box(
                modifier =
                    Modifier.size(40.dp).clickable(role = Role.Button, onClick = { onQueryChange("") }).semantics {
                        contentDescription = clearLabel
                    },
                contentAlignment = Alignment.Center,
            ) {
                Box(
                    modifier = Modifier.size(20.dp).clip(CircleShape).background(palette.clearBg),
                    contentAlignment = Alignment.Center,
                ) {
                    HikingGlyphIcon(
                        path = HikingGlyphs.Close,
                        tint = Color.White,
                        modifier = Modifier.size(11.dp),
                        stroke = 2.6f,
                    )
                }
            }
        }
    }
}

/**
 * Swiss hiking signpost route number badge (`.kj .hk-sign`, Swiss hiking signage handbook Tab. 4): Pantone 368 C green
 * (`#4AAC24`), square-cornered, black-weight italic white number, expanding cleanly at 200% text.
 */
@Composable
internal fun RouteSignBadge(
    sign: RouteSign,
    large: Boolean = false,
    decorative: Boolean = false,
    modifier: Modifier = Modifier,
) {
    val palette = rememberHikingPalette()
    val baseSize = if (large) 40.dp else 36.dp
    val fontSize =
        when {
            large && sign.number > 99 -> 17.sp
            large -> 23.sp
            sign.number > 99 -> 15.sp
            else -> 20.sp
        }
    val desc = routeSignLabel(sign)
    Box(
        modifier =
            modifier
                .defaultMinSize(minWidth = baseSize, minHeight = baseSize)
                .clip(RectangleShape)
                .background(palette.signGreen)
                .padding(horizontal = 4.dp, vertical = 2.dp)
                // (a badge beside text that already says it is not read twice)
                .then(
                    if (decorative) Modifier.clearAndSetSemantics {}
                    else Modifier.semantics { contentDescription = desc },
                ),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text = sign.number.toString(),
            color = palette.signInk,
            fontSize = fontSize,
            lineHeight = fontSize,
            fontWeight = FontWeight.Black,
            fontStyle = FontStyle.Italic,
            letterSpacing = (-0.4).sp,
            maxLines = 1,
            softWrap = false,
        )
    }
}

/** Web `.kj .hk-row-icon`: 36 dp `--sun` circle with 20 dp stroked `#344D77` mountain-and-flag hiking glyph. */
@Composable
internal fun ImportedHikeBadge(
    large: Boolean = false,
    modifier: Modifier = Modifier,
) {
    val palette = rememberHikingPalette()
    val size = if (large) 40.dp else 36.dp
    val iconSize = if (large) 22.dp else 20.dp
    Box(
        modifier = modifier.size(size).clip(CircleShape).background(palette.importedBg),
        contentAlignment = Alignment.Center,
    ) {
        HikingGlyphIcon(
            path = HikingGlyphs.Hike,
            tint = palette.importedFg,
            modifier = Modifier.size(iconSize),
            stroke = 2f,
        )
    }
}

/** Web `.kj .hk-h`: uppercase section heading (`12px/16px`, `600`, `--ink-3`). */
@Composable
internal fun HikingSectionHeader(
    title: String,
    modifier: Modifier = Modifier,
) {
    val palette = rememberHikingPalette()
    val locale = LocalConfiguration.current.locales[0]
    Text(
        text = title.uppercase(locale),
        fontSize = 12.sp,
        lineHeight = 16.sp,
        fontWeight = FontWeight.SemiBold,
        letterSpacing = 0.24.sp,
        color = palette.ink3,
        modifier =
            modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, top = 14.dp, bottom = 2.dp).semantics {
                heading()
            },
    )
}

/** Web `.kj .ps-row-btn`: single hike row in "Your hikes", "On the map", or "Routes". */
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
    val palette = rememberHikingPalette()
    val reduced = isReducedMotion
    val largeFont = LocalDensity.current.fontScale >= 1.3f
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val rowBg by
        animateColorAsState(
            targetValue = if (pressed && !isLoading) palette.tonal else Color.Transparent,
            animationSpec = SantiagoMotion.easeTween(110, reduced),
            label = "hkRowBg",
        )

    val sign = remember(id) { routeSign(id) }
    val signText = sign?.let { routeSignLabel(it) }
    val temporaryText = if (unsavedBadge) tr("Temporary") else null
    val loadingText = if (isLoading) tr("Loading…") else null
    // One line for a screen reader, once: the sign, the name, the stretch.
    val spoken =
        remember(signText, name, subtitle, temporaryText) {
            spokenLine(signText, name, subtitle, temporaryText)
        }

    Row(
        modifier =
            modifier
                .fillMaxWidth()
                .defaultMinSize(minHeight = 56.dp)
                .background(rowBg)
                .clickable(
                    enabled = !isLoading,
                    role = Role.Button,
                    interactionSource = interaction,
                    indication = null,
                    onClick = onClick,
                )
                .padding(horizontal = 16.dp, vertical = 12.dp)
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
                    fontSize = 16.sp,
                    lineHeight = 21.sp,
                    fontWeight = FontWeight.Bold,
                    color = palette.ink,
                    maxLines = if (largeFont) 3 else 2,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f, fill = false),
                )
                if (unsavedBadge) {
                    Box(
                        modifier =
                            Modifier.clip(RoundedCornerShape(4.dp))
                                .background(palette.tonal)
                                .padding(horizontal = 6.dp, vertical = 1.dp),
                    ) {
                        Text(
                            text = tr("Temporary"),
                            fontSize = 12.sp,
                            lineHeight = 16.sp,
                            fontWeight = FontWeight.Medium,
                            color = palette.ink2,
                        )
                    }
                }
            }
            if (subtitle.isNotBlank()) {
                Text(
                    text = subtitle,
                    fontSize = 13.5.sp,
                    lineHeight = 18.sp,
                    color = palette.ink2,
                    maxLines = if (largeFont) 2 else 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
        if (isLoading) {
            Spacer(modifier = Modifier.width(10.dp))
            CircularProgressIndicator(
                modifier = Modifier.size(18.dp),
                strokeWidth = 2.dp,
                color = palette.accentInk,
            )
        }
    }
}

/** Web `.kj .hk-stats`: four-column summary strip (2×2 grid at >=125% text or narrow screens so values stay whole). */
@Composable
internal fun HikeStatsRow(
    stats: HikeStats,
    heightsStatus: HeightsStatus,
    modifier: Modifier = Modifier,
    progress: HikeProgress? = null,
) {
    val placeholder = if (heightsStatus == HeightsStatus.LOADING) "…" else "–"
    val remaining = progress?.left != null
    val climb = if (remaining) progress.climb else stats.climb
    val distValue = String.format(Locale.getDefault(), "%.1f km", progress?.left ?: stats.distanceKm)
    val upValue = climb?.let { "${it.up} m" } ?: placeholder
    val downValue = climb?.let { "${it.down} m" } ?: placeholder
    val timeValue =
        when {
            remaining -> progress.arrival ?: placeholder
            heightsStatus == HeightsStatus.LOADING -> "…"
            else -> formatDuration(stats.walkingMinutes)
        }

    val loadingWord = tr("Loading…")
    val unavailableWord = tr("Not available")
    val distanceLabel = tr(if (remaining) "Still to go" else "Distance")
    val upLabel = tr(if (remaining) "Still up" else "Up")
    val downLabel = tr(if (remaining) "Still down" else "Down")
    val timeLabel =
        tr(
            when {
                !remaining -> "Walking time"
                progress.reverse -> "At the start"
                else -> "Arrival"
            },
        )
    val spokenOf = { label: String, value: String ->
        spokenStatLine(label, value, loadingWord, unavailableWord)
    }

    val compactGrid =
        useCompactStatsGrid(
            fontScale = LocalDensity.current.fontScale,
            widthDp = LocalConfiguration.current.screenWidthDp,
        )

    if (!compactGrid) {
        Row(
            modifier = modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, top = 6.dp, bottom = 4.dp),
            horizontalArrangement = Arrangement.SpaceBetween,
        ) {
            HikeStatCell(distValue, distanceLabel, spokenOf(distanceLabel, distValue), Modifier.weight(1f))
            Spacer(Modifier.width(8.dp))
            HikeStatCell(upValue, upLabel, spokenOf(upLabel, upValue), Modifier.weight(0.85f))
            Spacer(Modifier.width(8.dp))
            HikeStatCell(downValue, downLabel, spokenOf(downLabel, downValue), Modifier.weight(0.85f))
            Spacer(Modifier.width(8.dp))
            HikeStatCell(timeValue, timeLabel, spokenOf(timeLabel, timeValue), Modifier.weight(1.15f))
        }
    } else {
        Column(
            modifier = modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, top = 6.dp, bottom = 4.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                HikeStatCell(distValue, distanceLabel, spokenOf(distanceLabel, distValue), Modifier.weight(1f))
                HikeStatCell(timeValue, timeLabel, spokenOf(timeLabel, timeValue), Modifier.weight(1f))
            }
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                HikeStatCell(upValue, upLabel, spokenOf(upLabel, upValue), Modifier.weight(1f))
                HikeStatCell(downValue, downLabel, spokenOf(downLabel, downValue), Modifier.weight(1f))
            }
        }
    }
}

@Composable
private fun HikeStatCell(
    value: String,
    label: String,
    spokenLineText: String,
    modifier: Modifier = Modifier,
) {
    val palette = rememberHikingPalette()
    Column(
        // read as "Distance: 12.3 km", label first
        modifier = modifier.clearAndSetSemantics { contentDescription = spokenLineText },
        verticalArrangement = Arrangement.spacedBy(2.dp),
    ) {
        Text(
            text = value,
            style =
                MaterialTheme.typography.titleSmall.copy(
                    fontSize = 17.sp,
                    lineHeight = 22.sp,
                    fontWeight = FontWeight.Bold,
                    fontFeatureSettings = "tnum",
                ),
            color = palette.ink,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
        )
        Text(
            text = label,
            fontSize = 12.sp,
            lineHeight = 16.sp,
            color = palette.ink3,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

private class CachedProfileGeometry {
    val linePath: Path = Path()
    val areaPath: Path = Path()
    var builtWidth: Float = -1f
    var builtHeight: Float = -1f
    var hasCurve: Boolean = false
}

/**
 * Web `.kj .hk-profile` elevation profile with `#C55A82` curve and 16% tinted area, side altitude labels (`.hk-hi` /
 * `.hk-lo`) that expand cleanly at 200% text, RTL-mirrored touch/drag scrubbing, memoized `Path` geometry for zero
 * per-frame scrub allocations, and TalkBack slider steps.
 */
@Composable
internal fun ElevationProfileChart(
    heights: List<Double>,
    distanceKm: Double,
    modifier: Modifier = Modifier,
    position: Float? = null,
    fractions: List<Float>? = null,
    /**
     * The scrubbed place as a 0..1 fraction of the trail's length, null when the scrub is cleared or the chart leaves.
     */
    onScrub: (Double?) -> Unit = {},
) {
    val palette = rememberHikingPalette()
    val rtl = LocalLayoutDirection.current == LayoutDirection.Rtl
    val density = LocalDensity.current

    val range =
        remember(heights) {
            var count = 0
            var minV = Double.POSITIVE_INFINITY
            var maxV = Double.NEGATIVE_INFINITY
            for (h in heights) {
                if (h.isFinite()) {
                    count++
                    if (h < minV) minV = h
                    if (h > maxV) maxV = h
                }
            }
            if (count >= 2) minV to maxV else null
        } ?: return

    val lo = range.first
    val hi = range.second
    val span = remember(lo, hi) { max(hi - lo, 50.0) }
    val chartHeight = profileChartHeightDp(density.fontScale).dp
    val geometry = remember(heights, fractions, lo, span, rtl) { CachedProfileGeometry() }
    val curveStroke =
        remember(density) {
            Stroke(
                width = with(density) { 2.dp.toPx() },
                cap = StrokeCap.Round,
                join = StrokeJoin.Round,
            )
        }

    // Unboxed Float state (NaN = not scrubbing) avoids autoboxing on 120 Hz touch drag frames.
    var scrubFraction by remember(heights) { mutableFloatStateOf(Float.NaN) }
    val isScrubbing = scrubFraction.isFinite()
    fun sampleAt(fraction: Float): Int {
        if (fractions == null) return nearestFiniteHeightIndex(heights, fraction)
        var best = -1
        var distance = Float.POSITIVE_INFINITY
        for (i in heights.indices) {
            val d = kotlin.math.abs(fractions[i] - fraction)
            if (heights[i].isFinite() && d < distance) {
                best = i
                distance = d
            }
        }
        return best
    }
    val activeIdx = if (isScrubbing) sampleAt(scrubFraction) else -1
    val activeEle = if (activeIdx >= 0) heights[activeIdx] else Double.NaN
    val activeKm = if (isScrubbing) (scrubFraction.toDouble() * distanceKm).coerceAtLeast(0.0) else 0.0

    val chartA11y = profileAccessibilitySummary(tr("Height profile"), lo, hi)
    val chartHint = tr("Height profile: drag or swipe up and down to move along the trail")
    val scrubSpoken =
        if (activeIdx >= 0 && activeEle.isFinite()) {
            profileScrubAnnouncement(activeEle, activeKm)
        } else {
            null
        }

    // The map's marker follows the scrub; it goes when the scrub is cleared, the heights change or the chart leaves.
    val currentOnScrub by rememberUpdatedState(onScrub)
    LaunchedEffect(scrubFraction) {
        currentOnScrub(if (scrubFraction.isFinite()) scrubFraction.toDouble() else null)
    }
    DisposableEffect(Unit) { onDispose { currentOnScrub(null) } }

    Row(
        modifier = modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, top = 10.dp, bottom = 2.dp),
        verticalAlignment = Alignment.Top,
    ) {
        // .hk-hi / .hk-lo: intrinsic width so 200% font never clips "2502 m"
        Column(
            modifier = Modifier.defaultMinSize(minWidth = 34.dp).height(chartHeight),
            verticalArrangement = Arrangement.SpaceBetween,
            horizontalAlignment = Alignment.End,
        ) {
            Text(
                text = "${hi.roundToInt()} m",
                style =
                    MaterialTheme.typography.labelSmall.copy(
                        fontSize = 11.sp,
                        lineHeight = 14.sp,
                        fontFeatureSettings = "tnum",
                    ),
                color = palette.ink3,
                maxLines = 1,
                softWrap = false,
            )
            Text(
                text = "${lo.roundToInt()} m",
                style =
                    MaterialTheme.typography.labelSmall.copy(
                        fontSize = 11.sp,
                        lineHeight = 14.sp,
                        fontFeatureSettings = "tnum",
                    ),
                color = palette.ink3,
                maxLines = 1,
                softWrap = false,
            )
        }

        Spacer(modifier = Modifier.width(8.dp))

        Column(
            modifier = Modifier.weight(1f),
            verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            Canvas(
                modifier =
                    Modifier.fillMaxWidth()
                        .height(chartHeight)
                        .semantics {
                            contentDescription = chartA11y
                            stateDescription = scrubSpoken ?: chartHint
                            progressBarRangeInfo =
                                ProgressBarRangeInfo(
                                    current = if (scrubFraction.isFinite()) scrubFraction else 0f,
                                    range = 0f..1f,
                                    steps = 19,
                                )
                            setProgress { value ->
                                scrubFraction = value.coerceIn(0f, 1f)
                                true
                            }
                        }
                        .pointerInput(heights, rtl) {
                            detectTapGestures { offset ->
                                val next = profileFractionForTouch(offset.x, size.width.toFloat(), rtl)
                                scrubFraction =
                                    if (scrubFraction.isFinite() && abs(scrubFraction - next) < 0.04f) {
                                        Float.NaN
                                    } else {
                                        next
                                    }
                            }
                        }
                        .pointerInput(heights, rtl) {
                            detectHorizontalDragGestures(
                                onDragStart = { offset ->
                                    scrubFraction = profileFractionForTouch(offset.x, size.width.toFloat(), rtl)
                                },
                                onHorizontalDrag = { change, _ ->
                                    change.consume()
                                    scrubFraction =
                                        profileFractionForTouch(change.position.x, size.width.toFloat(), rtl)
                                },
                            )
                        },
            ) {
                val w = size.width
                val h = size.height
                if (w <= 2f || h <= 2f) return@Canvas
                val pad = 3.dp.toPx()
                val plotH = (h - pad * 2f).coerceAtLeast(1f)
                val denom = (heights.size - 1).coerceAtLeast(1).toFloat()

                if (geometry.builtWidth != w || geometry.builtHeight != h) {
                    geometry.linePath.reset()
                    geometry.areaPath.reset()
                    var firstX = 0f
                    var lastX = 0f
                    var started = false
                    for (i in heights.indices) {
                        val v = heights[i]
                        if (!v.isFinite()) continue
                        val x = profileXForFraction(fractions?.get(i) ?: (i / denom), w, rtl)
                        val norm = ((v - lo) / span).toFloat().coerceIn(0f, 1f)
                        val y = pad + plotH * (1f - norm)
                        if (!started) {
                            firstX = x
                            geometry.linePath.moveTo(x, y)
                            geometry.areaPath.moveTo(x, h)
                            geometry.areaPath.lineTo(x, y)
                            started = true
                        } else {
                            geometry.linePath.lineTo(x, y)
                            geometry.areaPath.lineTo(x, y)
                        }
                        lastX = x
                    }
                    if (started) {
                        geometry.areaPath.lineTo(lastX, h)
                        geometry.areaPath.lineTo(firstX, h)
                        geometry.areaPath.close()
                    }
                    geometry.builtWidth = w
                    geometry.builtHeight = h
                    geometry.hasCurve = started
                }

                if (!geometry.hasCurve) return@Canvas
                drawPath(path = geometry.areaPath, color = palette.trailArea)
                drawPath(path = geometry.linePath, color = palette.trailCurve, style = curveStroke)

                val frac = if (scrubFraction.isFinite()) scrubFraction else position ?: Float.NaN
                if (frac.isFinite()) {
                    val idx = sampleAt(frac)
                    if (idx >= 0) {
                        val ele = heights[idx]
                        val x = profileXForFraction(fractions?.get(idx) ?: (idx / denom), w, rtl)
                        val norm = ((ele - lo) / span).toFloat().coerceIn(0f, 1f)
                        val y = pad + plotH * (1f - norm)
                        drawLine(
                            color = palette.trailCurve.copy(alpha = 0.6f),
                            start = Offset(x, 0f),
                            end = Offset(x, h),
                            strokeWidth = 1.2.dp.toPx(),
                        )
                        drawCircle(
                            color = palette.surface,
                            radius = 5.5.dp.toPx(),
                            center = Offset(x, y),
                        )
                        drawCircle(
                            color = palette.trailCurve,
                            radius = 3.8.dp.toPx(),
                            center = Offset(x, y),
                        )
                    }
                }
            }

            // Distance axis & live scrub readout aligned directly to the plot's start/end bounds
            val stackReadout = density.fontScale >= 1.35f
            if (activeIdx >= 0 && activeEle.isFinite() && stackReadout) {
                ScrubReadoutBadge(ele = activeEle, km = activeKm, palette = palette)
            }
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    text = "0 km",
                    style =
                        MaterialTheme.typography.labelSmall.copy(
                            fontSize = 11.sp,
                            lineHeight = 14.sp,
                            fontFeatureSettings = "tnum",
                        ),
                    color = palette.ink3,
                    maxLines = 1,
                )
                if (activeIdx >= 0 && activeEle.isFinite() && !stackReadout) {
                    ScrubReadoutBadge(ele = activeEle, km = activeKm, palette = palette)
                }
                Text(
                    text = String.format(Locale.US, "%.1f km", distanceKm),
                    style =
                        MaterialTheme.typography.labelSmall.copy(
                            fontSize = 11.sp,
                            lineHeight = 14.sp,
                            fontFeatureSettings = "tnum",
                        ),
                    color = palette.ink3,
                    maxLines = 1,
                )
            }
        }
    }
}

@Composable
private fun ScrubReadoutBadge(
    ele: Double,
    km: Double,
    palette: HikingPalette,
) {
    Box(
        modifier =
            Modifier.clip(RoundedCornerShape(6.dp))
                .background(palette.trailArea)
                .padding(horizontal = 6.dp, vertical = 2.dp),
    ) {
        Text(
            text = String.format(Locale.US, "%d m · %.1f km", ele.roundToInt(), km),
            style =
                MaterialTheme.typography.labelSmall.copy(
                    fontSize = 11.sp,
                    lineHeight = 14.sp,
                    fontWeight = FontWeight.SemiBold,
                    fontFeatureSettings = "tnum",
                ),
            color = palette.trailText,
            maxLines = 1,
        )
    }
}

/**
 * Web `hike-ends` map marker style (`apps/web/src/extensions/hiking/index.ts`): hollow rose ring for Start, filled rose
 * disc for End.
 */
@Composable
internal fun TrailEndpointMarker(
    isEnd: Boolean,
    modifier: Modifier = Modifier,
) {
    val palette = rememberHikingPalette()
    Canvas(modifier = modifier.size(14.dp)) {
        val r = size.minDimension / 2f
        val center = Offset(size.width / 2f, size.height / 2f)
        if (isEnd) {
            drawCircle(color = palette.trailCurve, radius = r, center = center)
            drawCircle(
                color = palette.surface,
                radius = r,
                center = center,
                style = Stroke(width = 1.6.dp.toPx()),
            )
        } else {
            drawCircle(color = Color.White, radius = r, center = center)
            drawCircle(
                color = palette.trailCurve,
                radius = (r - 1.5.dp.toPx()).coerceAtLeast(1f),
                center = center,
                style = Stroke(width = 3.dp.toPx()),
            )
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
    val palette = rememberHikingPalette()
    val bg = if (isError) palette.alarmBg else palette.tonal
    val fg = if (isError) palette.alarm else palette.ink
    val closeLabel = tr("Close")

    Surface(
        modifier =
            modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = 4.dp)
                // announced when it appears: an import or export result is not always on screen where it was asked for
                .semantics { liveRegion = LiveRegionMode.Polite },
        shape = RoundedCornerShape(12.dp),
        color = bg,
        contentColor = fg,
    ) {
        Row(
            modifier = Modifier.padding(start = 12.dp, end = 4.dp, top = 6.dp, bottom = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            if (isError) {
                HikingGlyphIcon(
                    path = HikingGlyphs.Alert,
                    tint = fg,
                    modifier = Modifier.size(17.dp),
                    stroke = 2.1f,
                )
                Spacer(modifier = Modifier.width(8.dp))
            }
            Text(
                text = message,
                fontSize = 13.5.sp,
                lineHeight = 18.sp,
                color = fg,
                modifier = Modifier.weight(1f),
            )
            Box(
                modifier =
                    Modifier.size(40.dp).clickable(role = Role.Button, onClick = onDismiss).semantics {
                        contentDescription = closeLabel
                    },
                contentAlignment = Alignment.Center,
            ) {
                HikingGlyphIcon(
                    path = HikingGlyphs.Close,
                    tint = fg,
                    modifier = Modifier.size(15.dp),
                    stroke = 2.3f,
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
    val palette = rememberHikingPalette()
    AlertDialog(
        onDismissRequest = onDismiss,
        shape = RoundedCornerShape(20.dp),
        containerColor = palette.surface,
        title = {
            Text(
                text = tr("Delete hike"),
                color = palette.ink,
                fontWeight = FontWeight.Bold,
            )
        },
        text = {
            Text(
                text = tr("Delete “{1}” from this device?").replace("{1}", hikeName),
                color = palette.ink2,
            )
        },
        confirmButton = {
            Button(
                onClick = onConfirm,
                shape = RoundedCornerShape(percent = 50),
                colors =
                    ButtonDefaults.buttonColors(
                        containerColor = palette.alarm,
                        contentColor = if (palette.isDark) Color(0xFF1A0F14) else Color.White,
                    ),
            ) {
                Text(text = tr("Delete"), fontWeight = FontWeight.SemiBold)
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) {
                Text(text = tr("Cancel"), color = palette.accentInk, fontWeight = FontWeight.SemiBold)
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
    val palette = rememberHikingPalette()
    var name by remember(initialName) { mutableStateOf(initialName) }
    var stretch by remember(initialStretch) { mutableStateOf(initialStretch) }

    AlertDialog(
        onDismissRequest = onDismiss,
        shape = RoundedCornerShape(20.dp),
        containerColor = palette.surface,
        title = {
            Text(
                text = tr("Rename hike"),
                color = palette.ink,
                fontWeight = FontWeight.Bold,
            )
        },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                OutlinedTextField(
                    value = name,
                    onValueChange = { name = it.take(160) },
                    label = { Text(text = tr("Name")) },
                    singleLine = true,
                    shape = RoundedCornerShape(12.dp),
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedTextField(
                    value = stretch,
                    onValueChange = { stretch = it.take(200) },
                    label = { Text(text = tr("From – To")) },
                    singleLine = true,
                    shape = RoundedCornerShape(12.dp),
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
                shape = RoundedCornerShape(percent = 50),
                colors =
                    ButtonDefaults.buttonColors(
                        containerColor = palette.primaryBg,
                        contentColor = Color.White,
                    ),
            ) {
                Text(text = tr("Save"), fontWeight = FontWeight.SemiBold)
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) {
                Text(text = tr("Cancel"), color = palette.accentInk, fontWeight = FontWeight.SemiBold)
            }
        },
    )
}
