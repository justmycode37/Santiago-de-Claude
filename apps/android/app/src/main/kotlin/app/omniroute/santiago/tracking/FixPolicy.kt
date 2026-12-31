package app.omniroute.santiago.tracking

/** Guard the tracker, vehicle matcher and pace meter before any of them see a provider sample. */
internal object FixPolicy {
    /** Prefer the phone's monotonic timestamp. A cached fix with no usable timestamp is never "now". */
    fun timestamp(now: Long, elapsedNanos: Long, fixElapsedNanos: Long, wallMs: Long): Long? {
        val age =
            when {
                fixElapsedNanos > 0 && elapsedNanos > 0 -> (elapsedNanos - fixElapsedNanos) / 1_000_000L
                wallMs > 0 -> now - wallMs
                else -> return null
            }
        return if (age in -5_000L until FIX_STALE_MS) now - maxOf(0L, age) else null
    }

    fun sample(
        ll: LL,
        time: Long,
        accuracy: Float?,
        speed: Float?,
        bearing: Float?,
        speedError: Float?,
        bearingError: Float?,
    ): Fix? {
        if (ll.lat !in -90.0..90.0 || ll.lon !in -180.0..180.0) return null
        if (
            accuracy == null ||
                !accuracy.isFinite() ||
                accuracy <= 0f ||
                accuracy >= app.omniroute.santiago.kante.StartupPolicy.trackingAccuracyM
        )
            return null
        val measured = speed?.takeIf {
            it in 0f..120f && (speedError == null || speedError in 0f..maxOf(2f, it * 0.5f))
        }
        val course = bearing?.takeIf {
            measured != null &&
                measured >= 0.5f &&
                it >= 0f &&
                it < 360f &&
                (bearingError == null || bearingError in 0f..60f)
        }
        val off = speedError?.takeIf { measured != null && it > 0f && it.isFinite() }
        return Fix(ll, maxOf(1.0, accuracy.toDouble()), time, course, measured, off)
    }

    /** Do not count a cached fix twice after a handoff, or let a network fix displace recent GPS. */
    fun accept(previous: Fix?, incoming: Fix, now: Long): Boolean {
        if (now - incoming.t !in 0L until FIX_STALE_MS) return false
        if (previous == null || previous.t > now + 5_000) return true
        val gap = incoming.t - previous.t
        if (gap < 0 || (gap == 0L && incoming.acc >= previous.acc)) return false
        if (gap < 12_000 && incoming.acc > previous.acc * 2 + 30) return false
        return true
    }

    /** High precision on foot and around transfers, reduced power on long uninterrupted rides. */
    fun intervalMs(state: FollowState, first: Long?, now: Long, visible: Boolean): Long {
        val startsIn = (first ?: now) - now
        val rideLeft = (state.legEndMs ?: now) - now
        return when {
            state.arrived || startsIn > 30 * 60_000 -> 0
            startsIn > 10 * 60_000 -> 30_000
            state.offRoute || state.missedLeg != null || state.rerouting -> 1_000
            state.onBoard && !visible && rideLeft > 10 * 60_000 -> 8_000
            state.onBoard && !visible && rideLeft > TimetableAlerts.STOP_LEAD_MS -> 5_000
            state.onBoard && !state.getOffNext -> 3_000
            !visible &&
                !state.onBoard &&
                state.journey.legsList.getOrNull(state.legIndex)?.hasRide() == true &&
                (state.nextDepMs ?: now) - now > 3 * 60_000 -> 10_000
            else -> 1_000
        }
    }
}
