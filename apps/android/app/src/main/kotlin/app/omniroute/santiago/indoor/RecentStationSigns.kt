package app.omniroute.santiago.indoor

import android.os.SystemClock
import app.omniroute.santiago.camera.Sight
import org.json.JSONArray
import org.json.JSONObject

/** One confirmed sign reading: its text and when it was read, in milliseconds on the cache's monotonic clock. */
data class RecentSign(val text: String, val readMs: Long)

/**
 * The last few confirmed sign readings, held in memory for a short while so a station view opened right after a scan
 * can still use them. At most five readings, each dropped [TTL_MS] after it was read. Nothing is stored, logged or
 * sent; the readings say nothing about where they were made, so a station view uses them only once fresh GPS evidence
 * puts you there (see [IndoorSession.recentSigns]).
 *
 * [clock]: monotonic milliseconds; the default is the one [IndoorStation] uses, so [RecentSign.readMs] compares with
 * its fixes. Thread-safe.
 */
class RecentStationSigns(private val clock: () -> Long = { SystemClock.elapsedRealtime() }) {
    private var readings = emptyList<RecentSign>()

    /** A confirmed reading, now. Blank text is ignored; over-long text is cut. */
    @Synchronized
    fun remember(text: String) {
        val t = text.trim().take(MAX_CHARS)
        if (t.isEmpty()) return
        val now = clock()
        readings = retained(readings + RecentSign(t, now), now)
    }

    @Synchronized
    fun clear() {
        readings = emptyList()
    }

    /**
     * The readings that have not expired, oldest first; the cache is empty afterwards (each reading is handed out
     * once).
     */
    @Synchronized
    fun take(): List<RecentSign> {
        val res = retained(readings, clock())
        readings = emptyList()
        return res
    }

    private fun retained(items: List<RecentSign>, now: Long): List<RecentSign> {
        if (items.isEmpty()) return items
        val input = JSONObject().put("now", now / 1000.0).put("times", JSONArray(items.map { it.readMs / 1000.0 }))
        val keep = Sight.stateless("pendingSigns", input)?.getJSONArray("keep") ?: return emptyList()
        return List(keep.length()) { items[keep.getInt(it)] }
    }

    companion object {
        const val TTL_MS = 120_000L
        internal const val MAX_CHARS = 500
    }
}
