package app.omniroute.santiago.sports

import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import org.json.JSONArray
import org.json.JSONObject

/** What a stretch of a route is. */
enum class LegKind {
    TRACK,
    LIFT,
    WALK,
}

/**
 * One stretch of a route: a run or trail, a lift, or a walk (sidestepping, or pushing the bike). `what`: the run's
 * difficulty name or the trail's grade ("0".."5"), or the lift's kind (chair_lift …). `grade`: the same as a number, -1
 * for none.
 */
class Leg(
    val kind: LegKind,
    val name: String,
    val what: String?,
    val grade: Int,
    var m: Double,
    var s: Double,
    var up: Double,
    var down: Double,
    val points: MutableList<LngLat>,
)

/** A route: seconds, metres, metres up and down (bike), legs, and the hardest run or trail it takes (-1: none). */
class Route(
    val s: Double,
    val m: Double,
    val up: Double,
    val down: Double,
    val legs: List<Leg>,
    val hardest: Int,
) {
    val liftCount
        get() = legs.count { it.kind == LegKind.LIFT }

    val points: List<LngLat>
        get() = legs.flatMap { it.points }
}

/** Rust returns only the chosen edges. Lift geometry stays in the original area. */
internal class Edge(area: Area, edge: JSONObject) {
    val f = edge.getInt("f")
    val s = edge.getDouble("s")
    val m = edge.getDouble("m")
    val dz = edge.getDouble("dz")
    val j = edge.getBoolean("j")
    private val lift = area.lifts.getOrNull(f)?.line
    private val reverse = edge.getBoolean("rev")
    private val a = edge.getJSONArray("a").position()
    private val b = edge.getJSONArray("b").position()

    fun points() = lift?.points(reverse)?.toMutableList() ?: mutableListOf(a, b)
}

internal class Search(val seconds: Double, val edges: List<Edge>)

private fun JSONArray.position() = LngLat(getDouble(0), getDouble(1))

internal fun Line.coordinates(heights: Boolean): JSONArray {
    val points = JSONArray()
    for (i in 0 until size) {
        val point = JSONArray().put(lon[i]).put(lat[i])
        if (heights) point.put(z?.get(i) ?: 0.0)
        points.put(point)
    }
    return points
}

private fun network(
    area: Area,
    op: String,
    to: LngLat,
    levels: List<Int>,
    kmh: Double,
    noDown: Boolean,
    waits: DoubleArray?,
    from: LngLat? = null,
    climb: Double? = null,
    starts: List<LngLat> = emptyList(),
    max: Int? = null,
): JSONArray {
    val lifts = JSONArray()
    for (lift in area.lifts) {
        lifts.put(
            JSONObject()
                .put("kind", lift.kind)
                .put("name", lift.name)
                .put("line", lift.line.coordinates(false))
                .put("seconds", lift.seconds)
                .put("joined", lift.joined)
                .put("unconfirmed", lift.unconfirmed),
        )
    }
    val ways = JSONArray()
    val tracks = if (op == "stations" && climb != null) emptyList() else area.tracks
    for (track in tracks) {
        ways.put(
            JSONObject()
                .put("line", track.line.coordinates(true))
                .put("grade", track.grade)
                .put("two", if (climb == null) track.twoWay else !track.oneWay)
                .put("path", track.kind == "path"),
        )
    }
    val delays = JSONArray()
    waits?.forEach { if (it.isFinite()) delays.put(it) else delays.put(JSONObject.NULL) }
    val request =
        JSONObject()
            .put("op", op)
            .put("lifts", lifts)
            .put("ways", ways)
            .put("to", to.trailPoint())
            .put("levels", JSONArray(levels))
            .put("kmh", kmh)
            .put("noDown", noDown)
            .put("waits", delays)
            .put("starts", JSONArray(starts.map { it.trailPoint() }))
    max?.let { request.put("max", it.coerceAtLeast(0)) }
    from?.let { request.put("from", it.trailPoint()) }
    climb?.let { request.put("climb", it) }
    return Rules.ask(RuleName.TRAILS, JSONObject().put("network", request)) as JSONArray
}

internal fun sportPaths(
    area: Area,
    from: LngLat,
    to: LngLat,
    levels: List<Int>,
    kmh: Double,
    noDown: Boolean,
    waits: DoubleArray? = null,
    climb: Double? = null,
): List<Search> {
    val paths = network(area, "routes", to, levels, kmh, noDown, waits, from, climb)
    return List(paths.length()) { i ->
        val path = paths.getJSONObject(i)
        val edges = path.getJSONArray("edges")
        Search(path.getDouble("seconds"), List(edges.length()) { Edge(area, edges.getJSONObject(it)) })
    }
}

internal fun sportStations(area: Area, to: LngLat, prefs: SkiRouter.Prefs?, max: Int? = null): List<SkiRouter.Station> {
    val bike = if (prefs == null) MtbRouter.Prefs() else null
    val result =
        network(
            area,
            "stations",
            to,
            listOfNotNull(prefs?.max),
            prefs?.kmh ?: MtbRouter.DEFAULT_KMH,
            prefs?.skisDown ?: false,
            prefs?.waits,
            climb = bike?.climb,
            max = max,
        )
    return List(result.length()) { i ->
        val row = result.getJSONObject(i)
        val line = area.lifts[row.getInt("f")].line
        SkiRouter.Station(LngLat(line.lastLon, line.lastLat), row.getDouble("seconds"))
    }
}

internal fun timesTo(area: Area, starts: List<LngLat>, to: LngLat, prefs: SkiRouter.Prefs): DoubleArray {
    val times = network(area, "times", to, listOf(prefs.max), prefs.kmh, prefs.skisDown, prefs.waits, starts = starts)
    return DoubleArray(times.length()) { i -> if (times.isNull(i)) Double.POSITIVE_INFINITY else times.getDouble(i) }
}

internal fun skiReachFrom(area: Area, starts: List<LngLat>, prefs: SkiRouter.Prefs): List<Pair<Double, Double>> {
    val to = LngLat(area.west, area.south)
    val result = network(area, "reach", to, listOf(prefs.max), prefs.kmh, prefs.skisDown, prefs.waits, starts = starts)
    return List(result.length()) { i ->
        val row = result.getJSONObject(i)
        row.getDouble("km") to row.getDouble("downKm")
    }
}

/** Two legs of the same run or lift (one cut into ways) in a row are one; zero-length walks are dropped. */
internal fun mergeLegs(legs: List<Leg>): List<Leg> {
    val merged = ArrayList<Leg>()
    for (l in legs) {
        val prev = merged.lastOrNull()
        // (unnamed runs and trails of one grade in a row are one too: a step a person can follow)
        if (
            prev != null &&
                l.kind != LegKind.WALK &&
                l.kind == prev.kind &&
                l.name == prev.name &&
                l.what == prev.what &&
                (l.name.isNotEmpty() || l.kind == LegKind.TRACK)
        ) {
            prev.m += l.m
            prev.s += l.s
            prev.up += l.up
            prev.down += l.down
            prev.points.addAll(l.points.drop(1))
        } else merged.add(l)
    }
    // (a zero-length walk where the start or the end is on a vertex says nothing)
    return merged.filter { !(it.kind == LegKind.WALK && it.m < 1.0) }
}

internal const val REACH_M = 300.0
