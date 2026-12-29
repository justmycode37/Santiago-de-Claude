package app.omniroute.santiago.ui

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.VectorConverter
import androidx.compose.animation.core.tween
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.State
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.layout
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.constrainWidth
import androidx.compose.ui.unit.offset
import app.omniroute.santiago.PageEase
import kotlinx.coroutines.flow.collectLatest

internal const val BAR_SIDE_GLIDE_MS = 280

/** Whether a finger is on the screen. Watched from above everything, so it takes no touch away from anything. */
@Stable
internal class ScreenTouch {
    var down by mutableStateOf(false)
}

internal fun Modifier.watchTouch(touch: ScreenTouch): Modifier =
    pointerInput(touch) {
        awaitEachGesture {
            awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial)
            touch.down = true
            try {
                do {
                    val event = awaitPointerEvent(PointerEventPass.Initial)
                } while (event.changes.any { it.pressed })
            } finally {
                touch.down = false
            }
        }
    }

/**
 * How far the bar's slot starts in from the leading edge to stay clear of a side pane. A pane that comes or goes moves
 * it only once no finger is down, so it never slides away under one; a finger that comes back stops it where it is.
 * Read it during layout only: a glide then composes nothing. A new [window] width is a new layout, not a move.
 */
@Composable
internal fun rememberBarSide(side: Dp, window: Dp, touch: ScreenTouch, reducedMotion: Boolean): State<Dp> {
    val shown = remember(window) { Animatable(side, Dp.VectorConverter) }
    val target by rememberUpdatedState(side)
    LaunchedEffect(shown, touch, reducedMotion) {
        // The finger is only asked about while the bar has somewhere to go: otherwise a touch wakes nothing here.
        snapshotFlow { target.takeUnless { it != shown.value && touch.down } }
            .collectLatest { goal ->
                when {
                    goal == null || goal == shown.value ->
                        Unit // already there: a tween would still run its full length
                    reducedMotion -> shown.snapTo(goal)
                    else -> shown.animateTo(goal, tween(BAR_SIDE_GLIDE_MS, easing = PageEase))
                }
            }
    }
    return shown.asState()
}

/** The start side of `Modifier.padding`, for an inset that moves: measured and placed, mirrored in RTL. */
internal fun Modifier.barSideInset(side: State<Dp>): Modifier = layout { measurable, constraints ->
    val start = side.value.roundToPx()
    val placeable = measurable.measure(constraints.offset(horizontal = -start))
    layout(constraints.constrainWidth(placeable.width + start), placeable.height) {
        placeable.placeRelative(start, 0)
    }
}
