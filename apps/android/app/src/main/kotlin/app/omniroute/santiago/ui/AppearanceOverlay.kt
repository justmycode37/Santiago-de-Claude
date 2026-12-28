package app.omniroute.santiago.ui

import androidx.activity.compose.BackHandler
import androidx.compose.animation.core.Transition
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.updateTransition
import androidx.compose.foundation.focusGroup
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Stable
import androidx.compose.runtime.State
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.hideFromAccessibility
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.coerceIn
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.storage.Settings
import app.omniroute.santiago.ui.glass.glassSmoothstep

private const val EDITOR_IN_MS = 320
private const val EDITOR_OUT_MS = 260

/** Settings is gone before the sheet has arrived, so the two never look like one stack of pages. */
private const val CONCEALED_AT = 0.7f

/** Touches count once the sheet has all but arrived: the second half of a double tap must not close it again. */
private const val ARRIVED_AT = 0.97f

/** Keys that act on the editor's controls: slider [TuningKeys] plus Compose click/toggle activation keys. */
private val DismissBlockedKeys =
    TuningKeys +
        setOf(
            Key.Enter,
            Key.NumPadEnter,
            Key.Spacebar,
            Key.DirectionCenter,
        )

/**
 * [GlassAppearanceEditor] in the place of Settings. Settings stays composed with its scroll position and only fades, so
 * the way back needs no navigation, and both ways can turn round at any moment.
 */
@Stable
internal class AppearanceOverlay(private val transition: Transition<Boolean>, private val shown: State<Float>) {
    /** Where it is heading. From the first frame of closing on, Settings is the page again. */
    val open: Boolean
        get() = transition.targetState

    /** Any of it is on screen. */
    val present: Boolean
        get() = transition.currentState || transition.targetState

    /** 0: Settings, 1: the editor over the bare map. Read it while drawing. */
    val progress: Float
        get() = shown.value
}

@Composable
internal fun rememberAppearanceOverlay(open: Boolean, reducedMotion: Boolean): AppearanceOverlay {
    val transition = updateTransition(open, label = "Appearance editor")
    val shown =
        transition.animateFloat(
            transitionSpec = {
                SantiagoMotion.springTween(if (targetState) EDITOR_IN_MS else EDITOR_OUT_MS, reducedMotion)
            },
            label = "Appearance editor shown",
        ) {
            if (it) 1f else 0f
        }
    return remember(transition, shown) { AppearanceOverlay(transition, shown) }
}

/**
 * The editor itself. Compose it last, above everything it stands over and outside anything clickable: no touch gets
 * past it while it is [AppearanceOverlay.open], and Back closes it from its first frame on. Leaving, it lets go of
 * both.
 */
@Composable
internal fun AppearanceEditorHost(overlay: AppearanceOverlay, settings: Settings, onClose: () -> Unit) {
    if (!overlay.present) return
    val close by rememberUpdatedState(onClose)
    val rtl = LocalLayoutDirection.current == LayoutDirection.Rtl
    BackHandler(enabled = overlay.open) { close() }
    // The editor brings its own outside area, but that is still on its way in with it.
    if (overlay.open) Box(Modifier.fillMaxSize().pointerInput(Unit) {})
    GlassAppearanceEditor(
        settings = settings,
        onClose = { if (overlay.open) close() },
        modifier =
            Modifier.graphicsLayer {
                    val away = 1f - overlay.progress
                    if (size.width > size.height && size.width >= SIDE_SHEET_WINDOW.toPx()) {
                        translationX = (if (rtl) -away else away) * SIDE_SHEET_TRAVEL.toPx()
                    } else {
                        translationY = away * size.height * BOTTOM_SHEET_TRAVEL
                    }
                }
                // Always in the chain, so it also ends a drag that began before the editor closed.
                .pointerInput(overlay) {
                    awaitPointerEventScope {
                        while (true) {
                            val event = awaitPointerEvent(PointerEventPass.Initial)
                            if (!overlay.open || overlay.progress < ARRIVED_AT) event.changes.forEach { it.consume() }
                        }
                    }
                }
                // It keeps the keyboard's focus on its way out: a key held or pressed then must not move a slider or
                // activate a focused switch, preset, or button.
                .onPreviewKeyEvent { !overlay.open && it.key in DismissBlockedKeys }
                .then(if (overlay.open) Modifier else Modifier.clearAndSetSemantics { hideFromAccessibility() }),
    )
}

/** For what the editor stands in for: it fades where it is and is out of reach, but keeps its state. */
internal fun Modifier.concealedBy(overlay: AppearanceOverlay): Modifier =
    if (!overlay.present) this
    else
        this.graphicsLayer { alpha = 1f - glassSmoothstep(0f, CONCEALED_AT, overlay.progress) }
            .then(if (overlay.open) Modifier.clearAndSetSemantics { hideFromAccessibility() } else Modifier)

/** While [blocked], Tab and arrow keys pass by everything in here. */
internal fun Modifier.keyboardOutOfReach(blocked: Boolean): Modifier =
    this.focusProperties { if (blocked) onEnter = { cancelFocusChange() } }.focusGroup()

// The measures of GlassAppearanceEditor: from this width on a landscape window gets a side sheet.
private val SIDE_SHEET_WINDOW = 560.dp
private val SIDE_SHEET_TRAVEL = 480.dp
private const val BOTTOM_SHEET_TRAVEL = 0.7f

/**
 * What the editor's side sheet takes from the end of a [width] x [height] window with [insets] at its sides, margins
 * included. 0 where it is a bottom sheet. The planner's bar has to end before it.
 */
internal fun appearanceSheetSide(width: Dp, height: Dp, insets: Dp): Dp =
    if (width > height && width >= SIDE_SHEET_WINDOW) (width - insets - 456.dp).coerceIn(300.dp, 400.dp) + 24.dp
    else 0.dp
