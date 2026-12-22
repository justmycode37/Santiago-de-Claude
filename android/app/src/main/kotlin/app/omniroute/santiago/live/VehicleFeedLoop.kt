package app.omniroute.santiago.live

import app.omniroute.santiago.kante.KanteException
import java.io.IOException
import kante.v1.VehiclesResponse
import kotlin.random.Random
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.isActive

internal const val STREAM_RECONNECT_MS = 1_500L
internal const val STREAM_BACKOFF_BASE_MS = 4_000L
internal const val STREAM_BACKOFF_MAX_MS = 60_000L
internal const val POOL_FALLBACK_POLLS = 4
internal const val POOL_FALLBACK_INTERVAL_MS = 15_000L

/**
 * Exponential backoff with symmetric jitter, capped at [maxMs].
 * [randomUnit] returns a value in [0.0, 1.0) so unit tests can use a deterministic clock.
 */
internal fun backoffWithJitterMs(
    attempt: Int,
    baseMs: Long,
    maxMs: Long,
    jitterFraction: Double = 0.2,
    randomUnit: () -> Double = { Random.nextDouble() },
): Long {
    val shift = attempt.coerceIn(0, 10)
    val unjittered = (baseMs shl shift).coerceAtMost(maxMs)
    val unit = randomUnit().coerceIn(0.0, 1.0)
    val factor = 1.0 + (unit * 2.0 - 1.0) * jitterFraction
    return (unjittered * factor).toLong().coerceAtLeast(1L)
}

/**
 * Keeps the live vehicle feed fresh while online without spinning when the network is absent or
 * the backend is down. A refused stream (full server pool) still falls back to 15 s one-shot polls.
 */
internal suspend fun runVehicleFeedLoop(
    online: Flow<Boolean>,
    stream: () -> Flow<VehiclesResponse>,
    poll: suspend () -> VehiclesResponse,
    onSnapshot: (VehiclesResponse) -> Unit,
    onError: (Boolean) -> Unit,
    randomUnit: () -> Double = { Random.nextDouble() },
) {
    var lastPublished: VehiclesResponse? = null
    online.distinctUntilChanged().collectLatest { connected ->
        if (!connected) {
            onError(true)
            return@collectLatest
        }
        var failures = 0
        while (currentCoroutineContext().isActive) {
            var delivered = false
            try {
                stream().collect { snapshot ->
                    delivered = true
                    failures = 0
                    onError(false)
                    if (snapshot != lastPublished) {
                        lastPublished = snapshot
                        onSnapshot(snapshot)
                    }
                }
                val waitMs = if (delivered) {
                    failures = 0
                    STREAM_RECONNECT_MS
                } else {
                    val ms = backoffWithJitterMs(failures, STREAM_BACKOFF_BASE_MS, STREAM_BACKOFF_MAX_MS, randomUnit = randomUnit)
                    failures = (failures + 1).coerceAtMost(10)
                    ms
                }
                delay(waitMs)
            } catch (e: IOException) {
                val refused = (e as? KanteException)?.refused == true
                if (refused) {
                    var pollFailures = 0
                    for (i in 0 until POOL_FALLBACK_POLLS) {
                        try {
                            val snapshot = poll()
                            pollFailures = 0
                            failures = 0
                            onError(false)
                            if (snapshot != lastPublished) {
                                lastPublished = snapshot
                                onSnapshot(snapshot)
                            }
                            delay(POOL_FALLBACK_INTERVAL_MS)
                        } catch (_: IOException) {
                            onError(true)
                            val waitMs = backoffWithJitterMs(
                                pollFailures,
                                POOL_FALLBACK_INTERVAL_MS,
                                STREAM_BACKOFF_MAX_MS,
                                randomUnit = randomUnit,
                            )
                            pollFailures = (pollFailures + 1).coerceAtMost(10)
                            delay(waitMs)
                        }
                    }
                } else {
                    onError(true)
                    val waitMs = backoffWithJitterMs(failures, STREAM_BACKOFF_BASE_MS, STREAM_BACKOFF_MAX_MS, randomUnit = randomUnit)
                    failures = (failures + 1).coerceAtMost(10)
                    delay(waitMs)
                }
            }
        }
    }
}
