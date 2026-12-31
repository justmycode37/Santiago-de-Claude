package app.omniroute.santiago.transfers

import app.omniroute.santiago.journeys.arrival
import app.omniroute.santiago.journeys.departure
import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.decodePath
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import kante.v1.Coord
import kante.v1.PlaceRef
import kante.v1.PlanOptions
import kante.v1.Stairs
import kante.v1.StopCall
import kante.v1.Walk
import kante.v1.WalkPoint
import kante.v1.WalkRequest
import kante.v1.WalkStepKind
import kante.v1.Wheelchair
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.hypot
import org.json.JSONObject

internal fun walkLimit(
    nowS: Double,
    departureS: Double?,
    change: Boolean,
    marginS: Int,
    insideS: Int = 0,
    finalWalk: Boolean = false,
): Int? {
    val window =
        JSONObject()
            .put("nowS", nowS)
            .put("departureS", departureS)
            .put("change", change)
            .put("finalWalk", finalWalk)
            .put("marginS", marginS)
            .put("insideS", insideS)
    val budget = Rules.ask(RuleName.WAYS, JSONObject().put("reroute", window)) as? JSONObject ?: return null
    return if (budget.isNull("limitS")) null else budget.getInt("limitS")
}

/**
 * Ask the same engine as the planner for a street link to one known model entrance. With no approach, ask for a
 * complete replacement after a live move. Do not share the local name of a saved place or a location history.
 */
internal suspend fun StreetRequests.connect(
    approach: StationApproach?,
    original: Walk,
    before: StopCall?,
    after: StopCall?,
    options: PlanOptions,
): StationPath? {
    val inside = approach?.inside?.walk
    val incoming = approach?.incoming
    val entry =
        if (inside != null) {
            val points = decodePath(inside.geometry)
            if (points.size < 2) return null
            PlaceRef.newBuilder().setExact(true).setPos(if (incoming == true) points.first() else points.last()).build()
        } else null
    val from = (if (incoming == false) entry else original.from.ref(before)) ?: return null
    val to = (if (incoming == true) entry else original.to.ref(after)) ?: return null
    val start = (before?.arrival ?: original.dep) + if (incoming == false) inside?.durationS ?: 0 else 0
    if (start <= 0) return null
    val query = WalkRequest.newBuilder().setOptions(options).setFrom(from).setTo(to).setTime(start)
    if (before != null && after != null) {
        // Keep the requested buffer out of the time available for a detour.
        // A zero limit asks Kante for the quickest route even on a missed change.
        val room =
            walkLimit(
                nowS = before.arrival?.toDouble() ?: return null,
                departureS = after.departure?.toDouble() ?: return null,
                change = true,
                marginS = options.transferMarginS,
                insideS = inside?.durationS ?: 0,
            ) ?: return null
        query.limitS = room.toFloat()
    }
    val street = get(query.build()) ?: return null
    // The engine's only way there may lead a few metres through what is closed at this hour. The whole walk then says
    // so.
    if (!street.suitable(options) || approach != null && street.closedM > 0) return null
    val points = decodePath(street.geometry)
    if (!street.complete(points)) return null
    if (incoming != false && !street.from.matches(from, points.first(), before)) return null
    if (incoming != true && !street.to.matches(to, points.last(), after)) return null
    if (before == null && original.hasStartDoor() && !street.hasStartDoor()) return null
    if (after == null && original.hasDoor() && !street.hasDoor()) return null
    if (approach == null) return StationPath(street)

    // The exact end must meet the actual route, not just share an address
    // with it. An underground path below an entrance is not a valid join.
    val cut = if (approach.incoming) points.lastIndex else 0
    if (!points[cut].withinMetres(requireNotNull(entry).pos, 2.0)) return null
    val floor = street.getLevels(cut)
    if (approach.onPath && !floor.hasLevel()) return null
    if (floor.hasLevel() && !(abs(floor.level) < .01f)) return null
    val section = StreetSection(street, points, approach.incoming, cut, street.stepsList)
    val walk = section.join(approach.inside.walk) ?: return null
    return StationPath(walk, approach.inside.notice)
}

/**
 * The way inside with the engine's walks to the platforms its model does not have. Null: one of them could not be had,
 * so that the engine's whole walk stands.
 */
internal suspend fun StreetRequests.toPlatforms(
    path: StationPath,
    original: Walk,
    before: StopCall?,
    after: StopCall?,
    options: PlanOptions,
): StationPath? {
    var walk = path.walk
    val start = before?.arrival ?: original.dep
    if (start <= 0) return null
    for (gap in path.gaps) {
        val call = (if (gap.before) before else after) ?: return null
        val platform = WalkPoint.getDefaultInstance().ref(call) ?: return null
        val edge = PlaceRef.newBuilder().setExact(true).setPos(gap.edge).build()
        val query = WalkRequest.newBuilder().setOptions(options)
        query.setFrom(if (gap.before) platform else edge).setTo(if (gap.before) edge else platform)
        val street = get(query.setTime(if (gap.before) start else start + walk.durationS).build()) ?: return null
        val points = decodePath(street.geometry)
        if (!street.suitable(options) || street.closedM > 0 || !street.complete(points)) return null
        val cut = if (gap.before) points.lastIndex else 0
        val outer = if (gap.before) street.from else street.to
        if (!points[cut].withinMetres(gap.edge, 2.0) || !outer.matches(platform, points[points.lastIndex - cut], call))
            return null
        // An underground path below the platform is not a valid join.
        val inside = walk.getLevels(if (gap.before) 0 else walk.levelsCount - 1)
        if (abs(street.getLevels(cut).level - inside.level) >= .01f) return null
        walk =
            StreetSection(street, points, gap.before, cut, street.stepsList, entrance = false).join(walk) ?: return null
    }
    return StationPath(walk, path.notice)
}

private fun WalkPoint.ref(call: StopCall?): PlaceRef? {
    if (call == null) return if (hasPos()) PlaceRef.newBuilder().setPos(pos).build() else null
    val id = call.quay.id.ifBlank { call.quay.sloid }
    return if (id.isBlank()) null else PlaceRef.newBuilder().setQuay(id).build()
}

internal fun Coord.withinMetres(other: Coord, radius: Double): Boolean {
    val metres = 111_320.0
    return hypot((lat - other.lat) * metres, (lon - other.lon) * metres * cos(Math.toRadians(lat))) <= radius
}

private fun WalkPoint.matches(ref: PlaceRef, end: Coord, call: StopCall?): Boolean {
    if (call == null) return ref.hasPos() && (if (hasPos()) pos else end).withinMetres(ref.pos, 2.0)
    if (!hasQuay() || ref.quay != quay.id && ref.quay != quay.sloid) return false
    return !changed(call)
}

private fun Walk.suitable(options: PlanOptions): Boolean {
    if (
        durationS <= 0 ||
            distanceM <= 0 ||
            approximate ||
            hasApproxStart() ||
            hasApproxEnd() ||
            unmappedLevelChanges > 0
    )
        return false
    val stepFree = options.wheelchair || options.stairs == Stairs.STAIRS_NEVER
    if (
        stepFree &&
            (!this.stepFree ||
                stairsUp > 0 ||
                stairsDown > 0 ||
                noStepFreeDoor ||
                stepsList.any {
                    it.kind == WalkStepKind.WALK_STEP_KIND_STAIRS_UP ||
                        it.kind == WalkStepKind.WALK_STEP_KIND_STAIRS_DOWN
                })
    )
        return false
    if (
        (stepFree || options.hasEscalators() && !options.escalators) &&
            (escalators > 0 ||
                stepsList.any {
                    it.kind == WalkStepKind.WALK_STEP_KIND_ESCALATOR_UP ||
                        it.kind == WalkStepKind.WALK_STEP_KIND_ESCALATOR_DOWN
                })
    )
        return false
    return !options.wheelchair ||
        (door.wheelchair != Wheelchair.WHEELCHAIR_NO && startDoor.wheelchair != Wheelchair.WHEELCHAIR_NO)
}

private fun Walk.complete(points: List<Coord>): Boolean {
    if (
        points.size < 2 ||
            levelsCount != points.size ||
            !hasNetwork() ||
            network.from !in points.indices ||
            network.to !in network.from..points.lastIndex
    )
        return false
    if (stepsCount == 0 || stepsList.first().from != 0 || stepsList.last().to != points.lastIndex) return false
    if (
        stepsList.any { it.from !in points.indices || it.to !in it.from..points.lastIndex } ||
            stepsList.zipWithNext().any { (a, b) -> a.to != b.from }
    )
        return false
    return coveredList.all { it.from in points.indices && it.to in it.from..points.lastIndex }
}
