package app.omniroute.santiago.live

import app.omniroute.santiago.kante.EngineClock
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
internal const val STREAM_HEALTHY_MS = 30_000L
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
 * the backend is down:
 * - Offline: 0 requests, reconnects immediately when connectivity returns.
 * - Stream-hostile networks (stream fails without delivering, or breaks before [STREAM_HEALTHY_MS]):
 *   exponentially backs off stream reconnects while falling back to one-shot [poll] reads so data on
 *   screen stays within ~15 s whenever the server answers.
 * - Full stream pool (`refused`): falls back to 4 one-shot 15 s polls before retrying the stream.
 */
internal suspend fun runVehicleFeedLoop(
    online: Flow<Boolean>,
    stream: () -> Flow<VehiclesResponse>,
    poll: suspend () -> VehiclesResponse,
    onSnapshot: (VehiclesResponse) -> Unit,
    onError: (Boolean) -> Unit,
    clockMs: () -> Long = EngineClock::elapsedMs,
    randomUnit: () -> Double = { Random.nextDouble() },
) {
    var lastPublished: VehiclesResponse? = null
    var lastDeliveredAt = Long.MIN_VALUE

    fun publish(snapshot: VehiclesResponse) {
        lastDeliveredAt = clockMs()
        onError(false)
        if (snapshot != lastPublished) {
            lastPublished = snapshot
            onSnapshot(snapshot)
        }
    }

    suspend fun tryPollOnce(): Boolean = try {
        publish(poll())
        true
    } catch (_: IOException) {
        onError(true)
        false
    }

    suspend fun tryPollIfDue(): Boolean {
        val freshEnough = lastDeliveredAt != Long.MIN_VALUE &&
            (clockMs() - lastDeliveredAt) in 0L until POOL_FALLBACK_INTERVAL_MS
        return if (freshEnough) true else tryPollOnce()
    }

    suspend fun waitWithFallbackPolls(backoffMs: Long, initialPollHealthy: Boolean) {
        val deadline = clockMs() + backoffMs
        var pollHealthy = initialPollHealthy
        while (currentCoroutineContext().isActive) {
            val remaining = deadline - clockMs()
            if (remaining <= 0L) return
            if (!pollHealthy) {
                delay(remaining)
                return
            }
            val sinceDelivery = if (lastDeliveredAt == Long.MIN_VALUE) {
                POOL_FALLBACK_INTERVAL_MS
            } else {
                (clockMs() - lastDeliveredAt).coerceAtLeast(0L)
            }
            val untilNextPoll = (POOL_FALLBACK_INTERVAL_MS - sinceDelivery).coerceAtLeast(0L)
            if (untilNextPoll >= remaining) {
                delay(remaining)
                return
            }
            if (untilNextPoll > 0L) delay(untilNextPoll)
            pollHealthy = tryPollOnce()
        }
    }

    online.distinctUntilChanged().collectLatest { connected ->
        if (!connected) {
            onError(true)
            return@collectLatest
        }
        var failures = 0
        while (currentCoroutineContext().isActive) {
            val streamStartedAt = clockMs()
            var deliveredInStream = false
            try {
                stream().collect { snapshot ->
                    deliveredInStream = true
                    if (clockMs() - streamStartedAt >= STREAM_HEALTHY_MS) {
                        failures = 0
                    }
                    publish(snapshot)
                }
                val healthy = deliveredInStream && (clockMs() - streamStartedAt) >= STREAM_HEALTHY_MS
                if (healthy) {
                    failures = 0
                    delay(STREAM_RECONNECT_MS)
                } else {
                    val waitMs = backoffWithJitterMs(failures, STREAM_BACKOFF_BASE_MS, STREAM_BACKOFF_MAX_MS, randomUnit = randomUnit)
                    failures = (failures + 1).coerceAtMost(10)
                    val pollHealthy = if (!deliveredInStream) tryPollIfDue() else true
                    waitWithFallbackPolls(waitMs, pollHealthy)
                }
            } catch (e: IOException) {
                val refused = (e as? KanteException)?.refused == true
                if (refused) {
                    var pollFailures = 0
                    for (i in 0 until POOL_FALLBACK_POLLS) {
                        if (tryPollOnce()) {
                            pollFailures = 0
                            failures = 0
                            delay(POOL_FALLBACK_INTERVAL_MS)
                        } else {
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
                    val healthy = deliveredInStream && (clockMs() - streamStartedAt) >= STREAM_HEALTHY_MS
                    if (healthy) {
                        failures = 0
                        delay(STREAM_RECONNECT_MS)
                    } else {
                        val waitMs = backoffWithJitterMs(failures, STREAM_BACKOFF_BASE_MS, STREAM_BACKOFF_MAX_MS, randomUnit = randomUnit)
                        failures = (failures + 1).coerceAtMost(10)
                        val pollHealthy = if (!deliveredInStream) tryPollIfDue() else true
                        waitWithFallbackPolls(waitMs, pollHealthy)
                    }
                }
            }
        }
    }
}
