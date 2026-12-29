package app.omniroute.santiago.search

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.Crossfade
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.draw.scale
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTag
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.Panel
import app.omniroute.santiago.rendering.glass.GlassKind
import app.omniroute.santiago.ui.LocalGlassLight
import app.omniroute.santiago.ui.LocalLiquidGlassEnabled
import app.omniroute.santiago.ui.SantiagoMotion
import app.omniroute.santiago.ui.SearchShellState
import app.omniroute.santiago.ui.glass.LiquidGlassTokens
import app.omniroute.santiago.ui.glass.liquidGlassSurface
import app.omniroute.santiago.ui.searchShellHeader
import app.omniroute.santiago.ui.tr

internal const val SEARCH_HEADER_SURFACE_TAG = "search-header-surface"
internal const val SEARCH_HEADER_WORD_TAG = "search-header-word"

/**
 * Whether the pin and trip actions stand on a row of their own. Decided by the width, the text size and the kind of
 * search, never by what is typed: room for the Clear button is always set aside, so no keystroke moves a row.
 */
internal fun searchHeaderStacked(availableWidthDp: Float, fontScale: Float, role: String?): Boolean {
    if (role != null) return false
    val field = availableWidthDp - 4f * 48f - 2f * HEADER_ROW_INSET_DP
    return field < 136f * fontScale.coerceAtLeast(1f)
}

/**
 * The size of a compact action's word that is [widthDp] wide at [wantedDp]: it grows with the text size until it fills
 * the chip. Null where only a word too small to read would fit.
 */
internal fun compactWordSize(wantedDp: Float, widthDp: Float): Float? {
    val fitted = if (widthDp > COMPACT_WORD_ROOM_DP) wantedDp * COMPACT_WORD_ROOM_DP / widthDp else wantedDp
    return fitted.takeIf { it >= COMPACT_WORD_MIN_DP }
}

/** The room for the word in a chip 42 dp wide. */
internal const val COMPACT_WORD_ROOM_DP = 36f
internal const val COMPACT_WORD_MIN_DP = 11f

/** The most that still leaves the glyph its place above, in a row that stays 48 dp. */
internal const val COMPACT_WORD_MAX_DP = 14f

private const val HEADER_ROW_INSET_DP = 2f

/** Where the planner's field text starts, from the edge of its bar (`TripRow`). */
private const val PLANNER_FIELD_START_DP = 46f

private const val STACKED_HEADER_BODY = 0.34f

/**
 * Search's field with its actions. On its own it is a floating bar with its own surface; [plated] it stands on the
 * [shell]'s plate, which already has the planner's place and becomes this one's.
 */
@Composable
internal fun SearchHeaderBar(
    text: TextFieldValue,
    onTextChange: (TextFieldValue) -> Unit,
    placeholder: String,
    search: Panel.Search,
    hasOrigin: Boolean,
    hasDestination: Boolean,
    busy: Boolean,
    palette: SearchPalette,
    reducedMotion: Boolean,
    focusRequester: FocusRequester,
    onBack: () -> Unit,
    onPinTap: () -> Unit,
    onClear: () -> Unit,
    onTripAction: () -> Unit,
    onEnter: () -> Unit,
    liveBackdrop: Boolean = true,
    opaqueBackdrop: Boolean = false,
    shell: SearchShellState? = null,
    plated: Boolean = false,
) {
    var focused by remember { mutableStateOf(false) }
    val glass = LocalLiquidGlassEnabled.current
    val glassLight = LocalGlassLight.current
    val headerPalette =
        remember(palette, glass, glassLight) {
            if (glass) liquidGlassSearchPalette(palette, light = glassLight) else palette
        }
    val rtl = LocalLayoutDirection.current == LayoutDirection.Rtl
    val density = LocalDensity.current
    val borderColor = if (focused) headerPalette.accentInk.copy(alpha = 0.45f) else headerPalette.hair
    val borderWidth = if (focused) 1.25.dp else 0.5.dp
    val isPlanStart = !search.start && !hasDestination
    val tripDesc =
        when {
            isPlanStart -> tr("Choose where the trip starts")
            search.start && !(hasOrigin && hasDestination) -> tr("Where to?")
            else -> tr("Swap start and destination")
        }
    val tripActionLabel =
        when {
            isPlanStart -> tr("Starting point")
            search.start && !(hasOrigin && hasDestination) -> tr("Where to?")
            else -> tr("Swap start and destination")
        }
    // The word under the compact action. Swapping has none: its two arrows say it, and
    // "Tauschen" or "Inverser" would not fit.
    val tripWord =
        when {
            isPlanStart -> tr("From")
            search.start && !(hasOrigin && hasDestination) -> tr("To")
            else -> null
        }
    // Two arrows only where a tap swaps; the other two actions go to one end of the trip.
    val tripTurns = tripWord != null
    val tripGlyph = if (tripTurns) SearchGlyphs.PLAN_TURN else SearchGlyphs.SWAP
    val tripTint = if (search.start) headerPalette.accentInk else headerPalette.barSecondary
    val pinDesc = tr("Choose on map")
    val actionChipBg = if (glass && !glassLight) LiquidGlassTokens.Selected else headerPalette.pressed
    val tripWordColor = if (search.start && !glass) headerPalette.accentInk else headerPalette.barText
    val headerRadius = 23.dp

    if (shell != null) DisposableEffect(shell) { onDispose { shell.focused = false } }

    BoxWithConstraints(Modifier.fillMaxWidth()) {
        val stacked = searchHeaderStacked(maxWidth.value, density.fontScale, search.role)
        if (shell != null) {
            // The field's text starts after the Back button, and after the pin or the badge if they are in its row.
            val fieldStart =
                HEADER_ROW_INSET_DP +
                    48f +
                    when {
                        search.role != null -> 44f
                        stacked -> 0f
                        else -> 48f
                    }
            SideEffect {
                shell.headerTall = stacked
                shell.forStart = search.start
                shell.rtl = rtl
                shell.fieldShift = with(density) { (fieldStart - PLANNER_FIELD_START_DP).dp.toPx() }
            }
        }

        val content: @Composable () -> Unit = {
            Box(Modifier.fillMaxWidth()) {
                Column(Modifier.fillMaxWidth()) {
                    Row(
                        modifier =
                            Modifier.fillMaxWidth().heightIn(min = 48.dp).padding(horizontal = HEADER_ROW_INSET_DP.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        SearchIconButton(
                            contentDescription = tr("Back"),
                            reducedMotion = reducedMotion,
                            onClick = onBack,
                        ) {
                            StrokedGlyph(
                                path = SearchGlyphs.BACK,
                                tint = headerPalette.barText,
                                modifier = Modifier.size(20.dp).graphicsLayer { if (rtl) scaleX = -1f },
                                strokeWidth = 2.3f,
                            )
                        }

                        if (search.role == null && !stacked) {
                            SearchBarCompactAction(
                                word = tr("Map"),
                                contentDescription = pinDesc,
                                wordColor = headerPalette.barText,
                                chipBg = actionChipBg,
                                reducedMotion = reducedMotion,
                                onClick = onPinTap,
                                // Away from the text it stands before.
                                chipAlignment = Alignment.CenterStart,
                            ) {
                                TripPinGlyph(
                                    start = search.start,
                                    dark = headerPalette.dark,
                                    modifier = Modifier.size(14.dp, 18.dp),
                                )
                            }
                        } else if (search.role != null) {
                            Box(
                                modifier = Modifier.size(width = 44.dp, height = 48.dp),
                                contentAlignment = Alignment.Center,
                            ) {
                                SearchDiscBadge(
                                    spec = savedRoleBadge(search.role, headerPalette),
                                    discSize = 30.dp,
                                    glyphSize = 15.dp,
                                )
                            }
                        }

                        BasicTextField(
                            value = text,
                            onValueChange = onTextChange,
                            modifier =
                                Modifier.weight(1f)
                                    .heightIn(min = 48.dp)
                                    .padding(end = 6.dp)
                                    .focusRequester(focusRequester)
                                    .onFocusChanged {
                                        focused = it.isFocused
                                        shell?.focused = it.isFocused
                                    },
                            singleLine = true,
                            textStyle =
                                TextStyle(
                                    fontSize = 17.sp,
                                    lineHeight = 22.sp,
                                    color = headerPalette.barText,
                                    fontWeight = FontWeight.Normal,
                                ),
                            cursorBrush = SolidColor(headerPalette.accentInk),
                            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                            keyboardActions = KeyboardActions(onSearch = { onEnter() }),
                            decorationBox = { innerTextField ->
                                Box(
                                    modifier = Modifier.heightIn(min = 48.dp),
                                    contentAlignment = Alignment.CenterStart,
                                ) {
                                    if (text.text.isEmpty()) {
                                        // Going from the start to the destination changes the words, not the field.
                                        Crossfade(
                                            targetState = placeholder,
                                            animationSpec = tween(if (reducedMotion) 0 else 140),
                                            label = "searchPlaceholder",
                                        ) { words ->
                                            Text(
                                                text = words,
                                                fontSize = 17.sp,
                                                lineHeight = 22.sp,
                                                color = headerPalette.barSecondary,
                                                maxLines = 1,
                                                overflow = TextOverflow.Ellipsis,
                                            )
                                        }
                                    }
                                    innerTextField()
                                }
                            },
                        )

                        val clearEnter =
                            if (reducedMotion) fadeIn(tween(0))
                            else {
                                fadeIn(tween(140)) +
                                    scaleIn(tween(180, easing = SantiagoMotion.BounceEasing), initialScale = 0.65f)
                            }
                        val clearExit =
                            if (reducedMotion) fadeOut(tween(0))
                            else {
                                fadeOut(tween(110)) + scaleOut(tween(130), targetScale = 0.65f)
                            }
                        AnimatedVisibility(visible = text.text.isNotEmpty(), enter = clearEnter, exit = clearExit) {
                            SearchIconButton(
                                contentDescription = tr("Clear"),
                                reducedMotion = reducedMotion,
                                onClick = onClear,
                            ) {
                                Box(
                                    modifier = Modifier.size(20.dp).clip(CircleShape).background(headerPalette.clearBg),
                                    contentAlignment = Alignment.Center,
                                ) {
                                    StrokedGlyph(
                                        path = SearchGlyphs.CLOSE,
                                        tint = headerPalette.barBg,
                                        modifier = Modifier.size(9.dp),
                                        strokeWidth = 2.8f,
                                    )
                                }
                            }
                        }

                        if (search.role == null && !stacked) {
                            SearchBarCompactAction(
                                word = tripWord,
                                contentDescription = tripDesc,
                                wordColor = tripWordColor,
                                chipBg = actionChipBg,
                                reducedMotion = reducedMotion,
                                onClick = onTripAction,
                            ) {
                                StrokedGlyph(
                                    path = tripGlyph,
                                    tint = if (search.start) headerPalette.accentInk else headerPalette.barText,
                                    // Set towards where it points: the turn arrow's stem and corner weigh on the other
                                    // side.
                                    modifier =
                                        Modifier.offset(x = if (tripTurns) 1.5.dp else 0.dp)
                                            .size(if (tripTurns) 18.dp else 20.dp)
                                            .graphicsLayer { if (rtl && tripTurns) scaleX = -1f },
                                    strokeWidth = 2.1f,
                                )
                            }
                        }
                    }

                    AnimatedVisibility(
                        visible = stacked,
                        enter =
                            if (reducedMotion) fadeIn(tween(0))
                            else
                                expandVertically(tween(200, easing = SantiagoMotion.SpringEasing)) + fadeIn(tween(160)),
                        exit =
                            if (reducedMotion) fadeOut(tween(0))
                            else
                                shrinkVertically(tween(180, easing = SantiagoMotion.SpringEasing)) +
                                    fadeOut(tween(120)),
                    ) {
                        Column(Modifier.fillMaxWidth()) {
                            HorizontalDivider(
                                modifier = Modifier.padding(horizontal = 12.dp),
                                color = headerPalette.hair,
                                thickness = 0.5.dp,
                            )
                            Row(
                                modifier = Modifier.fillMaxWidth().padding(horizontal = 8.dp),
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                SearchBarSecondaryAction(
                                    label = pinDesc,
                                    contentDescription = pinDesc,
                                    palette = headerPalette,
                                    reducedMotion = reducedMotion,
                                    onClick = onPinTap,
                                    modifier = Modifier.weight(1f),
                                    chipBg = actionChipBg,
                                ) {
                                    TripPinGlyph(
                                        start = search.start,
                                        dark = headerPalette.dark,
                                        modifier = Modifier.size(12.dp, 15.dp),
                                    )
                                }
                                SearchBarSecondaryAction(
                                    label = tripActionLabel,
                                    contentDescription = tripDesc,
                                    palette = headerPalette,
                                    reducedMotion = reducedMotion,
                                    labelColor = tripWordColor,
                                    onClick = onTripAction,
                                    modifier = Modifier.weight(1f),
                                    chipBg = actionChipBg,
                                ) {
                                    StrokedGlyph(
                                        path = tripGlyph,
                                        tint = tripTint,
                                        modifier =
                                            Modifier.size(16.dp).graphicsLayer { if (rtl && tripTurns) scaleX = -1f },
                                        strokeWidth = 2.1f,
                                    )
                                }
                            }
                        }
                    }
                }

                // A quick answer shows no line at all; a slow one gets it without a blink at either end.
                AnimatedVisibility(
                    visible = busy,
                    modifier = Modifier.align(Alignment.BottomCenter),
                    enter = if (reducedMotion) fadeIn(tween(0)) else fadeIn(tween(180, delayMillis = 90)),
                    exit = if (reducedMotion) fadeOut(tween(0)) else fadeOut(tween(200)),
                ) {
                    SearchBarProgressLine(
                        color = headerPalette.accentInk,
                        reducedMotion = reducedMotion,
                        modifier = Modifier.fillMaxWidth().height(2.5.dp),
                    )
                }
            }
        }

        // The same place as the planner's bar, so the shared plate hardly has to move.
        val place = Modifier.fillMaxWidth().padding(top = 12.dp, bottom = 6.dp)
        if (shell != null && plated) {
            Box(place.searchShellHeader(shell).testTag(SEARCH_HEADER_SURFACE_TAG)) { content() }
        } else {
            Surface(
                modifier =
                    place
                        .then(
                            if (glass) {
                                Modifier.liquidGlassSurface(
                                    // One kind for every height: another one would cost the bar its glass for a few
                                    // frames.
                                    kind = GlassKind.PILL,
                                    radius = headerRadius,
                                    liveBackdrop = liveBackdrop,
                                    opaqueBackdrop = opaqueBackdrop,
                                    minBody = if (stacked) STACKED_HEADER_BODY else 0f,
                                )
                            } else {
                                Modifier
                            },
                        )
                        .testTag(SEARCH_HEADER_SURFACE_TAG),
                shape = RoundedCornerShape(headerRadius),
                color = if (glass) Color.Transparent else headerPalette.barBg,
                shadowElevation = if (glass) 0.dp else if (focused) 8.dp else 6.dp,
                tonalElevation = 0.dp,
                border = if (glass) null else BorderStroke(borderWidth, borderColor),
            ) {
                if (shell == null) content() else Box(Modifier.searchShellHeader(shell)) { content() }
            }
        }
    }
}

@Composable
private fun SearchBarSecondaryAction(
    label: String,
    contentDescription: String,
    palette: SearchPalette,
    reducedMotion: Boolean,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    labelColor: Color = palette.barText,
    chipBg: Color = palette.pressed,
    icon: @Composable () -> Unit,
) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by
        animateFloatAsState(
            targetValue = if (pressed) 0.97f else 1f,
            animationSpec = SantiagoMotion.springTween(160, reducedMotion),
            label = "searchBarActionScale",
        )
    Box(
        modifier =
            modifier
                .heightIn(min = 48.dp)
                .widthIn(min = 48.dp)
                .scale(scale)
                .clickable(
                    interactionSource = interaction,
                    indication = null,
                    role = Role.Button,
                    onClick = onClick,
                )
                .semantics { this.contentDescription = contentDescription }
                .padding(vertical = 6.dp),
        contentAlignment = Alignment.Center,
    ) {
        Row(
            modifier =
                Modifier.fillMaxWidth()
                    .heightIn(min = 34.dp)
                    .clip(RoundedCornerShape(14.dp))
                    .background(chipBg)
                    .padding(horizontal = 10.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterHorizontally),
        ) {
            icon()
            Text(
                text = label,
                modifier = Modifier.weight(1f, fill = false).clearAndSetSemantics {},
                fontSize = 12.5.sp,
                lineHeight = 15.5.sp,
                fontWeight = FontWeight.Medium,
                color = labelColor,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

/**
 * An action in the field's own row: the second row's chip stood upright, its glyph over one short [word]. Target and
 * chip have one size whatever the word, so neither typing nor another language moves the field.
 */
@Composable
private fun SearchBarCompactAction(
    word: String?,
    contentDescription: String,
    wordColor: Color,
    chipBg: Color,
    reducedMotion: Boolean,
    onClick: () -> Unit,
    chipAlignment: Alignment = Alignment.Center,
    icon: @Composable () -> Unit,
) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by
        animateFloatAsState(
            targetValue = if (pressed) 0.92f else 1f,
            animationSpec = SantiagoMotion.springTween(170, reducedMotion),
            label = "searchBarCompactActionScale",
        )
    Box(
        modifier =
            Modifier.size(48.dp)
                .scale(scale)
                .clickable(
                    interactionSource = interaction,
                    indication = null,
                    role = Role.Button,
                    onClick = onClick,
                )
                .semantics { this.contentDescription = contentDescription },
        contentAlignment = chipAlignment,
    ) {
        Column(
            modifier = Modifier.size(width = 42.dp, height = 40.dp).clip(RoundedCornerShape(17.dp)).background(chipBg),
            verticalArrangement = Arrangement.spacedBy(1.dp, Alignment.CenterVertically),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            icon()
            if (word != null) {
                // "From" becomes "To" along with the field's placeholder.
                Crossfade(
                    targetState = word,
                    animationSpec = tween(if (reducedMotion) 0 else 140),
                    label = "searchBarCompactWord",
                ) {
                    SearchBarCompactWord(it, wordColor)
                }
            }
        }
    }
}

/** The word of a [SearchBarCompactAction]. It is never cut: one too long for the chip leaves the glyph alone. */
@Composable
private fun SearchBarCompactWord(word: String, color: Color) {
    val density = LocalDensity.current
    val measurer = rememberTextMeasurer()
    val base = MaterialTheme.typography.labelSmall
    val style =
        remember(word, base, density, measurer) {
            with(density) {
                val sized = { size: Float ->
                    base.copy(
                        fontSize = size.dp.toSp(),
                        lineHeight = (size * 1.2f).dp.toSp(),
                        fontWeight = FontWeight.Medium,
                        letterSpacing = 0.sp,
                    )
                }
                val wanted = COMPACT_WORD_MIN_DP.sp.toDp().value.coerceIn(COMPACT_WORD_MIN_DP, COMPACT_WORD_MAX_DP)
                val width =
                    measurer.measure(text = word, style = sized(wanted), softWrap = false, maxLines = 1).size.width
                compactWordSize(wanted, width.toDp().value)?.let { sized(it) }
            }
        } ?: return
    Text(
        text = word,
        modifier = Modifier.clearAndSetSemantics { testTag = SEARCH_HEADER_WORD_TAG },
        style = style,
        color = color,
        softWrap = false,
        maxLines = 1,
    )
}

@Composable
private fun SearchBarProgressLine(
    color: Color,
    reducedMotion: Boolean,
    modifier: Modifier = Modifier,
) {
    if (reducedMotion) {
        Box(modifier.background(color.copy(alpha = 0.45f)))
        return
    }
    val transition = rememberInfiniteTransition(label = "searchProgress")
    val phase by
        transition.animateFloat(
            initialValue = -0.35f,
            targetValue = 1.15f,
            animationSpec =
                infiniteRepeatable(
                    animation = tween(durationMillis = 1050, easing = LinearEasing),
                    repeatMode = RepeatMode.Restart,
                ),
            label = "searchProgressPhase",
        )
    Box(
        modifier.drawWithContent {
            val segW = size.width * 0.35f
            val x = phase * size.width
            drawRect(
                brush =
                    Brush.horizontalGradient(
                        colors = listOf(Color.Transparent, color.copy(alpha = 0.85f), Color.Transparent),
                        startX = x,
                        endX = x + segW,
                    ),
                topLeft = Offset(x.coerceAtLeast(0f), 0f),
                size = Size((x + segW).coerceAtMost(size.width) - x.coerceAtLeast(0f), size.height),
            )
        },
    )
}
