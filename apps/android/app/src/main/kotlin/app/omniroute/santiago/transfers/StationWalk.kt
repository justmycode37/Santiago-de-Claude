package app.omniroute.santiago.transfers

import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.stations.Station3D
import app.omniroute.santiago.stations.StationRouter
import app.omniroute.santiago.stations.StationRouter.StepKind
import app.omniroute.santiago.stations.numbers
import kante.v1.Coord
import kante.v1.Floor
import kante.v1.Range
import kante.v1.Walk
import kante.v1.WalkStep
import kante.v1.WalkStepKind
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.roundToInt

/**
 * The protocol's precision-7 polyline. Keep coincident vertices, especially the two ends of a lift. Each floor and
 * direction references those exact indices.
 */
internal fun encodePath(points: List<Coord>): String = buildString {
    fun delta(d: Long) {
        var value = (d shl 1) xor (d shr 63)
        while (value >= 32L) {
            append(((value.toInt() and 31) + 95).toChar())
            value = value ushr 5
        }
        append((value.toInt() + 63).toChar())
    }
    var lat = 0L
    var lon = 0L
    for (point in points) {
        delta(point.latE7 - lat)
        delta(point.lonE7 - lon)
        lat = point.latE7.toLong()
        lon = point.lonE7.toLong()
    }
}

private fun StationRouter.Step.direction(metres: Int, duration: Int, numbers: List<Double>): WalkStep {
    val down = dir == "down" || (dir == null && toLevel < level)
    val type =
        when (kind) {
            StepKind.WALK -> if (from == 0) WalkStepKind.WALK_STEP_KIND_DEPART else WalkStepKind.WALK_STEP_KIND_WALK
            StepKind.ARRIVE -> WalkStepKind.WALK_STEP_KIND_ARRIVE
            StepKind.ELEVATOR -> WalkStepKind.WALK_STEP_KIND_LIFT
            StepKind.ESCALATOR ->
                if (down) WalkStepKind.WALK_STEP_KIND_ESCALATOR_DOWN else WalkStepKind.WALK_STEP_KIND_ESCALATOR_UP
            StepKind.STAIRS ->
                if (down) WalkStepKind.WALK_STEP_KIND_STAIRS_DOWN else WalkStepKind.WALK_STEP_KIND_STAIRS_UP
            StepKind.RAMP -> if (down) WalkStepKind.WALK_STEP_KIND_RAMP_DOWN else WalkStepKind.WALK_STEP_KIND_RAMP_UP
        }
    return WalkStep.newBuilder()
        .setKind(type)
        .setText(text)
        .setFrom(from)
        .setTo(to)
        .setLevel(numbers[0].toFloat())
        .setToLevel(numbers[1].toFloat())
        .setDistM(metres)
        .setDurS(duration)
        .apply { place?.let { setName(it) } }
        .build()
}

/**
 * Per-step metres and seconds are independently rounded by the router. Reconcile those rounding errors with its
 * authoritative total, otherwise splitting and joining a street on every live update slowly changes it.
 */
private fun List<StationRouter.Step>.distribute(total: Int, value: (StationRouter.Step) -> Int): IntArray {
    val sum = sumOf(value)
    var running = 0
    var assigned = 0
    return IntArray(size) { i ->
        running += value(this[i])
        val next = if (sum == 0) total else (running.toDouble() * total / sum).roundToInt()
        (next - assigned).also { assigned = next }
    }
}

/**
 * Convert a complete station route into the same walk as the map, tracking and directions read. Geometry-specific flags
 * of the old path cannot carry over, e.g. guessed ranges, doors in the middle or indexes of covered edges. Its levels
 * have the numbers on the signs, as those of the engine's walks do, not the ids of the model.
 */
internal fun stationWalk(model: Station3D.Model, route: StationRouter.Route): Walk? {
    if (route.same || route.points.size < 2 || route.seconds <= 0 || route.length < 0) return null
    val points = route.points
    val levels = model.levels
    if (
        levels.isEmpty() ||
            levels.any { !it.id.isFinite() || !it.z.isFinite() } ||
            levels.zipWithNext().any { (a, b) -> b.id <= a.id }
    )
        return null
    // Fractional points on a ramp can interpolate between its documented
    // floors. Never extrapolate a missing level from another storey's height.
    fun known(level: Double) = levels.any { it.id == level }
    if (
        points.any { p ->
            !p.x.isFinite() ||
                !p.y.isFinite() ||
                !p.level.isFinite() ||
                !known(p.level) && !(known(floor(p.level)) && known(ceil(p.level)))
        }
    )
        return null
    if (
        route.steps.isEmpty() ||
            route.steps.any {
                it.warn || it.from !in points.indices || it.to !in it.from..points.lastIndex
            }
    )
        return null
    val coords = points.map { point ->
        val (lat, lon) = model.toLatLng(point.xy)
        if (lat !in 45.6..48.0 || lon !in 5.7..10.7) return null
        coord(lat, lon)
    }
    // Interpolate only between the model's known heights. Count the climb
    // on foot, without counting metres travelled in a lift as a hill.
    var up = 0.0
    var down = 0.0
    if (levels.size >= 2)
        for (step in route.steps) {
            if (step.kind == StepKind.ELEVATOR || step.kind == StepKind.ESCALATOR) continue
            for (i in step.from until step.to) {
                val dz = model.z(points[i + 1].level) - model.z(points[i].level)
                if (dz > 0) up += dz else down -= dz
            }
        }
    // The station model records flights, not the number of individual steps.
    // Keep their directions, without inventing values for stairsUp/stairsDown.
    val escalators = route.steps.count { it.kind == StepKind.ESCALATOR }
    val stairs = route.steps.any { it.kind == StepKind.STAIRS }
    val metres = route.steps.distribute(route.length) { it.len }
    val seconds = route.steps.distribute(route.seconds) { it.seconds }
    val numbers = levels.numbers(route.steps.flatMap { listOf(it.level, it.toLevel) }).chunked(2)
    val steps = route.steps.mapIndexed { i, step -> step.direction(metres[i], seconds[i], numbers[i]) }
    return Walk.newBuilder()
        .setGeometry(encodePath(coords))
        .addAllLevels(levels.numbers(points.map { it.level }).map { Floor.newBuilder().setLevel(it.toFloat()).build() })
        .addAllSteps(steps)
        .setNetwork(Range.newBuilder().setFrom(0).setTo(points.lastIndex))
        .setDistanceM(route.length)
        .setDurationS(route.seconds)
        .setClimbM(up.roundToInt())
        .setDescentM(down.roundToInt())
        .setLifts(route.steps.count { it.kind == StepKind.ELEVATOR })
        .setEscalators(escalators)
        .setStepFree(!stairs && escalators == 0)
        .build()
}
