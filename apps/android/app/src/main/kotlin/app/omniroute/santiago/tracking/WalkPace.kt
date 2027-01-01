package app.omniroute.santiago.tracking

import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import org.json.JSONArray
import org.json.JSONObject

internal data class Stretch(val s: Double, val m: Double)

internal class PaceMeter(private val commit: (Stretch) -> Unit) {
    private var state: String? = null

    private fun update(fix: Fix?) {
        val answer = motion("measure", JSONObject().put("state", state).put("fix", fix?.sensorFix())) as? JSONObject
        state = if (fix == null) null else answer?.getString("state")
        answer?.optJSONObject("stretch")?.let { commit(Stretch(it.getDouble("s"), it.getDouble("m"))) }
    }

    fun fix(f: Fix) = update(f.takeIf { it.validSensorReading() })

    fun stop() = update(null)

    fun drop() {
        state = null
    }
}

/** A stretch as kept: its day number (days since 1970), seconds and metres. No positions are kept. */
internal data class Walked(val day: Long, val s: Int, val m: Int)

/**
 * What is kept of the walking measured: each stretch's day, length and duration (nothing else, no positions), on this
 * device only; deleted when "Adjust to how I walk" goes off.
 */
internal class PaceBook(walks: List<Walked> = emptyList()) {
    var walks: List<Walked> = walks
        private set

    private fun records() = JSONArray(walks.map { JSONObject().put("d", it.day).put("s", it.s).put("m", it.m) })

    fun add(st: Stretch, day: Long) {
        val stretch = JSONObject().put("s", st.s).put("m", st.m)
        val request = JSONObject().put("walks", records()).put("day", day).put("stretch", stretch)
        val saved = motion("record", request) as? JSONArray ?: return
        walks =
            List(saved.length()) {
                val w = saved.getJSONObject(it)
                Walked(w.getLong("d"), w.getInt("s"), w.getInt("m"))
            }
    }

    fun clear() {
        walks = emptyList()
    }

    fun usualKmh(): Double? = (motion("usual", JSONObject().put("walks", records())) as? Number)?.toDouble()

    /** "day:s:m;day:s:m" */
    fun encode(): String = walks.joinToString(";") { "${it.day}:${it.s}:${it.m}" }

    companion object {
        /** What encode() wrote; whatever is unreadable is left out. */
        fun decode(text: String?): PaceBook =
            PaceBook(
                text.orEmpty().split(';').mapNotNull { part ->
                    val x = part.split(':')
                    if (x.size != 3) return@mapNotNull null
                    val d = x[0].toLongOrNull() ?: return@mapNotNull null
                    val s = x[1].toIntOrNull() ?: return@mapNotNull null
                    val m = x[2].toIntOrNull() ?: return@mapNotNull null
                    if (s > 0 && m > 0) Walked(d, s, m) else null
                },
            )
    }
}

/** The stops of the walking-speed slider (km/h, slow to fast) and which one a usual pace belongs to. */
internal object PaceStops {
    fun indexOf(kmh: Double, stops: List<Double>): Int = preset(kmh, stops, null)

    fun stopFor(kmh: Double, cur: Int, stops: List<Double>): Int = preset(kmh, stops, cur.coerceAtLeast(0))

    private fun preset(kmh: Double, stops: List<Double>, current: Int?): Int {
        val request = JSONObject().put("stops", JSONArray(stops)).put("kmh", kmh).put("current", current)
        return (motion("preset", request) as? Number)?.toInt() ?: current ?: 0
    }
}

internal fun motion(operation: String, input: Any): Any? =
    Rules.ask(RuleName.MOTION, JSONObject().put(operation, input))

internal fun Fix.validSensorReading() = ll.lat in -90.0..90.0 && ll.lon in -180.0..180.0 && acc.isFinite() && acc >= 0.0

internal fun Fix.sensorFix(): JSONObject =
    JSONObject()
        .put("ll", JSONArray().put(ll.lat).put(ll.lon))
        .put("t", t)
        .put("acc", acc)
        .put("speed", speed?.takeIf { it.isFinite() })
