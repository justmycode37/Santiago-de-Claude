package app.omniroute.santiago.stations

import org.json.JSONArray
import org.json.JSONObject

/** What the engine shows of a station by itself (`station.state` in docs/map-engine.md). */
internal data class StationShown(
    val ready: Boolean = false,
    /** Its files cannot be had, or make no station. */
    val failed: Boolean = false,
    /** Of which way the rest is said. */
    val way: Int = 0,
    val step: Int? = null,
    val floor: Double? = null,
    /** The train is looked at: these coaches of it, or none and so all. */
    val train: List<Int>? = null,
    /** All of the station is looked at. */
    val all: Boolean = false,
    val playing: Boolean = false,
    /** One stands in it. */
    val eye: Boolean = false,
    val hasBuildings: Boolean = false,
    /** While one goes: the step the next sign is for, and the metres to it. */
    val cue: Pair<Int, Int>? = null,
) {
    companion object {
        fun of(json: String): StationShown =
            JSONObject(json).run {
                StationShown(
                    ready = getBoolean("ready"),
                    failed = text("failed") != null,
                    way = optInt("way"),
                    step = if (isNull("step")) null else getInt("step"),
                    floor = if (isNull("floor")) null else Station3D.normZero(getDouble("floor")),
                    train = optJSONArray("train")?.let { list -> List(list.length()) { list.getInt(it) } },
                    all = getBoolean("all"),
                    playing = getBoolean("playing"),
                    eye = getBoolean("eye"),
                    hasBuildings = getBoolean("hasBuildings"),
                    cue = optJSONArray("cue")?.let { it.getInt(0) to it.getDouble(1).toInt() },
                )
            }
    }
}

/** A place in the station that was tapped, in the model's metres. */
data class StationSpot(val xy: XY, val level: Double)

/** The next sign on the way. */
data class StationCue(
    val index: Int,
    val metres: Int,
    val kind: StationRouter.StepKind,
    val turn: StationRouter.Turn?,
    val dir: String?,
    /** The floor it leads to, as the signs number it. */
    val toNumber: Double,
)

private fun XY.pair() = JSONArray().put(x).put(y)

/** The way as the engine takes it (`station.way`). */
internal fun StationRouter.Route.told(): JSONObject =
    JSONObject()
        .put("points", points.array { it.xy.pair().put(it.level) })
        .put("dists", JSONArray(dists))
        .put(
            "steps",
            steps.array {
                JSONObject()
                    .put("kind", it.kind.id)
                    .put("from", it.from)
                    .put("to", it.to)
                    .put("level", it.level)
                    .put("toLevel", it.toLevel)
                    .put("dir", it.dir)
                    .put("turn", it.turn?.id)
                    .put("seconds", it.seconds)
            },
        )
        .put("laid", isLaid)
        .put("same", same)
        .put("toStop", toStop?.let { JSONObject().put("ref", it.ref).put("name", it.name).put("mode", it.mode) })

/** A vehicle at its platform as the engine takes it (`station.trains`). */
internal fun StationTrain.Standing.told(
    door: StationTrain.Door? = null,
    nearest: Boolean = false,
    sector: String? = null,
): JSONObject {
    val cars =
        layout.cars.array { car ->
            val coach =
                car.coach?.let {
                    JSONObject()
                        .put("kind", it.kind.name.lowercase())
                        .put("cls", it.travelClass)
                        .put("closed", it.closed)
                        .put("recommended", it.recommended)
                        .put("declassed", it.declassed)
                        .put("sectors", JSONArray(it.sectors))
                        .put("sign", it.number?.toString())
                }
            JSONObject()
                .put("a", car.a.pair())
                .put("b", car.b.pair())
                .put("idx", car.index)
                .put("noseA", car.noseA)
                .put("noseB", car.noseB)
                .put("coach", coach)
        }
    val laid =
        JSONObject()
            .put("kind", layout.kind)
            .put("level", layout.level)
            .put("cars", cars)
            .put("side", layout.side.pair())
            .put("narrow", layout.narrow)
            .put("approx", layout.approx)
    return JSONObject()
        .put("role", if (arriving) "alight" else "board")
        .put("layout", laid)
        .put("targets", JSONArray(layout.cars.filter { it.coach?.recommended == true }.map { it.index }))
        .put("door", door?.let { JSONObject().put("xy", it.spot.pair()).put("inside", it.inside.pair()) })
        .put("nearest", nearest)
        .put("sector", sector)
        .put("sectors", JSONArray(sectors))
        .put("title", title)
        .put("heading", heading)
        .put("usual", usual)
}
