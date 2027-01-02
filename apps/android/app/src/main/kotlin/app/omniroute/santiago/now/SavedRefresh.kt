package app.omniroute.santiago.now

import app.omniroute.santiago.journeys.refreshed
import app.omniroute.santiago.kante.KanteException
import app.omniroute.santiago.kante.TimelineWire.News
import app.omniroute.santiago.storage.Library
import app.omniroute.santiago.storage.SavedCard
import app.omniroute.santiago.storage.SavedTrip
import java.io.IOException

/** Null card means the written bookmark. A failed refresh leaves the last confirmed calls on screen. */
internal data class SavedResult(val card: SavedCard?, val stale: Boolean = false, val noMatch: Boolean = false) {
    fun persist(library: Library, saved: SavedTrip, previous: SavedCard) {
        if (noMatch) library.updateCard(saved, null)
        else if (card != null && (card.journey != previous.journey || card.journey.said.arrive > saved.arr))
            library.updateCard(saved, card)
    }
}

/** Now already scheduled this card. Ask for every leg together, even outside the open planner's live window. */
internal suspend fun NowQuery.refreshSaved(
    previous: SavedCard?,
    now: Int,
    refresh: suspend (String) -> String,
    restored: Boolean = false,
    restore: suspend () -> NowAnswer?,
): SavedResult {
    val journey = previous?.journey ?: return SavedResult(null)
    if (saved?.rides.isNullOrEmpty() || journey.legsList.none { it.hasRide() }) return SavedResult(null)
    val failed = SavedResult(previous, stale = true)
    val answer =
        try {
            journey.refreshed(now * 1000L, options, refresh)
        } catch (e: IOException) {
            if (e !is KanteException || e.code != 5) return failed
            // Timetable changed. Only the engine's exact wanted match can replace these obsolete ride IDs.
            if (restored) return SavedResult(null)
            val plan = restore() ?: return failed
            val exact = plan.read(now)?.selected?.journey ?: return SavedResult(null, noMatch = true)
            if (plan.live) return SavedResult(previous.copy(journey = exact, at = now, live = true))
            // New IDs from the timetable have not had a live check yet. Try once, even for a later trip.
            return refreshSaved(previous.copy(journey = exact, live = false), now, refresh, true, restore)
        }
    // Refresh leaves out trips with no news. Their old calls still contribute to what the engine says.
    if (answer == null || !answer.checked || answer.news == News.NONE) return failed
    val partial = answer.news == News.SOME
    val at = if (partial) previous.at else now
    return SavedResult(previous.copy(journey = answer.journey, at = at, live = true), partial)
}
