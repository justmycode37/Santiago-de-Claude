package app.omniroute.santiago.ui.glass

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.isSpecified
import app.omniroute.santiago.rendering.glass.GlassKind

/**
 * Hands [entry] its look, with where a finger bends the glass and how strongly. [focus] is a point of the surface as
 * drawn (0..1 from its physical left and top) and [pressure] its strength (0..1, null: the plain press).
 *
 * [refresh] reads them, so whoever calls it in an observed block hears of the next change and needs neither
 * composition nor a frame loop. Without strength the focus is not even read: a finger that bends nothing wakes nobody,
 * and the last point stays, so that a bulge fades out where it was. Main thread only.
 */
internal class GlassTouch(
    val entry: GlassEntry,
    focus: (() -> Offset)?,
    pressure: (() -> Float)?,
) {
    // State, so that a caller with new sources is heard without a new surface.
    private var focus by mutableStateOf(focus)
    private var pressure by mutableStateOf(pressure)
    private var press by mutableFloatStateOf(0f)

    private var kind = entry.kind
    private var radius = entry.radius
    private var density = entry.density
    private var x = 0.5f
    private var y = 0.5f

    fun source(focus: (() -> Offset)?, pressure: (() -> Float)?) {
        this.focus = focus
        this.pressure = pressure
    }

    /** True when the look of the surface changed. */
    fun style(kind: GlassKind, radius: Float, density: Float, press: Float): Boolean {
        this.kind = kind
        this.radius = radius
        this.density = density
        this.press = press
        return refresh()
    }

    /** Takes the finger as it is now. True when the look of the surface changed. */
    fun refresh(): Boolean {
        val held = pressure
        val strength = unit(if (held != null) held() else press)
        val at = focus
        if (at == null) {
            x = 0.5f
            y = 0.5f
        } else if (strength > 0f) {
            val point = at()
            if (point.isSpecified && point.x.isFinite() && point.y.isFinite()) {
                x = point.x.coerceIn(0f, 1f)
                y = point.y.coerceIn(0f, 1f)
            }
        }
        return entry.style(kind, radius, density, strength, x, y)
    }
}
