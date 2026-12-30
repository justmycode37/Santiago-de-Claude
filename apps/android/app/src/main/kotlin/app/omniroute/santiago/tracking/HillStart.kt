package app.omniroute.santiago.tracking

import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import kante.v1.Walk
import org.json.JSONArray
import org.json.JSONObject

/**
 * Immutable, worker-readable snapshot of the loaded map. No tile requests. Return null for unknown or coarse land, or
 * where the complete street layer around the start is unavailable (including tile edges).
 */
class HillMap(
    val height: (LL) -> Double?,
    val streets: (LL) -> List<Street>?,
) {
    /** Exclude rails and transit. Mark bridges, tunnels, steps and nonzero layers as separated. */
    data class Street(val a: LL, val b: LL, val separated: Boolean)
}

private fun LL.point() = JSONArray().put(lon).put(lat)

private fun slope(key: String, value: Any) = Rules.ask(RuleName.SLOPE, JSONObject().put(key, value))

/** Only the eligibility bit goes to the sheet. The fix stays in the tracker. */
internal fun atHillStart(step: FootStep, fix: Fix, now: Long, km: Double): Boolean {
    if (!step.routed || step.walkedPoints != 0 || step.etaMs != null || !Rules.isThere) return false
    if (!fix.acc.isFinite() || !fix.ll.lat.isFinite() || !fix.ll.lon.isFinite() || !km.isFinite()) return false
    val at =
        JSONObject()
            .put("origin", step.line.first().point())
            .put("p", fix.ll.point())
            .put("acc", fix.acc)
            .put("age", now - fix.t)
            .put("metres", km * 1000)
    return slope("at", at) == true
}

internal fun hillStart(walk: Walk, map: HillMap): String? {
    val line = decodeLL(walk.geometry)
    val origin = line.firstOrNull() ?: return null
    val way =
        JSONObject()
            .put("coords", JSONArray(line.map { it.point() }))
            .put("levels", JSONArray(walk.levelsList.map { if (it.hasLevel()) it.level else JSONObject.NULL }))
            .put("approxTo", if (walk.hasApproxStart()) walk.approxStart else null)
            .put("approxFrom", if (walk.hasApproxEnd()) walk.approxEnd else null)
            .put("mapped", !walk.approximate)
            .put("covered", walk.coveredCount > 0)
            .put("floors", walk.stepsList.any { it.hasToLevel() && it.level != it.toLevel })
            .put("stairsUp", walk.stairsUp)
            .put("stairsDown", walk.stairsDown)
            .put("lifts", walk.lifts)
            .put("escalators", walk.escalators)
    val plan = slope("sample", way) as? JSONObject ?: return null
    val points = plan.getJSONArray("points")
    val heights = JSONArray()
    for (i in 0 until points.length()) {
        val p = points.getJSONArray(i)
        val h = map.height(LL(p.getDouble(1), p.getDouble(0))) ?: return null
        if (!h.isFinite()) return null
        heights.put(h)
    }
    val rise = slope("rise", heights) as? String ?: return null
    val bounds = plan.getJSONArray("bounds")
    val sw = bounds.getJSONArray(0)
    val ne = bounds.getJSONArray(1)
    val streets = JSONArray()
    for (s in map.streets(origin) ?: return null) {
        if (
            minOf(s.a.lon, s.b.lon) > ne.getDouble(0) ||
                maxOf(s.a.lon, s.b.lon) < sw.getDouble(0) ||
                minOf(s.a.lat, s.b.lat) > ne.getDouble(1) ||
                maxOf(s.a.lat, s.b.lat) < sw.getDouble(1)
        )
            continue
        streets.put(JSONObject().put("a", s.a.point()).put("b", s.b.point()).put("separated", s.separated))
    }
    val cue = JSONObject().put("rise", rise).put("checks", plan.getJSONArray("checks")).put("streets", streets)
    return when (slope("cue", cue)) {
        "up" -> "Walk uphill"
        "down" -> "Walk downhill"
        else -> null
    }
}
