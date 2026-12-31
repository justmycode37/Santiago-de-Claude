package app.omniroute.santiago.stations

import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.stations.StationRouter.Step
import app.omniroute.santiago.stations.StationRouter.StepKind
import app.omniroute.santiago.stations.StationRouter.Turn
import org.json.JSONArray
import org.json.JSONObject

internal object RouterWords {
    fun levelShort(l: Double): String = Math.round(l).toString().replace('-', '−')

    fun fmtDist(m: Double): String = Rules.ask(RuleName.STATION_STEPS, JSONObject().put("metres", m)) as String

    fun step(o: JSONObject) =
        Step(
            StepKind.of(o.getString("kind")),
            o.getInt("from"),
            o.getInt("to"),
            o.getDouble("level"),
            o.getDouble("toLevel"),
            o.text("dir"),
            o.getInt("len"),
            o.getInt("seconds"),
            o.getString("text"),
            Turn.entries.firstOrNull { it.id == o.text("turn") },
            o.text("place"),
            o.optBoolean("warn"),
            o.text("sector"),
        )

    fun assumed(o: JSONObject): StationRouter.Assumed {
        val xy = o.getJSONArray("xy")
        return StationRouter.Assumed(o.text("sector"), XY(xy.getDouble(0), xy.getDouble(1)), o.getString("text"))
    }
}

/** Only the caller retains the last accepted fix. Coordinates stay on the device. */
internal fun StationRouter.Route.follow(request: JSONObject): JSONObject? {
    val path =
        request
            .put("points", points.array { it.json() })
            .put("dists", JSONArray(dists))
            .put("steps", steps.array { JSONObject().put("from", it.from).put("to", it.to).put("kind", it.kind.id) })
    return Rules.ask(RuleName.STATION_STEPS, JSONObject().put("follow", path)) as? JSONObject
}

/** [number] and [toNumber]: the floors of the step as the signs number them. */
internal data class StationMarker(
    val begin: Double,
    val cueUntil: Double?,
    val changes: Boolean,
    val number: Double,
    val toNumber: Double,
)

/** One set of markers per walk, reused by every frame of the preview. */
internal fun StationRouter.Route.previewMarkers(): List<StationMarker> {
    val input = steps.array {
        JSONObject()
            .put("kind", it.kind.id)
            .put("turn", it.turn?.id)
            .put("at", dists[it.from])
            .put("level", it.level)
            .put("toLevel", it.toLevel)
    }
    val levels = floors.array { JSONObject().put("id", it.id).put("number", it.number) }
    val query = JSONObject().put("steps", input).put("floors", levels)
    val cues = Rules.ask(RuleName.STATION_STEPS, JSONObject().put("cues", query)) as JSONArray
    return List(cues.length()) {
        with(cues.getJSONObject(it)) {
            StationMarker(
                getDouble("begin"),
                if (isNull("cueUntil")) null else getDouble("cueUntil"),
                getBoolean("changes"),
                getDouble("number"),
                getDouble("toNumber"),
            )
        }
    }
}
