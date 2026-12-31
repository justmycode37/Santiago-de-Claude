package app.omniroute.santiago.tracking

import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import kante.v1.Walk
import org.json.JSONArray
import org.json.JSONObject

/**
 * The land and the streets of the map (its channel `hill`): from the points and the bounds that the rule wants to the
 * `heights` and `streets` it takes. It waits until the map has both, and has nothing without a map.
 */
fun interface HillMap {
    suspend fun read(points: JSONArray, bounds: JSONArray): JSONObject?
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

internal suspend fun hillStart(walk: Walk, map: HillMap): String? {
    val line = decodeLL(walk.geometry)
    if (line.isEmpty()) return null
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
    val seen = map.read(plan.getJSONArray("points"), plan.getJSONArray("bounds")) ?: return null
    val rise = slope("rise", seen.getJSONArray("heights")) as? String ?: return null
    val cue =
        JSONObject()
            .put("rise", rise)
            .put("checks", plan.getJSONArray("checks"))
            .put("streets", seen.getJSONArray("streets"))
    return when (slope("cue", cue)) {
        "up" -> "Walk uphill"
        "down" -> "Walk downhill"
        else -> null
    }
}
