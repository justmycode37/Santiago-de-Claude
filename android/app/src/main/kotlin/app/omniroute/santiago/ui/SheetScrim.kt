package app.omniroute.santiago.ui

import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.onPlaced
import androidx.compose.ui.layout.positionInRoot

/** A side pane never takes more than 46 % of the window; a bottom sheet leaves out no more than a display cutout. */
private const val BOTTOM_SHEET_WIDTH = 0.6f

/**
 * How much (0..1) of a scrim at the bottom of the window to show for a [sheet], given from the scrim's own top left.
 * It grows with the part of the scrim that the sheet has reached. A side pane beside the bar needs none.
 */
internal fun sheetScrimShare(sheet: Rect, scrim: Size): Float =
    if (scrim.height <= 0f || sheet.width < scrim.width * BOTTOM_SHEET_WIDTH) 0f
    else ((scrim.height - sheet.top) / scrim.height).coerceIn(0f, 1f)

/**
 * Ties a scrim to the sheet it belongs to: it is drawn on the sheet only and comes and goes with the sheet's edge.
 * [bounds] is the sheet in root pixels, or null. It is read while drawing, so a moving sheet composes nothing.
 */
@Composable
internal fun Modifier.onSheetOnly(bounds: () -> Rect?): Modifier {
    var origin by remember { mutableStateOf(Offset.Zero) }
    fun sheet(): Rect? = bounds()?.translate(-origin)
    return this
        .onPlaced { origin = it.positionInRoot() }
        .graphicsLayer { alpha = sheet()?.let { sheetScrimShare(it, size) } ?: 0f }
        .drawWithContent {
            val top = sheet()?.top ?: return@drawWithContent
            clipRect(top = top.coerceIn(0f, size.height)) { this@drawWithContent.drawContent() }
        }
}
