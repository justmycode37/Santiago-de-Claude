package app.omniroute.santiago.system

import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.storage.metres
import kante.v1.Coord

/**
 * Pure still/moving classifier for the foreground blue dot.
 *
 * Enters [isStill] only after [WINDOW_MS] of good fixes ([accuracy] <= [MAX_GOOD_ACCURACY_M])
 * staying within an accuracy-derived enter radius and with no reported speed above
 * [ENTER_SPEED_MPS]. Uses wider radius and speed thresholds to exit so standing GPS jitter
 * cannot oscillate between 1 s and 5 s updates, while real movement wakes back to 1 s on the
 * very first fix.
 */
internal class StillnessDetector {
    private val samples = ArrayDeque<Fix>()
    private var lastElapsedMs: Long? = null
    private var lastGoodElapsedMs: Long? = null
    private var anchorPoint: Coord? = null
    private var anchorAccuracyM: Float = 0f

    var isStill: Boolean = false
        private set

    fun reset() {
        samples.clear()
        lastElapsedMs = null
        lastGoodElapsedMs = null
        anchorPoint = null
        anchorAccuracyM = 0f
        isStill = false
    }

    fun record(fix: Fix): Boolean {
        val prevElapsed = lastElapsedMs
        if (prevElapsed != null && (fix.elapsed < prevElapsed || fix.elapsed - prevElapsed > MAX_GAP_MS)) {
            reset()
        }
        lastElapsedMs = fix.elapsed

        val good = fix.accuracy <= MAX_GOOD_ACCURACY_M
        if (isStill) {
            if (fix.speed != null && fix.speed >= EXIT_SPEED_MPS) {
                resetWith(fix, good)
                return false
            }
            if (!good) {
                val lastGood = lastGoodElapsedMs
                if (lastGood == null || fix.elapsed - lastGood > MAX_GAP_MS) {
                    reset()
                    lastElapsedMs = fix.elapsed
                    return false
                }
                return true
            }
            lastGoodElapsedMs = fix.elapsed
            val anchor = anchorPoint
            val exitRadius = exitRadiusM(maxOf(anchorAccuracyM, fix.accuracy))
            if (anchor == null || metres(anchor, fix.point) > exitRadius) {
                resetWith(fix, good = true)
                return false
            }
            return true
        }

        if (!good) {
            val lastGood = lastGoodElapsedMs
            if (lastGood != null && fix.elapsed - lastGood > MAX_GAP_MS) {
                samples.clear()
            }
            return false
        }

        lastGoodElapsedMs = fix.elapsed
        if (fix.speed != null && fix.speed > ENTER_SPEED_MPS) {
            samples.clear()
            return false
        }

        samples.addLast(fix)
        while (samples.size > 1 && fix.elapsed - samples[1].elapsed >= WINDOW_MS) {
            samples.removeFirst()
        }
        if (samples.size < MIN_SAMPLES || fix.elapsed - samples.first().elapsed < WINDOW_MS) {
            return false
        }

        val centroid = centroidOf(samples)
        val repAcc = medianAccuracy(samples)
        val enterRadius = enterRadiusM(repAcc)
        for (s in samples) {
            if (metres(centroid, s.point) > enterRadius) return false
        }

        isStill = true
        anchorPoint = centroid
        anchorAccuracyM = repAcc
        return true
    }

    private fun resetWith(fix: Fix, good: Boolean) {
        reset()
        lastElapsedMs = fix.elapsed
        if (good) {
            lastGoodElapsedMs = fix.elapsed
            if (fix.speed == null || fix.speed <= ENTER_SPEED_MPS) {
                samples.addLast(fix)
            }
        }
    }

    companion object {
        const val WINDOW_MS = 45_000L
        const val MIN_SAMPLES = 4
        const val MAX_GOOD_ACCURACY_M = 25f
        const val MAX_GAP_MS = 20_000L
        const val ENTER_SPEED_MPS = 0.5f
        const val EXIT_SPEED_MPS = 0.75f

        internal fun enterRadiusM(accuracyM: Float): Double =
            (accuracyM.toDouble() * 1.5).coerceIn(8.0, 20.0)

        internal fun exitRadiusM(accuracyM: Float): Double =
            maxOf(enterRadiusM(accuracyM) + 4.0, (accuracyM.toDouble() * 2.0).coerceIn(12.0, 28.0))

        private fun centroidOf(fixes: List<Fix>): Coord {
            var sumLat = 0.0
            var sumLon = 0.0
            for (f in fixes) {
                sumLat += f.point.lat
                sumLon += f.point.lon
            }
            val n = fixes.size.toDouble()
            return coord(sumLat / n, sumLon / n)
        }

        private fun medianAccuracy(fixes: List<Fix>): Float {
            val sorted = fixes.map { it.accuracy }.sorted()
            return sorted[sorted.size / 2]
        }
    }
}
