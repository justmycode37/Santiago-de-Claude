package app.omniroute.santiago.kante

import android.os.SystemClock
import com.google.protobuf.MessageLite
import kante.v1.DueRequest
import kante.v1.DueResponse
import kante.v1.IdentifyRequest
import kante.v1.IdentifyResponse
import kante.v1.StreamVehiclesRequest
import kante.v1.Trip
import kante.v1.TripRequest
import kante.v1.VehiclesRequest
import kante.v1.VehiclesResponse
import kotlin.math.abs
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/**
 * Time for transit. Keep elapsed durations, GPS ages, caches and user records on the device clocks. Only the production
 * Kante transport can submit samples. The estimate lives in this process.
 */
object EngineClock {
    // elapsedRealtime includes device sleep. The client is also exercised on ordinary JVMs.
    private val device = System.getProperty("java.vm.name") == "Dalvik"

    internal fun elapsedMs(): Long = if (device) SystemClock.elapsedRealtime() else System.nanoTime() / 1_000_000L

    private val estimate = ClockEstimate(System::currentTimeMillis, ::elapsedMs)

    /** Signed milliseconds to add to phone times. Emits only on a meaningful change of skew. */
    val offsetMs: StateFlow<Long> = estimate.offsetMs

    fun nowMs(): Long = estimate.nowMs()

    fun nowS(): Int = (nowMs() / 1000L).toInt()

    fun fromPhone(wallMs: Long): Long = wallMs + offsetMs.value

    fun onPhone(timetableMs: Long): Long = timetableMs - offsetMs.value

    /** Smooth fractional Unix seconds for moving vehicles. */
    fun engineNow(): Double = estimate.engineNow()

    internal fun note(epochMs: Long, receivedElapsedMs: Long) = estimate.note(epochMs, receivedElapsedMs)
}

/** As in src/clock.ts, whole-second timestamps are lower bounds. Use the least delayed recent sample. */
internal class ClockEstimate(private val wall: () -> Long, private val elapsed: () -> Long) {
    private val skew = MutableStateFlow(0L)
    val offsetMs = skew.asStateFlow()
    private val samples = ArrayDeque<Long>()
    private var base: Long? = null
    private var lastEngine = Long.MIN_VALUE

    fun nowMs() = wall() + skew.value

    @Synchronized
    fun note(epochMs: Long, receivedElapsedMs: Long) {
        // A missing uint32 timestamp reads as zero. Never let it move the clock to 1970.
        if (epochMs !in 946_684_800_000L..4_294_967_295_000L) return
        val perf = elapsed()
        if (perf - receivedElapsedMs !in 0..30_000L) return
        samples.addLast(epochMs - receivedElapsedMs)
        if (samples.size > 20) samples.removeFirst()
        val best = samples.maxOrNull() ?: return
        base = best
        val difference = best + perf - wall()
        val next = if (abs(difference) > 20_000L) difference else 0L
        if (abs(next - skew.value) > 5_000L) skew.value = next
    }

    @Synchronized
    fun engineNow(): Double {
        val anchor = base ?: return nowMs() / 1000.0
        lastEngine = maxOf(lastEngine, anchor + elapsed())
        return lastEngine / 1000.0
    }
}

/** Only unpinned "now" values are clock samples. Explicit historical or simulated requests never are. */
internal fun liveTimestamp(request: MessageLite, answer: MessageLite): Long? {
    val seconds =
        when {
            answer is VehiclesResponse &&
                (request is StreamVehiclesRequest || (request is VehiclesRequest && !request.hasT())) -> answer.t
            answer is DueResponse && request is DueRequest && !request.hasT() -> answer.t
            answer is Trip && request is TripRequest && !request.hasT() && answer.hasPosition() -> answer.position.t
            answer is IdentifyResponse && request is IdentifyRequest && !request.hasT() -> answer.t
            else -> return null
        }
    return Integer.toUnsignedLong(seconds).takeIf { it != 0L }?.times(1000L)
}
