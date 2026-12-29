package app.omniroute.santiago.map.levels

import app.omniroute.santiago.stations.Station3D
import app.omniroute.santiago.stations.StationSolid
import app.omniroute.santiago.stations.XY
import kante.v1.Mode
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min

/** Result of testing a live vehicle against an open station level. */
internal sealed interface VehicleLevelSight {
    /** Vehicle is outside the open station's region: draw normally. */
    data object Outside : VehicleLevelSight

    /** Vehicle belongs to the currently open level: draw clearly (not tunnel-faded) at [baseZ] metres. */
    data class Show(val baseZ: Double) : VehicleLevelSight

    /** Vehicle is in the open station's region on a different floor: hide from drawing and taps. */
    data object Hide : VehicleLevelSight
}

/**
 * Per-station rail & stop level matcher, ported from iOS `LevelRails.swift`.
 *
 * Indexes every floor's railway tracks (including 35 m approach stubs past track ends so arriving/departing trains stay
 * matched cleanly across the pit edge) and street-level bus/tram stops so live vehicles inside an opened station appear
 * ONLY on their own level.
 */
internal class LevelRails(
    private val model: Station3D.Model,
    private val floorZById: Map<Double, Double>,
    private val tracks: List<TrackSpan>,
    private val platformLevels: Map<String, Set<Double>>,
    private val surfaceLevels: Set<Double>,
    private val regionMinX: Double,
    private val regionMinY: Double,
    private val regionMaxX: Double,
    private val regionMaxY: Double,
) {
    internal data class TrackSpan(
        val levelId: Double,
        val underground: Boolean,
        val line: List<XY>,
        val minX: Double,
        val minY: Double,
        val maxX: Double,
        val maxY: Double,
    )

    /**
     * Evaluates whether a vehicle with [mode], sampled WGS-84 coordinates [coordsLatLon] (`[lat0, lon0, lat1, lon1,
     * ...]`), [onTunnel] flag, and optional [platformRef] should be shown on [activeFloorId] (at elevation [activeZ]).
     */
    fun classify(
        activeFloorId: Double,
        activeZ: Double,
        activeField: LevelField,
        tilted: Boolean,
        mode: Mode,
        coordsLatLon: DoubleArray,
        coordCount: Int,
        onTunnel: Boolean,
        platformRef: String? = null,
    ): VehicleLevelSight {
        if (coordCount <= 0) return VehicleLevelSight.Outside
        val normActive = LevelNumbers.normZero(activeFloorId)
        val activeUnderground = activeZ < -0.5 || normActive < -0.05

        // Sample up to 3 points (front, middle, rear) in local station metres.
        var anyInStationBox = false
        var anyInActiveCut = false
        val sampleIdx =
            when {
                coordCount == 1 -> intArrayOf(0)
                coordCount == 2 -> intArrayOf(0, 1)
                else -> intArrayOf(0, coordCount / 2, coordCount - 1)
            }
        val locals = ArrayList<XY>(sampleIdx.size)
        for (idx in sampleIdx) {
            val lat = coordsLatLon[idx * 2]
            val lon = coordsLatLon[idx * 2 + 1]
            val p = model.toLocal(lat, lon)
            locals.add(p)
            if (
                p.x >= regionMinX - REGION_PAD_M &&
                    p.x <= regionMaxX + REGION_PAD_M &&
                    p.y >= regionMinY - REGION_PAD_M &&
                    p.y <= regionMaxY + REGION_PAD_M
            ) {
                anyInStationBox = true
            }
            if (activeField.contains(p.x, p.y, padM = 8.0)) {
                anyInActiveCut = true
            }
        }
        if (!anyInStationBox && !anyInActiveCut) return VehicleLevelSight.Outside

        val isRail =
            mode == Mode.MODE_RAIL ||
                mode == Mode.MODE_METRO ||
                mode == Mode.MODE_RACK ||
                mode == Mode.MODE_FUNICULAR ||
                mode == Mode.MODE_CABLEWAY
        if (!isRail) {
            // Trams, buses, and boats live at street level (or at a modelled non-rail stop level).
            val targetZ = if (tilted) activeZ else 0.0
            val onThisFloor =
                if (surfaceLevels.isNotEmpty()) {
                    normActive in surfaceLevels
                } else {
                    !activeUnderground && abs(normActive) < 0.05
                }
            return if (onThisFloor) VehicleLevelSight.Show(targetZ) else VehicleLevelSight.Hide
        }

        // 1. Direct match by platform ref when unambiguous.
        val refKey = platformRef?.trim().orEmpty()
        if (refKey.isNotEmpty()) {
            val levels = platformLevels[refKey]
            if (levels != null && levels.size == 1) {
                val matched = levels.first()
                return if (abs(matched - normActive) < 0.05) {
                    VehicleLevelSight.Show(if (tilted) activeZ else 0.0)
                } else {
                    VehicleLevelSight.Hide
                }
            }
        }

        // 2. Match sampled coach positions against modelled tracks (breaking vertical overlaps by tunnel status).
        var bestLevel: Double? = null
        var bestScore = Double.POSITIVE_INFINITY
        var bestActiveDist = Double.POSITIVE_INFINITY
        var bestOtherDist = Double.POSITIVE_INFINITY

        for (span in tracks) {
            var sum = 0.0
            var hits = 0
            for (p in locals) {
                if (
                    p.x < span.minX - TRACK_MATCH_M ||
                        p.x > span.maxX + TRACK_MATCH_M ||
                        p.y < span.minY - TRACK_MATCH_M ||
                        p.y > span.maxY + TRACK_MATCH_M
                ) {
                    continue
                }
                val d = distanceToPolyline(p, span.line)
                if (d <= TRACK_MATCH_M) {
                    sum += d
                    hits++
                }
            }
            if (hits == 0) continue
            val avg = sum / hits
            val tunnelPenalty = if (span.underground == onTunnel) 0.0 else 3.2
            val score = avg + tunnelPenalty
            if (abs(span.levelId - normActive) < 0.05) {
                if (score < bestActiveDist) bestActiveDist = score
            } else {
                if (score < bestOtherDist) bestOtherDist = score
            }
            if (score < bestScore) {
                bestScore = score
                bestLevel = span.levelId
            }
        }

        if (bestLevel != null) {
            // If the active level has a track matching equally well (within 1.5 m), prefer showing it.
            val matchesActive =
                abs(bestLevel - normActive) < 0.05 ||
                    (bestActiveDist <= TRACK_MATCH_M && bestActiveDist <= bestOtherDist + 1.5)
            return if (matchesActive) {
                VehicleLevelSight.Show(if (tilted) activeZ else 0.0)
            } else {
                VehicleLevelSight.Hide
            }
        }

        // 3. Fallback when inside the pit cut without a direct track match (e.g. unmodelled siding):
        //    keep trains whose tunnel state agrees with the opened floor's underground state, hide the opposite.
        if (anyInActiveCut) {
            return if (onTunnel == activeUnderground) {
                VehicleLevelSight.Show(if (tilted) activeZ else 0.0)
            } else {
                VehicleLevelSight.Hide
            }
        }
        return VehicleLevelSight.Outside
    }

    companion object {
        private const val REGION_PAD_M = 18.0
        private const val TRACK_MATCH_M = 6.5
        private const val ONWARD_LEAD_M = 35.0

        fun build(
            model: Station3D.Model,
            solid: StationSolid,
            offeredFloorIds: List<Double>,
            floorZById: Map<Double, Double>,
            regionBounds: DoubleArray,
        ): LevelRails {
            val spans = ArrayList<TrackSpan>()
            val offeredSet = offeredFloorIds.map { LevelNumbers.normZero(it) }.toHashSet()

            fun addTrack(levelId: Double, rawLine: List<XY>) {
                if (rawLine.size < 2) return
                val extended = extendEnds(rawLine, ONWARD_LEAD_M)
                var minX = Double.POSITIVE_INFINITY
                var minY = Double.POSITIVE_INFINITY
                var maxX = Double.NEGATIVE_INFINITY
                var maxY = Double.NEGATIVE_INFINITY
                for (p in extended) {
                    if (p.x < minX) minX = p.x
                    if (p.x > maxX) maxX = p.x
                    if (p.y < minY) minY = p.y
                    if (p.y > maxY) maxY = p.y
                }
                val norm = LevelNumbers.normZero(levelId)
                val z = floorZById[norm] ?: model.z(norm)
                spans.add(TrackSpan(norm, z < -0.5 || norm < -0.05, extended, minX, minY, maxX, maxY))
            }

            for (t in model.tracks) {
                addTrack(t.level, t.line)
            }
            if (spans.isEmpty()) {
                for (t in solid.tracks) {
                    val lvl = solid.nearestLevel(t.z + 1.1)
                    addTrack(lvl, t.line)
                }
            }

            val platformLevels = HashMap<String, MutableSet<Double>>()
            for (s in model.stops) {
                if (!s.isTrain || s.ref.isEmpty()) continue
                val norm = LevelNumbers.normZero(s.level)
                if (norm in offeredSet) {
                    platformLevels.getOrPut(s.ref.trim()) { HashSet() }.add(norm)
                }
            }
            for (a in model.areas) {
                if (a.kind != Station3D.AreaKind.PLATFORM) continue
                val norm = LevelNumbers.normZero(a.level)
                if (norm !in offeredSet) continue
                for (ref in a.refs) {
                    val r = ref.trim()
                    if (r.isNotEmpty()) platformLevels.getOrPut(r) { HashSet() }.add(norm)
                }
            }

            val surfaceLevels = HashSet<Double>()
            for (s in model.stops) {
                if (!s.isTrain) {
                    val norm = LevelNumbers.normZero(s.level)
                    if (norm in offeredSet) surfaceLevels.add(norm)
                }
            }
            if (surfaceLevels.isEmpty() && 0.0 in offeredSet) surfaceLevels.add(0.0)

            return LevelRails(
                model = model,
                floorZById = floorZById,
                tracks = spans,
                platformLevels = platformLevels,
                surfaceLevels = surfaceLevels,
                regionMinX = regionBounds[0],
                regionMinY = regionBounds[1],
                regionMaxX = regionBounds[2],
                regionMaxY = regionBounds[3],
            )
        }

        private fun extendEnds(line: List<XY>, leadM: Double): List<XY> {
            if (line.size < 2 || leadM <= 0.0) return line
            val out = ArrayList<XY>(line.size + 2)
            val a0 = line[0]
            val a1 = line[1]
            val len0 = hypot(a1.x - a0.x, a1.y - a0.y)
            if (len0 > 0.5) {
                out.add(XY(a0.x - (a1.x - a0.x) / len0 * leadM, a0.y - (a1.y - a0.y) / len0 * leadM))
            }
            out.addAll(line)
            val b0 = line[line.lastIndex - 1]
            val b1 = line[line.lastIndex]
            val len1 = hypot(b1.x - b0.x, b1.y - b0.y)
            if (len1 > 0.5) {
                out.add(XY(b1.x + (b1.x - b0.x) / len1 * leadM, b1.y + (b1.y - b0.y) / len1 * leadM))
            }
            return out
        }

        internal fun distanceToPolyline(p: XY, line: List<XY>): Double {
            var best = Double.POSITIVE_INFINITY
            for (i in 0 until line.lastIndex) {
                val a = line[i]
                val b = line[i + 1]
                val dx = b.x - a.x
                val dy = b.y - a.y
                val l2 = dx * dx + dy * dy
                val t = if (l2 > 1e-9) (((p.x - a.x) * dx + (p.y - a.y) * dy) / l2).coerceIn(0.0, 1.0) else 0.0
                val d = hypot(a.x + dx * t - p.x, a.y + dy * t - p.y)
                if (d < best) best = d
            }
            return best
        }
    }
}
