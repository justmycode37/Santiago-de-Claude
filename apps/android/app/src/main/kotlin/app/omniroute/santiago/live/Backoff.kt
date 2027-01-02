package app.omniroute.santiago.live

import kotlin.random.Random

/**
 * Exponential backoff with symmetric jitter, capped at [maxMs]. [randomUnit] returns a value in [0.0, 1.0) so unit
 * tests can use a deterministic clock.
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
