package app.omniroute.santiago.widget

import android.content.SharedPreferences
import app.omniroute.santiago.board.BoardRow
import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import kotlin.math.roundToLong
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject

/** A redraw and its alarm use the same clock sample and the same Rust selection. */
internal class WidgetSnapshots(private val saved: SharedPreferences, private val nowMs: Long) {
    class Row(source: JSONObject, @JvmField val delay: Int) {
        @JvmField val dep = source.getLong("dep")
        @JvmField val cancelled = source.optBoolean("cancelled")
        @JvmField val line = source.optString("line")
        @JvmField val to = source.optString("to")
        @JvmField val plat = source.optString("plat")
        @JvmField val planned = source.optString("planned")
    }

    private class Snapshot(val rows: List<Row>, val wakeMs: Long?)

    private val snapshots = mutableMapOf<Int, Snapshot>()

    fun rows(id: Int): List<Row> = snapshot(id).rows

    /** All widgets on the launcher share one Android alarm. */
    fun nextWake(ids: IntArray): Long? = ids.asSequence().mapNotNull { snapshot(it).wakeMs }.minOrNull()

    private fun snapshot(id: Int) =
        snapshots.getOrPut(id) {
            val data = saved.getString("data.$id", null)
            val stored =
                try {
                    if (data == null) JSONArray() else JSONArray(data)
                } catch (_: JSONException) {
                    JSONArray()
                }
            val originals = ArrayList<JSONObject>()
            val times = JSONArray()
            for (i in 0 until stored.length()) {
                val row = stored.optJSONObject(i) ?: continue
                // A pinned or restored widget can supply malformed timestamps.
                val dep = row.optLong("dep", -1)
                val aimed = row.optLong("aimed")
                if (dep !in 0L..0xffff_ffffL || aimed !in 0L..0xffff_ffffL) continue
                originals.add(row)
                times.put(
                    JSONObject().put("dep", dep).put("aimed", aimed).put("live", row.optBoolean("live")),
                )
            }
            val query = JSONObject().put("now", nowMs / 1000.0).put("rows", times)
            val result = Rules.ask(RuleName.BOARD, JSONObject().put("snapshot", query)) as JSONObject
            val selected = result.getJSONArray("rows")
            val rows =
                List(selected.length()) { i ->
                    val entry = selected.getJSONObject(i)
                    Row(originals[entry.getInt("index")], entry.getInt("delay"))
                }
            val wake = if (result.isNull("wake")) null else (result.getDouble("wake") * 1000).roundToLong()
            Snapshot(rows, wake)
        }

    companion object {
        fun encode(rows: List<BoardRow>): String {
            val saved = JSONArray()
            for (row in rows.take(12)) {
                saved.put(
                    JSONObject()
                        .put("dep", row.depSec)
                        .put("aimed", row.aimedDepSec ?: 0L)
                        .put("live", row.live)
                        .put("cancelled", row.cancelled)
                        .put("line", row.lineLabel)
                        .put("to", row.headsign)
                        .put("plat", row.platformLabel)
                        .put("planned", if (row.platformChanged) row.plannedLabel.orEmpty() else ""),
                )
            }
            return saved.toString()
        }
    }
}
