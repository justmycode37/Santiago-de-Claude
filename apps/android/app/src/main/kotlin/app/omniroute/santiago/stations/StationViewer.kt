package app.omniroute.santiago.stations

import app.omniroute.santiago.kante.Scene
import app.omniroute.santiago.kante.Scene.floats
import java.nio.ByteBuffer
import org.json.JSONArray
import org.json.JSONObject
import org.json.JSONTokener

internal class StationGeometryUnavailable(reason: String = "no answer") :
    IllegalStateException("The station geometry: $reason")

/**
 * An answer of the shared station viewer (engine/rust/crates/rules/src/architecture/viewer). It lays out the station,
 * its trains and the way, and plays the walk. A question is JSON; the answer is JSON too, with packed numbers after it.
 * Nothing is kept between two questions.
 */
internal class StationViewer(command: String, payload: Any, operation: Int = 130) {
    val bytes: ByteBuffer
    val result: Any

    init {
        val input = "{\"$command\":$payload}".toByteArray()
        bytes = Scene.batch(operation, input.size) { put(input) } ?: throw StationGeometryUnavailable()
        result = bytes.header()
        (result as? JSONObject)
            ?.optString("wrong")
            ?.takeIf { it.isNotEmpty() }
            ?.let {
                throw StationGeometryUnavailable("$command: $it")
            }
    }

    fun floats(): FloatArray = bytes.floats(bytes.remaining() / 4)

    /** The named buffers that follow one another in the answer. */
    fun meshes(): Map<String, MeshData> {
        val groups = (result as JSONObject).getJSONArray("groups")
        return (0 until groups.length()).associate { i ->
            val group = groups.getJSONObject(i)
            val n = group.getInt("count")
            group.getString("name") to MeshData(bytes.floats(n * MeshData.STRIDE), n)
        }
    }
}

/** What an answer says of the numbers after it, where this buffer then stands. */
internal fun ByteBuffer.header(): Any {
    val text = ByteArray(int)
    get(text)
    position((position() + 3) and -4)
    return JSONTokener(String(text, Charsets.UTF_8)).nextValue()
}

internal fun XY.pair() = JSONArray().put(x).put(y)

internal fun List<XY>.coordinates() = array { it.pair() }

/** The station by its number at the rules, which read all that is drawn of it from its files. */
internal fun Station3D.Model.drawn(): Long = rules.id ?: throw StationGeometryUnavailable("the station is not open")

/** A way through the station: east, north, level, height and metres from its start. */
internal fun StationRouter.Route.viewerData(model: Station3D.Model): JSONObject =
    JSONObject()
        .put(
            "points",
            JSONArray(
                points.mapIndexed { i, p -> p.xy.pair().put(p.level).put(model.z(p.level)).put(dists[i]) },
            ),
        )
        .put(
            "steps",
            steps.array {
                JSONObject().put("kind", it.kind.id).put("from", it.from).put("to", it.to).put("seconds", it.seconds)
            },
        )
        .put("laid", isLaid)

private fun StationPalette.station() =
    JSONObject(
        mapOf(
            "top" to floorTop,
            "deep" to floorDeep,
            "upper" to floorUpper,
            "wall" to partition,
            "kerb" to kerb,
            "glass" to glass,
            "track" to track,
            "rail" to rail,
            "step" to step,
            "riser" to riser,
            "room" to room,
            "outline" to outline,
            "truss" to truss,
            "handrail" to handrail,
            "glassEdge" to glassEdge,
            "eyeWall" to povWall,
            "floor" to povFloor,
            "ceil" to povCeil,
            "bed" to bed,
            "steel" to steel,
            "route" to route,
            "up" to escUp,
            "down" to escDown,
            "both" to escBoth,
            "platform" to platform,
            "shop" to shop,
            "food" to food,
            "service" to service,
            "toilets" to toilets,
        ),
    )

/** Everything the renderer draws of a station but the way and the train. One upload holds both views. */
internal fun stationScene(
    model: Station3D.Model,
    palette: StationPalette,
    buildings: Boolean,
    route: StationRouter.Route? = null,
): StationScene {
    val input =
        JSONObject()
            .put("station", model.drawn())
            .put("compact", true)
            .put("colors", palette.station())
            .put("buildings", buildings)
            .put("route", route?.viewerData(model) ?: JSONObject())
    val viewer = StationViewer("world", input)
    val result = viewer.result as JSONObject
    val meshes = viewer.meshes()
    fun mesh(name: String) = meshes[name] ?: MeshData.EMPTY
    val rows = result.getJSONArray("fills")
    val fills =
        List(rows.length()) { i ->
            val f = rows.getJSONArray(i)
            Fill(
                first = f.getInt(0),
                count = f.getInt(1),
                level = f.getDouble(2).toFloat(),
                mode = f.getInt(3),
                y = f.getDouble(4).toFloat(),
                mat = f.getInt(5),
                underside = f.getBoolean(6),
            )
        }
    val box = result.getJSONArray("box")
    return StationScene(
        main = mesh("main"),
        shell = mesh("shell"),
        fillData = mesh("fill").data,
        fills = fills,
        labels = sceneLabels(result.getJSONArray("labels")),
        box = DoubleArray(6) { box.getDouble(it) },
        over = mesh("over"),
        pov = mesh("pov"),
        lines = mesh("lines"),
    )
}

private fun sceneLabels(rows: JSONArray): List<SceneLabel> =
    List(rows.length()) { i ->
        val l = rows.getJSONObject(i)
        val kind = l.getString("kind")
        val up = l.getDouble("up")
        val (style, height) =
            when (kind) {
                "platform",
                "place",
                "entrance",
                "level",
                "landmark",
                "facility" -> kind to up
                // (a train names the sectors along itself)
                "sector" -> "platform-sector" to up
                // a shop: over the head of its pin, which the shader stretches with the station
                else -> "room" to up / StationScene.STRETCH
            }
        SceneLabel(
            l.getString("text"),
            style,
            l.getDouble("x"),
            l.getDouble("z") + height,
            -l.getDouble("y"),
            Station3D.normZero(l.getDouble("level")),
            l.optInt("room", -1),
            l.getInt("priority"),
            l.getDouble("near"),
            l.optBoolean("aside"),
        )
    }

/** The cabin of a lift round the rider, who stands at its origin and faces +x. */
internal fun liftCar(): MeshData =
    StationViewer("car", JSONObject().put("compact", true)).meshes()["car"] ?: MeshData.EMPTY
