package app.omniroute.santiago.tracking

import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import kotlin.math.PI
import kotlin.math.cos
import org.json.JSONArray
import org.json.JSONObject

internal fun motion(operation: String, input: Any): Any? =
    Rules.ask(RuleName.MOTION, JSONObject().put(operation, input))

internal fun Fix.validSensorReading() = ll.lat in -90.0..90.0 && ll.lon in -180.0..180.0 && acc.isFinite() && acc >= 0.0

internal fun Fix.sensorFix(): JSONObject =
    JSONObject()
        .put("ll", JSONArray().put(ll.lat).put(ll.lon))
        .put("t", t)
        .put("acc", acc)
        .put("speed", speed?.takeIf { it.isFinite() })

/** One in-memory Rust filter state per location source. */
internal class GpsFilter {
    data class Estimate(val ll: LL, val acc: Double, val t: Long, val taken: Boolean, val raw: Boolean)

    private var state: String? = null

    fun reset() {
        state = null
    }

    fun filtered(f: Fix): Fix? {
        val e = update(f)
        if (!e.taken) return null
        return if (e.raw) f else f.copy(ll = e.ll, acc = e.acc, t = e.t)
    }

    fun update(f: Fix): Estimate {
        if (!f.validSensorReading()) return Estimate(f.ll, f.acc, f.t, taken = false, raw = false)
        val result = motion("filter", JSONObject().put("state", state).put("fix", f.sensorFix())) as? JSONObject
        state = result?.getString("state")
        val e = result?.getJSONObject("estimate") ?: return Estimate(f.ll, f.acc, f.t, taken = false, raw = false)
        val ll = e.getJSONArray("ll")
        return Estimate(
            LL(ll.getDouble(0), ll.getDouble(1)),
            e.getDouble("acc"),
            e.getLong("t"),
            e.getBoolean("taken"),
            e.getBoolean("raw"),
        )
    }

    companion object {
        private const val RAD = PI / 180
        private const val M_PER_DEG = 6371000.0 * RAD

        fun offset(p: LL, east: Double, north: Double) =
            LL(p.lat + north / M_PER_DEG, p.lon + east / (M_PER_DEG * cos(p.lat * RAD)))
    }
}

internal fun speedOf(r: List<Fix>): Double? =
    (motion("speed", JSONArray(r.filter { it.validSensorReading() }.map { it.sensorFix() })) as? Number)?.toDouble()
