package app.omniroute.santiago.stations

import app.omniroute.santiago.kante.StationWire
import app.omniroute.santiago.kante.StationWire.Format
import org.json.JSONArray
import org.json.JSONObject

/** Rust reads the survey and validates all geometry. Only project the canonical record into drawing types here. */
internal object StationScript {
    class Failure(message: String) : Exception(message)

    fun payload(script: String, kind: Format = Format.PAYLOAD, key: String? = null): JSONObject =
        StationWire.file(StationWire.Asset(key, kind, script)) ?: throw Failure("Invalid station file")

    private fun <T> JSONArray.values(read: JSONArray.(Int) -> T) = List(length()) { read(it) }

    private fun <T> JSONObject.rows(key: String, read: JSONObject.() -> T) =
        getJSONArray(key).values { getJSONObject(it).read() }

    private fun JSONObject.strings(key: String) = getJSONArray(key).values { getString(it) }

    private fun JSONObject.numbers(key: String) = getJSONArray(key).values { getDouble(it) }

    private fun JSONObject.number(key: String) = if (isNull(key)) null else getDouble(key)

    private fun JSONObject.integer(key: String) = if (isNull(key)) null else getInt(key)

    private fun JSONArray.xy() = XY(getDouble(0), getDouble(1))

    private fun JSONArray.point() = XYL(getDouble(0), getDouble(1), getDouble(2))

    private fun JSONArray.line() = values { getJSONArray(it).xy() }

    private fun JSONObject.line() = getJSONArray("line").line()

    private fun JSONObject.rings(key: String) = getJSONArray(key).values { getJSONArray(it).line() }

    private fun JSONObject.xy() = getJSONArray("xy").xy()

    private fun JSONObject.level() = Station3D.normZero(getDouble("level"))

    private fun JSONObject.levels() =
        rows("levels") {
            Station3D.Level(
                Station3D.normZero(getDouble("id")),
                getDouble("z"),
                getString("name"),
                number("sh"),
                getDouble("number"),
            )
        }

    private fun JSONObject.closed() =
        optJSONObject("closed")?.run {
            Station3D.Closure(text("from"), text("until"), text("note"))
        }

    /** The station for drawing, and open at the rules, which find the ways over the floors of [solid]. */
    fun model(script: String, key: String? = null, solid: String? = null): Station3D.Model {
        val model = payload(script, Format.MODEL, key).model()
        return model.opened(StationWire.open(StationWire.Published(model = script, solid = solid)))
    }

    /** A station with ways to walk, and who surveyed it. */
    fun station(script: String, solid: String, key: String): StationCatalog.Loaded {
        val model = model(script, key, solid)
        val surveyed = payload(solid, Format.SOLID, key).strings("attribution")
        return StationCatalog.Loaded(model, (model.attribution + surveyed).distinct())
    }

    /** The layout of the railway station [uic] in a pack of them, which has no ways to walk. */
    fun layout(pack: String, uic: String): StationCatalog.Loaded {
        val plan = payload(pack, Format.LAYOUT, uic)
        val model = plan.getJSONObject("model").model()
        val solid = plan.getJSONObject("solid")
        val names = solid.rows("labels") { Triple(getString("kind"), getString("text"), getDouble("z")) }
        return StationCatalog.Loaded(
            model.opened(StationWire.open(StationWire.Published(key = uic, layout = pack))),
            (model.attribution + solid.strings("attribution")).distinct(),
            names
                .filter { (kind) -> kind == "platform" }
                .asReversed()
                .associate { (_, name, z) -> StationRouter.platformKey(name) to z },
        )
    }

    /** How a layout is drawn (as in station-layout-decode.ts). */
    private fun layoutNote(tag: String) =
        when (tag) {
            "outline" -> "Mapped platform outlines"
            "kerb" -> "Platform edges shown at schematic width"
            "axis" -> "Mapped platform lines shown at schematic width"
            "length" -> "ATLAS platform length · Position and width schematic"
            "paving" -> "Trackside paving traced from aerial imagery · Platform boundary unknown"
            "none" -> "Platform outlines unavailable · Boarding locations shown"
            "swissTLM3D" -> "Includes swissTLM3D"
            "heights" -> "Heights are schematic"
            "construction" -> "Includes track mapped under construction"
            else -> null
        }

    private fun JSONObject.model() =
        Station3D.Model(
            key = getString("key"),
            name = getString("name"),
            attribution = strings("attribution"),
            origin = getJSONArray("origin").xy(),
            uics = strings("uics"),
            levels = levels(),
            stops =
                rows("stops") {
                    Station3D.Stop(
                        getString("uic"),
                        getString("ref"),
                        getString("mode"),
                        getString("name"),
                        level(),
                        xy(),
                        getInt("node"),
                        getJSONArray("nodes").values { getInt(it) },
                        closed(),
                        text("note"),
                        optJSONArray("at")?.xy(),
                    )
                },
            entrances =
                rows("entrances") {
                    Station3D.Entrance(getString("name"), level(), xy(), getInt("node"), closed())
                },
            nodes = getJSONObject("graph").getJSONArray("nodes").values { getJSONArray(it).point() },
            layoutNote =
                text("layoutNote")
                    ?: optJSONArray("layout")?.values { getString(it) }?.mapNotNull(::layoutNote)?.joinToString("\n"),
            heights =
                getJSONArray("heights").values {
                    getJSONArray(it).run { Station3D.Height(getDouble(0), getDouble(1)) }
                },
            bbox = optJSONArray("bbox")?.values { getDouble(it) }.orEmpty(),
        )
}
