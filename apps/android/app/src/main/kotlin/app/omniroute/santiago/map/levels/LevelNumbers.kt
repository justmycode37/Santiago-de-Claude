package app.omniroute.santiago.map.levels

import app.omniroute.santiago.stations.XY
import app.omniroute.santiago.stations.XYL
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.round

/**
 * Station floor numbering rules matching iOS `LevelNumbers.swift` and `EngineLevels.swift`.
 *
 * Some Swiss stations number their model floors differently from OpenStreetMap / SBB signage (for example Zürich HB's
 * underground passages and Löwenstrasse / Museumstrasse levels). Keeping these tables pure and local lets the level
 * picker, signs, and followed-journey guide agree without touching the routing engine.
 */
internal object LevelNumbers {
    /** Model floor id -> displayed OSM/SBB floor number, for stations where the two differ. */
    private val other: Map<String, Map<Double, Double>> =
        mapOf(
            "zurich" to mapOf(-5.0 to -4.0, -4.0 to -3.0, -3.0 to -2.0),
            "burgdorf" to mapOf(-2.0 to -1.0),
            "interlaken-west" to mapOf(-2.0 to -1.0),
            "langenthal" to mapOf(-3.0 to -1.0, -2.0 to -1.0),
            "lugano" to mapOf(-4.0 to -3.0, -3.0 to -2.0, -2.0 to -1.0),
        )

    /** Display number for a model floor id at [stationKey]. */
    fun display(stationKey: String, floorId: Double): Double =
        normZero(other[stationKey]?.get(normZero(floorId)) ?: floorId)

    /** Short floor tag for the picker button and badges ("0", "−1", "0.5"), using a typographic minus sign. */
    fun tag(level: Double): String {
        val v = normZero(level)
        val absVal = abs(v)
        val rounded = round(absVal)
        val digits =
            if (abs(absVal - rounded) < 1e-6) {
                rounded.toLong().toString()
            } else {
                absVal.toString().trimEnd('0').trimEnd('.')
            }
        return if (v < 0.0) "−$digits" else digits
    }

    /** Positive magnitude string for translated templates ("Level −{1}" / "Level {1}"). */
    fun absDigits(level: Double): String {
        val absVal = abs(normZero(level))
        val rounded = round(absVal)
        return if (abs(absVal - rounded) < 1e-6) {
            rounded.toLong().toString()
        } else {
            absVal.toString().trimEnd('0').trimEnd('.')
        }
    }

    fun normZero(value: Double): Double = if (value == 0.0 || abs(value) < 1e-9) 0.0 else value
}

/**
 * Resolves an engine/OSM level number back to a model floor id, disambiguating stations where two model floors share
 * one OSM number (such as Langenthal's -3 and -2 both mapping to -1) by the nearest graph node.
 */
internal class NumberedFloors(
    val stationKey: String,
    val floorIds: List<Double>,
    private val graphNodes: List<XYL> = emptyList(),
) {
    private val byDisplay: Map<Double, List<Double>> = floorIds.groupBy { LevelNumbers.display(stationKey, it) }

    /**
     * Maps an OSM/engine [level] to the matching model floor id, or the nearest offered floor within 0.6 levels.
     * Optional local [at] breaks ties when two model floors share one display number.
     */
    fun floorId(level: Double, at: XY? = null): Double? {
        if (!level.isFinite() || floorIds.isEmpty()) return null
        val norm = LevelNumbers.normZero(level)
        val exact = byDisplay[norm]
        if (exact != null) {
            if (exact.size == 1 || at == null || graphNodes.isEmpty()) return exact.first()
            return pickNearest(exact, at)
        }
        var bestFloor: Double? = null
        var bestDiff = Double.POSITIVE_INFINITY
        for (id in floorIds) {
            val d = abs(LevelNumbers.display(stationKey, id) - norm)
            if (d < bestDiff) {
                bestDiff = d
                bestFloor = id
            }
        }
        return if (bestDiff <= 0.6) bestFloor else null
    }

    private fun pickNearest(candidates: List<Double>, at: XY): Double {
        val allowed = candidates.toHashSet()
        var best = candidates.first()
        var bestDist = Double.POSITIVE_INFINITY
        for (node in graphNodes) {
            val nid = LevelNumbers.normZero(node.level)
            if (nid !in allowed) continue
            val d = hypot(node.x - at.x, node.y - at.y)
            if (d < bestDist) {
                bestDist = d
                best = nid
            }
        }
        return best
    }
}

/**
 * Zürich Hardbrücke's OSM walk levels are shifted by +1 in the routing engine (1 -> 0 street/bridge, 2 -> 1 upper
 * walkway). Matches iOS `EngineLevels.swift` without editing the engine client.
 */
internal object HardbrueckeLevels {
    private const val CENTER_LAT = 47.38518
    private const val CENTER_LON = 8.51727
    private const val REACH_M = 250.0
    private val COS_LAT = cos(Math.toRadians(CENTER_LAT))

    fun inRange(lat: Double, lon: Double): Boolean {
        val dx = (lon - CENTER_LON) * 111_320.0 * COS_LAT
        val dy = (lat - CENTER_LAT) * 110_540.0
        return dx * dx + dy * dy <= REACH_M * REACH_M
    }

    fun fixLevel(level: Double, lat: Double, lon: Double): Double {
        if (!level.isFinite() || !inRange(lat, lon)) return level
        val n = LevelNumbers.normZero(level)
        return when {
            abs(n - 1.0) < 0.05 -> 0.0
            abs(n - 2.0) < 0.05 -> 1.0
            else -> n
        }
    }
}
