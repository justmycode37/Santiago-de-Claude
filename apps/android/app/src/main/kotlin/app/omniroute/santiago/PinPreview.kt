package app.omniroute.santiago

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.key
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.layout
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.community.CommunityPinCard
import app.omniroute.santiago.map.MapPopup
import kotlin.math.max

internal fun popupOrigin(
    anchor: IntOffset,
    width: Int,
    height: Int,
    viewWidth: Int,
    top: Int,
    bottom: Int,
    gap: Int,
): IntOffset {
    val x = (anchor.x - width / 2).coerceIn(0, (viewWidth - width).coerceAtLeast(0))
    val above = anchor.y - gap - top
    val below = bottom - gap - anchor.y
    val y = if (above >= height || above >= below) anchor.y - height - gap else anchor.y + gap
    return IntOffset(x, y.coerceIn(top, (bottom - height).coerceAtLeast(top)))
}

/**
 * An amenity on the map is a popup, not a visit to the add-on browser. The map and its displayed symbols remain in
 * place. Projection changes only lay out this box.
 */
@Composable
internal fun PinPreview(model: Planner, popup: MapPopup, top: Dp, bottom: Dp) {
    DisposableEffect(popup) { onDispose { popup.dismiss() } }
    val place = popup.pin ?: return
    val safe = WindowInsets.safeDrawing.asPaddingValues()
    key(place.id) {
        Box(
            Modifier.layout { measurable, constraints ->
                val edge = 8.dp.roundToPx()
                val y0 = (safe.calculateTopPadding() + top).roundToPx() + edge
                val end = constraints.maxHeight - (safe.calculateBottomPadding() + bottom).roundToPx() - edge
                val gap = 17.dp.roundToPx()
                val anchor = popup.anchor ?: IntOffset(constraints.maxWidth / 2, (y0 + end) / 2)
                val available = (end - y0).coerceAtLeast(1)
                // A one-pixel change in projection shouldn't remeasure every row in a
                // scrolling popup. Leave the anchor pixel-accurate, bin just the limit.
                val room = max(anchor.y - y0, end - anchor.y) - gap
                val step = 20.dp.roundToPx().coerceAtLeast(1)
                val w = (320.dp * fontScale.coerceIn(1f, 1.6f) + 32.dp).roundToPx()
                val child =
                    measurable.measure(
                        constraints.copy(
                            minWidth = 0,
                            minHeight = 0,
                            maxWidth = w.coerceAtMost(constraints.maxWidth),
                            maxHeight = (room / step * step).coerceAtLeast(160.dp.roundToPx()).coerceAtMost(available),
                        ),
                    )
                val pos = popupOrigin(anchor, child.width, child.height, constraints.maxWidth, y0, end, gap)
                layout(constraints.maxWidth, constraints.maxHeight) { child.place(pos.x, pos.y) }
            },
        ) {
            CommunityPinCard(
                place,
                onDirections = {
                    popup.dismiss()
                    model.choose(it)
                },
                onClose = popup::dismiss,
                onDetails = {
                    popup.dismiss()
                    model.push(Panel.Addon("events", it))
                },
            )
        }
    }
}
