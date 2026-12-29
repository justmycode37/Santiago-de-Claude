package app.omniroute.santiago.indoor

import android.os.SystemClock

/** One confirmed sign reading: its text and when it was read, in milliseconds on the cache's monotonic clock. */
data class RecentSign(val text: String, val readMs: Long)

/**
 * The last few confirmed sign readings, held in memory for a short while so a station view opened right after a scan
 * can still use them. At most [MAX] readings, each dropped [TTL_MS] after it was read. Nothing is stored, logged or
 * sent; the readings say nothing about where they were made, so a station view uses them only once fresh GPS evidence
 * puts you there (see [IndoorSession.recentSigns]).
 *
 * [clock]: monotonic milliseconds; the default is the one [IndoorStation] uses, so [RecentSign.readMs] compares with
 * its fixes. Thread-safe.
 */
class RecentStationSigns(private val clock: () -> Long = { SystemClock.elapsedRealtime() }) {
    private val readings = ArrayDeque<RecentSign>()

    /** A confirmed reading, now. Blank text is ignored; over-long text is cut. */
    @Synchronized
    fun remember(text: String) {
        val t = text.trim().take(MAX_CHARS)
        if (t.isEmpty()) return
        val now = clock()
        prune(now)
        readings.addLast(RecentSign(t, now))
        while (readings.size > MAX) readings.removeFirst()
    }

    @Synchronized fun clear() = readings.clear()

    /**
     * The readings that have not expired, oldest first; the cache is empty afterwards (each reading is handed out
     * once).
     */
    @Synchronized
    fun take(): List<RecentSign> {
        prune(clock())
        val res = readings.toList()
        readings.clear()
        return res
    }

    private fun prune(now: Long) {
        readings.removeAll { now - it.readMs > TTL_MS || it.readMs > now }
    }

    companion object {
        const val MAX = 5
        const val TTL_MS = 120_000L
        internal const val MAX_CHARS = 500
    }
}
