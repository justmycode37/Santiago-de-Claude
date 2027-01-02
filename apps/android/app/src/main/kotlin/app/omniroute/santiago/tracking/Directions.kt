package app.omniroute.santiago.tracking

import app.omniroute.santiago.transfers.directionsUnavailable
import kante.v1.WalkStepKind
import kotlin.math.max
import kotlin.math.roundToInt

/** The walk direction to show now: what to do next (`text`), in how many metres, and what comes after it. */
data class WalkGuidance(
    val text: String,
    val distanceM: Int,
    val kind: WalkStepKind,
    val then: String?,
    /** Metres left of the walk. */
    val leftM: Int,
    /** Which of the walk's steps `text` is (to buzz once per turn). */
    val stepIndex: Int,
    val atHillStart: Boolean = false,
)

/**
 * The walk's next direction from where you are on it (km into the step's line). The engine's WalkStep from/to index its
 * own geometry, which follows the part already walked on a rerouted walk, and the walks before it in the same step.
 */
internal fun walkGuidance(st: FootStep, kmIn: Double, destination: String? = null): WalkGuidance? {
    // An unavailable transfer can still have both platform coordinates. The straight segment
    // between them is only a drawing fallback and must never become a walking instruction.
    val k = st.legAt(kmIn) - st.leg
    val walk = st.walks.getOrNull(k)?.takeUnless { it.directionsUnavailable || st.line.size < 2 } ?: return null
    val o = st.starts[k]
    val steps = walk.stepsList
    val leftM = max(0.0, (st.lengthKm - kmIn) * 1000).roundToInt()
    fun kmAt(idx: Int) = st.cum.getOrElse(o + idx) { st.lengthKm }
    if (steps.isEmpty()) {
        val name = destination?.takeIf(String::isNotBlank) ?: walk.to.name.ifEmpty { walk.to.quay.stationName }
        return WalkGuidance(
            if (name.isEmpty()) "Walk to the destination" else "Walk to $name",
            leftM,
            WalkStepKind.WALK_STEP_KIND_ARRIVE,
            null,
            leftM,
            0,
        )
    }
    // the step you are on: the last one that starts behind you (a step a metre ahead counts as begun)
    var cur = 0
    for ((k, s) in steps.withIndex()) if (kmAt(s.from) <= kmIn + 0.001) cur = k
    val next = steps.getOrNull(cur + 1)
    return if (next == null) {
        val s = steps[cur]
        WalkGuidance(s.text, leftM, s.kind, null, leftM, cur)
    } else {
        val dist = max(0.0, (kmAt(next.from) - kmIn) * 1000).roundToInt()
        WalkGuidance(next.text, dist, next.kind, steps.getOrNull(cur + 2)?.text, leftM, cur + 1)
    }
}
