package app.omniroute.santiago.transfers

import kante.v1.Walk
import kante.v1.WalkRequest
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withTimeoutOrNull

/**
 * Optional PlanWalk requests for the parts outside a station model. One instance belongs to one plan, including any
 * second pass for less time outside. Nothing persists a person's coordinates beyond that plan.
 *
 * Calls are sequential. Bound both the request count and the total time spent waiting, so a slow street router cannot
 * hold up a plan indefinitely.
 */
internal class StreetRequests(
    val liveOnly: Boolean,
    private var budgetMs: Long = if (liveOnly) 750L else 1_250L,
    private val limit: Int = if (liveOnly) 2 else 4,
    private val request: suspend (WalkRequest) -> Walk,
) {
    private val results = mutableMapOf<WalkRequest, Walk?>()

    suspend fun get(query: WalkRequest): Walk? {
        currentCoroutineContext().ensureActive()
        if (query in results) return results[query]
        if (results.size >= limit || budgetMs <= 0L) return null
        val start = System.nanoTime()
        val answer =
            try {
                withTimeoutOrNull(minOf(750L, budgetMs)) { request(query) }
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                currentCoroutineContext().ensureActive()
                null
            } finally {
                budgetMs -= ((System.nanoTime() - start) / 1_000_000).coerceAtLeast(1L)
            }
        results[query] = answer
        return answer
    }
}
