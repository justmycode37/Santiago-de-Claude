package app.omniroute.santiago.sports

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

internal const val REACH_M = 300.0

internal fun sportRule(op: String, input: Any): Any? = Rules.ask("sport", JSONObject().put(op, input))

internal fun LngLat.point() = JSONArray().put(lon).put(lat)

private fun Line.path() =
    JSONArray().apply {
        for (i in 0 until size) put(JSONArray().put(lon[i]).put(lat[i]))
    }

internal fun Track.way(bike: Boolean) =
    JSONObject()
        .put("name", label)
        .put("grade", grade.takeIf { it >= 0 })
        .put("difficulty", if (bike) MtbRouter.difficultyOf(this) else SkiRouter.gradeOf(this))
        .put("twoWay", if (bike) !oneWay else twoWay)
        .put("path", line.path())
        .put("heights", line.z?.let { z -> JSONArray().apply { for (h in z) put(h) } })

/** The local Rust graph returns indices into the lifts followed by the tracks. */
internal fun Area.plan(
    kmh: Double,
    limit: Int,
    noLiftDown: Boolean,
    waits: DoubleArray? = null,
    climb: Double? = null,
) =
    JSONObject()
        .put("android", true)
        .put("kmh", kmh)
        .put("limit", limit)
        .put("noLiftDown", noLiftDown)
        .put("climb", climb)
        .put("ways", JSONArray(tracks.map { it.way(climb != null) }))
        .put(
            "lifts",
            JSONArray(
                lifts.mapIndexed { i, l ->
                    val wait = waits?.getOrNull(i)
                    JSONObject()
                        .put("name", l.name)
                        .put("kind", l.kind)
                        .put("path", l.line.path())
                        .put("seconds", l.seconds)
                        .put("joined", l.joined)
                        .put("down", l.kind in SkiRouter.RIDE_DOWN)
                        .put("wait", wait?.takeIf { it.isFinite() })
                        .put("closed", wait == Double.POSITIVE_INFINITY)
                },
            ),
        )

internal fun JSONObject.starts(points: List<LngLat>, to: LngLat? = null) =
    put("starts", JSONArray(points.map { it.point() })).put("to", to?.point())

internal fun Area.routes(input: JSONObject, from: LngLat, to: LngLat, options: Boolean): List<Route> {
    input.put("from", from.point()).put("to", to.point())
    val results = sportRule(if (options) "options" else "route", input)
    return when (results) {
        is JSONArray -> List(results.length()) { readRoute(results.getJSONObject(it)) }
        is JSONObject -> listOf(readRoute(results))
        else -> emptyList()
    }
}

private fun Area.readRoute(r: JSONObject): Route {
    val parts = r.getJSONArray("legs")
    val legs =
        List(parts.length()) { i ->
            val l = parts.getJSONObject(i)
            val f = l.optInt("f", -1)
            val lift = lifts.getOrNull(f)
            val track = tracks.getOrNull(f - lifts.size)
            val grade = track?.grade ?: -1
            val what =
                lift?.kind
                    ?: if (grade < 0) null
                    else if (sport == Sport.SKI) SkiRouter.GRADE_NAMES[grade] else grade.toString()
            val points = l.getJSONArray("c")
            Leg(
                if (lift != null) LegKind.LIFT else if (track != null) LegKind.TRACK else LegKind.WALK,
                lift?.name ?: track?.label ?: "",
                what,
                grade,
                l.getDouble("m"),
                l.getDouble("s"),
                l.getDouble("up"),
                l.getDouble("down"),
                MutableList(points.length()) { j ->
                    val p = points.getJSONArray(j)
                    LngLat(p.getDouble(0), p.getDouble(1))
                },
            )
        }
    return Route(r.getDouble("s"), r.getDouble("m"), r.getDouble("up"), r.getDouble("down"), legs, r.getInt("hardest"))
}
