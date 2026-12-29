package app.omniroute.santiago.ui

import kotlin.math.abs
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** A finger that rests this long on a tab means it, even on its way to another one. */
internal const val VIEW_PREVIEW_MS = 300L

/** Arriving on Maps is plainer, moving or not: the drag that ends there chooses it or pulls its layers up. */
internal const val MAPS_PREVIEW_MS = 120L

/** A finger that moved further than this, in tabs, was not resting. */
private const val REST_TRAVEL = 0.12f

/** With Settings this far in, a finger still over the Maps tab is most likely passing it. */
internal const val PASSING_MAPS_REVEAL = 0.08f

/**
 * Shows the map in the view of the tab under the finger before it lets go. Each change of view loads another map
 * style, and the map stands without labels until that is done. So a tab counts only once the finger stayed on it,
 * brushing past one loads nothing, and a view that is on screen already is never asked for again.
 *
 * [show] gets the view to preview (true: satellite), or null for the committed one. Main thread only.
 */
internal class MapViewPreview(private val scope: CoroutineScope, private val show: (Boolean?) -> Unit) {
    private var shown: Boolean? = null
    private var wanted: Boolean? = null
    private var patience = 0L
    private var restingAt = 0f
    private var job: Job? = null

    /**
     * The finger is at [at] (0..2 along the bar), on a tab whose view is [satellite]; [committed] is the view without
     * a preview. [passing]: it is probably on its way to another tab.
     */
    fun over(satellite: Boolean, committed: Boolean, at: Float, passing: Boolean = false) {
        if (satellite == (shown ?: committed)) {
            stopWaiting()
            return
        }
        val wait = if (satellite || passing) VIEW_PREVIEW_MS else MAPS_PREVIEW_MS
        val rests = wait == MAPS_PREVIEW_MS || abs(at - restingAt) <= REST_TRAVEL
        if (wanted == satellite && patience == wait && rests) return
        stopWaiting()
        wanted = satellite
        patience = wait
        restingAt = at
        job = scope.launch {
            delay(wait)
            wanted = null
            put(satellite)
        }
    }

    /** The finger decided on this view, so there is nothing to wait for. */
    fun choose(satellite: Boolean, committed: Boolean) {
        stopWaiting()
        if (satellite != (shown ?: committed)) put(satellite)
    }

    /** Back to the committed view. */
    fun clear() {
        stopWaiting()
        put(null)
    }

    private fun put(view: Boolean?) {
        shown = view
        show(view)
    }

    private fun stopWaiting() {
        wanted = null
        job?.cancel()
        job = null
    }
}
