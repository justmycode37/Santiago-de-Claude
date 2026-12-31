package app.omniroute.santiago.transfers

import app.omniroute.santiago.kante.decodePath
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.stations.Station3D
import app.omniroute.santiago.stations.StationRouter
import kante.v1.Coord
import kante.v1.Range
import kante.v1.Walk
import kante.v1.WalkStep
import kante.v1.WalkStepKind
import kotlin.math.abs

/**
 * A longer approach to a station (or the street after it). Reuse the engine's street directions only when a whole
 * direction ends at a known entrance, on the correct floor. No new street segment is inferred or sent for routing.
 */
internal class StationEntrance
private constructor(
    val entrance: Station3D.Entrance,
    val endpoint: StationRouter.Endpoint.Node,
    val section: StreetSection,
) {
    companion object {
        fun find(
            model: Station3D.Model,
            walk: Walk,
            incoming: Boolean,
            prefs: StationRouter.Prefs,
            forViewer: Boolean = false,
        ): StationEntrance? {
            if (
                walk.stepsCount < 2 ||
                    walk.approximate ||
                    walk.hasApproxStart() ||
                    walk.hasApproxEnd() ||
                    walk.unmappedLevelChanges > 0 ||
                    walk.closedM > 0 ||
                    !walk.hasNetwork() ||
                    (prefs.stepFree && !walk.stepFree)
            )
                return null
            val points = decodePath(walk.geometry)
            val steps = walk.stepsList
            if (
                points.size < 3 ||
                    walk.levelsCount != points.size ||
                    steps.first().from != 0 ||
                    steps.last().to != points.lastIndex ||
                    steps.zipWithNext().any { (a, b) -> a.to != b.from } ||
                    steps.any { it.from !in points.indices || it.to !in it.from..points.lastIndex } ||
                    walk.network.from !in points.indices ||
                    walk.network.to !in points.indices
            )
                return null
            val day = prefs.day ?: StationRouter.today()
            val splits = 1..steps.lastIndex
            for (i in if (incoming) splits else splits.reversed()) {
                val cut = steps[i].from
                if (cut <= 0 || cut >= points.lastIndex || cut !in walk.network.from..walk.network.to) continue
                val floor = walk.getLevels(cut)
                val at = model.toLocal(points[cut].lat, points[cut].lon)
                val number = if (floor.hasLevel()) floor.level.toDouble() else null
                val (entrance, node) =
                    model.rules.entrance(StationRouter.Endpoint.Position(at, number = number), day) ?: continue
                val retained = if (incoming) steps.take(i) else steps.drop(i)
                // Street-only steps carry over. A second indoor section or a
                // separate change of floor needs its original complete path.
                if (!forViewer && retained.any { it.kind !in streetKinds }) continue
                return StationEntrance(
                    entrance,
                    node,
                    StreetSection(walk, points, incoming, cut, retained),
                )
            }
            return null
        }

        private val streetKinds =
            setOf(
                WalkStepKind.WALK_STEP_KIND_DEPART,
                WalkStepKind.WALK_STEP_KIND_WALK,
                WalkStepKind.WALK_STEP_KIND_CROSS,
                WalkStepKind.WALK_STEP_KIND_ARRIVE,
            )
    }
}

/**
 * A verified prefix or suffix of the original walk, or all of a fresh street walk requested to a known entrance using
 * PlanWalk.
 */
internal class StreetSection(
    private val original: Walk,
    private val points: List<Coord>,
    private val incoming: Boolean,
    private val cut: Int,
    private val street: List<WalkStep>,
    /** It leads to or from an entrance, not a platform that the model does not have. */
    private val entrance: Boolean = true,
) {
    private val complete = if (incoming) cut == points.lastIndex else cut == 0

    fun join(inside: Walk): Walk? {
        val route = decodePath(inside.geometry)
        if (route.size < 2) return null
        // Keep the street's own time and distance, including any short link
        // through a door. Only remove the old directions inside the station.
        val removed =
            when {
                complete -> emptyList()
                incoming -> original.stepsList.drop(street.size)
                else -> original.stepsList.dropLast(street.size)
            }
        val metres = original.distanceM - removed.sumOf { it.distM }
        val seconds = original.durationS - removed.sumOf { it.durS }
        if (metres <= 0 || seconds <= 0 || street.none { it.distM > 0 }) return null
        val vertices = if (incoming) points.take(cut) + route else route + points.drop(cut + 1)
        val levels =
            if (incoming) original.levelsList.take(cut) + inside.levelsList
            else inside.levelsList + original.levelsList.drop(cut + 1)
        val offset = if (incoming) 0 else route.lastIndex - cut
        val graph =
            if (incoming) Range.newBuilder().setFrom(original.network.from).setTo(vertices.lastIndex)
            else inside.network.toBuilder().setTo(original.network.to + offset)
        val out =
            inside
                .toBuilder()
                .setGeometry(encodePath(vertices))
                .setDurationS(inside.durationS + seconds)
                .setDistanceM(inside.distanceM + metres)
                .setStepFree(inside.stepFree && original.stepFree)
                .clearLevels()
                .addAllLevels(levels)
                .setNetwork(graph)
                .clearSteps()
        if (complete) {
            out.setStairsUp(original.stairsUp + inside.stairsUp)
                .setStairsDown(original.stairsDown + inside.stairsDown)
                .setLifts(original.lifts + inside.lifts)
                .setEscalators(original.escalators + inside.escalators)
        }
        // Terrain totals cannot be apportioned between the two old sections.
        // Reporting only the station's climb as the total would be misleading.
        out.clearClimbM().clearDescentM()
        if (incoming) {
            if (original.hasStartDoor()) out.setStartDoor(original.startDoor)
            for (step in street) {
                if (step.kind == WalkStepKind.WALK_STEP_KIND_ARRIVE) {
                    // The exact entrance can lie just beyond the last mapped
                    // street vertex. Keep the link, but the journey continues.
                    if (step.from != step.to)
                        out.addSteps(
                            step
                                .toBuilder()
                                .setKind(WalkStepKind.WALK_STEP_KIND_WALK)
                                .setText(if (entrance) "Walk to the station entrance" else "Continue"),
                        )
                } else out.addSteps(step)
            }
            for (step in inside.stepsList) {
                val shifted = step.shifted(cut)
                if (step.kind == WalkStepKind.WALK_STEP_KIND_DEPART) shifted.setKind(WalkStepKind.WALK_STEP_KIND_WALK)
                out.addSteps(shifted)
            }
        } else {
            if (original.hasDoor()) out.setDoor(original.door)
            out.setNoStepFreeDoor(original.noStepFreeDoor)
            out.addAllSteps(inside.stepsList.filterNot { it.kind == WalkStepKind.WALK_STEP_KIND_ARRIVE })
            for ((i, step) in street.withIndex()) {
                val shifted = step.shifted(offset)
                // Turning angles at the exit depended on the old approach.
                if (
                    i == 0 &&
                        (step.kind == WalkStepKind.WALK_STEP_KIND_WALK ||
                            step.kind == WalkStepKind.WALK_STEP_KIND_DEPART)
                ) {
                    val along = if (step.name.isBlank()) "" else " along " + step.name
                    shifted
                        .setKind(WalkStepKind.WALK_STEP_KIND_WALK)
                        .setText(if (step.distM == 0) "Continue" + along else "Walk " + step.distM + " m" + along)
                }
                out.addSteps(shifted)
            }
        }
        // Retain only the exact surviving roof ranges. Their vertex numbers
        // may have moved when an exit walk was replaced.
        if (incoming) {
            out.clearCovered()
            for (cover in inside.coveredList) out.addCovered(
                cover.toBuilder().setFrom(cover.from + cut).setTo(cover.to + cut),
            )
        }
        for (cover in original.coveredList) {
            val first = maxOf(cover.from, if (incoming) 0 else cut)
            val last = minOf(cover.to, if (incoming) cut else points.lastIndex)
            if (first < last) out.addCovered(cover.toBuilder().setFrom(first + offset).setTo(last + offset))
        }
        return out.build()
    }

    private fun WalkStep.shifted(offset: Int) = toBuilder().setFrom(from + offset).setTo(to + offset)
}
