package app.omniroute.santiago.map.levels

import app.omniroute.santiago.kante.decodePath
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.map.usable
import app.omniroute.santiago.stations.XY
import app.omniroute.santiago.tracking.FollowState
import kante.v1.Coord
import kante.v1.Mode
import kante.v1.Walk
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min

/**
 * Automatic station-level selection during a followed journey, ported from iOS `LevelGuide.swift` + `LevelStep.swift`.
 *
 * Rules:
 * - On a walk leg inside the active multi-level station: extracts the walk's level runs from `walk.geometry` +
 *   `walk.levelsList` (the rules tell which floor has a number, see [LevelScene.floorIds]), projects the traveller's
 *   current position / progress onto the walk, and advances to the next level once [SHARE] (30%) of a connecting
 *   stair/ramp/lift transition has been covered, requiring [BACK_M] (6 m) back before reverting.
 * - Waiting to board a ride (`!onBoard`): picks the departure platform's level in [LevelScene].
 * - On board a vehicle (`onBoard`): returns `null` ("From above") so the rider sees the outside map.
 * - Manual choice via the level picker overrides automatic selection until another step of the journey begins, the map
 *   leaves the station, or the level is chosen that the map would show anyway.
 */
internal class LevelGuide {
    /** One constant-level or transition run along a walk polyline (in metres from walk start). */
    internal data class Run(
        val startM: Double,
        val endM: Double,
        val floorId: Double,
    )

    internal data class Decision(
        /** Floor where the traveller currently is (used for the blue ring and "You are here"), or null if outside. */
        val here: Double?,
        /** Floor that should be opened automatically (respecting manual override), or null for "From above". */
        val chosen: Double?,
        /** True when [chosen] reflects a manual user tap rather than automatic tracking. */
        val byHand: Boolean,
    )

    private var stationKey: String? = null
    private var lastLegIndex: Int = -1
    private var lastWalk: Walk? = null
    private var lastWay: Way? = null
    private var currentHere: Double? = null
    private var peakAlongM: Double = 0.0
    private var manualFloor: Double? = null
    private var hasManual: Boolean = false

    val isManual: Boolean
        get() = hasManual

    /** User tapped a floor (or `null` for "From above"). What would be shown anyway returns to automatic selection. */
    fun pickByHand(floorId: Double?) {
        val norm = floorId?.let(LevelNumbers::normZero)
        val own = currentHere
        val isOwn = if (norm == null || own == null) norm == own else abs(norm - own) < 0.05
        if (isOwn) {
            hasManual = false
            manualFloor = null
            return
        }
        hasManual = true
        manualFloor = norm
    }

    /** Clears manual override and step state (called when leaving the station or ending Follow). */
    fun reset() {
        stationKey = null
        lastLegIndex = -1
        lastWalk = null
        lastWay = null
        currentHere = null
        peakAlongM = 0.0
        manualFloor = null
        hasManual = false
    }

    /**
     * Evaluates the followed journey [follow] against the active [scene] (if any). Pure & allocation-light on steady
     * frames.
     */
    fun update(scene: LevelScene?, follow: FollowState?): Decision {
        if (scene == null) {
            reset()
            return Decision(here = null, chosen = null, byHand = false)
        }
        if (stationKey != scene.key) {
            stationKey = scene.key
            lastLegIndex = -1
            lastWalk = null
            lastWay = null
            currentHere = null
            peakAlongM = 0.0
            hasManual = false
            manualFloor = null
        }

        if (follow == null || follow.arrived || follow.upcoming) {
            currentHere = null
            return Decision(
                here = null,
                chosen = if (hasManual) manualFloor else null,
                byHand = hasManual,
            )
        }

        val legIndex = follow.legIndex
        val journey = follow.journey
        if (legIndex !in 0 until journey.legsCount) {
            currentHere = null
            return Decision(here = null, chosen = if (hasManual) manualFloor else null, byHand = hasManual)
        }
        val leg = journey.getLegs(legIndex)

        // Another step, the first one too, releases what was chosen by hand: its own walk or platform opens.
        if (lastLegIndex != legIndex) {
            hasManual = false
            manualFloor = null
            currentHere = null
            peakAlongM = 0.0
        }
        lastLegIndex = legIndex

        val autoHere: Double? =
            when {
                leg.hasRide() -> {
                    val ride = leg.ride
                    if (follow.onBoard) {
                        null
                    } else {
                        val quay = ride.from.quay
                        val atStation =
                            quay.pos.usable() && scene.containsApprox(quay.pos.lat, quay.pos.lon, padM = 60.0)
                        if (!atStation) null
                        else {
                            val isTrain =
                                ride.line.mode == Mode.MODE_RAIL ||
                                    ride.line.mode == Mode.MODE_METRO ||
                                    ride.line.mode == Mode.MODE_RACK ||
                                    ride.line.mode == Mode.MODE_FUNICULAR
                            scene.floorForPlatform(quay.label, isTrain = isTrain)
                                ?: if (!isTrain && scene.floor(0.0) != null) 0.0 else null
                        }
                    }
                }
                leg.hasWalk() -> {
                    resolveWalkFloor(scene, leg.walk, follow.position, follow.legProgress)
                }
                else -> null
            }

        currentHere = autoHere

        val chosen = if (hasManual) manualFloor else autoHere
        return Decision(here = autoHere, chosen = chosen, byHand = hasManual)
    }

    private fun resolveWalkFloor(
        scene: LevelScene,
        walk: Walk,
        position: Coord?,
        legProgress: Float,
    ): Double? {
        if (lastWalk !== walk || lastWay?.scene !== scene) {
            // (another walk at the same step: what was behind them on the old one is not on this one)
            if (lastWalk != walk) peakAlongM = 0.0
            lastWalk = walk
            lastWay = wayOf(scene, walk)
        }
        val way = lastWay ?: return null
        val pts = way.pts
        val cumulative = way.cumulative
        val runs = way.runs
        if (runs.isEmpty()) return null
        val totalM = cumulative.last()

        // Determine traveller distance along the walk (prefer projected GPS/follow position if near the path).
        val alongM =
            if (position != null && position.usable()) {
                val proj = projectAlong(pts, cumulative, position)
                if (proj.distM <= 45.0) proj.alongM else (legProgress.coerceIn(0f, 1f) * totalM)
            } else {
                legProgress.coerceIn(0f, 1f) * totalM
            }

        // Only auto-select when the traveller's walk point actually lies inside this station.
        val sampleCoord = interpolateAt(pts, cumulative, alongM)
        if (!scene.containsApprox(sampleCoord.lat, sampleCoord.lon, padM = 35.0)) return null

        val picked = pickFromRuns(runs, alongM, currentHere, peakAlongM)
        peakAlongM = max(peakAlongM, alongM)
        return picked
    }

    /** The walk as it lies in the station, worked out once: a position comes every second. */
    private class Way(val scene: LevelScene, val pts: List<Coord>, val cumulative: DoubleArray, val runs: List<Run>)

    private fun wayOf(scene: LevelScene, walk: Walk): Way? {
        if (walk.levelsCount <= 0) return null
        val pts = decodePath(walk.geometry).takeIf { it.size >= 2 && it.all(Coord::usable) } ?: return null
        val cumulative = DoubleArray(pts.size)
        for (i in 1 until pts.size) {
            cumulative[i] = cumulative[i - 1] + distanceM(pts[i - 1], pts[i])
        }
        if (cumulative.last() < 0.5) return null
        return Way(scene, pts, cumulative, buildRuns(scene, pts, cumulative, walk))
    }

    companion object {
        /** Fraction of a ramp/stair transition needed before switching to the upcoming floor (matches iOS `0.3`). */
        const val SHARE = 0.3
        /** Metres walked back past a transition boundary before reverting to the previous floor (matches iOS `6 m`). */
        const val BACK_M = 6.0

        internal fun buildRuns(
            scene: LevelScene,
            pts: List<Coord>,
            cumulative: DoubleArray,
            walk: Walk,
        ): List<Run> {
            val places = ArrayList<Pair<XY, Double>>()
            val pieces = ArrayList<Int>()
            for (i in 0 until pts.lastIndex) {
                val number =
                    when {
                        i < walk.levelsCount && walk.getLevels(i).hasLevel() -> walk.getLevels(i).level.toDouble()
                        i + 1 < walk.levelsCount && walk.getLevels(i + 1).hasLevel() ->
                            walk.getLevels(i + 1).level.toDouble()
                        else -> continue
                    }
                val midLat = (pts[i].lat + pts[i + 1].lat) * 0.5
                val midLon = (pts[i].lon + pts[i + 1].lon) * 0.5
                places.add(scene.model.toLocal(midLat, midLon) to number)
                pieces.add(i)
            }
            val out = ArrayList<Run>()
            for ((k, floor) in scene.floorIds(places).withIndex()) {
                val floorId = floor ?: continue
                val i = pieces[k]
                val start = cumulative[i]
                val end = cumulative[i + 1]
                val last = out.lastOrNull()
                if (last != null && abs(last.floorId - floorId) < 0.05 && abs(last.endM - start) < 1.0) {
                    out[out.lastIndex] = last.copy(endM = end)
                } else {
                    out.add(Run(start, end, floorId))
                }
            }
            return out
        }

        internal fun pickFromRuns(
            runs: List<Run>,
            alongM: Double,
            previousFloor: Double?,
            peakAlongM: Double,
        ): Double? {
            if (runs.isEmpty()) return null
            // Find the run containing alongM (with early-switch lookahead across short transitions).
            var idx = runs.indexOfFirst { alongM <= it.endM }
            if (idx < 0) idx = runs.lastIndex
            val cur = runs[idx]

            // Look ahead if we are near the end of the current run and past SHARE of the transition into the next
            // floor.
            var candidate = cur.floorId
            if (idx + 1 < runs.size) {
                val next = runs[idx + 1]
                val gap = max(0.0, next.startM - cur.endM)
                val switchAt = if (gap > 0.5) cur.endM + gap * SHARE else cur.endM
                if (alongM >= switchAt) candidate = next.floorId
            }

            // Hysteresis: avoid jittering back to an earlier floor unless walked back by >= BACK_M.
            if (
                previousFloor != null &&
                    abs(candidate - previousFloor) > 0.05 &&
                    alongM < peakAlongM &&
                    peakAlongM - alongM < BACK_M
            ) {
                val prevStillValid = runs.any { abs(it.floorId - previousFloor) < 0.05 }
                if (prevStillValid) return previousFloor
            }
            return candidate
        }

        private data class Projection(val alongM: Double, val distM: Double)

        private fun projectAlong(pts: List<Coord>, cumulative: DoubleArray, pos: Coord): Projection {
            val kx = 111_320.0 * cos(Math.toRadians(pos.lat))
            var bestDist = Double.POSITIVE_INFINITY
            var bestAlong = 0.0
            for (i in 0 until pts.lastIndex) {
                val ax = (pts[i].lon - pos.lon) * kx
                val ay = (pts[i].lat - pos.lat) * 110_540.0
                val bx = (pts[i + 1].lon - pos.lon) * kx
                val by = (pts[i + 1].lat - pos.lat) * 110_540.0
                val dx = bx - ax
                val dy = by - ay
                val l2 = dx * dx + dy * dy
                val t = if (l2 > 1e-9) (-(ax * dx + ay * dy) / l2).coerceIn(0.0, 1.0) else 0.0
                val d = hypot(ax + dx * t, ay + dy * t)
                if (d < bestDist) {
                    bestDist = d
                    bestAlong = cumulative[i] + t * (cumulative[i + 1] - cumulative[i])
                }
            }
            return Projection(bestAlong, bestDist)
        }

        private fun interpolateAt(pts: List<Coord>, cumulative: DoubleArray, alongM: Double): Coord {
            if (alongM <= 0.0) return pts.first()
            if (alongM >= cumulative.last()) return pts.last()
            var i = 0
            while (i < pts.lastIndex - 1 && cumulative[i + 1] < alongM) i++
            val seg = cumulative[i + 1] - cumulative[i]
            val t = if (seg > 1e-6) ((alongM - cumulative[i]) / seg).coerceIn(0.0, 1.0) else 0.0
            val a = pts[i]
            val b = pts[i + 1]
            return Coord.newBuilder()
                .setLatE7((a.latE7 + (b.latE7 - a.latE7) * t).toInt())
                .setLonE7((a.lonE7 + (b.lonE7 - a.lonE7) * t).toInt())
                .build()
        }

        private fun distanceM(a: Coord, b: Coord): Double {
            val midLat = (a.lat + b.lat) * 0.5
            val dx = (b.lon - a.lon) * 111_320.0 * cos(Math.toRadians(midLat))
            val dy = (b.lat - a.lat) * 110_540.0
            return hypot(dx, dy)
        }
    }
}
