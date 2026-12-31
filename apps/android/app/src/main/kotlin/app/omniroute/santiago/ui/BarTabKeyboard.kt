package app.omniroute.santiago.ui

import androidx.compose.foundation.focusGroup
import androidx.compose.foundation.focusable
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.InputMode
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.platform.LocalInputModeManager
import androidx.compose.ui.unit.dp

/**
 * Keyboard focus for a bar tab, with no pointer input of its own: touch stays with the bar's handler. Enter, Space and
 * the D-pad's centre press on release, so a held key presses once. The ring shows only while a keyboard is in use.
 */
@Composable
internal fun Modifier.barTabKeyboard(ring: Color, onPress: () -> Unit): Modifier {
    val input = LocalInputModeManager.current
    // Read only while drawing, so focus moving along the bar composes nothing.
    var focused by remember { mutableStateOf(false) }
    // The key that went down here. A release without it, after focus arrived mid-press, presses nothing.
    val held = remember { arrayOfNulls<Key>(1) }
    return this.onFocusChanged {
            focused = it.isFocused
            if (!it.isFocused) held[0] = null
        }
        .onKeyEvent { event ->
            val key = event.key
            if (key != Key.Enter && key != Key.NumPadEnter && key != Key.Spacebar && key != Key.DirectionCenter) {
                return@onKeyEvent false
            }
            if (event.type == KeyEventType.KeyDown) {
                if (held[0] == null && event.nativeKeyEvent.repeatCount == 0) held[0] = key
            } else if (event.type == KeyEventType.KeyUp && held[0] == key) {
                held[0] = null
                if (!event.nativeKeyEvent.isCanceled) onPress()
            }
            true
        }
        .focusable()
        .drawWithContent {
            drawContent()
            if (!focused || input.inputMode != InputMode.Keyboard) return@drawWithContent
            val width = 2.dp.toPx()
            val inset = 4.dp.toPx() + width / 2f
            val height = size.height - inset * 2f
            drawRoundRect(
                color = ring,
                topLeft = Offset(inset, inset),
                size = Size(size.width - inset * 2f, height),
                cornerRadius = CornerRadius(height / 2f),
                style = Stroke(width),
            )
        }
}

/** While [blocked], Tab and arrow keys pass by everything in here. */
internal fun Modifier.keyboardOutOfReach(blocked: Boolean): Modifier =
    this.focusProperties { if (blocked) onEnter = { cancelFocusChange() } }.focusGroup()
