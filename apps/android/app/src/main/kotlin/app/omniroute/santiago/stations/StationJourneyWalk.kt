package app.omniroute.santiago.stations

import app.omniroute.santiago.kante.StationWire
import app.omniroute.santiago.kante.decodePath
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import kante.v1.Coord
import kante.v1.Walk
import kante.v1.WalkStepKind

/**
 * A walk of a planned journey, drawn in the layout of a station that has no walking graph of its own. [boarding]: it
 * leads to a train here (its last stretch in the station is shown), else from one (its first).
 */
data class StationJourneyWalk(val walks: List<Walk>, val boarding: Boolean)

/** The part of the journey's walk that lies in this layout; null: none of it is known to. */
internal fun StationCatalog.Loaded.route(walk: StationJourneyWalk, platform: String?): StationRouter.Route? {
    // where the engine knows no level, the walk is on the platform's
    val height =
        platform?.let(StationRouter::platformKey)?.let { key ->
            solid.labels.firstOrNull { it.kind == "platform" && StationRouter.platformKey(it.text) == key }?.z
        }
    val query =
        StationWire.Journey(
            bbox = model.bbox,
            heights = model.heights.map { listOf(it.level, it.z) },
            walks = walk.walks.map { it.part(model) },
            boarding = walk.boarding,
            fallbackLevel = model.levels.firstOrNull { it.z == height }?.id ?: 0.0,
            rounded = true,
        )
    val r = StationWire.journey(query) ?: return null
    val points = r.getJSONArray("points")
    val steps = r.getJSONArray("steps")
    val dists = r.getJSONArray("dists")
    return StationRouter.Route(
        points =
            List(points.length()) {
                with(points.getJSONArray(it)) { XYL(getDouble(0), getDouble(1), getDouble(2)) }
            },
        nodes = emptyList(),
        length = r.getInt("length"),
        seconds = r.getInt("seconds"),
        steps = List(steps.length()) { RouterWords.step(steps.getJSONObject(it)) },
        dists = List(dists.length()) { dists.getDouble(it) },
        edges = List(points.length() - 1) { -1 },
        fromDist = 0.0,
        toDist = 0.0,
        floors = model.levels,
    )
}

private fun Walk.part(model: Station3D.Model): StationWire.Part {
    val points = decodePath(geometry)
    fun line(of: List<Coord>) = of.map { c -> model.toLocal(c.lat, c.lon).let { listOf(it.x, it.y) } }
    val last = points.lastIndex
    // the straight lines at its ends are not ways
    val start = if (hasApproxStart() && approxStart > 0) minOf(approxStart, last) else null
    val end = if (hasApproxEnd() && approxEnd < last) approxEnd else null
    val directions =
        stepsList
            .filter { it.kind != WalkStepKind.WALK_STEP_KIND_ARRIVE }
            .map {
                val from = maxOf(it.from, start ?: 0)
                val to = minOf(it.to, end ?: last)
                StationWire.Direction(
                    coords = line(if (from <= to) points.subList(from, to + 1) else emptyList()),
                    text = it.text,
                    connector = it.kind.connector,
                )
            }
    return StationWire.Part(
        coords = line(points),
        levels = levelsList.map { if (it.hasLevel()) it.level.toDouble() else null },
        dirs = directions,
        approx = approximate,
        approxTo = start,
        approxFrom = end,
    )
}

private val WalkStepKind.connector: String?
    get() =
        when (this) {
            WalkStepKind.WALK_STEP_KIND_STAIRS_UP,
            WalkStepKind.WALK_STEP_KIND_STAIRS_DOWN -> "stairs"
            WalkStepKind.WALK_STEP_KIND_ESCALATOR_UP,
            WalkStepKind.WALK_STEP_KIND_ESCALATOR_DOWN -> "escalator"
            WalkStepKind.WALK_STEP_KIND_RAMP_UP,
            WalkStepKind.WALK_STEP_KIND_RAMP_DOWN -> "ramp"
            WalkStepKind.WALK_STEP_KIND_LIFT -> "lift"
            else -> null
        }
