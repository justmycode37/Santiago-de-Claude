package app.omniroute.santiago.ui

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animate
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.LocalIndication
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.focusGroup
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.draggable
import androidx.compose.foundation.gestures.rememberDraggableState
import androidx.compose.foundation.gestures.waitForUpOrCancellation
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.ExpandLess
import androidx.compose.material.icons.rounded.Tune
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.FilledIconButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.MutableState
import androidx.compose.runtime.Stable
import androidx.compose.runtime.State
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.changedToDownIgnoreConsumed
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.layout
import androidx.compose.ui.layout.onPlaced
import androidx.compose.ui.layout.positionInParent
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.hideFromAccessibility
import androidx.compose.ui.semantics.isTraversalGroup
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.paneTitle
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.coerceIn
import androidx.compose.ui.unit.dp
import androidx.compose.ui.util.lerp
import app.omniroute.santiago.storage.GlassAppearance
import app.omniroute.santiago.storage.GlassTone
import app.omniroute.santiago.storage.Settings
import kotlin.math.roundToInt
import kotlinx.coroutines.delay

internal const val GLASS_EDITOR_SHEET_TAG = "glass-editor-sheet"
internal const val GLASS_EDITOR_OUTSIDE_TAG = "glass-editor-outside"
internal const val GLASS_EDITOR_SCROLL_TAG = "glass-editor-scroll"
internal const val GLASS_EDITOR_SWITCH_TAG = "glass-editor-switch"
internal const val GLASS_EDITOR_DONE_TAG = "glass-editor-done"
internal const val GLASS_EDITOR_HANDLE_TAG = "glass-editor-handle"
internal const val GLASS_EDITOR_CALM_TAG = "glass-editor-calm"
internal const val GLASS_EDITOR_RESET_TAG = "glass-editor-reset"
internal const val GLASS_EDITOR_ADJUST_TAG = "glass-editor-adjust"

private const val REVEAL_MS = 360

/** From here on the controls take touches: until then they are still passing under the finger. */
private const val REVEALED_AT = 0.97f

/** Named looks for the three sliders. They leave the glass color and calm motion alone. */
internal enum class GlassPreset(val frost: Float, val tint: Float, val depth: Float) {
    Clear(0.2f, 0.25f, 0.7f),
    Balanced(0.5f, 0.5f, 0.5f),
    Soft(0.85f, 0.65f, 0.25f);

    fun applyTo(look: GlassAppearance) = look.copy(frost = frost, tint = tint, depth = depth)

    companion object {
        /** The preset that shows the same percentages as [look], or null for a custom look. */
        fun of(look: GlassAppearance): GlassPreset? = entries.firstOrNull {
            tuningPercent(it.frost) == tuningPercent(look.frost) &&
                tuningPercent(it.tint) == tuningPercent(look.tint) &&
                tuningPercent(it.depth) == tuningPercent(look.depth)
        }
    }
}

@Composable
internal fun GlassPreset.label(): String =
    when (this) {
        // "Clear" is already the shared key for erasing a field ("Löschen"), so the look has a key of its own.
        GlassPreset.Clear -> tr("Clear glass").let { if (it == "Clear glass") "Clear" else it }
        GlassPreset.Balanced -> tr("Balanced")
        GlassPreset.Soft -> tr("Soft")
    }

/** Saves what the sliders show: whole percentages. */
private fun Settings.saveGlass(look: GlassAppearance) =
    setGlassAppearance(
        look.copy(
            frost = tuningPercent(look.frost) / 100f,
            tint = tuningPercent(look.tint) / 100f,
            depth = tuningPercent(look.depth) / 100f,
        ),
    )

/** Picking a look asks for glass, so it also switches the glass on. Color and calm motion stay as they are. */
private fun Settings.choosePreset(preset: GlassPreset) {
    saveGlass(preset.applyTo(glassAppearance))
    setLiquidGlass(true)
}

/** The glass is on and in sight, so that tuning it shows on the map. High contrast pauses it. */
private val Settings.showsGlass: Boolean
    @Composable get() = liquidGlass && !LocalLiquidGlassPolicy.current.highContrastActive

/**
 * The step between the compact sheet, which holds the switch and the looks, and the full one with every control. Only
 * the row at the foot of the sheet takes it. The glass going on or off never does: the switch and the looks have to
 * stay where they are while someone compares them.
 */
@Stable
private class TuningReveal(wanted: MutableState<Boolean>, private val shown: State<Float>) {
    /** Where it is heading. */
    var open by wanted

    /** 0: only the looks, 1: every control. Read it while measuring or drawing. */
    val progress: Float
        get() = shown.value

    /** Any of the controls is on screen. */
    val present: Boolean
        get() = open || progress > 0f

    val moving: Boolean
        get() = progress != if (open) 1f else 0f

    val arrived: Boolean
        get() = open && progress >= REVEALED_AT

    /** When the latest touch on the row that opens the controls began, in the time of pointer events. */
    var touchedAt = -10_000L

    // Heights from the latest measure pass: all of the scrolling part, the controls in it, the window over it once it
    // is
    // fully open, what stands above the controls, and the sliders, which come first among them.
    var content = 0
    var tuning = 0
    var window = 0
    var above = 0
    var sliders = 0

    /** As little scrolling as it takes to have all three sliders in the window. */
    val toSliders: Int
        get() = (above + sliders - window).coerceIn(0, above)
}

@Composable
private fun rememberTuningReveal(settings: Settings): TuningReveal {
    // With the glass in sight the controls are there from the start: whoever comes back wants to tune it.
    val tunable = settings.showsGlass
    val open = remember { mutableStateOf(tunable) }
    val shown =
        animateFloatAsState(
            targetValue = if (open.value) 1f else 0f,
            animationSpec = SantiagoMotion.springTween(REVEAL_MS, isReducedMotion),
            label = "glassTuning",
        )
    return remember(open, shown) { TuningReveal(open, shown) }
}

private fun Modifier.recordHeight(record: (Int) -> Unit) = layout { measurable, constraints ->
    val placeable = measurable.measure(constraints)
    record(placeable.height)
    layout(placeable.width, placeable.height) { placeable.place(0, 0) }
}

/**
 * Tunes Liquid Glass over the real map: a bottom sheet, or a sheet at the end side in landscape, that leaves the search
 * bar at the top start in view. Nothing is drawn over the upper map, so the glass keeps its true colors.
 *
 * The sheet starts small, with the switch, the looks and one row at its foot. Opening it changes nothing; picking a
 * look switches the glass on with it. The row then offers the other controls, which grow out between the looks and the
 * row itself, so the row stays under the finger and a second tap takes them back in. With the glass already on they are
 * out from the start. Switching the glass on or off moves nothing and keeps all tuning.
 *
 * Every change shows at once. A drag is only a preview until the finger lifts; leaving the composition drops an
 * unfinished one. The host animates this in and out, handles system Back and hides what is underneath from
 * accessibility. [onClose] comes from Done, a tap outside or pulling the sheet down, and can come more than once while
 * the host is still animating out.
 */
@Composable
internal fun GlassAppearanceEditor(settings: Settings, onClose: () -> Unit, modifier: Modifier = Modifier) {
    val close by rememberUpdatedState(onClose)
    val done = remember { FocusRequester() }
    DisposableEffect(settings) {
        onDispose { settings.previewGlassAppearance(null) }
    }
    // Moves a keyboard's focus off the page behind; does nothing in touch mode.
    LaunchedEffect(done) { runCatching { done.requestFocus() } }
    val reveal = rememberTuningReveal(settings)
    val latestReveal by rememberUpdatedState(reveal)

    BoxWithConstraints(modifier.fillMaxSize()) {
        val side = maxWidth > maxHeight && maxWidth >= 560.dp
        Box(
            Modifier.fillMaxSize()
                .testTag(GLASS_EDITOR_OUTSIDE_TAG)
                .clearAndSetSemantics {}
                .drawWithCache {
                    val scrim =
                        if (!side) {
                            Brush.verticalGradient(0.3f to Color.Transparent, 1f to Color.Black.copy(alpha = 0.16f))
                        } else null
                    onDrawBehind {
                        if (scrim != null) drawRect(scrim)
                    }
                }
                .pointerInput(Unit) {
                    // Only a tap closes: someone trying to pan the map should not lose the editor. Nor should
                    // someone reaching for the sheet where it was before it began to shrink.
                    awaitEachGesture {
                        val down = awaitFirstDown()
                        val up = waitForUpOrCancellation() ?: return@awaitEachGesture
                        val tap = (up.position - down.position).getDistance() < viewConfiguration.touchSlop
                        if (tap && !latestReveal.moving) close()
                    }
                },
        )
        if (side) {
            // The search bar is at most 420dp wide; both keep 12dp margins inside the safe area.
            val safe = WindowInsets.safeDrawing.asPaddingValues()
            val insets =
                safe.calculateLeftPadding(LayoutDirection.Ltr) + safe.calculateRightPadding(LayoutDirection.Ltr)
            val width = (maxWidth - insets - 456.dp).coerceIn(300.dp, 400.dp)
            EditorSheet(
                settings,
                reveal,
                onClose = { close() },
                done = done,
                side = true,
                width = width,
                height = maxHeight - 24.dp,
                modifier =
                    Modifier
                        // From the bottom like the other sheet, so the row at its foot stays under the finger.
                        .align(Alignment.BottomEnd)
                        .windowInsetsPadding(WindowInsets.safeDrawing)
                        .padding(12.dp)
                        .width(width),
            )
        } else {
            EditorSheet(
                settings,
                reveal,
                onClose = { close() },
                done = done,
                side = false,
                width = minOf(maxWidth, 560.dp),
                height = maxHeight * 0.66f,
                modifier =
                    Modifier.align(Alignment.BottomCenter)
                        .widthIn(max = 560.dp)
                        .fillMaxWidth()
                        .heightIn(max = maxHeight * 0.66f),
            )
        }
    }
}

@Composable
private fun EditorSheet(
    settings: Settings,
    reveal: TuningReveal,
    onClose: () -> Unit,
    done: FocusRequester,
    side: Boolean,
    width: Dp,
    height: Dp,
    modifier: Modifier,
) {
    val colors = santiagoColors
    val reduced = isReducedMotion
    val density = LocalDensity.current
    val largeText = density.fontScale >= 1.3f
    // What the header has room for: "Liquid Glass" on one line beside the switch, with "Done" or only a check mark.
    val room = width / density.fontScale
    val switchPinned = width >= 168.dp + 88.dp * density.fontScale
    // The row at the foot stays in sight too, unless very large text on a small screen needs the room for the rest.
    val footPinned = height / density.fontScale >= 280.dp
    val pane = tr("Liquid Glass")
    val scroll = rememberScrollState()
    val present by remember(reveal) { derivedStateOf { reveal.present } }
    LaunchedEffect(reveal.open) {
        // Nothing has to move on the way in.
        if (!reveal.moving) return@LaunchedEffect
        // The controls have been measured from the next frame on.
        if (reveal.open) withFrameNanos {}
        scroll.animateScrollTo(if (reveal.open) reveal.toSliders else 0, SantiagoMotion.springTween(REVEAL_MS, reduced))
    }
    val foot =
        @Composable { modifier: Modifier ->
            SheetFoot(settings, reveal, largeText, modifier)
        }

    var pulled by remember { mutableFloatStateOf(0f) }
    val pull = rememberDraggableState { pulled = (pulled + it).coerceAtLeast(0f) }
    val pullDown =
        if (side) Modifier
        else
            Modifier.draggable(
                state = pull,
                orientation = Orientation.Vertical,
                onDragStopped = { velocity ->
                    if (with(density) { pulled > 96.dp.toPx() || pulled > 0f && velocity > 900.dp.toPx() }) {
                        onClose()
                        // The host slides the sheet away from here. If it stays open after all, put it back.
                        delay(600)
                    }
                    pull.drag {
                        animate(pulled, 0f, animationSpec = SantiagoMotion.springTween(280, reduced)) { y, _ ->
                            dragBy(y - pulled)
                        }
                    }
                },
            )

    Surface(
        modifier =
            modifier
                .offset { IntOffset(0, pulled.roundToInt()) }
                .testTag(GLASS_EDITOR_SHEET_TAG)
                .semantics {
                    paneTitle = pane
                    isTraversalGroup = true
                }
                .focusProperties { onExit = { cancelFocusChange() } }
                .focusGroup(),
        shape = if (side) RoundedCornerShape(28.dp) else RoundedCornerShape(topStart = 28.dp, topEnd = 28.dp),
        color = colors.sheetBg,
        contentColor = colors.barText,
        shadowElevation = 14.dp,
        border = BorderStroke(0.5.dp, colors.hair),
    ) {
        val edges =
            if (side) Modifier
            else Modifier.windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal))
        val bottomEdge =
            if (side) Modifier.padding(bottom = 8.dp)
            else
                Modifier.windowInsetsPadding(
                    WindowInsets.safeDrawing.only(WindowInsetsSides.Bottom).union(WindowInsets(bottom = 8.dp)),
                )
        Column(edges) {
            Column(pullDown.testTag(GLASS_EDITOR_HANDLE_TAG)) {
                if (side) Spacer(Modifier.height(8.dp))
                else
                    Box(
                        Modifier.align(Alignment.CenterHorizontally)
                            .padding(top = 8.dp, bottom = 2.dp)
                            .size(width = 36.dp, height = 4.dp)
                            .clip(RoundedCornerShape(2.dp))
                            .drawBehind { drawRect(colors.settingsRail) },
                    )
                Row(
                    Modifier.padding(start = 12.dp, end = 20.dp, bottom = 4.dp).fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.End),
                ) {
                    // Pinned, so the glass can be switched from anywhere. Very large text needs the room.
                    if (switchPinned) GlassSwitchRow(settings, largeText, Modifier.weight(1f))
                    DoneButton(iconOnly = room < 340.dp, onClick = onClose, modifier = Modifier.focusRequester(done))
                }
            }
            HorizontalDivider(
                Modifier.graphicsLayer { alpha = if (scroll.value > 0) 1f else 0f },
                thickness = 0.5.dp,
                color = colors.hair,
            )
            Column(
                Modifier.weight(1f, fill = false)
                    .testTag(GLASS_EDITOR_SCROLL_TAG)
                    .clipToBounds()
                    .layout { measurable, constraints ->
                        // The controls keep their full height throughout; only this window over them grows and
                        // shrinks. So it moves evenly even where the sheet can never show all of them.
                        val placeable = measurable.measure(constraints)
                        reveal.window = placeable.height
                        val compact = minOf(placeable.height, reveal.content - reveal.tuning)
                        layout(placeable.width, lerp(compact, placeable.height, reveal.progress)) {
                            placeable.place(0, 0)
                        }
                    }
                    .verticalScroll(scroll)
                    .recordHeight { reveal.content = it }
                    .then(if (footPinned) Modifier else bottomEdge),
            ) {
                Spacer(Modifier.height(4.dp))
                if (!switchPinned)
                    GlassSwitchRow(settings, largeText, Modifier.padding(horizontal = 12.dp).fillMaxWidth())
                PresetRow(settings, largeText)
                if (!footPinned) foot(Modifier.padding(top = 4.dp))
                if (present) {
                    TuningControls(
                        settings,
                        reveal,
                        largeText,
                        Modifier.recordHeight { reveal.tuning = it }
                            .onPlaced { reveal.above = it.positionInParent().y.roundToInt() },
                    )
                    DisposableEffect(reveal) { onDispose { reveal.tuning = 0 } }
                }
            }
            if (footPinned) {
                HorizontalDivider(
                    Modifier.graphicsLayer { alpha = if (scroll.canScrollForward) 1f else 0f },
                    thickness = 0.5.dp,
                    color = colors.hair,
                )
                foot(bottomEdge.padding(top = 4.dp))
            }
        }
    }
}

/**
 * Drops touches that were not meant for the controls: all of them while the controls are moving or not [live], and the
 * second half of a double tap on the row that opened them, even when a stalled frame has put them in its place at once.
 */
private fun Modifier.touchableAtRest(reveal: TuningReveal, live: Boolean) =
    pointerInput(reveal, live) {
        awaitPointerEventScope {
            var stray = false
            while (true) {
                val event = awaitPointerEvent(PointerEventPass.Initial)
                event.changes
                    .firstOrNull { it.changedToDownIgnoreConsumed() }
                    ?.let {
                        stray = it.uptimeMillis - reveal.touchedAt < viewConfiguration.doubleTapTimeoutMillis
                    }
                if (stray || !live || !reveal.arrived) event.changes.forEach { it.consume() }
            }
        }
    }

/**
 * Everything that only makes sense with the glass in sight. Switched off while they are out, the controls keep their
 * place but fade and can't be touched, focused or read; the same goes for their way out.
 */
@Composable
private fun TuningControls(settings: Settings, reveal: TuningReveal, largeText: Boolean, modifier: Modifier) {
    val live = settings.showsGlass && reveal.open
    val strengthState =
        animateFloatAsState(
            targetValue = if (settings.showsGlass) 1f else 0.38f,
            animationSpec = SantiagoMotion.easeTween(180, isReducedMotion),
            label = "tuningStrength",
        )
    // A drag that is under way when the glass goes off ends there and then.
    DisposableEffect(settings, live) { onDispose { settings.previewGlassAppearance(null) } }
    Box(modifier.graphicsLayer { alpha = reveal.progress * strengthState.value }) {
        Column(
            Modifier.touchableAtRest(reveal, live)
                .focusProperties { if (!live) canFocus = false }
                .then(if (live) Modifier else Modifier.clearAndSetSemantics { hideFromAccessibility() }),
        ) {
            TuningSliders(settings, Modifier.recordHeight { reveal.sliders = it })
            ToneRow(settings, largeText)
            CalmRow(settings)
            val tuned by remember(settings) { derivedStateOf { settings.glassAppearance != GlassAppearance() } }
            GroupActionButton(
                label = tr("Reset glass"),
                onClick = settings::resetGlassAppearance,
                enabled = tuned,
                modifier = Modifier.padding(horizontal = 4.dp).testTag(GLASS_EDITOR_RESET_TAG),
            )
        }
        // Takes the touches meant for them, but leaves scrolling to the sheet.
        if (!live) Box(Modifier.matchParentSize().pointerInput(Unit) {})
    }
}

/** The switch for Liquid Glass itself with the name of the look it shows, or keeps while it is off. */
@Composable
private fun GlassSwitchRow(settings: Settings, largeText: Boolean, modifier: Modifier = Modifier) {
    val colors = santiagoColors
    val on = settings.liquidGlass
    val paused = on && LocalLiquidGlassPolicy.current.highContrastActive
    val preset by remember(settings) { derivedStateOf { GlassPreset.of(settings.glassAppearance) } }
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    Row(
        modifier
            .clip(RoundedCornerShape(16.dp))
            .toggleable(
                value = on,
                interactionSource = interaction,
                indication = LocalIndication.current,
                role = Role.Switch,
                onValueChange = settings::setLiquidGlass,
            )
            .testTag(GLASS_EDITOR_SWITCH_TAG)
            .heightIn(min = 56.dp)
            .padding(horizontal = 8.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Column(Modifier.weight(1f)) {
            Text(tr("Liquid Glass"), style = MaterialTheme.typography.titleMedium, color = colors.barText)
            Box {
                val saved = if (largeText) tr("Off") + " · " + tr("Custom") else tr("Off · Custom look saved")
                val style = MaterialTheme.typography.bodyMedium
                // The longest of them keeps its room, so the switch stays put where only that one takes two lines.
                Text(saved, Modifier.graphicsLayer { alpha = 0f }.clearAndSetSemantics {}, style = style)
                Text(
                    text =
                        when {
                            !on -> if (preset == null) saved else tr("Off")
                            paused -> tr("Paused")
                            else -> preset?.label() ?: tr("Custom")
                        },
                    style = style,
                    color = colors.barSecondary,
                )
            }
        }
        SantiagoSwitch(checked = on, onCheckedChange = null, pressed = pressed)
    }
}

@Composable
private fun DoneButton(iconOnly: Boolean, onClick: () -> Unit, modifier: Modifier = Modifier) {
    val label = tr("Done")
    val color = santiagoColors.userBlue
    if (iconOnly) {
        FilledIconButton(
            onClick = onClick,
            modifier = modifier.testTag(GLASS_EDITOR_DONE_TAG),
            colors = IconButtonDefaults.filledIconButtonColors(containerColor = color, contentColor = Color.White),
        ) {
            Icon(Icons.Rounded.Check, contentDescription = label)
        }
    } else {
        Button(
            onClick = onClick,
            modifier = modifier.testTag(GLASS_EDITOR_DONE_TAG),
            colors = ButtonDefaults.buttonColors(containerColor = color, contentColor = Color.White),
        ) {
            Text(label, style = MaterialTheme.typography.labelLarge)
        }
    }
}

/**
 * The row at the foot of the sheet: what to do while the glass is off, the way to the other controls while it is on, or
 * why there is nothing to adjust while it is paused. All of them keep their room, so changing between them moves
 * nothing.
 */
@Composable
private fun SheetFoot(settings: Settings, reveal: TuningReveal, largeText: Boolean, modifier: Modifier) {
    val paused = LocalLiquidGlassPolicy.current.highContrastActive
    // Nobody watches the contrast while the glass is off, but switching it on would show the pause.
    val context = LocalContext.current
    val canPause = paused || remember(context) { readSystemHighContrast(context) }

    @Composable
    fun Line(shown: Boolean, content: @Composable () -> Unit) {
        val alphaState =
            animateFloatAsState(
                targetValue = if (shown) 1f else 0f,
                animationSpec = SantiagoMotion.easeTween(180, isReducedMotion),
                label = "glassFoot",
            )
        Box(
            Modifier.graphicsLayer { alpha = alphaState.value }
                .then(if (shown) Modifier else Modifier.clearAndSetSemantics {}),
        ) {
            content()
        }
    }

    @Composable
    fun Note(text: String, small: Boolean) =
        Text(
            text = text,
            modifier =
                Modifier.fillMaxWidth().padding(horizontal = 20.dp).semantics { liveRegion = LiveRegionMode.Polite },
            style = if (small) MaterialTheme.typography.bodyMedium else MaterialTheme.typography.bodyLarge,
            fontWeight = FontWeight.Medium,
            color = santiagoColors.barText,
        )

    Box(modifier.fillMaxWidth(), contentAlignment = Alignment.CenterStart) {
        Line(!settings.liquidGlass) { Note(tr("Choose a look to turn on Liquid Glass."), small = largeText) }
        if (canPause) {
            Line(settings.liquidGlass && paused) {
                Note(tr("Paused while Android high contrast is on. Your choice stays saved."), small = true)
            }
        }
        Line(settings.showsGlass) { AdjustRow(reveal, enabled = settings.showsGlass, largeText) }
    }
}

/** Brings out the sliders, the glass color and calm motion, and takes them back in. */
@Composable
private fun AdjustRow(reveal: TuningReveal, enabled: Boolean, largeText: Boolean) {
    val colors = santiagoColors
    val state = tr(if (reveal.open) "Expanded" else "Collapsed")
    Row(
        Modifier.fillMaxWidth()
            .padding(horizontal = 12.dp)
            .clip(RoundedCornerShape(16.dp))
            .background(colors.rowBg)
            .pointerInput(reveal) {
                awaitPointerEventScope {
                    while (true) {
                        val event = awaitPointerEvent(PointerEventPass.Initial)
                        event.changes
                            .firstOrNull { it.changedToDownIgnoreConsumed() }
                            ?.let { reveal.touchedAt = it.uptimeMillis }
                    }
                }
            }
            .clickable(enabled = enabled, role = Role.Button) { reveal.open = !reveal.open }
            .semantics { stateDescription = state }
            .testTag(GLASS_EDITOR_ADJUST_TAG)
            .heightIn(min = 52.dp)
            .padding(horizontal = 12.dp, vertical = 5.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Icon(Icons.Rounded.Tune, contentDescription = null, modifier = Modifier.size(24.dp), tint = colors.accentInk)
        Column(Modifier.weight(1f)) {
            Text(
                tr("Adjust glass"),
                style = MaterialTheme.typography.bodyLarge,
                fontWeight = FontWeight.SemiBold,
                color = colors.accentInk,
            )
            // Names what is in there. No values: they would change the length of the line with every look.
            if (!largeText)
                Text(
                    listOf(tr("Frost"), tr("Tint"), tr("Edge depth")).joinToString(" · "),
                    style = MaterialTheme.typography.bodyMedium,
                    color = colors.barSecondary,
                )
        }
        Icon(
            Icons.Rounded.ExpandLess,
            contentDescription = null,
            modifier = Modifier.size(24.dp).graphicsLayer { rotationZ = 180f * reveal.progress },
            tint = colors.accentInk,
        )
    }
}

/** Says what a double tap does, in place of a plain "activate". */
private fun Modifier.clickLabel(label: String?) = semantics { if (label != null) onClick(label = label, action = null) }

/** The looks. None of them is in use while the glass is off, so none is marked then. */
@Composable
private fun PresetRow(settings: Settings, largeText: Boolean) {
    val selected by
        remember(settings) {
            derivedStateOf { if (settings.liquidGlass) GlassPreset.of(settings.glassAppearance) else null }
        }
    val turnsOn = if (settings.liquidGlass) null else tr("Turn on Liquid Glass with this look")

    @Composable
    fun Card(preset: GlassPreset, modifier: Modifier) =
        PresetCard(
            preset = preset,
            selected = preset == selected,
            stacked = largeText,
            onClick = { settings.choosePreset(preset) },
            modifier = modifier.clickLabel(turnsOn),
        )

    if (largeText) {
        Column(Modifier.padding(horizontal = 12.dp).selectableGroup()) {
            for (preset in GlassPreset.entries) Card(preset, Modifier.fillMaxWidth())
        }
    } else {
        Row(
            Modifier.padding(horizontal = 14.dp).selectableGroup(),
            horizontalArrangement = Arrangement.spacedBy(2.dp),
        ) {
            for (preset in GlassPreset.entries) Card(preset, Modifier.weight(1f))
        }
    }
}

@Composable
private fun PresetCard(
    preset: GlassPreset,
    selected: Boolean,
    stacked: Boolean,
    onClick: () -> Unit,
    modifier: Modifier,
) {
    val colors = santiagoColors
    val reduced = isReducedMotion
    val interaction = remember { MutableInteractionSource() }
    val pressState =
        animateFloatAsState(
            targetValue = rememberPressScale(interaction),
            animationSpec = SantiagoMotion.easeTween(140, reduced),
            label = "presetPress",
        )
    val ringState =
        animateColorAsState(
            targetValue = if (selected) colors.accentInk else colors.accentInk.copy(alpha = 0f),
            animationSpec = SantiagoMotion.easeTween(180, reduced),
            label = "presetRing",
        )
    val look = remember(preset) { preset.applyTo(GlassAppearance()) }
    val pick =
        modifier
            .clip(RoundedCornerShape(18.dp))
            .selectable(
                selected = selected,
                interactionSource = interaction,
                indication = LocalIndication.current,
                role = Role.RadioButton,
                onClick = onClick,
            )
            .padding(6.dp)

    @Composable
    fun Swatch(modifier: Modifier) =
        AppearanceGlassSwatch(
            look = { look },
            light = LocalGlassLight.current,
            modifier =
                modifier
                    .graphicsLayer {
                        val p = pressState.value
                        scaleX = p
                        scaleY = p
                    }
                    .drawWithCache {
                        val strokeWidth = 2.dp.toPx()
                        val half = strokeWidth * 0.5f
                        val corner = CornerRadius((15.dp.toPx() - half).coerceAtLeast(0f))
                        val stroke = Stroke(strokeWidth)
                        val ringSize =
                            Size(
                                (size.width - strokeWidth).coerceAtLeast(0f),
                                (size.height - strokeWidth).coerceAtLeast(0f),
                            )
                        val ringTopLeft = Offset(half, half)
                        onDrawWithContent {
                            drawContent()
                            val c = ringState.value
                            if (c.alpha > 0.002f) {
                                drawRoundRect(
                                    color = c,
                                    topLeft = ringTopLeft,
                                    size = ringSize,
                                    cornerRadius = corner,
                                    style = stroke,
                                )
                            }
                        }
                    }
                    .padding(4.dp)
                    .height(if (stacked) 40.dp else 52.dp)
                    .clip(RoundedCornerShape(11.dp)),
        )

    @Composable
    fun Name(modifier: Modifier, align: TextAlign) =
        Text(
            text = preset.label(),
            modifier = modifier,
            style = MaterialTheme.typography.bodyMedium,
            // The same weight for all: a bolder name could need a second line and move the whole sheet.
            fontWeight = FontWeight.SemiBold,
            color = if (selected) colors.accentInk else colors.barText,
            textAlign = align,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
        )

    if (stacked) {
        Row(pick, verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
            Swatch(Modifier.width(96.dp))
            Name(Modifier.weight(1f), TextAlign.Start)
        }
    } else {
        Column(pick, horizontalAlignment = Alignment.CenterHorizontally) {
            Swatch(Modifier.fillMaxWidth())
            Name(Modifier.padding(top = 2.dp), TextAlign.Center)
        }
    }
}

@Composable
private fun TuningSliders(settings: Settings, modifier: Modifier) {
    val look = settings.glassAppearance

    @Composable
    fun Tuning(label: String, line: TuningLine, value: Float, with: GlassAppearance.(Float) -> GlassAppearance) =
        AppearanceTuningSlider(
            label = label,
            line = line,
            value = value,
            onPreview = { settings.previewGlassAppearance(settings.glassAppearance.with(it)) },
            onCommit = { settings.saveGlass(settings.glassAppearance.with(it)) },
            onCancel = { settings.previewGlassAppearance(null) },
        )

    Column(modifier.padding(start = 20.dp, end = 20.dp, top = 4.dp)) {
        Tuning(tr("Frost"), TuningLine.Frost, look.frost) { copy(frost = it) }
        Tuning(tr("Tint"), TuningLine.Tint, look.tint) { copy(tint = it) }
        Tuning(tr("Edge depth"), TuningLine.Depth, look.depth) { copy(depth = it) }
    }
}

/** The color of the glass alone; the app theme is a separate setting that Auto follows. */
@Composable
private fun ToneRow(settings: Settings, largeText: Boolean) {
    val colors = santiagoColors
    val reduced = isReducedMotion
    val tone = settings.glassAppearance.tone
    Column(Modifier.padding(start = 20.dp, end = 20.dp, top = 4.dp, bottom = 2.dp)) {
        val title =
            @Composable { modifier: Modifier ->
                Text(
                    tr("Glass color"),
                    modifier,
                    style = MaterialTheme.typography.bodyLarge,
                    fontWeight = FontWeight.Medium,
                    color = colors.barText,
                )
            }
        val hint =
            @Composable {
                AnimatedVisibility(
                    visible = tone == GlassTone.Auto,
                    enter = fadeIn(SantiagoMotion.easeTween(180, reduced)),
                    exit = fadeOut(SantiagoMotion.easeTween(120, reduced)),
                ) {
                    Text(
                        tr("Follows app theme"),
                        style = MaterialTheme.typography.bodyMedium,
                        color = colors.barSecondary,
                    )
                }
            }
        if (largeText) {
            title(Modifier)
            hint()
        } else {
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                title(Modifier.weight(1f))
                hint()
            }
        }
        val autoLabel = tr("Auto")
        val lightLabel = tr("Light")
        val darkLabel = tr("Dark")
        val toneOptions =
            remember(autoLabel, lightLabel, darkLabel) {
                listOf(
                    Triple(GlassTone.Auto, autoLabel, null),
                    Triple(GlassTone.Light, lightLabel, null),
                    Triple(GlassTone.Dark, darkLabel, null),
                )
            }
        SantiagoSegmentedControl(
            options = toneOptions,
            selected = tone,
            onSelect = { settings.saveGlass(settings.glassAppearance.copy(tone = it)) },
            modifier = Modifier.padding(top = 4.dp).selectableGroup(),
            // The equal-width form has the darker unselected ink (4.5:1 in light) and stacks instead of cutting a name.
            equalSegments = true,
        )
    }
}

@Composable
private fun CalmRow(settings: Settings) {
    val colors = santiagoColors
    val calm = settings.glassAppearance.calm
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    Row(
        Modifier.fillMaxWidth()
            .padding(horizontal = 12.dp)
            .clip(RoundedCornerShape(16.dp))
            .toggleable(
                value = calm,
                interactionSource = interaction,
                indication = LocalIndication.current,
                role = Role.Switch,
                onValueChange = { settings.saveGlass(settings.glassAppearance.copy(calm = it)) },
            )
            .testTag(GLASS_EDITOR_CALM_TAG)
            .heightIn(min = 52.dp)
            .padding(horizontal = 8.dp, vertical = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Column(Modifier.weight(1f)) {
            Text(
                tr("Calm motion"),
                style = MaterialTheme.typography.bodyLarge,
                fontWeight = FontWeight.Medium,
                color = colors.barText,
            )
            Text(
                tr("Less movement while glass is on"),
                style = MaterialTheme.typography.bodyMedium,
                color = colors.barSecondary,
            )
        }
        SantiagoSwitch(checked = calm, onCheckedChange = null, pressed = pressed)
    }
}
