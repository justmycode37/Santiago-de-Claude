package app.omniroute.santiago.live

import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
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
import org.json.JSONObject

private fun vehicleFeed(event: String, body: JSONObject.() -> Unit): JSONObject? =
    (Rules.ask(RuleName.VEHICLE_FEED, JSONObject().put("event", event).apply(body)) as? JSONObject)?.takeIf {
        // Invalid timers must never produce a busy retry loop or a new public transport.
        when (event) {
            "select" -> it.opt("mode") is String
            "poll" -> it.optInt("failures", -1) >= 0 && it.optLong("waitMs") > 0
            else -> false
        }
    }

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
        var fastTries = 0
        var current = "stop"
        while (currentCoroutineContext().isActive) {
            val selected =
                vehicleFeed("select") {
                        put("active", true)
                        put("connected", connected)
                        put("current", current)
                        put("publicView", publicView)
                    }
                    ?.optString("mode")
            if (selected == "stop") return@collectLatest onError(true)
            // Missing or invalid rules may never authorize a geographic file download.
            current = if (publicView && selected == "poll") "poll" else "cached"
            val ok =
                try {
                    val snapshot = if (current == "poll") poll() else cached()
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
                vehicleFeed("poll") {
                    put("ok", ok)
                    put("empty", lastPublished?.vehiclesCount == 0)
                    put("failures", fastTries)
                }
            fastTries = next?.getInt("failures") ?: 0
            delay(next?.getLong("waitMs") ?: 15_000L)
        }
    }
}
