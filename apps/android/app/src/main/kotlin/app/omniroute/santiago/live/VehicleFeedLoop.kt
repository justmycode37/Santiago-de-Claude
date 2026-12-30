package app.omniroute.santiago.live

import app.omniroute.santiago.kante.FeedWire
import app.omniroute.santiago.kante.StartupPolicy
import java.io.IOException
import kante.v1.VehiclesResponse
import kotlin.random.Random
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.isActive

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

/**
 * Polls live vehicles from the on-device engine while online. Keeps the previous snapshot on errors or offline so
 * vehicles on the map dim at 45 s and disappear at 120 s instead of vanishing immediately.
 */
internal suspend fun runLocalVehicleLoop(
    online: Flow<Boolean>,
    poll: suspend () -> VehiclesResponse,
    onSnapshot: (VehiclesResponse) -> Unit,
    onError: (Boolean) -> Unit,
    cached: suspend () -> VehiclesResponse,
    publicView: Boolean,
) {
    var lastPublished: VehiclesResponse? = null
    online.distinctUntilChanged().collectLatest { connected ->
        if (!connected) {
            onError(true)
            return@collectLatest
        }
        var fastTries = 0L
        var current = FeedWire.Mode.STOP
        while (currentCoroutineContext().isActive) {
            current =
                FeedWire.select(
                        FeedWire.Select(
                            active = true,
                            connected = connected,
                            current = current,
                            publicView = publicView,
                        ),
                    )
                    ?.mode ?: FeedWire.Mode.CACHED
            if (current == FeedWire.Mode.STOP) return@collectLatest onError(true)
            val ok =
                try {
                    val snapshot = if (current == FeedWire.Mode.POLL) poll() else cached()
                    currentCoroutineContext().ensureActive()
                    onError(false)
                    if (snapshot != lastPublished) {
                        lastPublished = snapshot
                        onSnapshot(snapshot)
                    }
                    true
                } catch (_: IOException) {
                    currentCoroutineContext().ensureActive()
                    onError(true)
                    false
                }
            val next =
                FeedWire.poll(FeedWire.Poll(ok = ok, empty = lastPublished?.vehiclesCount == 0, failures = fastTries))
            fastTries = next?.failures ?: 0L
            delay(next?.waitMs ?: StartupPolicy.vehiclePollMs.toLong())
        }
    }
}
