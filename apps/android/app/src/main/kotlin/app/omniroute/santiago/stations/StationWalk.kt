package app.omniroute.santiago.stations

import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.hypot
import org.json.JSONArray
import org.json.JSONObject

/** A way as somebody walks it: corners rounded, through the middle of doorways, and what hides the view from it. */
internal class StationWalk
private constructor(
    val model: Station3D.Model,
    val route: StationRouter.Route,
    private val way: JSONObject?,
    private val walls: Map<Double, String>,
) {
    /** Only the graph's way, without a station round it. */
    constructor(model: Station3D.Model, route: StationRouter.Route) : this(model, route, null, emptyMap())

    /** The way with its path, as the viewer takes it. */
    fun viewerData(): JSONObject = JSONObject().put("route", route.viewerData(model)).put("way", way)

    /** Along the platform where the way ends. */
    val axis: XY? = way?.optJSONArray("axis")?.let { XY(it.getDouble(0), it.getDouble(1)) }

    /**
     * Which places (with the closed room each is in, or -1) a wall hides at eye height. A room's own walls don't hide
     * what is in it.
     */
    fun hidden(eye: XY, level: Double, places: List<Pair<XY, Int>>): List<Boolean> {
        val lines = walls.minByOrNull { abs(it.key - level) }?.value
        if (places.isEmpty() || lines == null) return places.map { false }
        val to = places.array { (at, room) -> at.pair().put(room) }
        val answer = StationViewer("sight", "{\"from\":${eye.pair()},\"to\":$to,\"walls\":$lines}").result as JSONArray
        return List(answer.length()) { answer.getBoolean(it) }
    }

    /**
     * The way as drawn, with the step at hand marked and the metres behind you faded: from above a tube with a pin at
     * its end, in first person a line on the floor. It leads into the open [door] of a coach on [level].
     */
    fun mesh(
        c: StationPalette,
        step: Int?,
        done: Double,
        firstPerson: Boolean,
        door: StationTrain.Door? = null,
        level: Double = 0.0,
    ): MeshData {
        if (route.points.isEmpty()) return MeshData.EMPTY
        val colors =
            mapOf(
                "line" to c.route,
                "case" to c.routeCase,
                "mark" to c.routeCase,
                "start" to c.start,
                "end" to c.end,
                "active" to c.routeStep,
                "rim" to 0xFFFFFFFF.toInt(),
                "done" to c.routeDone,
            )
        val input =
            viewerData()
                .put("step", step)
                .put("done", done)
                .put("pov", firstPerson)
                .put("compact", true)
                .put("centre", XY.ZERO.pair())
                .put("colors", JSONObject(colors))
                .put(
                    "doors",
                    listOfNotNull(door).array {
                        JSONObject()
                            .put("board", true)
                            .put("spot", it.spot.pair())
                            .put("inside", it.inside.pair())
                            .put("z", model.z(level))
                    },
                )
        return StationViewer("route", input).meshes()["way"] ?: MeshData.EMPTY
    }

    companion object {
        fun through(model: Station3D.Model, route: StationRouter.Route): StationWalk {
            if (route.same) return StationWalk(model, route)
            val input =
                JSONObject().put("station", model.drawn()).put("route", route.viewerData(model)).put("wayOnly", true)
            val answer = StationViewer("world", input).result as JSONObject
            val floors = answer.getJSONArray("walls")
            val walls =
                (0 until floors.length()).associate { i ->
                    val floor = floors.getJSONArray(i)
                    Station3D.normZero(floor.getDouble(0)) to floor.getJSONArray(1).toString()
                }
            return StationWalk(model, route, answer.optJSONObject("way"), walls)
        }
    }
}

/**
 * How long each step of a play-through takes, where one is at any moment and where one looks. The shared viewer makes a
 * few frames a second; between two of them it goes straight. Times are seconds of real time.
 */
internal class StationPlayClock(private val walk: StationWalk, private val firstPerson: Boolean) {
    /** [ride]: in a lift, looking the same way all along. [jump]: when one stands where a jump to the step leads. */
    class Piece(json: JSONObject) {
        val step = json.getInt("step")
        val t0 = json.getDouble("start")
        val t1 = json.getDouble("end")
        val ride = json.getBoolean("ride")
        val jump = json.getDouble("jump")
        internal val first = json.getInt("first")
        internal val count = json.getInt("count")
    }

    /**
     * Where the walker is: the point and its height, the step, metres along the route, the way it faces in plan
     * (radians from east, counter-clockwise; null in a lift) and from the eye to what it looks at in the scene.
     */
    data class Pose(
        val point: XYL,
        val height: Double,
        val step: Int,
        val along: Double,
        val dir: Double?,
        val look: StationFirstPerson.Look?,
        val ride: Boolean = false,
    )

    val pieces: List<Piece>
    private val frames: FloatArray

    init {
        val answer = StationViewer("timeline", walk.viewerData().put("pov", firstPerson))
        val rows = answer.result as JSONArray
        pieces = List(rows.length()) { Piece(rows.getJSONObject(it)) }
        frames = answer.floats()
    }

    val total: Double
        get() = pieces.lastOrNull()?.t1 ?: 0.0

    fun pieceOf(step: Int): Piece? = pieces.firstOrNull { it.step == step }

    /** When step i starts; a step that does not move (the arrival) starts at the end. */
    fun timeOfStep(i: Int): Double = pieces.firstOrNull { it.step >= i }?.t0 ?: total

    private fun pieceAt(t: Double): Piece? = pieces.firstOrNull { t < it.t1 } ?: pieces.lastOrNull()

    fun stepAt(t: Double): Int = pieceAt(t)?.step ?: 0

    /** The first time at which the walker has come so many metres along the route. */
    fun timeAtAlong(along: Double): Double {
        val question = walk.viewerData().put("pov", firstPerson).put("seek", along)
        return (StationViewer("timeline", question).result as Number).toDouble()
    }

    fun poseAt(t: Double): Pose {
        val piece = pieceAt(t)
        if (piece == null) {
            val r = walk.route
            val end = r.points.lastOrNull() ?: XYL(0.0, 0.0, 0.0)
            return Pose(
                end,
                walk.model.z(end.level),
                maxOf(0, r.steps.size - 1),
                r.dists.lastOrNull() ?: 0.0,
                null,
                null,
            )
        }
        val at = ((t - piece.t0) / (piece.t1 - piece.t0)).coerceIn(0.0, 1.0) * (piece.count - 1)
        val j = at.toInt().coerceIn(0, piece.count - 2)
        val from = (piece.first + j) * FRAME
        fun v(i: Int) = frames[from + i] + (frames[from + FRAME + i] - frames[from + i]) * (at - j)
        return Pose(
            point = XYL(v(0), v(1), v(2)),
            height = v(3),
            step = piece.step,
            along = v(4),
            dir = if (piece.ride || hypot(v(5), v(6)) < 0.01) null else atan2(v(6), v(5)),
            look = StationFirstPerson.Look(v(7), v(8), v(9)),
            ride = piece.ride,
        )
    }

    private companion object {
        /** East, north, level, height, metres along the way, the heading in plan, the look in the scene. */
        const val FRAME = 10
    }
}

/** Which labels a wall hides from the eye in first person. Asked again only once the eye has moved on. */
internal class StationSight(private val walk: StationWalk?, private val labels: List<DisplayLabel>) {
    private var eye: XY? = null
    private var level = 0.0
    private var hidden = BooleanArray(labels.size)

    fun hidden(from: XY, on: Double): BooleanArray {
        val was = eye
        if (walk == null || was != null && (from - was).length < 0.4 && abs(on - level) < 0.1) return hidden
        eye = from
        level = on
        val near =
            labels.indices.filter { i ->
                val l = labels[i]
                l.priority < 95 && abs(l.level - on) <= 0.5 && hypot(l.x - from.x, l.z + from.y) <= FAR
            }
        val answer = walk.hidden(from, on, near.map { XY(labels[it].x, -labels[it].z) to labels[it].room })
        hidden = BooleanArray(labels.size)
        near.forEachIndexed { k, i -> hidden[i] = answer[k] }
        return hidden
    }

    companion object {
        /** Metres at which a label is still of use to somebody walking. */
        const val FAR = 90.0
    }
}
