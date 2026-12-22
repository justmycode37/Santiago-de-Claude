package app.omniroute.santiago.ui.glass

import androidx.compose.runtime.Stable
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue

/**
 * Glass controls that leave the screen together. The map draws their glass in a surface of its own, and under load its
 * next frame comes many UI frames after the one without the controls: they would leave empty glass behind.
 *
 * Remember a group where it outlives the controls and provide it around them ([LocalGlassExitGroup]); every surface
 * registered below belongs to it. While the controls are gone and [pending] is true, show a still picture of them.
 * Main thread only.
 */
@Stable
internal class GlassExitGroup {
    private val shown = HashSet<Long>()

    /**
     * Whether the map shows glass of the group or may still do so: from the moment GL can draw one of its surfaces
     * (so already in the composition that removes them) until one UI frame after the map swapped a frame without any
     * of them. False while no map draws glass: switched off, paused, without a style, failed or gone. Compose state.
     */
    var pending by mutableStateOf(false)
        private set

    /** Surface [id] may be on screen as glass, or no longer. */
    internal fun track(id: Long, on: Boolean) {
        val changed = if (on) shown.add(id) else shown.remove(id)
        if (changed) pending = shown.isNotEmpty()
    }
}

/** The group of the glass surfaces below (null: nobody waits for their glass to go). */
internal val LocalGlassExitGroup = compositionLocalOf<GlassExitGroup?> { null }
