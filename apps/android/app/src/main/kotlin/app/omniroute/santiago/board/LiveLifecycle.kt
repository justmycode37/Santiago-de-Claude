package app.omniroute.santiago.board

import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import app.omniroute.santiago.live.backoffWithJitterMs
import kotlin.random.Random
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay

/**
 * Live updates of the board and trip sheets run only while the screen is STARTED (visible). Android keeps the
 * composition alive when the app is stopped or hidden, so a bare `LaunchedEffect` loop would keep polling Kante in the
 * background. [block] is cancelled on ON_STOP and started afresh on ON_START.
 */
internal suspend fun LifecycleOwner.whileStarted(block: suspend CoroutineScope.() -> Unit) =
    repeatOnLifecycle(Lifecycle.State.STARTED, block)

/**
 * How long to wait before the next poll: the rest of [intervalMs] since [lastUpdateMs], 0 when that is already past
 * (stale: update at once), the whole interval when nothing has been loaded yet (the first load is in flight).
 */
internal fun livePollDelayMs(lastUpdateMs: Long?, nowMs: Long, intervalMs: Long): Long =
    if (lastUpdateMs == null) intervalMs else (intervalMs - (nowMs - lastUpdateMs)).coerceIn(0L, intervalMs)

/**
 * Polls every [intervalMs]. On (re)entry it updates at once only if the last update ([lastUpdateMs]) is stale, else it
 * waits out the rest of the interval. A poll that does not move [lastUpdateMs] (skipped, or failed) still counts as an
 * attempt, so a failing source is asked once per interval, never in a tight loop.
 */
internal suspend fun runLivePolling(
    intervalMs: Long,
    clockMs: () -> Long,
    lastUpdateMs: () -> Long?,
    poll: suspend () -> Unit,
): Nothing {
    var lastAttemptMs: Long? = null
    while (true) {
        val last = listOfNotNull(lastUpdateMs(), lastAttemptMs).maxOrNull()
        delay(livePollDelayMs(last, clockMs(), intervalMs))
        lastAttemptMs = clockMs()
        poll()
    }
}

/**
 * Offline- and backoff-aware variant of [runLivePolling]: skips requests while [isOnline] is false (reconnection
 * listeners refresh immediately) and applies exponential backoff with jitter when [poll] returns false on a failed
 * network read. An update from elsewhere (a reconnect, a manual refresh) ends the backoff.
 */
internal suspend fun runResilientLivePolling(
    intervalMs: Long,
    clockMs: () -> Long,
    lastUpdateMs: () -> Long?,
    isOnline: () -> Boolean,
    maxBackoffMs: Long = intervalMs * 4L,
    randomUnit: () -> Double = { Random.nextDouble() },
    poll: suspend () -> Boolean,
): Nothing {
    var lastAttemptMs: Long? = null
    var failures = 0
    var periodMs = intervalMs
    while (true) {
        val now = clockMs()
        // A clock set back leaves earlier stamps in the future. Waiting a whole backoff from them each time round
        // would hold every poll off until the clock caught up again.
        if (lastAttemptMs?.let { it > now } == true) lastAttemptMs = now
        val updated = lastUpdateMs()?.takeIf { it <= now }
        val attempted = lastAttemptMs
        if (updated != null && attempted != null && updated > attempted) {
            failures = 0
            periodMs = intervalMs
        }
        val waitMs = livePollDelayMs(listOfNotNull(updated, attempted).maxOrNull(), now, periodMs)
        if (waitMs > intervalMs) {
            delay(intervalMs)
            continue
        }
        delay(waitMs)
        lastAttemptMs = clockMs()
        failures = if (!isOnline() || poll()) 0 else (failures + 1).coerceAtMost(4)
        periodMs =
            if (failures == 0) intervalMs
            else backoffWithJitterMs(failures - 1, intervalMs, maxBackoffMs, randomUnit = randomUnit)
    }
}

/** A board load was cancelled (screen stopped, station changed): no spinner may stay on, or polls would stop. */
internal fun BoardUiState.afterCancelledLoad(): BoardUiState =
    copy(
        isRefreshing = false,
        isLoadingLater = false,
        isLoading = isLoading && allRows.isEmpty() && error == null,
    )

/** A trip load was cancelled: drop the refresh flag the 30 s poll waits on. */
internal fun TripUiState.afterCancelledLoad(): TripUiState =
    copy(isRefreshing = false, isLoading = isLoading && trip == null && error == null)
