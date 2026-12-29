package app.omniroute.santiago.now

import app.omniroute.santiago.kante.KanteException
import app.omniroute.santiago.live.askRefresh
import app.omniroute.santiago.storage.SavedCard
import java.io.IOException
import kante.v1.HeldJourney
import kante.v1.RefreshResponse

/** Null card means the written bookmark. A failed refresh leaves the last confirmed calls on screen. */
internal data class SavedResult(val card: SavedCard?, val stale: Boolean = false)

/** Now already scheduled this card. Ask for every leg together, even outside the open planner's live window. */
internal suspend fun NowQuery.refreshSaved(
    previous: SavedCard?,
    now: Int,
    refresh: suspend (List<HeldJourney>) -> RefreshResponse,
    restore: suspend () -> NowAnswer?,
): SavedResult {
    val journey = previous?.journey ?: return SavedResult(null)
    if (saved?.rides.isNullOrEmpty() || journey.legsList.none { it.hasRide() }) return SavedResult(null)
    val failed = SavedResult(previous, stale = true)
    val answer =
        try {
            askRefresh(listOf(journey), mutableMapOf(), now * 1000L, refresh)
        } catch (e: IOException) {
            if (e !is KanteException || e.code != 5) return failed
            // Timetable changed. Only the engine's exact wanted match can replace these obsolete ride IDs.
            val plan = restore() ?: return SavedResult(null)
            val exact = plan.read(now)?.selected?.journey ?: return SavedResult(null)
            return SavedResult(SavedCard(exact, now, plan.live))
        }
    if (!answer.realtime) return failed
    val updated = answer.updated(journey, options) ?: return failed
    return SavedResult(SavedCard(updated, now, live = true))
}
