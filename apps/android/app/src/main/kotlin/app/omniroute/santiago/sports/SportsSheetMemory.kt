package app.omniroute.santiago.sports

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue

/**
 * What one sports panel keeps while it is off screen (a journey checked by transit, then Back): the area open, its tab
 * and filters, the place picked, the route with its ends and the alternative chosen, the map's last box and the sheet's
 * height.
 *
 * Give [SportsSheet] the same object each time the same panel comes back. It holds plain values only: no Activity, no
 * job, no callback, not your position (a route endpoint at "Your position" uses a fresh fix on return) and not the lift
 * status (read again when it is on). Nothing is read or fetched while the sheet is closed.
 */
class SportsSheetMemory {
    /** Consumed on first display, before any subsequent sheet restoration, or by the sheet on show. */
    internal var pendingDay by mutableStateOf<Pair<AreaInfo, SkiDayDraft>?>(null)

    internal var saved: SportsSnapshot? = null

    /**
     * The last trip request the sheet acted on: the same one again is not opened again (that would reset what was
     * chosen).
     */
    internal var tripId: Long? = null

    /** The sheet's detent (peek, half, most). */
    internal var detent: Int? = null

    internal fun take(sport: Sport): SportsSnapshot? = saved?.takeIf { it.sport == sport }
}

/** The controller's state as plain values, see [SportsSheetMemory]. */
internal data class SportsSnapshot(
    val sport: Sport,
    val query: String,
    val open: AreaInfo?,
    val tab: AreaTab,
    val grades: Set<Int>,
    val inQuery: String,
    val roads: Boolean,
    val picked: Pick?,
    val planning: Boolean,
    /** Null when it was you: your position then is stale. */
    val start: Endpoint?,
    val end: Endpoint?,
    val picking: Side?,
    val options: List<Route>,
    val chosen: Int,
    val note: String?,
    val downOnly: Boolean,
    val routedIn: AreaInfo?,
    val positionSide: Side?,
    val lastFit: GeoBox?,
    val stepsOpen: Boolean = false,
    val skiDay: SkiDayDraft? = null,
)
